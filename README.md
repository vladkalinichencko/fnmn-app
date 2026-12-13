# REED

![REED Technical Reader Overview](docs/reed-hero.svg)

REED is a technical reader for iPhone, iPad, and Mac that turns web articles, arXiv papers, full PDF books, threads, and YouTube videos into one native plate-by-plate reading stream with LaTeX math, margin notes, and synchronized audio narration. Every document lives as plain files inside an iCloud Drive folder with per-article state and a disposable local SQLite search cache, while a Mac menu-bar companion server handles heavy ingestion, OCR, and Apple Silicon text-to-speech.

## What REED reads

REED ships ingestion adapters in `server/adapters/` that normalize diverse sources into immutable USTAR delivery packages (`deliveries/<id>.tar`) containing clean Markdown, local media assets, and metadata.

- **Web articles and interactive essays.** HTTP-first extraction with a single headless Chrome CDP fallback for script-rendered pages, stripping boilerplate while preserving custom interactive figures as live crops.
- **arXiv papers.** Compiles directly from LaTeX source tarballs when available and routes PDF-only papers through the PDF book pipeline.
- **Full technical PDF books.** The pipeline in [server/pdf-book](server/pdf-book/README.md) runs layout-aware OCR, re-OCRs formulas and footnotes on Metal, repairs OCR math-command joins during assembly, and exports complete chaptered books with native formulas.
- **Substack, X threads, and ChatGPT shares.** Extracts full multi-post X threads with quoted posts and inline video streams, Substack newsletters, and public ChatGPT conversations.
- **YouTube videos.** Imports metadata and deduplicated subtitle transcripts through `yt-dlp`, keeping embedded playback by default with optional local video download and targeted caption retry (`POST /jobs/captions`).
- **Share Extension and file imports.** Accepts URLs, PDFs, EPUB containers, and images directly from iOS, iPadOS, and macOS share sheets into `CaptureInbox`, preserving source binaries under `originals/`.

## Reading experience

![REED Reading Modes](docs/reed-reading-modes.svg)

REED organizes the app into two tabs: **Library** (Continue, active In Progress imports, Unsorted, Collections, Sources, Authors, and collection-grouped full-text Search) and **Shelf** (grouped Annotations and recency-ordered Archive). Article tiles with and without cover images share one unified Liquid Glass card layout, and list views render as dividerless native rows without wrapping the whole list in one glass slab.

- **Plate-by-plate reading and native LaTeX.** Every paragraph, heading, code block, image, display equation, and interactive figure is an independent plate rendered natively through `Textual` and `SwiftUIMath` with Latin Modern math fonts and horizontal scrolling for wide equations.
- **Red reading line and collapsible TOC.** Drag the red reading line to mark exact read progress across plates; dragging across a collapsed section automatically unfolds it, and the navigation-bar table of contents includes Collapse All and Expand All controls alongside heading jumps.
- **Single-plate pager.** Isolates one block per viewport with velocity-aware horizontal paging while preserving the same annotations, highlights, and reading position.
- **RSVP speed reading.** Anchors the red optimal recognition point (ORP) letter in place with six independent pause scales (comma, clause, sentence, paragraph, numbers, long words), separate profiles for books and articles, hold-to-inspect for the full plate, and automatic stops on formulas, code, tables, and media.
- **Audio narration with MLX Qwen3-TTS.** Generates full-article WAV audio and exact block-indexed timelines (`timeline.json`) on Apple Silicon, caches them locally, syncs playback progress with the active plate, and supports 0.8x to 2.0x playback speed.
- **AI handoff and BYOK keys.** Sends any selected passage or plate with a customizable prompt template to ChatGPT, Claude, Gemini, Grok, or DeepSeek, and stores user-supplied API keys for all five providers in the system Keychain.

## Architecture and folder-first storage

![REED System Architecture](docs/reed-architecture.svg)

REED keeps the file folder as the primary source of truth through `LibraryStoragePort` in [Sources/REEDCore](Sources/REEDCore/LibraryStoragePort.swift). There is no CloudKit schema and no single synced catalog database that devices overwrite.

- **Per-article state files.** Each item owns `items/<id>/state.json` storing its reading position, read-through index, red reading line, folded headings, annotations, deletion tombstones, custom title, archive timestamp, and collection memberships. When two devices edit the same article offline, REED merges conflicting `NSFileVersion` revisions deterministically field by field.
- **Collections and immutable deliveries.** Ordered collections and tombstones live in `collections.json`, document payloads live as immutable USTAR archives in `deliveries/<id>.tar`, and source PDFs, EPUBs, and downloaded videos stay in `originals/`.
- **Disposable local SQLite cache.** Each device maintains `Library/Caches/catalog.sqlite` with an FTS5 full-text index updated incrementally by file modification time (`mtime`), including immediate placeholder rows for evicted `.icloud` files. Deleting the cache directory loses zero user data because REED rebuilds it from the folder on next launch.
- **Passive contradiction audit.** Device journals under `state/<device>.jsonl` stay write-only for diagnostics through `JournalAudit`, which logs any mismatch against `state.json` without mutating primary article state.

For full module boundaries, reducers, state machines, and invariants, see [APP_SPEC.md](APP_SPEC.md).

## macOS menu-bar companion server (`App/REEDServer`)

`App/REEDServer` is a native SwiftUI macOS menu-bar application (`REED Server.app`) that wraps the Python FastAPI ingestion server and Tailscale Funnel in one lightweight utility (`LSUIElement = true`).

### Build and run

```zsh
./App/REEDServer/build-app.sh
open "App/REEDServer/.build/release/REED Server.app"
```

From the menu bar you can start, stop, or restart the local server (`127.0.0.1:8765`) and Tailscale Funnel via `server/reed-server.sh`, inspect live job stages with targeted retry, submit website URLs or local PDF/EPUB/Markdown files directly into the library, and copy the public Funnel URL or Bearer token into the iOS and iPadOS Settings screen.

### Optional MLX Qwen3-TTS narration setup

Audio narration runs lazily on Apple Silicon through `mlx-audio` using `mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16` (override with `REED_TTS_MODEL`). Install it into the server virtual environment to enable `POST /narration`:

```zsh
uv pip install --python .venv/bin/python mlx-audio
```

If `mlx-audio` is absent, `GET /narration/status` reports the missing dependency cleanly and every other server endpoint keeps running unaffected.

## Build modes

REED compiles against one `LibraryStoragePort` contract with two storage backends selected by build configuration:

- **Self-hosted dev build (GitHub).** Uses `DevFolderStorage`. On Mac Catalyst it binds directly to the local `REED` folder inside iCloud Drive with no picker prompt; on iOS dev builds it falls back to a one-time security-scoped folder bookmark because iOS sandboxing requires explicit user selection outside a paid App Store container.
- **App Store release build.** Uses `UbiquityContainerStorage` backed by `FileManager.url(forUbiquityContainerIdentifier:)`, mounting the app's own iCloud Drive Documents container automatically on every device with zero folder selection.

## Companion project

Social feed aggregation and daily digest delivery from X, Telegram, and Instagram now live in the sibling `REED-Digest` repository so REED remains focused strictly on technical reading, personal library management, and study workflows.

## Verification

Run the full repository guard suite (diff checks, comment and style guards, `ruff`, `pyright`, `swiftlint --strict`, `REEDCore` tests, Python server and `pdf-book` unit tests, iOS Simulator and Mac Catalyst builds, and `REEDTests`):

```zsh
python3 scripts/guards.py --app
```

Run the macOS menu-bar server package tests independently with:

```zsh
swift test --package-path App/REEDServer
```
