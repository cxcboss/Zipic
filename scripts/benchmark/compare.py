#!/usr/bin/env python3
"""Compare the same native queue in two disposable source trees on one Mac."""
from pathlib import Path
import argparse
import json
import math
import os
import shutil
import statistics as stats
import subprocess
import tempfile


HERE = Path(__file__).resolve().parent
CURRENT = HERE.parent.parent
BASE_SHA = "d90dff8c0b48f824530a3c4cb97dda27cd2dcbf9"


def run(command, directory, env=None):
    subprocess.run(command, cwd=directory, env=env, check=True, timeout=300)


def p95(series):
    return sorted(series)[math.ceil(len(series) * 0.95) - 1]


def compare(records):
    for label, rows in records.items():
        if len(rows) < 5:
            raise RuntimeError(f"{label}: at least five paired runs required")
        for row in rows:
            for job in ("single", "batch", "target", "duplicate-50"):
                if job not in row or row[job]["seconds"] <= 0:
                    raise RuntimeError(f"{label}: missing measurement for {job}")
                if row[job]["fingerprints"] != records["baseline"][0][job]["fingerprints"]:
                    raise RuntimeError(f"{label}: output differs in {job}")
    lines = [
        f"Queue comparison, {len(records['candidate'])} alternating pairs; identical output bytes, sizes, dimensions and write/keep decisions.",
        "Times in milliseconds. p95 uses nearest rank. RSS is the entire test process high-water mark in MiB.",
        "Workload | baseline median | candidate median | baseline p95 | candidate p95 | median ratio",
        "---|---:|---:|---:|---:|---:",
    ]
    for name, sample in [
        ("1 JPEG", lambda r: r["single"]["seconds"] * 1000),
        ("8 JPG/PNG → JPG", lambda r: r["batch"]["seconds"] * 1000),
        ("PNG → 64 KiB JPEG", lambda r: r["target"]["seconds"] * 1000),
        ("Batch import call only", lambda r: r["batch"]["admission"] * 1000),
        ("Longest main-actor tick (3 ms poll)", lambda r: r["batch"]["longestMainTick"] * 1000),
        ("Re-drop duplicate × 50, no encoding", lambda r: r["duplicate-50"]["seconds"] * 1000),
        ("Peak test process RSS (MiB)", lambda r: r["rss"] / 1048576),
    ]:
        before, after = ([sample(r) for r in records[k]] for k in ("baseline", "candidate"))
        old, new = stats.median(before), stats.median(after)
        lines.append(f"{name} | {old:.3f} | {new:.3f} | {p95(before):.3f} | {p95(after):.3f} | {old / new:.2f}×")
    lines.append("Byte identity (mode:dimensions:bytes:base64 SHA-256):")
    for name in ("single", "batch", "target"):
        for stamp in records["candidate"][0][name]["fingerprints"]:
            lines.append(f"  {name}: {stamp}")
    return "\n".join(lines)


def report_output(output):
    print(output, flush=True)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as handle:
            print(output, file=handle)


def launch_only(root, base, pairs):
    # Run independently, after the archive and image evidence have been saved.
    run(["xcrun", "swiftc", "-O", str(HERE / "Launch.swift"), "-o", "probe"], root)
    timings = {"baseline": [], "candidate": []}
    executable = "extracted/Zipic.app/Contents/MacOS/Zipic"
    for label, checkout in (("baseline", base), ("candidate", CURRENT)):
        target = root / label
        target.mkdir()
        run(["ditto", "-x", "-k", str(checkout / "dist/Zipic-arm64.zip"), "extracted"], target)
        run(["codesign", "--verify", "--deep", "--strict", "extracted/Zipic.app"], target)
    for i in range(pairs):
        for label in (reversed(timings) if i % 2 else timings):
            line = subprocess.check_output([str(root / "probe"), executable],
                                           cwd=root / label, text=True, timeout=15).strip()
            if line == "headless":
                report_output("::warning::No GUI session: first-window timings unavailable. "
                              "Visible workbench verification still required before publishing.")
                return
            elapsed = float(line)
            if not math.isfinite(elapsed) or elapsed <= 0:
                raise RuntimeError("Missing first-window observation")
            timings[label].append(elapsed)
            print(f"First visible window {i + 1} {label} {elapsed:.2f} ms", flush=True)
    report_output("Fresh process to first visible window, milliseconds (not a UI acceptance test):\n" +
                  "\n".join(f"{k}: median {stats.median(v):.2f}, p95 {p95(v):.2f}" for k, v in timings.items()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path, help="clean v1.1.1 checkout")
    parser.add_argument("--pairs", type=int, choices=range(5, 21), default=10)
    parser.add_argument("--launch-only", action="store_true", help="only probe archived apps on a disposable Actions runner")
    args = parser.parse_args()
    base = args.baseline.resolve()
    if subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=base, text=True).strip() != BASE_SHA:
        raise RuntimeError("Expected the v1.1.1 source checkout")
    if args.launch_only and os.getenv("GITHUB_ACTIONS") != "true":
        raise RuntimeError("The installed-app launch probe is for an isolated test desktop only")
    run(["git", "diff", "--exit-code", "HEAD", "--", "Package.swift", "Sources", "Tests"], base)
    with tempfile.TemporaryDirectory(prefix="zipic-compare-") as temp:
        root = Path(temp)
        if args.launch_only:
            return launch_only(root, base, args.pairs)
        data = root / "data"
        data.mkdir()
        run(["xcrun", "swiftc", "-O", str(HERE / "QueueFixtures.swift"), "-o", "make-fixtures"], root)
        run([str(root / "make-fixtures"), "photos"], data)
        (data / "duplicates").mkdir()
        for i in range(512):
            os.link(data / "photos/frame-0.jpg", data / "duplicates" / f"{i}.jpg")
        command = ["xcrun", "swift", "test", "-c", "release", "--filter", "zipicQueueProfile", "--no-parallel"]
        for label, checkout in (("baseline", base), ("candidate", CURRENT)):
            target = root / label
            target.mkdir()
            shutil.copy2(checkout / "Package.swift", target)
            for component in ("Sources", "Tests"):
                shutil.copytree(checkout / component, target / component)
            shutil.copy2(HERE / "QueueBench.swift", target / "Tests/ZipicAppTests")
            run(command, target)
        records = {"baseline": [], "candidate": []}
        for i in range(args.pairs):
            order = list(records)
            if i % 2:
                order.reverse()
            for label in order:
                target = root / label
                report = data / "run.json"
                report.unlink(missing_ok=True)
                run(command + ["--skip-build"], target, dict(os.environ, ZIPIC_COMPARISON_DIRECTORY=str(data)))
                row = {r["name"]: r for r in json.loads(report.read_text())}
                row.update(rss=int((data / "maxrss.txt").read_text()))
                records[label].append(row)
                print("sample", i + 1, label, json.dumps(row, sort_keys=True), flush=True)
        report_output(compare(records))


if __name__ == "__main__":
    main()
