"""Release regressions using local Git remotes and fake publication services only."""

import hashlib
import importlib.util
import io
import json
import os
import subprocess
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("release", ROOT / "scripts/release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def changelog(version):
    return f"{release.SEPARATOR}\nVersion: {version}\nDate: 2026-10-29\n  Changes:\n    - Release notes.\n"


class Portal:
    def __init__(self, events):
        self.events = events
        self.uploaded = None
        self.fail = False
        self.invalid_key = False

    def exists(self, manifest):
        if self.uploaded and self.uploaded != manifest["sha1"]:
            raise release.ReleaseError("Different portal contents")
        return self.uploaded is not None

    def sync_listing(self, info, source_url, description):
        self.listing = (info["title"], source_url, description)

    def sync_gallery(self, name, paths):
        self.gallery = (name, paths)

    def authorize_upload(self, manifest):
        if self.invalid_key:
            raise release.ReleaseError("InvalidApiKey")

    def upload(self, manifest, archive):
        self.events.append("portal-upload")
        if self.fail:
            raise release.ReleaseError("Simulated upload failure")
        self.uploaded = manifest["sha1"]


class GitHub:
    repository = "test/mod"

    def __init__(self, events):
        self.events = events
        self.state = None

    def release(self, tag):
        return self.state

    def asset_matches(self, asset, path):
        return asset["digest"] == "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()

    def create_draft(self, manifest, commit, notes):
        self.events.append("github-draft")
        self.state = {"draft": True, "assets": []}
        return self.state

    def upload(self, tag, path):
        self.events.append("github-upload:" + path.name)
        self.state["assets"].append({"name": path.name, "digest": "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest()})

    def publish(self, tag):
        self.events.append("github-publish")
        self.state["draft"] = False


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / "source"
        self.origin = self.base / "origin.git"
        self.out = self.base / "out"
        self.root.mkdir()
        release.git(self.root, "init", "--initial-branch=main")
        release.git(self.root, "config", "user.name", "Release test")
        release.git(self.root, "config", "user.email", "test@example.invalid")
        release.git(self.root, "config", "commit.gpgsign", "false")
        release.git(self.root, "config", "tag.gpgsign", "false")
        self.info = {"name": "test-mod", "version": "1.2.3", "title": "Test mod", "factorio_version": "2.0"}
        (self.root / "info.json").write_text(json.dumps(self.info, indent=2) + "\n")
        (self.root / "changelog.txt").write_text(changelog("1.2.3"))
        (self.root / "docs").mkdir()
        (self.root / "docs/mod_portal_description.md").write_text("# 中文介绍\n")
        (self.root / "control.lua").write_text("-- initial source\n")
        (self.root / "gui").mkdir()
        (self.root / "gui/main.lua").write_text("return {}\n")
        (self.root / "license").write_text("MIT\n")
        self.commit("Initial release")
        release.git(self.root, "tag", "v1.2.3")
        (self.root / "control.lua").write_text("-- faster source\n")
        self.source = self.commit("perf(output): 减少输出等待")
        release.git(self.root, "init", "--bare", str(self.origin))
        release.git(self.root, "remote", "add", "origin", str(self.origin))
        release.git(self.root, "push", "origin", "main", "--tags")
        self.events = []
        self.portal = Portal(self.events)
        self.github = GitHub(self.events)

    def commit(self, subject):
        release.git(self.root, "add", "--all")
        release.git(self.root, "commit", "-m", subject)
        return release.git(self.root, "rev-parse", "HEAD")

    def prepare(self):
        return release.prepare(self.root, self.out)

    def publish(self):
        return release.publish(self.root, self.out, self.portal, self.github)

    def retry_checkout(self):
        release.git(self.root, "checkout", "--detach", self.source)

    def test_patch_release_preserves_checkout_and_packages_only_runtime(self):
        for name in ("secret/key.md", "dist/old.lua", "tests/regression.lua", ".github/workflows/release.yml", "gui/.hidden"):
            p = self.root / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text("must never ship")
        original = {p: (self.root / p).read_bytes() for p in ("info.json", "changelog.txt")}
        manifest = self.prepare()
        self.assertEqual(manifest["version"], "1.2.4")
        self.assertEqual(manifest["source_commit"], self.source)
        self.assertIn("### Optimizations", (self.out / "notes.md").read_text())
        self.assertIn("减少输出等待", (self.out / "notes.md").read_text())
        for p, data in original.items():
            self.assertEqual((self.root / p).read_bytes(), data)
        with zipfile.ZipFile(self.out / manifest["archive"]) as z:
            self.assertEqual(set(z.namelist()), {"test-mod_1.2.4/" + p for p in
                ("info.json", "changelog.txt", "control.lua", "gui/main.lua", "license")})
        self.assertEqual(release.verify(self.root, self.out), manifest)

    def test_deterministic_across_mtimes_modes_and_retries(self):
        m1 = self.prepare()
        for p in release.package_mod.source_files(self.root):
            os.utime(p, (10, 10))
            p.chmod(0o755)
        out2 = self.base / "out2"
        m2 = release.prepare(self.root, out2)
        self.assertEqual(m1, m2)
        self.assertEqual((self.out / m1["archive"]).read_bytes(), (out2 / m2["archive"]).read_bytes())

    def test_existing_tag_recognizes_legacy_windows_metadata(self):
        manifest = self.prepare()
        commit = release.release_commit(self.root, self.out, manifest)
        path = self.out / "changelog.txt"
        path.write_bytes(path.read_bytes().replace(b"\n", b"\r\n"))
        self.assertEqual(release.existing_release_commit(self.root, self.out, manifest), commit)
        path.write_bytes(path.read_bytes() + b"different release\r\n")
        with self.assertRaisesRegex(release.ReleaseError, "metadata differs"):
            release.existing_release_commit(self.root, self.out, manifest)

    def test_explicit_version_and_notes_survive_retry_even_without_metadata_diff(self):
        self.info["version"] = "2.0.0"
        (self.root / "info.json").write_text(json.dumps(self.info, indent=2) + "\n")
        (self.root / "changelog.txt").write_text(changelog("2.0.0"))
        self.source = self.commit("feat: major upgrade")
        release.git(self.root, "push", "origin", "main")
        manifest = self.prepare()
        self.assertEqual(manifest["version"], "2.0.0")
        self.publish()
        self.assertEqual(release.git(self.root, "rev-parse", "HEAD^"), self.source)
        self.retry_checkout()
        rerun = release.prepare(self.root, self.base / "rerun")
        self.assertEqual(rerun, manifest)
        self.publish()
        self.assertEqual(self.events.count("github-publish"), 1)

    def test_packaging_failure_restores_source(self):
        original = (self.root / "info.json").read_bytes(), (self.root / "changelog.txt").read_bytes()
        with patch.object(release.package_mod, "package", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.prepare()
        self.assertEqual(original, ((self.root / "info.json").read_bytes(), (self.root / "changelog.txt").read_bytes()))

    def test_publish_order_atomic_metadata_push_and_safe_retry(self):
        m = self.prepare()
        self.publish()
        commit = release.git(self.root, "rev-parse", "HEAD")
        self.assertEqual(release.git(self.origin, "rev-parse", "refs/heads/main"), commit)
        self.assertEqual(release.git(self.origin, "rev-parse", m["tag"]), commit)
        self.assertEqual(release.git(self.root, "rev-parse", "HEAD^"), self.source)
        self.assertEqual(set(release.git(self.root, "diff", "--name-only", "HEAD^", "HEAD").splitlines()),
                         {"info.json", "changelog.txt"})
        self.assertIn("[skip ci]", release.git(self.root, "show", "-s", "--format=%s", "HEAD"))
        self.assertLess(self.events.index("github-draft"), self.events.index("portal-upload"))
        self.assertLess(self.events.index("portal-upload"), self.events.index("github-publish"))
        self.retry_checkout()
        self.assertEqual(self.portal.listing, ("Test mod", "https://github.com/test/mod", "# 中文介绍\n"))
        events = list(self.events)
        self.publish()
        self.assertEqual(events, self.events)
        self.assertIn("Published **v1.2.4**", (self.out / "published.md").read_text())

    def test_portal_failure_keeps_draft_and_retry_completes(self):
        self.prepare()
        self.portal.fail = True
        with self.assertRaisesRegex(release.ReleaseError, "Simulated"):
            self.publish()
        self.assertTrue(self.github.state["draft"])
        self.assertNotIn("github-publish", self.events)
        self.retry_checkout()
        self.portal.fail = False
        self.publish()
        self.assertEqual(self.events.count("github-draft"), 1)
        self.assertEqual(sum(e.startswith("github-upload:") for e in self.events), 2)
        self.assertFalse(self.github.state["draft"])

    def test_github_publish_failure_reuses_successful_portal_upload(self):
        self.prepare()
        with patch.object(self.github, "publish", side_effect=release.ReleaseError("GitHub unavailable")):
            with self.assertRaises(release.ReleaseError):
                self.publish()
        self.retry_checkout()
        self.publish()
        self.assertEqual(self.events.count("portal-upload"), 1)

    def test_stale_push_skips_even_when_next_version_is_taken(self):
        m = self.prepare()
        (self.root / "control.lua").write_text("-- newer push\n")
        newer = self.commit("fix: newer change")
        release.git(self.root, "tag", m["tag"])
        release.git(self.root, "push", "origin", "main", "--tags")
        self.retry_checkout()
        self.portal.uploaded = "different-release"
        self.publish()
        self.assertEqual(self.events, [])
        self.assertEqual(release.git(self.origin, "rev-parse", "main"), newer)
        self.assertIn("skipped", (self.out / "published.md").read_text())

    def test_remote_push_rejection_has_no_publication_side_effects(self):
        self.prepare()
        hook = self.origin / "hooks/pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        with self.assertRaises(release.ReleaseError):
            self.publish()
        self.assertEqual(self.events, [])
        self.assertEqual(release.git(self.origin, "rev-parse", "main"), self.source)
        self.assertEqual(release.git(self.origin, "tag", "--list", "v1.2.4"), "")

    def test_different_existing_assets_never_overwritten(self):
        m = self.prepare()
        self.github.state = {"draft": True, "assets": [{"name": m["archive"], "digest": "sha256:wrong"}]}
        with self.assertRaisesRegex(release.ReleaseError, "different contents"):
            self.publish()
        self.assertEqual(self.events, [])
        self.assertEqual(release.git(self.origin, "rev-parse", "main"), self.source)

    def test_invalid_portal_key_fails_before_version_commit_or_draft(self):
        self.prepare()
        self.portal.invalid_key = True
        with self.assertRaisesRegex(release.ReleaseError, "InvalidApiKey"):
            self.publish()
        self.assertEqual(release.git(self.root, "rev-parse", "HEAD"), self.source)
        self.assertEqual(release.git(self.origin, "rev-parse", "main"), self.source)
        self.assertEqual(release.git(self.origin, "tag", "--list", "v1.2.4"), "")
        self.assertIsNone(self.github.state)
        self.assertEqual(self.events, [])

    def test_tampered_archive_fails_before_publication(self):
        m = self.prepare()
        (self.out / m["archive"]).write_bytes(b"not a valid archive")
        with self.assertRaisesRegex(release.ReleaseError, "checksum mismatch"):
            self.publish()
        self.assertEqual(self.events, [])

    def test_missing_archive_source_rejected_even_with_updated_hashes(self):
        m = self.prepare()
        archive = self.out / m["archive"]
        with zipfile.ZipFile(archive) as z:
            entries = {n: z.read(n) for n in z.namelist() if not n.endswith("control.lua")}
        with zipfile.ZipFile(archive, "w") as z:
            for n, data in entries.items():
                z.writestr(n, data)
        m["sha256"] = hashlib.sha256(archive.read_bytes()).hexdigest()
        m["sha1"] = hashlib.sha1(archive.read_bytes()).hexdigest()
        (self.out / "manifest.json").write_text(json.dumps(m))
        (self.out / "SHA256SUMS").write_text(f"{m['sha256']}  {m['archive']}\n")
        with self.assertRaisesRegex(release.ReleaseError, "missing, extra or duplicate"):
            self.publish()
        self.assertEqual(self.events, [])

    def test_changed_source_or_notes_rejected(self):
        self.prepare()
        (self.root / "control.lua").write_text("-- untested change\n")
        with self.assertRaisesRegex(release.ReleaseError, "Packaged source"):
            self.publish()
        release.git(self.root, "checkout", "--", "control.lua")
        (self.out / "notes.md").write_text("wrong notes")
        with self.assertRaisesRegex(release.ReleaseError, "notes"):
            self.publish()
        self.assertEqual(self.events, [])

    def test_final_readback_required_for_success(self):
        self.prepare()
        with patch.object(self.github, "publish"):
            with self.assertRaisesRegex(release.ReleaseError, "not confirmed"):
                self.publish()
        self.assertFalse((self.out / "published.md").exists())

    def test_portal_version_checks_bypass_cached_release_lists(self):
        client = release.Factorio("fake-test-key")
        m = {"name": "test-mod", "version": "1.2.4", "sha1": "same-hash", "archive": "test-mod_1.2.4.zip"}
        entry = {"version": m["version"], "sha1": m["sha1"], "file_name": m["archive"]}
        with patch.object(client, "json", side_effect=[{"releases": []}, {"releases": [entry]}]) as api:
            self.assertFalse(client.exists(m))
            self.assertTrue(client.exists(m))
        urls = [call.args[0] for call in api.call_args_list]
        self.assertNotEqual(urls[0], urls[1], "repeat reads would hit the same CDN snapshot")
        for call in api.call_args_list:
            url = release.parse.urlsplit(call.args[0])
            self.assertEqual(url.hostname, "mods.factorio.com")
            self.assertEqual(url.path, "/api/mods/test-mod/full")
            self.assertTrue(release.parse.parse_qs(url.query).get("release_check"))
            self.assertEqual(call.kwargs["headers"]["Cache-Control"], "no-cache")

    def test_new_mod_uses_publish_endpoint_only_for_a_missing_listing(self):
        client = release.Factorio("upload-key", publish_key="publish-key")
        manifest = self.prepare()
        missing = release.error.HTTPError("https://mods.factorio.com", 404, "Not Found", {}, io.BytesIO(b"{}"))
        with patch.object(client.opener, "open", side_effect=missing):
            self.assertFalse(client.exists(manifest))
        signed = {"upload_url": "https://uploads.factorio.com/signed"}
        with patch.object(client, "json", side_effect=[signed, {"success": True}]) as api, patch.object(client, "exists", return_value=True):
            client.upload(manifest, self.out / manifest["archive"])
        init, upload = api.call_args_list
        self.assertEqual(init.args[0], "https://mods.factorio.com/api/v2/mods/init_publish")
        self.assertEqual(init.args[2]["Authorization"], "Bearer publish-key")
        self.assertIn(b'name="license"\r\n\r\ndefault_mit', upload.args[1])
        self.assertNotIn("Authorization", upload.args[2])
        with patch.object(client, "json", side_effect=[{"releases": []}, signed]) as api:
            self.assertFalse(client.exists(manifest))
            client.authorize_upload(manifest)
        self.assertTrue(api.call_args.args[0].endswith("/releases/init_upload"))
        self.assertEqual(api.call_args.args[2]["Authorization"], "Bearer upload-key")

    def test_listing_update_preserves_unrelated_fields_and_rechecks_public_copy(self):
        client = release.Factorio("upload-key", "edit-key")
        info = {"name": "test-mod", "title": "New title", "homepage": "https://example.com/"}
        wanted = {"title": info["title"], "homepage": info["homepage"], "source_url": "https://github.com/test/mod"}
        info["description"] = "矿区规划器简介"
        wanted.update(summary=info["description"], description="# 矿区规划器\n\n正文", category="utilities",
                      tags=["blueprints", "fluids", "logistics", "mining", "power", "trains"])
        old = dict(wanted, summary="Old summary", description="Old description", faq="Custom FAQ", tags=["power"])
        with patch.object(client, "details", side_effect=[old, old, wanted, wanted]), patch.object(release.time, "sleep"):
            with patch.object(client, "json", return_value={"success": True}) as post:
                client.sync_listing(info, wanted["source_url"], wanted["description"] + "\n")
                client.sync_listing(info, wanted["source_url"], wanted["description"] + "\n")
        post.assert_called_once()
        url, body, headers = post.call_args.args
        self.assertEqual(url, "https://mods.factorio.com/api/v2/mods/edit_details")
        self.assertEqual(headers["Authorization"], "Bearer edit-key")
        self.assertIn('name="summary"\r\n\r\n矿区规划器简介'.encode(), body)
        self.assertIn('name="description"\r\n\r\n# 矿区规划器\n\n正文'.encode(), body)
        self.assertEqual(body.count(b'name="tags"'), len(wanted["tags"]))
        for tag in wanted["tags"]:
            self.assertIn(f'name="tags"\r\n\r\n{tag}\r\n'.encode(), body)
        self.assertNotIn(b'name="faq"', body)
        self.assertNotIn(b'name="homepage"', body)

    def test_gallery_retry_uploads_only_the_missing_image_and_checks_visibility(self):
        client = release.Factorio("upload-key", "edit-key")
        paths = [self.base / name for name in ("copper.jpg", "iron.jpg")]
        for path in paths:
            path.write_bytes(path.name.encode())
        copper, iron = [hashlib.sha1(path.read_bytes()).hexdigest() for path in paths]
        before = {"images": [{"id": "manually-added"}, {"id": copper}]}
        after = {"images": [*before["images"], {"id": iron}]}
        signed = "https://uploads.factorio.com/signed"
        with patch.object(client, "details", side_effect=[before, before, after, after]), patch.object(release.time, "sleep"):
            with patch.object(client, "json", side_effect=[{"upload_url": signed}, {"id": iron}]) as api:
                client.sync_gallery("test-mod", paths)
                client.sync_gallery("test-mod", paths)
        init, upload = api.call_args_list
        self.assertTrue(init.args[0].endswith("/mods/images/add"))
        self.assertEqual(init.args[2]["Authorization"], "Bearer edit-key")
        self.assertEqual(upload.args[0], signed)
        self.assertIn(b'name="image"; filename="iron.jpg"', upload.args[1])
        self.assertNotIn("Authorization", upload.args[2])

    def test_upload_waits_for_delayed_portal_visibility_without_reuploading(self):
        m = self.prepare()
        client = release.Factorio("fake-test-key")
        with patch.object(client, "json", side_effect=[{"upload_url": "https://uploads.factorio.com/signed"}, {"success": True}]) as api:
            with patch.object(client, "exists", side_effect=[False, False, False, True]) as exists:
                with patch.object(release.time, "sleep") as sleep:
                    client.upload(m, self.out / m["archive"])
        self.assertEqual(api.call_count, 2, "visibility polling must not repeat the upload")
        self.assertEqual(exists.call_count, 4)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [0, 2, 4, 8])

    def test_upload_url_validation_and_no_api_key_forwarding(self):
        m = self.prepare()
        client = release.Factorio("fake-test-key")
        for url in ("http://mods.factorio.com/upload", "https://factorio.com.evil.invalid/upload",
                    "https://user@mods.factorio.com/upload", "https://mods.factorio.com:444/upload"):
            with patch.object(client, "json", return_value={"upload_url": url}) as api:
                with self.assertRaises(release.ReleaseError):
                    client.upload(m, self.out / m["archive"])
                self.assertEqual(api.call_count, 1)
        with patch.object(client, "json", side_effect=[{"upload_url": "https://uploads.factorio.com/signed"}, {"success": True}]) as api:
            with patch.object(client, "exists", return_value=True):
                client.upload(m, self.out / m["archive"])
        self.assertEqual(api.call_args_list[0].args[2]["Authorization"], "Bearer fake-test-key")
        self.assertNotIn("Authorization", api.call_args_list[1].args[2])


class GitHubLookupTests(unittest.TestCase):
    def test_published_release_uses_tag_endpoint(self):
        state = {"id": 123, "tag_name": "v1.2.4", "draft": False, "assets": []}
        response = subprocess.CompletedProcess([], 0, json.dumps(state).encode(), b"")
        with patch.object(release.subprocess, "run", return_value=response):
            with patch.object(release, "run") as listing:
                self.assertEqual(release.GitHub("test/mod").release("v1.2.4"), state)
                listing.assert_not_called()

    def test_tag_404_finds_draft_in_paginated_authenticated_listing(self):
        state = {"id": 124, "tag_name": "v1.2.4", "draft": True, "assets": []}
        response = subprocess.CompletedProcess([], 1, b"{}", b"gh: Not Found (HTTP 404)")
        pages = [[{"tag_name": "v1.2.5", "draft": False}], [state]]
        with patch.object(release.subprocess, "run", return_value=response):
            with patch.object(release, "run", return_value=json.dumps(pages)) as listing:
                self.assertEqual(release.GitHub("test/mod").release("v1.2.4"), state)
                listing.assert_called_once_with("gh", "api", "repos/test/mod/releases?per_page=100",
                                                "--paginate", "--slurp")

    def test_tag_404_with_no_matching_draft_is_missing(self):
        response = subprocess.CompletedProcess([], 1, b"{}", b"gh: Not Found (HTTP 404)")
        with patch.object(release.subprocess, "run", return_value=response):
            with patch.object(release, "run", return_value="[[]]"):
                self.assertIsNone(release.GitHub("test/mod").release("v1.2.4"))

    def test_created_draft_uses_response_id_for_assets_and_publication(self):
        client = release.GitHub("test/mod")
        state = {"id": 125, "tag_name": "v1.2.4", "draft": True, "assets": []}
        m = {"tag": "v1.2.4", "title": "Test mod", "version": "1.2.4"}
        with tempfile.TemporaryDirectory() as directory:
            notes = Path(directory) / "notes.md"
            notes.write_text("Release notes with 中文")
            with patch.object(release, "run", return_value=json.dumps(state)) as api:
                self.assertEqual(client.create_draft(m, "source-commit", notes), state)
                payload = json.loads(api.call_args.kwargs["input_text"])
                self.assertEqual(payload["body"], notes.read_text())
                self.assertEqual(payload["target_commitish"], "source-commit")
                self.assertTrue(payload["draft"])
                self.assertEqual(api.call_args.args[2], "repos/test/mod/releases")
                client.upload("v1.2.4", Path("test.zip"))
                self.assertEqual(api.call_args.args[2], "https://uploads.github.com/repos/test/mod/releases/125/assets?name=test.zip")
                self.assertIn("--input", api.call_args.args)
                self.assertEqual(client.release("v1.2.4"), state)
                self.assertEqual(api.call_args.args[2], "repos/test/mod/releases/125")
                client.publish("v1.2.4")
                self.assertEqual(api.call_args.args[2], "repos/test/mod/releases/125")
                self.assertIn("draft=false", api.call_args.args)
                self.assertIn("make_latest=legacy", api.call_args.args)

    def test_factorio_error_reports_operation_and_code_without_secret_message(self):
        client = release.Factorio("fake-test-key")
        body = json.dumps({"error": "InvalidApiKey", "message": "fake-test-key https://uploads.factorio.com/private"}).encode()
        failure = release.error.HTTPError("https://mods.factorio.com", 400, "Bad Request", {}, io.BytesIO(body))
        with patch.object(client.opener, "open", side_effect=failure):
            with self.assertRaises(release.ReleaseError) as caught:
                client.authorize_upload({"name": "test-mod"})
        message = str(caught.exception)
        self.assertIn("upload initialization", message)
        self.assertIn("InvalidApiKey", message)
        self.assertIn("ModPortal: Upload Mods", message)
        self.assertNotIn("fake-test-key", message)
        self.assertNotIn("https://", message)

    def test_api_failure_is_not_treated_as_missing_release(self):
        response = subprocess.CompletedProcess([], 1, b"{}", b"gh: Service unavailable (HTTP 503)")
        with patch.object(release.subprocess, "run", return_value=response):
            with patch.object(release, "run") as listing:
                with self.assertRaises(release.ReleaseError):
                    release.GitHub("test/mod").release("v1.2.4")
                listing.assert_not_called()


if __name__ == "__main__":
    unittest.main()
