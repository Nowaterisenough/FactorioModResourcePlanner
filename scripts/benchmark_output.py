"""Profile output previews in an isolated Factorio benchmark process."""

import argparse
from collections import Counter
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

REPO = Path(__file__).resolve().parents[1]


def readiness_metrics(samples, ticks):
    """Exclude cleanup ticks after the preview first becomes usable."""
    if not 0 < ticks <= len(samples):
        raise ValueError(f"Expected {ticks} tick samples before readiness, got {len(samples)}")
    before_ready = samples[:ticks]
    peak, stage = max(before_ready, key=lambda sample: sample[0])
    times = sorted(ms for ms, _ in before_ready)
    return {
        "ready_ticks": ticks,
        "ready_ms": round(sum(times), 6),
        "ready_max_tick_ms": peak,
        "ready_peak_stage": stage,
        "ready_p95_tick_ms": times[math.ceil(.95 * ticks) - 1],
    }


def changes(previous, current):
    """Compare contents independently of draw slots, retaining duplicate layers."""
    shared = sum((Counter(previous) & Counter(current)).values())
    return {
        "unchanged": shared,
        "added": len(current) - shared,
        "removed": len(previous) - shared,
        "same_slot": sum(a == b for a, b in zip(previous, current)),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--factorio", type=Path, required=True)
    parser.add_argument("--save", type=Path, required=True, help="Existing save with player 1; read only")
    parser.add_argument("--data", type=Path, help="Factorio data directory; inferred when omitted")
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument("--ref", help="Git revision to compare with the working tree")
    baseline.add_argument("--package", type=Path, help="Previously packaged runtime to compare with the working tree")
    parser.add_argument(
        "--scenario", default="outputs", choices=(
            "outputs", "large", "move", "apply", "large-apply", "placement", "placement-output-only",
            "retarget", "retarget-output-only", "incremental", "incremental-output-only",
            "first-placement", "first-placement-output-only",
            "irregular", "contour", "load", "load-repeat", "load-output-only", "dense-mine",
            "dense-repeat", "dense-station", "station-first", "station-output-only", "fill"),
        help="Use placement for moves, retarget for interrupted clicks, incremental for live obstacles and reversals. "
             "Append -output-only to run after applying the mine.")
    parser.add_argument("--first-output", choices=("belts", "balanced", "station"),
                        help="Measure a single cold placement in a first-placement scenario (default station)")
    parser.add_argument("--mine-size", type=int, choices=(64, 128),
                        help="Square ore patch for first-placement scenarios (default 128)")
    parser.add_argument("--timing-only", action="store_true",
                        help="Skip correctness snapshots and their allocations between measured requests")
    parser.add_argument("--output", type=Path, help="Parent directory for the isolated run")
    args = parser.parse_args()
    first = args.scenario in ("first-placement", "first-placement-output-only")
    if not first and (args.first_output or args.mine_size):
        parser.error("--first-output and --mine-size require a first-placement scenario")
    binary, saved = args.factorio.resolve(), args.save.resolve()
    if not binary.is_file() or not saved.is_file():
        parser.error("The Factorio executable and save must exist")
    data = args.data.resolve() if args.data else next(
        (parent / "data" for parent in binary.parents if (parent / "data/base/info.json").is_file()), None)
    if not data or not (data / "base/info.json").is_file():
        parser.error("Cannot locate Factorio data; pass --data")
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
    root = Path(tempfile.mkdtemp(prefix="output-performance-", dir=args.output)).resolve()
    isolated_save = root / "input-save.zip"
    shutil.copyfile(saved, isolated_save)
    save_digest = hashlib.sha256(isolated_save.read_bytes()).hexdigest()
    source = REPO
    if args.ref:
        source = root / "source"
        source.mkdir()
        archive = root / "source.tar"
        subprocess.run(["git", "archive", "-o", str(archive), args.ref], cwd=REPO, check=True)
        with tarfile.open(archive) as bundle:
            bundle.extractall(source, filter="data")
    info = json.loads((source / "info.json").read_text())
    package_dir, mods = root / "package", root / "mods"
    mods.mkdir()
    if args.package:
        archive = args.package.resolve()
    else:
        packager = source / "scripts/package_mod.py"
        if args.ref and not packager.is_file():
            packager = source / "scripts/package-mod.py"
        subprocess.run([sys.executable, str(packager), "--output", str(package_dir)],
                       check=True, stdout=subprocess.DEVNULL)
        archive = next(package_dir.glob("*.zip"))
    digest = hashlib.sha256()
    with zipfile.ZipFile(archive) as bundle:
        info_files = [name for name in bundle.namelist() if len(Path(name).parts) == 2 and name.endswith("/info.json")]
        if len(info_files) != 1:
            parser.error("The runtime archive must contain one top-level mod folder")
        info = json.loads(bundle.read(info_files[0]))
        prefix = f"{info['name']}_{info['version']}/"
        if info_files[0] != prefix + "info.json":
            parser.error("Runtime folder does not match its mod name and version")
        for name in sorted(bundle.namelist()):
            if not name.startswith(prefix) or Path(name).is_absolute() or ".." in Path(name).parts:
                parser.error("Unsafe runtime archive path")
            digest.update(name.encode()); digest.update(bundle.read(name))
        bundle.extractall(mods)
    mod = mods / f"{info['name']}_{info['version']}"
    control = mod / "control.lua"
    harness = f'local output_performance_scenario = "{args.scenario}"\n'
    harness += f'local output_performance_capture = {str(not args.timing_only).lower()}\n'
    if first:
        harness += f'local first_output_kind = "{args.first_output or "station"}"\n'
        harness += f'local first_mine_size = {args.mine_size or 128}\n'
    harness += (REPO / "tests/integration/output_performance.lua").read_text()
    control.write_text(control.read_text() + "\n" + harness)
    enabled = [name for name in ("base", "elevated-rails", "quality", "recycler", "space-age")
               if (data / name / "info.json").is_file()] + [info["name"]]
    (mods / "mod-list.json").write_text(json.dumps({"mods": [{"name": n, "enabled": True} for n in enabled]}))
    config = root / "config.ini"
    config.write_text(f"[path]\nread-data={data}\nwrite-data={root / 'data'}\n[other]\ncheck-updates=false\n")
    log_path = root / "benchmark.log"
    with log_path.open("w") as output:
        result = subprocess.run([str(binary), "--config", str(config), "--mod-directory", str(mods),
                                 "--benchmark", str(isolated_save), "--benchmark-ticks", "1000" if first else "4000",
                                 "--benchmark-runs", "1"],
                                stdout=output, stderr=subprocess.STDOUT, env=dict(os.environ, SteamAppId="427520"))
    log = log_path.read_text()
    cases, samples = {}, {}
    for name, ms, stage in re.findall(r"OUTPUT PERF TICK ([\w-]+) .*?([\d.]+)ms stage=(\w+)", log):
        samples.setdefault(name, []).append((float(ms), stage))
    pattern = r"OUTPUT PERF ([\w-]+) total=.*?([\d.]+)ms ticks=(\d+) ready=(true|false) entities=(\d+) calls=(\{.*\})"
    for name, ms, ticks, ready, entities, calls in re.findall(pattern, log):
        if len(samples.get(name, ())) != int(ticks):
            raise ValueError(f"Incomplete tick log for {name}")
        cases[name] = dict(total_ms=float(ms), ticks=int(ticks), ready=ready == "true",
                           max_tick_ms=max(t for t, _ in samples[name]),
                           entities=int(entities), calls=json.loads(calls))
    for name, ticks in re.findall(r"OUTPUT PERF READY ([\w-]+) ticks=(\d+)", log):
        cases[name].update(readiness_metrics(samples[name], int(ticks)))
    for name, part, count, ms in re.findall(r"OUTPUT PERF DETAIL ([\w-]+) ([\w_]+) count=(\d+) .*?([\d.]+)ms", log):
        cases.setdefault(name, {}).setdefault("details", {})[part] = {"count": int(count), "ms": float(ms)}
    previous = {}
    for name, case in cases.items():
        for suffix, field in (("", "geometry_sha256"), ("-sprites", "sprites_sha256")):
            snapshot = root / "data/script-output/output-performance" / f"{name}{suffix}.json"
            if snapshot.is_file():
                rows = [json.dumps(row, sort_keys=True) for row in json.loads(snapshot.read_text())]
                if case["calls"].get("move") and suffix in previous:
                    key = "sprite_changes" if suffix else "entity_changes"
                    case[key] = changes(previous[suffix], rows)
                previous[suffix] = rows
                case[field] = hashlib.sha256("\n".join(sorted(rows)).encode()).hexdigest()
                if suffix:
                    case["sprite_order_sha256"] = hashlib.sha256("\n".join(rows).encode()).hexdigest()
    report = {"source": args.ref or (str(args.package) if args.package else "working-tree"), "scenario": args.scenario,
              "capture_snapshots": not args.timing_only,
              "runtime_sha256": digest.hexdigest(), "save_sha256": save_digest, "cases": cases}
    if first:
        report.update(first_output=args.first_output or "station", mine_size=args.mine_size or 128)
    (root / "results.json").write_text(json.dumps(report, indent=2) + "\n")
    print(root)
    if result.returncode or "OUTPUT PERF COMPLETE" not in log:
        print("\n".join(log.splitlines()[-35:]))
        raise SystemExit(result.returncode or 1)
    if first:
        case = cases[report["first_output"]]
        details = case["details"]
        if not case["ready"] or case["calls"].get("geometry_reused", 0):
            raise ValueError("Expected a ready preview without a previous output")
        if any(details[label]["count"] != 1 for label in ("activation", "click")):
            raise ValueError("The first placement must include exactly one activation and one click")
        print(f"Activation {details['activation']['ms']:.2f} ms, click {details['click']['ms']:.2f} ms, "
              f"ready P95 {case['ready_p95_tick_ms']:.2f} ms, peak stage {case['ready_peak_stage']}")
    for name, case in cases.items():
        print(f"{name}: total={case['total_ms']:.2f} ms, max tick={case['max_tick_ms']:.2f} ms, "
              f"ready={case['ready']}, ready ticks={case.get('ready_ticks', '-')}, ticks={case['ticks']}")


if __name__ == "__main__":
    main()
