# Folder-First Storage, Local Cache, and Passive Journal Audit

REED's library is a facelift over a single folder of files. Each article folder on disk is the sole source of truth for both its content and its reading state. All derived structures (sorting, Archives, Annotations, Authors, Collections, full-text search) live in a disposable on-device cache in `Library/Caches/` that never syncs to iCloud. The existing append-only journal stays in place purely as a passive contradiction detector and audit trail; it never drives UI state or catalog loading.

## 1. Storage Port: Dev vs. Release Backends

Expose one storage port (`LibraryStoragePort` / `CloudFolder` replacement in `Sources/REEDCore/`) so the rest of the app never branches on where the folder lives. The port owns four operations: resolving the root URL, enumerating entries (including un-downloaded `.icloud` stubs), triggering on-demand downloads, and emitting incremental filesystem change notifications.

- **Dev backend (`DEBUG` / local personal builds):**
  - **macOS / Mac Catalyst:** Hardcodes `~/Library/Mobile Documents/com~apple~CloudDocs/REED` (App Sandbox disabled for local dev builds on Mac). Removes the folder-picker screen (`LibraryFolderScreen`) completely on Mac dev builds.
  - **iOS / iPadOS:** The OS kernel enforces the App Sandbox on every iOS build, so without a paid Apple Developer entitlement for an app container, iOS dev builds keep the one-time system folder picker and persisted security-scoped bookmark as a fallback behind the same port.
- **Release backend (paid Apple Developer Program):**
  - Uses Apple's **iCloud Drive App Container** (`FileManager.default.url(forUbiquityContainerIdentifier:)` -> `Documents/`), **not** CloudKit.
  - Sets `NSUbiquitousContainerIsDocumentScopePublic = true` so the library stays a normal folder of files visible in Finder and Files.app and scriptable from Python.
  - Removes the folder-picker screen completely across iOS, iPadOS, and macOS.

## 2. Single Source of Truth on Disk

Remove synced `index.json` from the iCloud folder. Two devices writing a single shared catalog file is the main source of sync conflicts and stale reads.

- **Per-article folder:** Each item lives in its own directory (`items/<id>/`) containing immutable delivery files (`package.json`, `content.md`, `assets/`) alongside a small mutable `state.json` (reading position, `lastOpened`, `archivedAt`, `annotations`, `collections`, per-field timestamps).
- **Conflict isolation:** Reading Article A on iPhone while archiving Article B on Mac modifies two separate files, so iCloud Drive never sees a conflict.
- **Same-article conflict merge:** If two devices edit the same article offline and iCloud surfaces a conflict via `NSFileVersion.unresolvedConflictVersionsOfItem(at:)`, merge deterministically per field (latest `lastOpened`, furthest or latest-timestamp reading position, union of annotations respecting deletion tombstones, latest timestamp for `archivedAt` and collection membership) and mark conflict versions resolved.
- **Collections:** Item membership lives in each item's `state.json`. Empty or renamed collections live in a small `collections.json` merged by union + tombstone timestamp.
- **Atomic coordinated writes:** Every write goes through `NSFileCoordinator` and writes to a sibling temporary file before atomic rename (`replaceItemAt`), preventing half-synced JSON or `"state 2.json"` duplicates.

## 3. Disposable On-Device Cache (`Library/Caches/`)

Derived data never syncs across devices. Each device maintains its own local cache (`Library/Caches/catalog.sqlite`, excluded from backups) that powers instant UI queries.

- **What it stores:** One row per item (`id`, `path`, `contentMtime`, `stateMtime`, `downloadState`, `title`, `byline`, `kind`, `snippet`, `archivedAt`, `lastOpened`, `readShare`, `collections`, `annotations`) plus the full-text search index (`SearchBody` / FTS5).
- **Instant views:** Opening Library, Continue Reading, Archives, Annotations, Authors, Collections, or Search runs a single local query in milliseconds without opening 1,500 article folders.
- **Incremental updates:** On launch and on filesystem change notifications (`NSMetadataQuery` for iCloud Drive containers, `FSEvents` / lightweight `mtime` diff for local dev), compare each folder's `(contentMtime, stateMtime)` against the cache and re-parse only new or changed files. Remove rows whose paths no longer exist on disk.
- **Zero-risk recovery:** Deleting `Library/Caches/` loses no user data. The app immediately renders filesystem placeholders and rebuilds the cache incrementally in the background.

## 4. Direct File-Proxy Cards and Lazy Loading

Library cards are direct visual proxies of files on disk rather than snapshots assembled from a journal.

- **Immediate placeholders:** Directory enumeration sees both local items and un-downloaded `.icloud` stubs (`.name.icloud` / `URLResourceKey.ubiquitousItemDownloadingStatusKey == .notDownloaded`). Stubs appear immediately as placeholder cards showing their cached title or filename and download status.
- **Lazy materialization:** Thumbnails, snippets, and article bodies load on demand as cards scroll into view or open, calling `FileManager.startDownloadingUbiquitousItem(at:)` when needed instead of blocking app startup on bulk downloads.
- **In-flight imports:** Pending imports remain explicit cards tied to their local job until the finished folder lands on disk, at which point the card seamlessly becomes the file proxy.

## 5. Journal as Passive Contradiction Detector

Keep writing append-only per-device journal entries (`state/<device>.jsonl`) on user actions, but demote the journal from primary state to a passive diagnostic sensor.

- **Per-article file always wins:** `LibraryModel`, `LibraryQueries`, and every UI screen read exclusively from the per-article files (via the local cache). The journal never constructs, overrides, or mutates library state.
- **Contradiction check:** On launch or during a background idle pass, compare recent journal events against the current per-article state in the local cache. If a mismatch appears (for example, the journal recorded `archive` at timestamp `T2` while the item's `state.json` still shows unarchived at `T1`), record the discrepancy to a local diagnostic log (`contradictions.log` and an optional Settings debug indicator) without auto-mutating the file.
- **Purpose:** If iCloud Drive sync works cleanly, contradictions stay at zero. If a write or sync silently drops under real-world conditions, the log tells you exactly which item, field, and timestamp slipped through so the root cause can be fixed.

## 6. Code Simplification and Migration Plan

1. **Introduce `LibraryStoragePort`** with `DevFolderStorage` (hardcoded Mac path, iOS bookmark fallback) and `UbiquityContainerStorage` (`url(forUbiquityContainerIdentifier:)`). Gate `LibraryFolderScreen` so it only appears when the active backend requires user folder selection.
2. **One-shot migration:** Materialize each item's current journal-derived state (`lastOpened`, reading progress, `archivedAt`, `annotations`, `collections`) into its per-article `state.json`, verify counts match, and stop writing `index.json` to the synced folder.
3. **Add local SQLite cache** in `Library/Caches/` with incremental `mtime`-based refresh and `NSMetadataQuery` / directory observation. Point `LibraryQueries`, Archives, Annotations, Authors, and Search at this local cache.
4. **Add `NSFileVersion` field-level merge** for same-article `state.json` conflicts and `.icloud` stub decoding for placeholder cards.
5. **Demote `JournalSync` to `JournalAudit`:** Remove journal replay from catalog loading and `LibrarySnapshot` construction; keep event writes and add the passive read-only contradiction check.

## 7. Edge Cases and Guards to Verify

- **`.icloud` placeholder naming:** Un-downloaded files appear as `.<filename>.icloud`; strip the leading dot and trailing `.icloud` when mapping stubs to item IDs and never treat a stub as a corrupted package.
- **Concurrent coordination:** Always wrap iCloud reads/writes in `NSFileCoordinator` and keep file I/O off the main actor.
- **Deletion semantics:** Deleting an item moves its folder to Trash / removes it from the container; local cache drops the row on the next incremental pass, and the journal records `delete` so an older un-synced copy reappearing flags a contradiction rather than silently resurrecting unseen.
- **Required guards (`AGENTS.md`):**
  - Unit tests for incremental cache refresh (only modified `mtime`s re-parsed), `NSFileVersion` per-field merge, `.icloud` stub placeholder projection, and contradiction detection logging without mutating primary state.
  - Architecture guard test verifying `LibraryModel` and UI views never read the journal to build library state and never write `index.json` into the synced folder.
