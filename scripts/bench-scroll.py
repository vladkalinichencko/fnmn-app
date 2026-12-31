#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import json
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_ROOT = Path.home() / "Library" / "Application Support" / "REED" / "scroll-bench"
DERIVED_DATA = OUT_ROOT / "DerivedData"
APP_BINARY = DERIVED_DATA / "Build" / "Products" / "Release-maccatalyst" / "REED.app" / "Contents" / "MacOS" / "REED"
APP_BUNDLE = DERIVED_DATA / "Build" / "Products" / "Release-maccatalyst" / "REED.app"
THUMBS_CACHE = Path.home() / "Library" / "Caches" / "local.reed.reader" / "REED" / "thumbs"


def run_cmd(cmd: list[str], env: dict[str, str] | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    print("$ " + " ".join(cmd), flush=True)
    return subprocess.run(cmd, cwd=REPO_ROOT, env=env, text=True, capture_output=False, check=check)


def build_bench_app() -> None:
    DERIVED_DATA.mkdir(parents=True, exist_ok=True)
    run_cmd([
        "xcodebuild",
        "-project", "App/REED.xcodeproj",
        "-scheme", "REED",
        "-destination", "platform=macOS,variant=Mac Catalyst",
        "-configuration", "Release",
        "-derivedDataPath", str(DERIVED_DATA),
        "DEBUG_INFORMATION_FORMAT=dwarf-with-dsym",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SCROLL_BENCH",
        "build",
    ])


def clear_thumb_cache() -> None:
    if THUMBS_CACHE.exists():
        trash_target = Path.home() / ".Trash" / f"reed-thumbs-{dt.datetime.now().strftime('%Y%m%d-%H%M%S')}"
        subprocess.run(["mv", str(THUMBS_CACHE), str(trash_target)], check=False)


def record_run(
    mode: str,
    grouping: str | None,
    layout: str | None,
    template: str | None,
    cold_disk: bool,
    run_dir: Path,
    settle: float,
) -> tuple[Path, Path | None]:
    if cold_disk:
        clear_thumb_cache()

    json_path = run_dir / "bench.json"
    trace_path = run_dir / "scroll.trace" if template else None
    app_args: list[str] = []
    if grouping:
        app_args += ["-collectionGrouping", grouping]
    if layout:
        app_args += ["-libraryLayout", layout]

    import os
    import time

    env = os.environ.copy()
    env["REED_SCROLL_BENCH_OUT"] = str(json_path)
    env["REED_SCROLL_BENCH_MODE"] = mode
    env["REED_SCROLL_BENCH_SETTLE"] = str(settle)
    env["LLVM_PROFILE_FILE"] = "/dev/null"

    launch_cmd = [str(APP_BINARY), *app_args]
    print("$ " + " ".join(launch_cmd), flush=True)
    app_proc = subprocess.Popen(launch_cmd, cwd=REPO_ROOT, env=env)

    trace_proc: subprocess.Popen[str] | None = None
    if template and trace_path is not None:
        time.sleep(0.3)
        trace_cmd = [
            "xcrun", "xctrace", "record",
            "--template", template,
            "--output", str(trace_path),
            "--no-prompt",
            "--time-limit", "90s",
            "--attach", str(app_proc.pid),
        ]
        print("$ " + " ".join(trace_cmd), flush=True)
        trace_proc = subprocess.Popen(trace_cmd, cwd=REPO_ROOT)

    app_exit = app_proc.wait(timeout=120)
    print(f"Bench app exited with code {app_exit}", flush=True)
    if trace_proc is not None:
        try:
            trace_exit = trace_proc.wait(timeout=180)
            print(f"xctrace exited with code {trace_exit}", flush=True)
        except subprocess.TimeoutExpired:
            trace_proc.terminate()
            print("xctrace timed out while saving", file=sys.stderr)
    return json_path, trace_path


def summarize_json(json_path: Path) -> None:
    if not json_path.exists():
        print(f"No JSON report written at {json_path}", file=sys.stderr)
        return
    data = json.loads(json_path.read_text())
    if not isinstance(data, dict) or "phases" not in data:
        print(f"Unexpected report content: {data}", file=sys.stderr)
        return
    print(f"\n=== {data['mode']} | {data['scrollViewClass']} | window {data['windowWidth']:.0f}x{data['windowHeight']:.0f} | content {data['contentWidth']:.0f}x{data['contentHeight']:.0f} | {data['maxFPS']}Hz ({data['expectedFrameMs']:.2f}ms budget) ===")
    print(f"{'phase':<12} {'fps':>6} {'p50':>7} {'p95':>7} {'p99':>7} {'max':>7} {'>8ms':>6} {'>16ms':>6} {'>33ms':>6} {'hitch/s':>9}")
    for p in data["phases"]:
        print(
            f"{p['name']:<12} {p['avgFPS']:6.1f} {p['p50Ms']:6.1f}ms {p['p95Ms']:6.1f}ms {p['p99Ms']:6.1f}ms {p['maxMs']:6.1f}ms "
            f"{p['framesOver8ms']:6d} {p['framesOver16ms']:6d} {p['framesOver33ms']:6d} {p['hitchMsPerSecond']:7.1f}ms"
        )
        if p.get("worstFrames"):
            spots = ", ".join(f"y={f['offsetY']:.0f}:{f['deltaMs']:.0f}ms" for f in p["worstFrames"][:4])
            print(f"             worst: {spots}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Benchmark Mac Catalyst REED scroll performance with xctrace.")
    parser.add_argument("--build", action="store_true", help="Build Release Catalyst app with SCROLL_BENCH and dSYMs")
    parser.add_argument("--mode", default="library", help="library, largest-album, or album:<name>")
    parser.add_argument("--grouping", default=None, help="albums, authors, types, or months")
    parser.add_argument("--layout", default=None, help="grid or list")
    parser.add_argument("--template", default="SwiftUI", help="xctrace template (e.g. 'SwiftUI', 'Animation Hitches', 'Time Profiler')")
    parser.add_argument("--no-trace", action="store_true", help="Skip xctrace and collect only frame timings")
    parser.add_argument("--cold-disk", action="store_true", help="Move thumbnail disk cache to Trash before run")
    parser.add_argument("--settle", type=float, default=1.5, help="Seconds to settle after library ready")
    parser.add_argument("--label", default="", help="Optional suffix for run directory")
    args = parser.parse_args()

    if args.build or not APP_BINARY.exists():
        build_bench_app()

    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    suffix = f"-{args.label}" if args.label else ""
    run_dir = OUT_ROOT / f"{stamp}-{args.mode.replace(':', '_')}{suffix}"
    run_dir.mkdir(parents=True, exist_ok=True)

    json_path, trace_path = record_run(
        mode=args.mode,
        grouping=args.grouping,
        layout=args.layout,
        template=None if args.no_trace else args.template,
        cold_disk=args.cold_disk,
        run_dir=run_dir,
        settle=args.settle,
    )
    summarize_json(json_path)
    print(f"\nSaved report: {json_path}")
    if trace_path is not None:
        print(f"Saved trace:  {trace_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
