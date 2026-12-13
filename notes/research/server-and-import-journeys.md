# REED Server & Import User Journeys

This document maps the actual user journeys across importing materials into REED and operating `REED Server` on macOS, identifies where the current architecture and UI break the user's mental model, and defines the simplified target design.

## 1. Core Mental Model

REED has two distinct surfaces with two distinct jobs:

- **REED (iOS / Mac reader)** is where materials enter the library, get organized into collections, and are read.
- **REED Server (macOS menu-bar utility)** is an operations monitor for the local Mac daemon: server health, live job queue, backend capabilities, and pairing devices. It is not a second place to paste URLs or drop files.

## 2. User Journeys and Current Failure Modes

### Journey A: Add a book or link and sort it right away

**What the user expects:** Drop a PDF or paste a link -> it immediately appears in **In Progress** (showing live progress) AND in **Unsorted** (as a real library item). The user can immediately move it to a collection, rename it, or delete it while the server transcribes it. When transcription finishes, the item leaves **In Progress** and stays in whichever collection the user already placed it.

**Why it is broken today:** Links submitted from the app create a local stub, while PDFs, EPUBs, and server-submitted files have no library item until the server finishes and writes a `.tar` into iCloud `deliveries/`. Because no item exists in `LibraryModel` during transcription, `Unsorted` cannot show it and the user cannot sort it until hours later.

**Architectural fix:** Create a lightweight stub item (keyed by the deterministic `file:<sha256>` or link ID) in the library the moment a job starts—whether submitted from the app or discovered via `GET /jobs?active=true`. Placing that stub into a collection writes the normal collection assignment for that ID. When the finished `.tar` arrives, delivery sync upgrades the same ID in place and preserves its collection placement.

### Journey B: Run a batch of books and watch the queue

**What the user expects:** Queue multiple books -> open the macOS menu-bar icon -> immediately see the active job with live progress, every queued job waiting behind it, and recent completed/failed jobs. Clicking any job expands its details (current stage, page progress, elapsed time, error summary, cancel or retry, and jump to its log).

**Why it is broken today:**
1. `REED Server.app` does not poll `GET /jobs` continuously; it only tracks jobs submitted from inside `REED Server.app` itself, so jobs submitted from REED iOS, REED Mac, or a batch script are invisible.
2. Jobs in the menu-bar popover are not clickable and offer no queue visibility or per-job cancel/inspect controls.

**Architectural fix:** Make `GET /jobs` the single source of truth for `REED Server.app` (polled every 2 seconds while the popover is open, and lightly in the background for the menu-bar icon badge/state). Show **Active**, **Queued**, and **Recent** jobs uniformly regardless of which client submitted them. Clicking a job toggles an inline detail disclosure (stage, page counter, Cancel for active/queued, Retry for failed, Copy Error Details in context menu).

### Journey C: Connect iPhone or Mac to the server

**What the user expects:** Open the server menu bar -> click **Connect Device** -> scan a QR code or copy one setup link / open it on Mac, and REED Settings fills in the server address and token automatically. If Tailscale needs setup or editing, it looks and behaves like a real setting, not a read-only IP string.

**Why it is broken today:** The status box prints `Local  ✓ 127.0.0.1:8765 · Healthy` and `Tailscale  ✓ host.ts.net` using identical static rows with middle dots (`·`), followed by two mystery buttons (`Copy Address`, `Copy Token`) with zero indication of where to paste a token or how to configure Tailscale.

**Simplified design:**
- Remove middle dots (`·`) and static IP clutter.
- Show one clean server state in the header (`Running`, `Offline`, `Starting…`), with server-level actions (Start/Stop, Restart) cleanly in the header with native macOS `.help(...)` tooltips.
- Replace the raw `Copy Address` / `Copy Token` pair with a single **Pair Device…** row/disclosure that shows a scannable `reed://pair?...` QR code for iPhone plus a one-click **Copy Setup Link** (and on Mac, **Open in REED**).
- If Tailscale is offline or needs configuration, make its row an interactive action (**Set Up Tailscale…** / **Configure…**) rather than passive gray text.

### Journey D: Missing backend capability (such as `mlx-audio` narration)

**What the user expects:** If an optional local backend component (like `mlx-audio` for narration) is not installed, clicking **Install** next to it installs it into the server's `.venv` and turns it green—no terminal command to read or copy.

**Why it is broken today:** The UI prints tiny gray explanatory text describing why narration is unavailable instead of offering a one-click fix.

**Simplified design:** Expose a `POST /capabilities/narration/install` (or local `ServerControlPort.installNarration()`) action so an unavailable capability shows a clean **Install** button directly on its row, switches to a compact progress spinner while installing, and flips to **Ready** automatically.

### Journey E: Native macOS menu-bar craft

**What was wrong with the popover:**
- Sharp legacy rectangle feel with nested custom boxes instead of native macOS popover chrome and clean grouped spacing.
- Crammed with an **Add Website or File** form that does not belong in a server monitor.
- Small gray explanatory text everywhere, middle dots (`·`), misaligned icon/text baselines, and missing tooltips on top icon buttons.
- Poor contrast between states (running vs queued vs failed vs offline).

**Simplified design rules for `REED Server.app`:**
1. **Single window, native SwiftUI controls only:** One menu-bar popover using standard SwiftUI `Button`, `Label`, `ProgressView`, `DisclosureGroup`, and `Divider` on the native macOS popover material—no custom nested boxes or secondary windows.
2. **Monochrome + REED red only (no green/red clash):** Neutral primary/secondary typography and SF Symbols for normal states; REED red reserved strictly for active progress, primary actions, and errors.
3. **Three focused areas only:**
   - **Header:** Title + plain state label (`Running` / `Offline`) and native icon buttons (`Stop`/`Start`, `Restart`) with `.help(...)` tooltips.
   - **Jobs (primary focus):** Live list from `GET /jobs` (active, queued, recent). Clicking a job toggles an inline `DisclosureGroup` with stage, progress, and direct native actions (`Cancel`, `Retry`, `Open Log`).
   - **Footer:** Plain aligned `Label` rows: **Pair Device** (inline disclosure with QR + one-click setup link), **Install Narration** (shown only when missing), **Open Library Folder**, **Open Logs**, **Quit**.
4. **One shared Design System in Swift:** Move shared visual tokens (single red accent, radii, spacing, typography weights, and shared SwiftUI primitives) into one shared package target so REED, REED Server, and Widgets reuse the exact same definitions with zero drift.
5. **No "Add Website or File" section, no middle dots (`·`), no walls of tiny gray prose, no static IP tables.**
