#!/usr/bin/env python3
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
import os
import re
import signal
import subprocess
import sys
import tarfile
import time
from pathlib import Path

DEFAULT_OUT_ROOT = Path.home() / "Library" / "Application Support" / "REED" / "ui-qa"
FIXTURE_DIR = DEFAULT_OUT_ROOT / "fixture"
REPO_ROOT = Path(__file__).resolve().parent.parent
RUN_SIM_SCRIPT = REPO_ROOT / "App" / "run-simulator.sh"
BUNDLE_ID = "local.reed.reader"
UDID_PATTERN = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}")
APPLE_EPOCH_OFFSET = 978307200.0


def apple_timestamp(unix_ts: float) -> float:
    return unix_ts - APPLE_EPOCH_OFFSET


def find_booted_udid() -> str:
    result = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "booted"],
        capture_output=True,
        text=True,
        check=True,
    )
    match = UDID_PATTERN.search(result.stdout)
    if not match:
        raise RuntimeError("No booted iOS simulator found.")
    return match.group(0)


def make_run_dir(out_dir: str | None) -> Path:
    if out_dir:
        path = Path(out_dir).expanduser().resolve()
    else:
        stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        path = DEFAULT_OUT_ROOT / stamp
    path.mkdir(parents=True, exist_ok=True)
    return path


def write_ustar_delivery(path: Path, package: dict[str, object]) -> None:
    payload = json.dumps(package, ensure_ascii=False).encode("utf-8")
    with tarfile.open(path, "w", format=tarfile.USTAR_FORMAT) as archive:
        info = tarfile.TarInfo(name="package.json")
        info.size = len(payload)
        info.mtime = 1700000000
        archive.addfile(info, io.BytesIO(payload))


def write_item_state(items_dir: Path, state: dict[str, object]) -> None:
    item_id = str(state["itemID"])
    digest = hashlib.sha256(item_id.encode("utf-8")).hexdigest()
    folder = items_dir / digest
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "state.json").write_text(json.dumps(state, ensure_ascii=False) + "\n")


def seed_fixture(fixture_dir: Path) -> Path:
    deliveries = fixture_dir / "deliveries"
    items_dir = fixture_dir / "items"
    deliveries.mkdir(parents=True, exist_ok=True)
    items_dir.mkdir(parents=True, exist_ok=True)
    (fixture_dir / "originals").mkdir(parents=True, exist_ok=True)

    now_unix = time.time()
    recent = apple_timestamp(now_unix - 120)
    older = apple_timestamp(now_unix - 3600)

    samples: list[tuple[dict[str, object], dict[str, object]]] = [
        (
            {
                "version": 1,
                "material": {
                    "id": "article:qa-books",
                    "kind": "article",
                    "title": "Why books don't work",
                    "sourceURL": "https://andymatuschak.org/books/",
                    "byline": "Andy Matuschak",
                    "source": {"name": "andymatuschak", "homepage": "https://andymatuschak.org/"},
                },
                "sections": [],
                "blocks": [],
                "folders": ["Essays"],
                "body": (
                    "# Why books don't work\n\n"
                    "Books are easy to take for granted. Words in lines on pages in chapters "
                    "shape how we expect ideas to arrive and stick.\n\n"
                    "## The hidden assumption\n\n"
                    "Most non-fiction assumes reading a sentence once transfers understanding. "
                    "Without practice or spaced prompts, the details fade within days.\n\n"
                    "## What works better when building dynamic media for long-term memory\n\n"
                    "Dynamic media can ask small questions right after a paragraph and reveal "
                    "whether the reader actually absorbed the mechanism behind the claim.\n\n"
                    "## Looking ahead\n\n"
                    "Tools for thought should keep the calm focus of a page while quietly "
                    "helping memory hold on to the parts worth keeping.\n\n"
                    "Long-form reading works best when the page stays steady under your eyes. "
                    "Every time a reader advances one line, the mind expects the anchor to stay "
                    "calm and predictable rather than jumping upward or snapping backward.\n\n"
                    "Paragraph two continues the argument with enough height to force genuine "
                    "vertical scrolling across multiple screenfuls on a modern phone display. "
                    "When a paragraph spans several lines, reading line synchronization becomes "
                    "immediately visible to the naked eye.\n\n"
                    "Paragraph three adds another substantial block of prose so automated tests "
                    "can tap repeatedly and measure exact frame-by-frame vertical stability of "
                    "the reading line while the scroll view animates underneath.\n\n"
                    "Paragraph four describes the same mechanism from a practical perspective: "
                    "a single clock driving both the content offset and the line indicator keeps "
                    "relative screen position constant across every refresh cycle.\n\n"
                    "Paragraph five rounds out the article with additional reading material so "
                    "neither the top clamp nor the bottom clamp suppresses real scroll motion "
                    "during tap-to-advance testing on the simulator.\n\n"
                    "Paragraph six ensures generous room below the fold so the viewport moves "
                    "freely through multiple consecutive taps without hitting the end of the page."
                ),
            },
            {
                "itemID": "article:qa-books",
                "position": {"blockID": "piece:2", "textOffset": 0},
                "positionUpdatedAt": recent,
                "progress": 0.42,
                "lastOpened": recent,
                "lastOpenedUpdatedAt": recent,
                "readingLine": {"piece": 2, "fraction": 0.35},
                "readingLineUpdatedAt": recent,
                "isRead": False,
                "folded": [],
                "annotations": [
                    {
                        "id": "11111111-1111-4111-8111-111111111111",
                        "materialID": "article:qa-books",
                        "piece": 2,
                        "text": "Most non-fiction assumes reading a sentence once transfers understanding. Without practice or spaced prompts, the details fade within days.",
                        "marks": [
                            {
                                "quote": "Without practice or spaced prompts, the details fade within days.",
                                "mark": "highlight",
                            }
                        ],
                        "note": "Core reason to keep review inside reading.",
                        "updatedAt": recent,
                    }
                ],
                "deletedAnnotationTimestamps": [],
                "collections": ["Essays"],
                "collectionsUpdatedAt": older,
                "addedAt": older,
            },
        ),
        (
            {
                "version": 1,
                "material": {
                    "id": "article:qa-x-clean",
                    "kind": "article",
                    "title": "Introducing Theta",
                    "sourceURL": "https://x.com/weightspacelabs/status/123456",
                    "byline": "weightspacelabs",
                    "source": {"name": "weightspacelabs", "homepage": "https://x.com/weightspacelabs"},
                },
                "sections": [],
                "blocks": [],
                "folders": [],
                "body": (
                    "https://x.com/i/article/2089772224790319104\n\n"
                    "Today's neural networks learn from text, images, or code. Theta learns "
                    "by encoding and decoding model weights directly in a compact latent space.\n\n"
                    "[article on X](https://x.com/i/article/2089772224790319104)"
                ),
            },
            {
                "itemID": "article:qa-x-clean",
                "isRead": False,
                "folded": [],
                "annotations": [],
                "deletedAnnotationTimestamps": [],
                "collections": [],
                "collectionsUpdatedAt": older,
                "addedAt": recent,
            },
        ),
        (
            {
                "version": 1,
                "material": {
                    "id": "article:qa-ml",
                    "kind": "article",
                    "title": "Scaling Laws in Practice",
                    "sourceURL": "https://example.org/scaling",
                    "byline": "Example Lab",
                    "source": {"name": "Example Lab", "homepage": "https://example.org/"},
                },
                "sections": [],
                "blocks": [],
                "folders": ["ML Theory"],
                "body": (
                    "# Scaling Laws in Practice\n\n"
                    "Predictable loss curves let small runs inform large training budgets "
                    "when data quality and optimizer schedules remain aligned across scales."
                ),
            },
            {
                "itemID": "article:qa-ml",
                "isRead": False,
                "folded": [],
                "annotations": [],
                "deletedAnnotationTimestamps": [],
                "collections": ["ML Theory"],
                "collectionsUpdatedAt": older,
                "addedAt": older,
            },
        ),
        (
            {
                "version": 1,
                "material": {
                    "id": "article:qa-read",
                    "kind": "article",
                    "title": "Finished Notes on Attention",
                    "sourceURL": "https://example.org/attention",
                    "byline": "Example Lab",
                    "source": {"name": "Example Lab", "homepage": "https://example.org/"},
                },
                "sections": [],
                "blocks": [],
                "folders": ["ML Theory"],
                "body": (
                    "# Finished Notes on Attention\n\n"
                    "Dot-product attention turns retrieval into a differentiable weighted sum "
                    "over values, gated by normalized query-key similarity."
                ),
            },
            {
                "itemID": "article:qa-read",
                "isRead": True,
                "isReadUpdatedAt": recent,
                "lastOpened": older,
                "lastOpenedUpdatedAt": older,
                "folded": [],
                "annotations": [],
                "deletedAnnotationTimestamps": [],
                "collections": ["ML Theory"],
                "collectionsUpdatedAt": older,
                "addedAt": older,
            },
        ),
        (
            {
                "version": 1,
                "material": {
                    "id": "article:qa-dlt",
                    "kind": "article",
                    "title": "The Principles of Deep Learning Theory",
                    "sourceURL": "https://example.org/dlt",
                    "byline": "Daniel A. Roberts",
                    "source": {"name": "Example Lab", "homepage": "https://example.org/"},
                },
                "sections": [],
                "blocks": [],
                "folders": ["ML Theory"],
                "body": (
                    "# The Principles of Deep Learning Theory\n\n"
                    "The dynamical equation reduces to $z_i(x; t+1) - z_i(x; t) = -\\sum_j Hi j z_j$ "
                    "and clarifies how the Hi matrix controls convergence at initialization.\n\n"
                    "A quick hi check confirms that plain text rows keep inline equations readable "
                    "without cramped boxes, and the total count stays beside the final word of the title."
                ),
            },
            {
                "itemID": "article:qa-dlt",
                "isRead": False,
                "folded": [],
                "annotations": [],
                "deletedAnnotationTimestamps": [],
                "collections": ["ML Theory"],
                "collectionsUpdatedAt": older,
                "addedAt": older,
            },
        ),
    ]

    for package, state in samples:
        item_id = str(state["itemID"])
        digest = hashlib.sha256(item_id.encode("utf-8")).hexdigest()
        write_ustar_delivery(deliveries / f"{digest}.tar", package)
        write_item_state(items_dir, state)
        (items_dir / digest / "package.json").write_text(
            json.dumps(package, ensure_ascii=False) + "\n"
        )

    return fixture_dir


def capture_screenshot(udid: str, destination: Path) -> Path:
    subprocess.run(
        ["xcrun", "simctl", "io", udid, "screenshot", str(destination)],
        check=True,
        capture_output=True,
        text=True,
    )
    return destination


def probe_duration(video_path: Path) -> float:
    result = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(video_path),
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    return max(float(result.stdout.strip() or "0"), 0.1)


def build_contact_sheet(video_path: Path, output_path: Path, frames: int, width: int) -> Path:
    duration = probe_duration(video_path)
    fps = frames / duration
    filter_expr = f"fps={fps:.4f},scale={width}:-1,tile={frames}x1:padding=6:margin=6:color=0x111111"
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "error",
            "-i",
            str(video_path),
            "-vf",
            filter_expr,
            "-frames:v",
            "1",
            str(output_path),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return output_path


def start_recording(udid: str, output_path: Path) -> subprocess.Popen[str]:
    return subprocess.Popen(
        ["xcrun", "simctl", "io", udid, "recordVideo", "--codec", "h264", "--force", str(output_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )


def stop_recording(proc: subprocess.Popen[str], output_path: Path) -> Path:
    proc.send_signal(signal.SIGINT)
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)
    if not output_path.exists() or output_path.stat().st_size == 0:
        stderr = proc.stderr.read() if proc.stderr else ""
        raise RuntimeError(f"Failed to record video: {stderr.strip()}")
    return output_path


def launch_with_fixture(udid: str, fixture_dir: Path, route: str | None = None) -> None:
    subprocess.run(["xcrun", "simctl", "terminate", udid, BUNDLE_ID], capture_output=True, text=True)
    env = os.environ.copy()
    env["SIMCTL_CHILD_REED_UI_QA_FOLDER"] = str(fixture_dir)
    if route:
        env["SIMCTL_CHILD_REED_UI_QA_ROUTE"] = route
    subprocess.run(["xcrun", "simctl", "launch", udid, BUNDLE_ID], check=True, env=env, capture_output=True, text=True)


def cmd_screenshot(args: argparse.Namespace) -> None:
    udid = args.udid or find_booted_udid()
    run_dir = make_run_dir(args.out_dir)
    target = run_dir / f"{args.name}.png"
    capture_screenshot(udid, target)
    print(json.dumps({"udid": udid, "screenshot": str(target)}))


def cmd_strip(args: argparse.Namespace) -> None:
    video = Path(args.video).expanduser().resolve()
    output = Path(args.out).expanduser().resolve() if args.out else video.with_name(f"{video.stem}-strip.png")
    build_contact_sheet(video, output, args.frames, args.width)
    print(json.dumps({"video": str(video), "strip": str(output), "frames": args.frames, "width": args.width}))


def cmd_record(args: argparse.Namespace) -> None:
    udid = args.udid or find_booted_udid()
    run_dir = make_run_dir(args.out_dir)
    video_path = run_dir / f"{args.name}.mp4"
    proc = start_recording(udid, video_path)
    try:
        time.sleep(args.seconds)
    finally:
        stop_recording(proc, video_path)
    payload: dict[str, object] = {"udid": udid, "video": str(video_path)}
    if args.strip_frames > 0:
        strip_path = run_dir / f"{args.name}-strip.png"
        build_contact_sheet(video_path, strip_path, args.strip_frames, args.strip_width)
        payload["strip"] = str(strip_path)
    print(json.dumps(payload))


def cmd_seed(args: argparse.Namespace) -> None:
    target = Path(args.dir).expanduser().resolve() if args.dir else FIXTURE_DIR
    seeded = seed_fixture(target)
    print(json.dumps({"fixture": str(seeded)}))


def cmd_tour(args: argparse.Namespace) -> None:
    udid = args.udid or find_booted_udid()
    run_dir = make_run_dir(args.out_dir)
    fixture_dir = seed_fixture(Path(args.fixture).expanduser().resolve() if args.fixture else FIXTURE_DIR)

    if args.build:
        subprocess.run([str(RUN_SIM_SCRIPT), udid], check=True)

    screenshots: list[str] = []
    shots = [
        ("01-library", "library", args.wait),
        ("02-search-list", "search-list", args.wait + 1.5),
        ("03-search-grid", "search-grid", args.wait + 1.5),
        ("04-shelf", "shelf", args.wait),
        ("05-read", "read", args.wait),
        ("06-annotations", "annotations", args.wait),
        ("07-settings", "settings", args.wait),
        ("08-reader", "reader", args.wait + 0.5),
        ("09-reader-line", "reader-line", args.wait + 0.5),
        ("10-reader-contents", "reader-contents", args.wait + 2.0),
        ("11-reader-note", "reader-note", args.wait + 2.2),
        ("12-speed-horizontal", "reader-speed-h", args.wait + 2.0),
        ("13-speed-bubble", "reader-speed-bubble", args.wait + 2.0),
        ("14-speed-vertical", "reader-speed-v", args.wait + 2.0),
    ]
    for name, route, delay in shots:
        launch_with_fixture(udid, fixture_dir, route=route)
        time.sleep(delay)
        screenshots.append(str(capture_screenshot(udid, run_dir / f"{name}.png")))

    video_path = run_dir / "15-open-reader.mp4"
    launch_with_fixture(udid, fixture_dir, route="continue-delayed")
    time.sleep(max(args.wait - 1.0, 2.0))
    proc = start_recording(udid, video_path)
    try:
        time.sleep(3.0)
    finally:
        stop_recording(proc, video_path)

    strip_path = run_dir / "15-open-reader-strip.png"
    build_contact_sheet(video_path, strip_path, args.strip_frames, args.strip_width)

    manifest = {
        "udid": udid,
        "fixture": str(fixture_dir),
        "run_dir": str(run_dir),
        "screenshots": screenshots,
        "videos": [str(video_path)],
        "strips": [str(strip_path)],
    }
    (run_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Token-efficient iOS simulator UI QA capture.")
    subparsers = parser.add_subparsers(dest="command", required=True)

    shot = subparsers.add_parser("screenshot", help="Capture a PNG screenshot from the booted simulator.")
    shot.add_argument("name", help="Output filename stem without .png.")
    shot.add_argument("--udid", default=None)
    shot.add_argument("--out-dir", default=None)
    shot.set_defaults(func=cmd_screenshot)

    strip = subparsers.add_parser("strip", help="Turn an MP4 video into a compact horizontal contact sheet.")
    strip.add_argument("video", help="Path to the input .mp4 video.")
    strip.add_argument("--frames", type=int, default=6)
    strip.add_argument("--width", type=int, default=320)
    strip.add_argument("--out", default=None)
    strip.set_defaults(func=cmd_strip)

    rec = subparsers.add_parser("record", help="Record simulator video and emit a compact contact sheet.")
    rec.add_argument("name", help="Output filename stem without .mp4.")
    rec.add_argument("--seconds", type=float, default=4.0)
    rec.add_argument("--strip-frames", type=int, default=6)
    rec.add_argument("--strip-width", type=int, default=320)
    rec.add_argument("--udid", default=None)
    rec.add_argument("--out-dir", default=None)
    rec.set_defaults(func=cmd_record)

    seed = subparsers.add_parser("seed", help="Write a deterministic sample library fixture.")
    seed.add_argument("--dir", default=None)
    seed.set_defaults(func=cmd_seed)

    tour = subparsers.add_parser("tour", help="Run a scripted simulator UI tour with screenshots and video strip.")
    tour.add_argument("--udid", default=None)
    tour.add_argument("--fixture", default=None)
    tour.add_argument("--build", action="store_true")
    tour.add_argument("--wait", type=float, default=4.0)
    tour.add_argument("--strip-frames", type=int, default=6)
    tour.add_argument("--strip-width", type=int, default=300)
    tour.add_argument("--out-dir", default=None)
    tour.set_defaults(func=cmd_tour)

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    try:
        args.func(args)
    except (OSError, RuntimeError, subprocess.CalledProcessError, ValueError) as error:
        print(json.dumps({"error": str(error)}), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
