"""Prepare a patch release from main; publish the same tested archive to both portals."""

import argparse
from datetime import date
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib import error, parse, request
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z")
SEPARATOR = "-" * 99
GALLERY_SCREENSHOTS = (
    "docs/examples/loading-stations/compact-nauvis-copper.jpg",
    "docs/examples/loading-stations/super-compact-nauvis-iron.jpg",
)
spec = importlib.util.spec_from_file_location("package_mod", ROOT / "scripts/package_mod.py")
package_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(package_mod)


class ReleaseError(Exception):
    pass


def run(*args, cwd=ROOT, binary=False, input_text=None):
    result = subprocess.run(args, cwd=cwd, capture_output=True,
                            input=None if input_text is None else input_text.encode())
    if result.returncode:
        # gh/git can include credential or signed URL details in errors; do not echo them.
        raise ReleaseError(f"{args[0]} {args[1]} failed (exit {result.returncode})")
    return result.stdout if binary else result.stdout.decode().strip()


def git(root, *args):
    return run("git", *args, cwd=root)


def version_tuple(version):
    if not VERSION.fullmatch(version):
        raise ReleaseError("Version must be three non-negative integers, for example 1.10.4")
    return tuple(map(int, version.split(".")))


def release_notes(changelog, version):
    sections = re.split(r"(?m)^-{10,}\s*$", changelog)
    sections = [s.strip() for s in sections if s.strip()]
    if not sections or sections[0].splitlines()[0] != f"Version: {version}":
        raise ReleaseError("The first changelog entry must match info.json")
    lines = sections[0].splitlines()
    if len(lines) < 4 or not lines[1].startswith("Date: "):
        raise ReleaseError("The latest changelog needs a date and release notes")
    try:
        date.fromisoformat(lines[1][6:])
    except ValueError as exc:
        raise ReleaseError("Invalid changelog date") from exc
    if not any(line.startswith("    - ") for line in lines):
        raise ReleaseError("The latest changelog must contain at least one bullet")
    notes = [f"## {version}", "", lines[1], ""]
    for line in lines[2:]:
        if line.startswith("  ") and not line.startswith("    ") and line.endswith(":"):
            notes.extend([f"### {line.strip()[:-1]}", ""])
        else:
            notes.append(line[4:] if line.startswith("    ") else line)
    return "\n".join(notes).rstrip() + "\n"


def github_release_notes(root, changelog, version):
    notes = release_notes(changelog, version)
    supplement = root / "docs" / "releases" / f"v{version}.md"
    if supplement.is_file():
        notes += "\n" + supplement.read_text(encoding="utf-8").strip() + "\n"
    return notes


def next_release(root):
    info = json.loads((root / "info.json").read_text(encoding="utf-8-sig"))
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", info["name"]):
        raise ReleaseError("Invalid mod name")
    current = version_tuple(info["version"])
    source = git(root, "rev-parse", "HEAD")
    tags = [t for t in git(root, "tag", "--merged", source, "--list", "v*").splitlines()
            if VERSION.fullmatch(t[1:])]
    previous = max(tags, key=lambda t: version_tuple(t[1:])) if tags else None
    if previous and current <= version_tuple(previous[1:]):
        major, minor, patch = version_tuple(previous[1:])
        info["version"] = f"{major}.{minor}.{patch + 1}"
    changelog = (root / "changelog.txt").read_text(encoding="utf-8-sig")
    top = re.search(r"(?m)^Version: (.+)$", changelog)
    if not top or top[1] != info["version"]:
        revision = f"{previous}..{source}" if previous else source
        subjects = git(root, "log", "--reverse", "--format=%h %s", revision).splitlines()
        groups = {"Features": [], "Bugfixes": [], "Optimizations": [], "Changes": []}
        for entry in subjects:
            subject = entry.split(" ", 1)[1]
            kind = subject.split(":", 1)[0].split("(", 1)[0]
            category = {"feat": "Features", "fix": "Bugfixes", "perf": "Optimizations"}.get(kind, "Changes")
            groups[category].append(entry)
        if not subjects:
            raise ReleaseError("No changes since the previous release")
        # Source date is stable when a failed run is retried on a different day.
        header = [SEPARATOR, f"Version: {info['version']}", f"Date: {git(root, 'show', '-s', '--format=%cs', source)}"]
        for category, entries in groups.items():
            if entries:
                header.extend([f"  {category}:", *(f"    - {entry}" for entry in entries)])
        changelog = "\n".join(header) + "\n" + changelog
    notes = github_release_notes(root, changelog, info["version"])
    return info, changelog, notes, source


def prepare(root, output):
    info, changelog, notes, source = next_release(root)
    original = {p: (root / p).read_bytes() for p in ("info.json", "changelog.txt")}
    info_text = json.dumps(info, ensure_ascii=False, indent=2) + "\n"
    output.mkdir(parents=True, exist_ok=True)
    # Package the prospective version without leaving local source edits behind.
    try:
        (root / "info.json").write_text(info_text, encoding="utf-8", newline="\n")
        (root / "changelog.txt").write_text(changelog, encoding="utf-8", newline="\n")
        archive = package_mod.package(root, output)
    finally:
        for p, data in original.items():
            (root / p).write_bytes(data)
    data = archive.read_bytes()
    manifest = dict(name=info["name"], title=info["title"], version=info["version"],
                    tag="v" + info["version"], source_commit=source, archive=archive.name,
                    sha256=hashlib.sha256(data).hexdigest(), sha1=hashlib.sha1(data).hexdigest())
    (output / "info.json").write_text(info_text, encoding="utf-8", newline="\n")
    (output / "changelog.txt").write_text(changelog, encoding="utf-8", newline="\n")
    (output / "notes.md").write_text(notes)
    (output / "SHA256SUMS").write_text(f"{manifest['sha256']}  {archive.name}\n")
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"Prepared {manifest['tag']} from {source[:12]}: {archive.name}")
    return manifest


def verify(root, output):
    m = json.loads((output / "manifest.json").read_text())
    version_tuple(m["version"])
    if m["tag"] != "v" + m["version"] or m["archive"] != f"{m['name']}_{m['version']}.zip":
        raise ReleaseError("Invalid release artifact identity")
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", m["name"]):
        raise ReleaseError("Invalid artifact mod name")
    if git(root, "rev-parse", "HEAD") != m["source_commit"]:
        raise ReleaseError("Release artifact belongs to another source commit")
    data = (output / m["archive"]).read_bytes()
    if hashlib.sha256(data).hexdigest() != m["sha256"] or hashlib.sha1(data).hexdigest() != m["sha1"]:
        raise ReleaseError("Release archive checksum mismatch")
    info = json.loads((output / "info.json").read_text(encoding="utf-8"))
    if (info["name"], info["version"]) != (m["name"], m["version"]):
        raise ReleaseError("Release metadata mismatch")
    if (output / "notes.md").read_text() != github_release_notes(root, (output / "changelog.txt").read_text(encoding="utf-8"), m["version"]):
        raise ReleaseError("Release notes do not match the changelog")
    if (output / "SHA256SUMS").read_text() != f"{m['sha256']}  {m['archive']}\n":
        raise ReleaseError("Release checksum file mismatch")
    with zipfile.ZipFile(output / m["archive"]) as z:
        prefix = f"{m['name']}_{m['version']}/"
        expected_names = {prefix + p.relative_to(root).as_posix() for p in package_mod.source_files(root)}
        names = z.namelist()
        if len(names) != len(set(names)) or set(names) != expected_names:
            raise ReleaseError("Release archive has missing, extra or duplicate files")
        for entry in names:
            if not entry.startswith(prefix) or ".." in Path(entry).parts:
                raise ReleaseError("Invalid archive member path")
            relative = entry[len(prefix):]
            expected = output / relative if relative in ("info.json", "changelog.txt") else root / relative
            if not expected.is_file() or z.read(entry) != expected.read_bytes():
                raise ReleaseError("Packaged source differs from the checked-out source")
        if json.loads(z.read(prefix + "info.json")) != info:
            raise ReleaseError("Packaged info.json mismatch")
    return m


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Factorio:
    def __init__(self, key, edit_key=None, publish_key=None):
        self.key = key
        self.edit_key = edit_key or key
        self.publish_key = publish_key or key
        self.new_listing = False
        self.opener = request.build_opener(NoRedirect())
        self.upload_url = None

    def json(self, url, data=None, headers=None, operation="request", missing_ok=False):
        try:
            with self.opener.open(request.Request(url, data=data, headers=headers or {}), timeout=60) as response:
                result = json.load(response)
        except error.HTTPError as exc:
            if missing_ok and exc.code == 404:
                exc.close()
                return None
            try:
                code = json.load(exc).get("error", "")
            except (ValueError, AttributeError):
                code = ""
            finally:
                exc.close()
            # Only expose a structured error code, never response messages or signed URLs.
            detail = f" ({code})" if isinstance(code, str) and re.fullmatch(r"[A-Za-z0-9_.-]{1,80}", code) else ""
            hint = "; FACTORIO_API_KEY needs a valid key with ModPortal: Upload Mods permission" if code == "InvalidApiKey" else ""
            if operation == "first publication" and (code == "InvalidApiKey" or exc.code in (401, 403)):
                hint = "; FACTORIO_PUBLISH_API_KEY or FACTORIO_API_KEY needs ModPortal: Publish Mods permission"
            if operation in ("listing update", "gallery upload initialization") and exc.code in (401, 403):
                hint = "; FACTORIO_EDIT_API_KEY or FACTORIO_API_KEY needs ModPortal: Edit Mods permission"
            raise ReleaseError(f"Factorio {operation} returned HTTP {exc.code}{detail}{hint}") from None
        except (error.URLError, TimeoutError, ValueError):
            raise ReleaseError("Factorio API request failed; retry to reconcile publication state") from None
        if result.get("error"):
            raise ReleaseError("Factorio API rejected the request")
        return result

    def details(self, name, missing_ok=False):
        # This endpoint is publicly cached for up to 15 minutes. Each verification
        # must bypass that snapshot, including the check before a retried upload.
        url = f"https://mods.factorio.com/api/mods/{name}/full?release_check={uuid.uuid4().hex}"
        result = self.json(url, headers={"Cache-Control": "no-cache"}, missing_ok=missing_ok)
        if result and "tags" in result:
            result["tags"] = sorted(result["tags"])
        if result and result.get("description"):
            result["description"] = result["description"].replace("\r\n", "\n").rstrip("\n")
        return result

    def exists(self, m):
        result = self.details(m["name"], missing_ok=True)
        self.new_listing = result is None
        if self.new_listing:
            return False
        release = next((r for r in result.get("releases", []) if r["version"] == m["version"]), None)
        if release and (release.get("sha1") != m["sha1"] or release.get("file_name") != m["archive"]):
            raise ReleaseError("Factorio version already exists with different contents; refusing to overwrite")
        return release is not None

    def sync_listing(self, info, source_url, description):
        name = info["name"]
        wanted = {"title": info["title"], "source_url": source_url,
                  "summary": info["description"], "description": description.rstrip("\n")}
        if info.get("homepage"):
            wanted["homepage"] = info["homepage"]
        current = self.details(name)
        wanted["category"] = "utilities"
        wanted["tags"] = sorted(set(current.get("tags", [])) | {"mining", "logistics", "fluids", "trains", "blueprints"})
        changes = {key: value for key, value in wanted.items() if current.get(key) != value}
        if not changes:
            return
        boundary = uuid.uuid4().hex
        body = "".join(f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'
                       for key, values in {"mod": name, **changes}.items()
                       for value in (values if key == "tags" else [values])) + f"--{boundary}--\r\n"
        response = self.json("https://mods.factorio.com/api/v2/mods/edit_details", body.encode(),
                             {"Authorization": "Bearer " + self.edit_key,
                              "Content-Type": "multipart/form-data; boundary=" + boundary}, operation="listing update")
        if response.get("success") is not True:
            raise ReleaseError("Factorio did not confirm the listing update")
        for delay in (0, 2, 4, 8, 16):
            time.sleep(delay)
            current = self.details(name)
            if all(current.get(key) == value for key, value in wanted.items()):
                return
        raise ReleaseError("Factorio listing update not yet visible; rerun to verify")

    def authorize_upload(self, m):
        """Validate the key before creating any release commits, tags or drafts."""
        endpoint = "init_publish" if self.new_listing else "releases/init_upload"
        key = self.publish_key if self.new_listing else self.key
        init = self.json("https://mods.factorio.com/api/v2/mods/" + endpoint,
                         parse.urlencode({"mod": m["name"]}).encode(),
                         {"Authorization": "Bearer " + key, "Content-Type": "application/x-www-form-urlencoded"},
                         operation="first publication" if self.new_listing else "upload initialization")
        self.upload_url = self.upload_destination(init)

    @staticmethod
    def upload_destination(init):
        url = init.get("upload_url", "")
        destination = parse.urlsplit(url)
        if (destination.scheme != "https" or not destination.hostname
                or not (destination.hostname == "factorio.com" or destination.hostname.endswith(".factorio.com"))
                or destination.username or destination.password or destination.port not in (None, 443)):
            raise ReleaseError("Unexpected Factorio upload destination")
        return url

    def sync_gallery(self, name, paths):
        def visible_ids():
            return {image["id"] for image in self.details(name)["images"]}

        visible = visible_ids()
        wanted = set()
        for path in paths:
            image = path.read_bytes()
            image_id = hashlib.sha1(image).hexdigest()
            wanted.add(image_id)
            if image_id in visible:
                continue
            init = self.json("https://mods.factorio.com/api/v2/mods/images/add",
                             parse.urlencode({"mod": name}).encode(),
                             {"Authorization": "Bearer " + self.edit_key,
                              "Content-Type": "application/x-www-form-urlencoded"},
                             operation="gallery upload initialization")
            boundary = uuid.uuid4().hex
            body = (f'--{boundary}\r\nContent-Disposition: form-data; name="image"; filename="{path.name}"\r\n'
                    'Content-Type: image/jpeg\r\n\r\n').encode() + image + f"\r\n--{boundary}--\r\n".encode()
            uploaded = self.json(self.upload_destination(init), body,
                                 {"Content-Type": f"multipart/form-data; boundary={boundary}"}, operation="gallery upload")
            if uploaded.get("id") != image_id:
                raise ReleaseError("Factorio did not confirm the uploaded screenshot's SHA-1")
        if wanted <= visible:
            return
        for delay in (0, 2, 4, 8, 16, 30):
            time.sleep(delay)
            if wanted <= visible_ids():
                return
        raise ReleaseError("Factorio gallery images not yet visible; rerun to verify")

    def upload(self, m, archive):
        if self.upload_url is None:
            self.authorize_upload(m)
        boundary = uuid.uuid4().hex
        metadata = ""
        if self.new_listing:
            metadata = "".join(f'--{boundary}\r\nContent-Disposition: form-data; name="{field}"\r\n\r\n{value}\r\n'
                               for field, value in (("category", "utilities"), ("license", "default_mit")))
        body = (metadata + f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{archive.name}"\r\n'
                'Content-Type: application/zip\r\n\r\n').encode() + archive.read_bytes() + f"\r\n--{boundary}--\r\n".encode()
        # The signed upload URL does not need the account API key.
        result = self.json(self.upload_url, body, {"Content-Type": f"multipart/form-data; boundary={boundary}"},
                           operation="archive upload")
        if result.get("success") is not True:
            raise ReleaseError("Factorio did not confirm upload success")
        for delay in (0, 2, 4, 8, 16, 30):
            time.sleep(delay)
            if self.exists(m):
                return
        raise ReleaseError("Factorio upload not yet visible; rerun to verify without duplicate upload")


class GitHub:
    def __init__(self, repository):
        if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
            raise ReleaseError("Invalid GITHUB_REPOSITORY")
        self.repository = repository
        self.release_ids = {}

    def release(self, tag):
        if tag in self.release_ids:
            # Read back by ID: a new draft may not appear in tag/list queries immediately.
            return json.loads(run("gh", "api", f"repos/{self.repository}/releases/{self.release_ids[tag]}"))
        result = subprocess.run(["gh", "api", f"repos/{self.repository}/releases/tags/{tag}"], capture_output=True)
        if result.returncode:
            if b"(HTTP 404)" in result.stderr:
                # The tag endpoint only returns published releases. Authenticated listing
                # also includes drafts, including one created by an interrupted run.
                pages = json.loads(run("gh", "api", f"repos/{self.repository}/releases?per_page=100",
                                       "--paginate", "--slurp"))
                found = next((r for page in pages for r in page if r["tag_name"] == tag), None)
                if found:
                    self.release_ids[tag] = found["id"]
                return found
            raise ReleaseError("Could not read GitHub release state")
        found = json.loads(result.stdout)
        self.release_ids[tag] = found["id"]
        return found

    def asset_matches(self, asset, path):
        expected = hashlib.sha256(path.read_bytes()).hexdigest()
        if asset.get("digest"):
            return asset["digest"] == "sha256:" + expected
        data = run("gh", "api", f"repos/{self.repository}/releases/assets/{asset['id']}",
                   "-H", "Accept: application/octet-stream", binary=True)
        return hashlib.sha256(data).hexdigest() == expected

    def create_draft(self, m, commit, notes):
        payload = dict(tag_name=m["tag"], target_commitish=commit, draft=True,
                       name=f"{m['title']} {m['version']}", body=notes.read_text())
        created = json.loads(run("gh", "api", f"repos/{self.repository}/releases",
                                 "--method", "POST", "--input", "-", input_text=json.dumps(payload)))
        if created.get("tag_name") != m["tag"] or not created.get("draft") or not created.get("id"):
            raise ReleaseError("GitHub did not return the expected draft identity")
        self.release_ids[m["tag"]] = created["id"]
        return created

    def upload(self, tag, path):
        if tag not in self.release_ids and not self.release(tag):
            raise ReleaseError("GitHub release is missing before asset upload")
        # Upload directly to the known draft instead of doing another tag lookup in gh.
        endpoint = (f"https://uploads.github.com/repos/{self.repository}/releases/{self.release_ids[tag]}/assets"
                    f"?name={parse.quote(path.name, safe='')}")
        run("gh", "api", endpoint, "--method", "POST", "--input", str(path),
            "-H", "Content-Type: application/octet-stream")

    def publish(self, tag):
        state = self.release(tag)
        # Semver selection prevents a retried older draft from becoming the latest release.
        run("gh", "api", f"repos/{self.repository}/releases/{state['id']}",
            "--method", "PATCH", "-F", "draft=false", "-f", "make_latest=legacy")


def existing_release_commit(root, output, m):
    """Validate a retry against the immutable release tag, without mutating anything."""
    existing = git(root, "tag", "--list", m["tag"])
    if existing:
        commit = git(root, "rev-parse", m["tag"] + "^{commit}")
        if commit != m["source_commit"]:
            if git(root, "rev-parse", commit + "^") != m["source_commit"]:
                raise ReleaseError("Release tag belongs to another push")
            changed = git(root, "diff", "--name-only", m["source_commit"], commit).splitlines()
            if set(changed) - {"info.json", "changelog.txt"}:
                raise ReleaseError("Release tag changes code beyond version metadata")
        for path in ("info.json", "changelog.txt"):
            # A prepared release from an older Windows runner can already be
            # tagged with Git-normalized LF while its immutable artifact has CRLF.
            tagged = run("git", "show", f"{commit}:{path}", cwd=root, binary=True)
            prepared = (output / path).read_bytes()
            if tagged.replace(b"\r\n", b"\n") != prepared.replace(b"\r\n", b"\n"):
                raise ReleaseError("Release tag metadata differs from the tested artifact")
        return commit
    return None


def release_commit(root, output, m):
    """Atomically advance main and create a tag, or reuse this run's immutable tag."""
    existing = existing_release_commit(root, output, m)
    if existing:
        return existing
    remote = git(root, "ls-remote", "origin", "refs/heads/main").split()
    if not remote or remote[0] != m["source_commit"]:
        return None  # A newer push will publish the combined changes; never move main backwards.
    for path in ("info.json", "changelog.txt"):
        (root / path).write_bytes((output / path).read_bytes())
    git(root, "add", "--", "info.json", "changelog.txt")
    if set(git(root, "diff", "--cached", "--name-only").splitlines()) - {"info.json", "changelog.txt"}:
        raise ReleaseError("Unrelated staged files found; refusing to include them in release commit")
    # Always use a child commit: a rerun of the source must not count its own tag as a previous release.
    git(root, "-c", "user.name=github-actions[bot]", "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
        "commit", "--allow-empty", "-m", f"build(release): 发布模组 {m['version']} [skip ci]")
    commit = git(root, "rev-parse", "HEAD")
    git(root, "tag", m["tag"], commit)
    git(root, "push", "--atomic", "origin", "HEAD:refs/heads/main", f"refs/tags/{m['tag']}")
    return commit


def publish(root, output, portal, github):
    m = verify(root, output)
    existing = git(root, "tag", "--list", m["tag"])
    remote = git(root, "ls-remote", "origin", "refs/heads/main").split()
    if not remote:
        raise ReleaseError("Remote main is missing")
    if remote[0] != m["source_commit"]:
        try:
            owned = existing_release_commit(root, output, m) if existing else None
        except ReleaseError:
            owned = None
        if not owned:
            (output / "published.md").write_text("A newer push reached main; this stale run skipped publication.\n")
            print("Skipped stale main push; the latest workflow run will publish.")
            return
    # Validate both existing destinations before any external mutation.
    portal_done = portal.exists(m)
    release = github.release(m["tag"])
    assets = {a["name"]: a for a in (release or {}).get("assets", [])}
    paths = [output / m["archive"], output / "SHA256SUMS"]
    for path in paths:
        if path.name in assets and not github.asset_matches(assets[path.name], path):
            raise ReleaseError("GitHub release asset has different contents; refusing to overwrite")
        if release and not release["draft"] and path.name not in assets:
            raise ReleaseError("Published GitHub release is missing an expected asset")
    if not portal_done:
        portal.authorize_upload(m)
    commit = release_commit(root, output, m)
    if commit is None:
        (output / "published.md").write_text("A newer push reached main; this stale run skipped publication.\n")
        print("Skipped stale main push; the latest workflow run will publish.")
        return
    if not release:
        release = github.create_draft(m, commit, output / "notes.md")
        if not release:
            raise ReleaseError("GitHub draft creation was not confirmed")
    for path in paths:
        if path.name not in assets:
            github.upload(m["tag"], path)
    if not portal_done:
        portal.upload(m, output / m["archive"])
    if release["draft"]:
        github.publish(m["tag"])
    confirmed = github.release(m["tag"])
    final_assets = {a["name"]: a for a in (confirmed or {}).get("assets", [])}
    if (not confirmed or confirmed["draft"] or not portal.exists(m)
            or any(p.name not in final_assets or not github.asset_matches(final_assets[p.name], p) for p in paths)):
        raise ReleaseError("Publication not confirmed; rerun to reconcile without overwriting assets")
    # A retry of a historical release must not overwrite the current listing.
    if git(root, "ls-remote", "origin", "refs/heads/main").split()[0] == commit:
        info = json.loads((output / "info.json").read_text(encoding="utf-8"))
        description = (root / "docs/mod_portal_description.md").read_text(encoding="utf-8")
        portal.sync_listing(info, f"https://github.com/{github.repository}", description)
        portal.sync_gallery(info["name"], [root / path for path in GALLERY_SCREENSHOTS])
    result = (f"Published **{m['tag']}** at `{commit}`.\n\n"
              f"- [GitHub Release](https://github.com/{github.repository}/releases/tag/{m['tag']})\n"
              f"- [Factorio Mod Portal](https://mods.factorio.com/mod/{m['name']})\n")
    (output / "published.md").write_text(result)
    print(result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("prepare", "publish"))
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "prepare":
            prepare(ROOT, args.output.resolve())
        else:
            if os.environ.get("GITHUB_REF") != "refs/heads/main":
                raise ReleaseError("Publishing is only permitted from main")
            if not os.environ.get("FACTORIO_API_KEY") or not os.environ.get("GH_TOKEN"):
                raise ReleaseError("FACTORIO_API_KEY and GH_TOKEN are required")
            publish(ROOT, args.output.resolve(), Factorio(os.environ["FACTORIO_API_KEY"], os.environ.get("FACTORIO_EDIT_API_KEY"),
                                                         os.environ.get("FACTORIO_PUBLISH_API_KEY")),
                    GitHub(os.environ.get("GITHUB_REPOSITORY", "")))
    except (ReleaseError, OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
        message = str(exc) if isinstance(exc, ReleaseError) else type(exc).__name__
        print("Release failed: " + message, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
