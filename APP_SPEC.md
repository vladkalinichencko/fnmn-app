# REED: application architecture

This document defines the architecture of the REED iOS, iPadOS, Mac Catalyst, and macOS companion apps: module boundaries, data flow, folder-first storage, state machines, and invariants. Screen layouts live in [notes/design/library-ui.md](notes/design/library-ui.md); the ingestion and narration server lives in [server/](server/); the deferred study feed lives in [SPEC.md](SPEC.md). Social digest aggregation lives in the separate `REED-Digest` sibling repository and is excluded from the REED app.

## Single data loop

```text
BOUNDARY ------------> STATE -------------> SELECTORS ------> VIEWS
LibraryStoragePort     LibrarySnapshot      LibraryQueries    SwiftUI views render
LocalCatalogCache      ReadingProgress      LibraryItem       values and send actions
ServerPort             (persistent data)    AlbumSummary
ImageFiles             Coordinator.state    AnnotationGroup
Keychain               (interaction state)  ReaderDocument
     ^                       ^                     |
     |                       +-- reduce <-- Action-+
     +---- side effects (launched only from new state) ---+
```

Library state splits into two observable stores because their write frequencies differ. `LibrarySnapshot` holds catalog records, collections, annotations, custom titles, and archive flags. `ReadingProgress` holds per-paragraph reading state: positions, read-through indices, reading lines, folded headings, last-opened timestamps, and read shares. Each store changes only through its pure reducer: `LibrarySnapshot.applying(_: LibraryChange)` and `ReadingProgress.applying(_: ProgressChange)`. `LibraryModel` coordinates writes, merges concurrent local progress edits across sync passes, publishes catalog and progress updates independently, and synchronizes cross-store rules through `progressChanges(since:)` so a replaced document body resets stale positions and highlights and a deletion clears both stores.

Every derived screen projection (Continue, Unsorted, Collections, Sources, Authors, Shelf annotation groups, Archive recency order, read pieces, and selection menu plans) is computed by pure selectors in `REEDCore` (`LibraryQueries`) from indexed catalog entries without parsing article bodies. Interactive screen flows (sheets, multi-selection, folding, reader find, audio narration, video playback, settings verification) live in dedicated coordinators with one `State`, one `Action`, and a pure reducer whose side effects run only after state transitions. Article IDs, sources and delivered job IDs are indexed once per catalog. Note edits reuse these indexes.

## Modules

| Module | Contents | Dependencies |
|---|---|---|
| `CorePrimitives` (root Swift package, Layer 0) | Reusable 4L effectors and contracts: `EpochFence`, `SerialPass`, `DebouncedTask`, `SingleFlight`, `TimelineSync`, `SyncableRecord`, `FeatureReducer`. Zero domain or UI dependencies, tested via `swift test`. | Foundation, Observation |
| `FolderSync` (root Swift package, Layer 1) | Reusable 4L folder and iCloud sync adapters: `CloudFolder`, `PosixStatScanner` (`lstat` + `SF_DATALESS`), `CloudConflictQuery` and `UbiquityMetadataWatcher` (`NSMetadataQuery`), `CoordinatedFileIO` (`NSFileCoordinator`). Zero REED domain references. | CorePrimitives, Foundation |
| `MediaPipeline` (root Swift package, Layer 1) | Reusable 4L ImageIO thumbnail generator (`ImageThumbnailer`). Zero REED domain references. | CorePrimitives, Foundation, ImageIO |
| `SearchEngine` (root Swift package, Layer 1) | Reusable 4L SQLite FTS5 full-text engine (`FullTextDatabase`), `TextMatcher` (exact, whole-word, fuzzy), `TextSpan`, `TextFold`, `SearchExcerpt`, `PlainTextExtractor`. Zero REED domain references. | CorePrimitives, Foundation, SQLite3, CryptoKit |
| `RemoteJobs` (root Swift package, Layer 1) | Reusable 4L companion transport primitives: `TarArchive` (USTAR reader/writer), `KeychainSecretStore`, `RemoteEndpoint`, `RemoteErrorInfo`, `DeviceIdentity`. Zero REED domain references. | CorePrimitives, Foundation, Security |
| `REEDCore` (root Swift package, Layer 2) | Document and library models, `LibraryChange` and `ProgressChange` reducers, `LibraryQueries`, Markdown and LaTeX block parsing, folding, RSVP `SpeedText`, `NarrationState`, `AIHandoff`, `UserFacingIssue`, `LibraryStoragePort`, `LibraryFile` (split into core, deliveries, search bodies, per-article sync, and journal), `PerArticleState` / `PerArticleStateStore` / `PerArticleStateMigration`, `LocalCatalogCache`, `JournalAudit`, `DeliveryArchive`, `SearchIndex`, `ImportStep`. Pure Swift with zero SwiftUI or UIKit imports, tested via `swift test`. | CorePrimitives, FolderSync, MediaPipeline, SearchEngine, RemoteJobs, Foundation, CryptoKit |
| `REED` (`App/REED`) | Layered app modules (`PlateViewer`/`CardSurface` -> `Store`/`Sync`/`Server`/`Import`/`SharedUI` -> `Library`/`Shelf`/`Reader`/`Video`/`Settings`/`Intents`/`Widget` -> `App` shell) verified acyclic, strictly downward, and zero-warning by `arch/check.py`. | CorePrimitives, FolderSync, MediaPipeline, SearchEngine, RemoteJobs, REEDCore, REEDDesignSystem, Textual |
| `REEDServer` (`App/REEDServer`) | Native SwiftUI macOS menu-bar companion app (`REED Server.app`, `LSUIElement = true`) managing the local Python service, Tailscale Funnel, URL and file submission, and active jobs via `REEDServerCore` (`ServerState`, `ServerReducer`, `ServerCoordinator`, `ServerControlPort`). | Foundation, SwiftUI, AppKit |
| `Textual` (`Vendor/Textual`) | SwiftUI Markdown, formula, Prism code highlighting, and table rendering. Vendored copy of Guille Gonzalez's library (MIT) extended with `textualSelectionMenu` for reader plate actions. | SwiftUIMath, swift-concurrency-extras |
| `SwiftUIMath` (`Vendor/SwiftUIMath`) | Native LaTeX formula typesetting (MIT) extended with `\underbrace{...}`, additional delimiter and matrix environments, and OCR command-join support using Latin Modern math fonts. | None |
| `Share` (`App/Share`) | Headless Share Extension accepting URLs (`public.url`), PDFs (`com.adobe.pdf`), EPUBs (`org.idpf.epub-container`), and images (`public.image`), storing captures in `CaptureInbox` inside the shared app group and launching `reed://inbox`. | REEDCore |
| `Activity` (`App/Activity`) | Import Live Activity (`BGContinuedProcessingTask`) and `ContinueWidget` reading `WidgetSnapshot` from `group.local.reed.reader`. | REEDDesignSystem, WidgetKit |

The app links `CorePrimitives`, `FolderSync`, `MediaPipeline`, `SearchEngine`, `RemoteJobs`, and `REEDCore` as local Swift package targets so `public` marks a compiler-checked module boundary shared identically between `swift test` and the Xcode targets. Architectural grammar, cycle freedom, layer direction, boundary isolation, and SwiftUI hot-path rules are verified by `python3 arch/check.py`.

## App file layout

```text
App/REED/
  PlateViewer/ PlateScrollList, HorizontalPan (Layer 1 reusable plate primitives)
  CardSurface/ ItemLayout, HighlightedText, ScreenSearch, NavigationChrome (Layer 1 reusable UI primitives)
  Store/       LibraryModel, LoadState, ImageFiles, NavigationState, AppSyncPort, LibraryDialogs, AppToast, Features
  Sync/        JournalSync, DeliverySync, LibrarySync, LibraryImporter, Original
  Import/      ImportJobs, ImportActivity, ImportActivityAttributes
  Server/      ServerLink, ServerPort, ServerClient (incl. YouTubeOEmbedClient), ServerConnection, ChatGPTHandoff
  SharedUI/    AppRefresh, PlateView (PlateHost), ReaderAppearance, ItemTile, ItemList, CardGrid, CardCollectionCell,
               ItemSelection, OpenOriginal, SearchResults
  Library/     LibraryScreen, ArrangedItems, Collections (AlbumFan, AlbumPicker)
  Reader/      ReaderState, ReaderCoordinator, MaterialReader, ReadingSession, BlockView, ReadingLineView,
               AudioNarrationPlayer, AudioNarrationView, SpeedPlayerState, SpeedPlayer, SpeedReader, FindBar,
               LiveCropView, MediaViewer, MarkedMarkdown, MarkdownStyles, ReaderSettings
  Video/       VideoCoordinator, VideoReaderView
  Shelf/       ShelfScreen
  Settings/    SettingsScreen, LibraryFolderScreen
  Intents/     ReadingIntents
  Widget/      WidgetSnapshot, WidgetSnapshotBuilder
  App/         REEDApp, Shell (AppShell, RouteStack, RouteScreen), ItemScreen (item router),
               LibraryDialogsView, ScrollBench

App/REEDServer/
  Sources/REEDServer/       REEDServerApp, ServerMenuView
  Sources/REEDServerCore/   ServerState, ServerReducer, ServerCoordinator, ServerControlPort,
                            ServerModels, LiveServerControlAdapter
```

The app shell uses two tabs in `ShellTab`: `library` and `shelf`. Each tab owns its own `NavigationStack(path:)`, hiding the tab bar whenever a detail route is pushed. `WindowNavigation` routes deep links and cold-start actions through one startup resolver (`resolvePending`) where explicit queued deep links (`pendingItems`) always take priority over pending `continueReading`.

## Library interface and unified cards

Every material container (Continue, Unsorted, Collections, Album, Source, Group, Archive, and Search) renders either a unified card grid (`ItemGrid`, `CardColumns`) or a dividerless native list (`ItemList`, `AlbumList` via `CardList`). `CardList` omits row dividers and never wraps the entire list inside one outer glass slab.

- **Unified article cards.** `ItemTile` renders materials with cover images and text-only materials through `REEDTile` inside `SingleCardInSlotLayout`, sharing the exact flat `reedCardShell` surface (`plateTint` fill + `0.5pt` hairline border, zero outer `.glassEffect`, zero drop shadows) with `REEDTileCard` and `REEDCollectionStack`. Multi-paragraph excerpts fill down to the bottom of the card under a bottom-half fade gradient, with a quiet header (date or source name only) and a Liquid Glass caption pill holding a subtle bottom progress line.
- **In Progress section.** A temporary tile represents a submission before it has a material. `PreparingTile` omits the floating top-right status icon and displays all phase icons and text through the shared `REEDStatusLine` directly above its action button. Once bound, the material row or tile owns progress, failure, retry and deletion. A repeated URL or identical file points to the saved item. The notice shows its current collections, Unsorted or Archive.
- **AlbumFan and AlbumPicker.** `AlbumFan` wraps `REEDCollectionStack` inside the exact same `REEDCardColumns(idealWidth: 170)` column slots as `ItemGrid`. Both `SingleCardInSlotLayout` and `CollectionFanLayout` derive card dimensions from `REEDCollectionStack.maxCardWidth(fitting: slotWidth)` so single article cards and rotated collection cards are geometrically identical 1:1 inside matching columns, with single cards sitting cleanly centered with wider breathing room around them. `LibraryScreen` shows `Sources` below `Collections` from `library.queries.standaloneSources` (only `.hub` items and `browserCatalog.sources` entries that have zero saved articles) in a 2-column-on-Mac grid (`idealWidth: 420`) with primary black collection-title typography, trailing arrow, full-column tap targets, and no hover highlight. `AlbumPicker` computes toggle membership (`none`, `partial`, `all`) across single or multi-selected items so tapping a collection adds or removes membership in one action.
- **Settings-owned layout control.** `LayoutPicker` lives in `SettingsScreen` (`libraryLayout` and per-scope `itemLayout.<scope>`) to keep Library navigation toolbars focused on adding content and settings.
- **Multi-selection.** Any material container supports `.itemSelection(album:)`, entered via `Select Multiple` in a card's context menu. `itemMenuPlan(items:facts:)` derives the batch `Actions` menu over all selected items (import retry, Format Again, Add to Collection, Mark as Read/Unread, Archive, Remove from Collection, Remove from Continue, Delete) while hiding single-item actions (Share, Open Original).
- **Collection-grouped Search.** `SearchResults` groups matching materials in active collection order with Unsorted last, supports Types and Authors grouping, and collapses repeated hits per item in grid mode while preferring excerpt matches.
- **Mac Catalyst chrome.** `AppRefresh` pairs the navigation title and sync indicator directly in the Catalyst toolbar header, and `SettingsToolbarButton` clears the red accent tint (`.tint(nil)`) while preserving the shared Liquid Glass circular background.

## Folder-first storage and caching

`LibraryStoragePort` in `Sources/REEDCore/LibraryStoragePort.swift` defines the folder contract with two implementations selected by build mode:

- **`DevFolderStorage` (self-hosted GitHub dev builds).** On Mac Catalyst it binds directly to the local `REED` folder in iCloud Drive (`requiresUserFolderSelection == false`) without showing a folder picker. On iOS dev builds it falls back to a one-time security-scoped folder bookmark stored via `BookmarkStorage` because iOS sandboxing requires explicit user selection outside a paid App Store container.
- **`UbiquityContainerStorage` (App Store release builds).** Resolves the app's own iCloud Drive Documents container through `FileManager.url(forUbiquityContainerIdentifier:)` with zero folder picker on every platform.

Deliveries and per-item state live in the shared folder. The app also reads a browser export from `catalog.json` and maintains local `articles.json`, `state.json`, progress, and search projections.

The library owns its folder. Refresh actions ask the library to sync. Manual folder selection is unavailable during import.

The directory observer watches the library root and renews the watches on `deliveries`, `items` and `originals` when the root changes. These watches cover immediate children. The iCloud container also listens for metadata changes.

- **`items/<id>/state.json` (`PerArticleState`).** Stores per-article reading position, progress, lastOpened, archivedAt, readThrough, isRead, folded headings, reading line, annotations with per-UUID deletion tombstones (`deletedAnnotationTimestamps`), collections, custom title, addedAt, resetAt, and an optional deletedAt. Deletion wins over stale edits until a newer delivery arrives. Each mutable field carries its own timestamp so offline edits from multiple devices merge deterministically field by field when reconciling `NSFileVersion` conflicts. Article and collection reads request missing cloud content before a write. Only a genuinely absent file starts empty. All conflicting copies must decode and the merged file must be saved before marking those copies resolved.
- **`collections.json`.** Stores ordered user collections and deletion tombstones, merged by union plus tombstones across devices.
- **`deliveries/<id>.tar`.** Immutable uncompressed USTAR archives containing `package.json` (`ImportPackage`) followed by relative media files. `LibraryDeliveries` parses each archive once via `DeliveryArchive` and removes shadowed link stubs when an article delivery replaces them. One writer checks paths and replaces the archive only after writing every member. The catalog returns obsolete link archives to the file store in either arrival order. An archive reused by the article stays in place.
- **`originals/`.** Preserves original PDFs, EPUBs, images, and downloaded video files beside their delivery IDs for Quick Look (`Open Original`) and local playback. File imports copy the original before publishing the card. A failed copy leaves one retryable import and starts no server work. Standalone images accept JPEG, PNG, GIF, WebP, HEIC, HEIF, TIFF and AVIF. The reader uses system image types to select a local cover and ImageIO to make the thumbnail.
- **`LocalCatalogCache`** is a standalone SQLite implementation. Sync skips it while launch and search use the JSON projections.
- **Search.** Library and Shelf repeat an open query when the catalog, annotations or indexed text change. The library invalidates its text index when articles change. Unreadable files leave usable hits visible and mark results incomplete. The next query retries the read.
- **`state/<device>.jsonl` (`JournalAudit`).** Device journals remain write-only diagnostic streams. Primary state never reads journals to overwrite `items/<id>/state.json`; instead, `JournalAudit` passively detects and logs contradictions between journal events and per-article state files without mutating primary state.

`DevFolderStorage` releases security-scoped resource access cleanly on folder replacement and on errors. The Mac companion marks its jobs with `companion=true`, publishes their packages and file originals to the shared folder, then requests server cleanup. A failed delivery can be retried without resubmission. `DeliverySync` requests downloads for evicted iCloud placeholders without blocking background sync, treats task cancellation as non-fatal, and triggers automatic catch-up in `LibraryModel` when `StorageObservation` reports folder changes while `.waiting`. `LibraryModel.reindexSearch` skips `.link` items and indexes article bodies without extracting article media.

## Boundary ports and pipelines

- **`ServerPort` / `ServerClient`.** Dedicated uncached `URLSession` with a 15-second inactivity timeout per control request, 10 seconds for health checks and 600 seconds for file transfers, Bearer authentication loaded lazily from Keychain (`ServerLink.savedConnection()`), bounded polling deadline (`maxWait`) with 1 to 5 second backoff, and automatic retry on transient connection drops and HTTP 408/429/500/502/503/504 responses across health checks, job submission, caption retries, package downloads, video downloads, and narration requests.
- **`ImageFiles`.** Bounded single-flight image decode pipeline backed by ImageIO thumbnailing, in-memory `NSCache` purged on memory warnings, disk caching, task cancellation checks before decode or write, bypass for already-sized local images, and routing for remote cover URLs so views never load images directly.
- **`CloudFolder`.** Enumerates local and evicted `.icloud` entries, resets cached URL resource values before checking download state, requests non-blocking downloads during sync, awaits downloads on explicit material open, and evicts local delivery copies after import.

## Interaction state machines

Every interactive flow uses an explicit `State`, `Action`, and pure `reduce`:

- **`LibraryModel`.** Lifecycle `idle`, `loading`, `ready`, `failed`. Concurrent local progress changes merge safely into refreshed snapshots without stale overwrite.
- **`ImportJobs`.** Job lifecycle `preparing(step, place, serverJobID)` and `failed(issue, place, serverJobID)` with `place` set to `.tile` or `.card(itemID)`. Retrying a failed job resumes the known `serverJobID` instead of resubmitting duplicate work; stopping wait keeps the job resumable while cancelling discards it. Submitting a URL already in the library raises a duplicate notice without hitting the server. The article stores the server job ID from its package. On restart, only that ID confirms delivery. An older article cannot confirm a later refresh. Each delivery replaces the in-session warnings for its card. The single-item menu groups matching summaries and copies all details, including separate failures with the same message.
- **`UserFacingIssue`.** Structured error and warning contract (`code`, `summary`, `detail`, `retryAction`, `severity`) mapping known network, HTTP, paywall, iCloud, and parsing codes to concise one-line human summaries while stripping raw stack traces. Every issue supports targeted retry (`importJob`, `captions`, `articleLoad`, `videoLoad`, `sync`, `settingsSave`, `narration`) and a `Copy Developer Report` action returning `developerReport`.
- **`LibraryDialogs`.** The window owns the active dialog, its draft and any pending deletion. Shelf annotations and collections share a confirmation dialog. Dismissal drops the pending change.
- **`ServerConnectionChecker` (`SettingsScreen`).** Request-keyed cancellable server check (`editing`, `checking`, `connected`, `failed(message)`) so a late or cancelled check cannot overwrite Keychain credentials or dismiss the sheet. `SettingsScreen` also manages `AIProvider` selection, prompt template editing, and per-provider BYOK API keys stored in Keychain (`APIKeyStore`).
- **`ItemScreen` (`ArticleOpener`).** Generation-fenced off-MainActor loading (`loading`, `downloading`, `ready`, `failed(issue)`). Routes `.link` items to `LinkScreen`, which surfaces active job recovery (`Try Again` / `Resume`), `Format for Reading` for unprepared links, `Open Original`, or `Delete` when no source exists. `ItemOpener` routes failed or source-less links to `LinkScreen` instead of dropping the tap. `DisplayTitle` inserts zero-width break opportunities after dots and slashes in domain titles while keeping original URLs, search matching, and accessibility labels intact. Invoking Continue with no in-progress item lands on the Library root.
- **`ReaderCoordinator`.** Owns `PlateMode` (`reading` or `noting(piece)`), `FindState` (`idle`, `searching`, `matches`), `NoteEdit`, reading place, red reading line, and folded headings. `ContentsPopover` lets readers jump to a heading. Searches share one text extraction per book. Editing or closing search cancels the previous scan off the main actor.
- **`SpeedPlayer` (RSVP)** tracks `loading`, `paused`, `playing` and `ended`. Play after the end repeats the last sentence at the selected speed. A manual step chooses a new starting word. Returning to the reader uses the current frame, while statistics count each newly reached word once.
- **`AudioNarration` (`NarrationState` + `AudioNarrationPlayer`).** Request-keyed phases `idle`, `preparing(stage, done, total, jobID)`, `downloading`, `playing(piece, currentTime, duration, rate)`, `paused(...)`, and `failed(issue)`. Supports playback speeds `0.8x`, `1.0x`, `1.25x`, `1.5x`, and `2.0x`, caches generated WAV audio and `timeline.json` locally by material digest, maps audio timestamps to exact reader block indices (`activePiece`, next and previous segment lookup), drops stale jobs after stop, and recovers cleanly on targeted retry. An interruption pauses at the player’s timestamp. Only the audio delegate marks a natural finish for replay or reports a decoding failure.
- **`ImportActivity`.** Phases `idle`, `requested(id, title, step)`, `running(task, step)`, `ended(id, success)`. Explicitly transitions `requested` to `ended(id, success: false)` if `BGContinuedProcessingTask` submission fails so the activity never stalls.
- **`VideoCoordinator`.** Monotonic seek IDs with keyed ACKs so late ACKs from earlier seeks never clear newer seeks, precomputed transcript cues, embed phase (`loading`, `ready`, `failed`), retry token reset, and one `TranscriptPosition` (`synced`, `browsing`, `noting`) whose scroll anchor is derived from the active cue rather than stored separately. The player confirms the requested timestamp before the reader moves the transcript and saves the position. Embedded playback confirms through the current page’s reported time. Swiping a cue to write a note holds that plate in view without pausing or seeking playback; closing the note returns the transcript to synced playback; releasing a manual scroll snaps back to the active cue after the resume timer. A transcript line opens at its start time from search, a REED link or a Shelf note. The cue index identifies the note within the video. The saved timestamp determines playback.
- **`PlateView`.** Article paragraphs and transcript cues share the swipe gesture, note editor, mark and save action. `LibraryModel.opening` resolves the destination for both readers. A note, search hit or link takes precedence over the saved position.

## Document rendering and AI handoff

ChatGPT, Claude, Gemini, Grok and DeepSeek public shares become articles with quoted prompts and answers in source order. Each adapter extracts visible turns and provider-specific visual blocks. ChatGPT, Grok and DeepSeek use one local renderer for line, scatter, grouped and stacked bar charts. Other series with named columns become tables. Gemini pairs embedded HTML with its answer by turn. Missing Gemini and Claude widgets link to the shared conversation. Pages embed known Tailwind and pako scripts when available. Other external resources may require a connection.

`ArticleBody.blocks` splits normalized Markdown into typed blocks (heading, prose plate, standalone image, `reed-video` with local poster and inline `AVPlayerViewController`, display math, and live interactive crop). `BlockView` maps each block type once and uses `.equatable()` so scroll progress redraws only blocks whose read state changed. `MarkedMarkdown` protects inline `$...$` and display `$$...$$` LaTeX expressions, converts wide display equations into horizontally scrollable `MathBlock` views, and renders highlights, strikethroughs, and UTF-16 search spans. `LiveCropView` keys its loaded state by `(url, selector)` with a bounded FIFO height cache. A failed remote figure offers its original page. A local figure never exposes the file path as a link. Local pages without viewport metadata use the device width. In quirks mode the local body fits its content so the current frame height cannot become the measured height.

Each AI provider inherits the shared prompt until the reader edits or resets that provider. The standard explanation includes section headings, the selected paragraph and its immediate text neighbors. Custom templates receive only the title and selection. The reader saves the last selection and its context on this device. Ask About This Passage formats them with the current provider and template. Providers that accept query strings (`chatgpt`, `claude`, `grok`) append percent-encoded prompts under 1800 UTF-8 bytes and fall back to their base URL alongside clipboard copy for longer passages or non-query providers (`gemini`, `deepseek`).

## Widgets

`ContinueWidget` lives inside `App/Activity` alongside the import Live Activity and supports `.systemSmall`, `.systemMedium`, `.systemLarge`, `.systemExtraLarge`, and `.systemExtraLargePortrait`. `WidgetSnapshotBuilder` writes `widget.json` and cover thumbnails to `group.local.reed.reader` off the main actor after a two-second debounce and on background transition, skipping file writes, cover copies, and `WidgetCenter.reloadTimelines(ofKind:)` calls when the Continue item snapshot has not changed. Tapping a widget tile opens `reed://item?id=<id>&piece=<n>`. Launch, background and edit updates share a single queue. A replacement waits for any in-flight write and cancels pending publication.

## Mac companion server and Python pipeline

The companion takes job membership from the complete GET /jobs response, including an empty list. If the request fails, a complete scan of the local job files can supply the list. An unreadable snapshot leaves the last list intact. A snapshot cannot overwrite a concurrent submission or an in-flight retry.

On Library and Shelf, pull-to-refresh, cloud retry and foreground activation await folder reconciliation followed by server job discovery. Folder observation schedules the local pass alone. Each channel owns one `SyncPass`. A request during a pass replaces the queued operation, all callers wait until the queue drains, and cancelling the debounce timer cannot interrupt an active write.

The [card lifecycle](notes/viz/system.md) starts with a shared link or original. The initiating REED client sends its journal device ID in X-REED-Device. The server scopes discovery and deduplication by device and submission channel. Only companion submissions publish directly to the shared folder. The app retrieves its archive, saves it and then requests cleanup. Job history cannot create a material. Explicit deletion cancels the transfer, while absence alone defers attachment. The live job list omits failed file attempts when a newer archive has the same file ID and a readable article.

`App/REEDServer` compiles to `REED Server.app` (`./App/REEDServer/build-app.sh`) with a pure SwiftUI core (`REEDServerCore`) managing server and Tailscale Funnel lifecycle via `server/reed-server.sh`, health polling with stale-response dropping, URL and file submission, job status polling with targeted retry, and address or Bearer token copying.

The companion reads the queue once per poll. Only the latest request can replace the list, provided no local job changed during the read. Counts and rows include every active job and the list retains all unresolved failures. Only successful history is limited to 20 entries.

The Python backend under `server/` enforces a strict 4-layer AST dependency DAG (`test_architecture.py`), `ruff` linting, and `pyright` type checking:

1. **Layer 1 (`net/`).** `errors.py`, `retry.py` (single retry abstraction), `http.py` (sole `httpx` owner), `chrome.py` (thread-safe flat CDP session manager), and `web.py`. Chrome tracks network responses only for open tabs and evicts a broken browser on every failed tab open, including the final attempt.
2. **Layer 2 (`adapters/` and `pdf-book/`).** Source adapters (`article`, `arxiv`, `chatgpt`, `file`, `hub`, `pdf`, `substack`, `x`, `youtube`) matching `sources.SPECS` and `adapters.registry.ADAPTERS`. X keeps readable posts and streams with separate warnings for missing images and an unverified conversation. YouTube import and caption retry share one track reader. A rate limit, empty track or failed download leaves the video playable with a warning on import and fails only the caption request on retry. The script `server/pdf-book/assemble-book.py` repairs OCR-joined math commands during book assembly. arXiv sources have a 40 MB input limit, a 200 MB expansion limit and an 8 MB limit per file. Duplicate paths fail extraction. The draft PDF assembly reports crop counts in its validation file. The server reuses page OCR for the same PDF and corrections for the same candidates and crop bytes. Each export starts in an empty directory. A successful archive write releases the OCR cache.
3. **Layer 3 (`importer.py`, `narration.py`, `jobs.py`, `package.py`, `markdown.py`, `publisher.py`).** `narration.py` prepares clean spoken prose from article blocks, lazily loads Apple Silicon `mlx-audio` (`Qwen3-TTS-12Hz-1.7B-Base-bf16`, override via `REED_TTS_MODEL`) behind `NarratorPort`, concatenates WAV segments with inter-block pauses, and writes `audio.wav` plus `timeline.json`. `jobs.py` persists job state atomically and restores completed or interrupted jobs across restarts.
4. **Layer 4 (`service.py`).** FastAPI HTTP boundary with Bearer token authentication, lifespan startup restore, `/health`, `/jobs`, `/jobs/captions`, `/files`, `/videos`, `/jobs/{id}`, `/jobs/{id}/package`, `/jobs/{id}/file`, `/narration/status`, `/narration`, `/narration/{id}/audio`, and `/narration/{id}/timeline`.

## Invariants

- Data stores mutate only through `LibrarySnapshot.applying` and `ReadingProgress.applying`; views and coordinators never write store fields directly.
- Per-article state and collections drive reconciliation. The passive audit reads changed journal files and replaces the local contradiction report only when its contents change.
- Derived projections (Continue, Unsorted, Collections, Sources, Authors, Shelf groups, Archive order, selection plans) live in `REEDCore` selectors rather than view bodies, and views never scan `snapshot.articles` directly.
- Every network call uses `ServerPort` over `ServerConnection`; every cover and article image decode routes through `ImageFiles` with bounded single-flight concurrency.
- Every async completion (server check, article open, narration generation, video seek, job update, server refresh) is fenced by a request ID or job ID so stale responses are dropped.
- Every user-visible error passes through `UserFacingIssue` with a concise plain-language summary, optional targeted retry, and a copyable developer report.
- Reader options across all reader surfaces share `ReaderAppearanceControls` inside a native `Menu`, and the entire app uses `Tokens.accent` (red) rather than system `Color.accentColor`.
