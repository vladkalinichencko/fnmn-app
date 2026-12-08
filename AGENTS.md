# AGENTS.md (REED)

Rules for agents working in this repository.

- Project state: [notes/state/reed.md](notes/state/reed.md)
- Work queue: [notes/tasks.md](notes/tasks.md)
- Apple performance patterns compared with our code: [notes/state/performance.md](notes/state/performance.md)
- Task execution rules for structure and interfaces: [notes/plan.md](notes/plan.md). Use `architect` before changing structure and `coding` when implementing.

## Skills to load first

Before changing code, read these skills in full; they are not in the harness's skill catalog, so open the files:

- `~/.agents/skills/coding/software-developer/SKILL.md` — the working loop: smallest running step, every decision explained, verification before a checkpoint.
- `~/.agents/skills/coding/coding/SKILL.md` — the form of the code: one source of truth, ports at the boundary, tests at the seam, the code-shape rules.
- `~/.agents/skills/coding/design/architect/SKILL.md` — before a structural change: the call, the input, the result, the owner, and the variants.

If a skill and this file disagree, this file wins for this repository, and the PR says where they disagreed.

## Guard rule

Fixing a performance or correctness defect is not enough. **The same PR must add a check that keeps the defect from coming back, at the strongest level that can observe the whole class of the defect, not the line where it happened.** A fix without a guard is incomplete. These rules govern every new test, lint rule or check you add, whether it guards a bug, a regression found in review, or a rule the owner asked for.

Choose the level by what the check can see:

1. **Type or ownership** — when the bug was a state that should not exist, change the shape so it cannot be constructed (one enum instead of a flag that can disagree with a value). No check to add; the compiler is the guard.
2. **Unit test** (`App/REEDTests`, `Tests/REEDCoreTests`) — behavior of one class or function, including its errors and the order of its calls.
3. **Source test** (`ArchitectureGuardTests`, `ServerLinkGuardTests`, `HotPathGuardTests`) — an invariant across files or the whole app. It reads every file, not only the diff, so it also sees code that was already there.
4. **Lint rule** (`.swiftlint.yml`) — a call or a name in the source; runs before the build and in the editor.
5. **Diff check** (`scripts/guards.py`, `diff_violations`) — how new code is written: style, comments, language. It only sees added lines, so **it may never be the only guard for a behavior or an interaction**; the interaction is exactly what it cannot see.
6. **CI job** — build, toolchain, runner.

Then:

- **Prove the guard fails without the fix.** Revert the fix or plant the violation, watch the check fail, restore. The PR says which check was proven and how.
- **Generalize one step above the bug.** Do not guard the exact line or value that broke; guard the form that allowed it. "A view read a lazy value before it was loaded" becomes "every file that reads the value must trigger the load", not "this view calls this method".
- **One rule, one home.** If a rule is already guarded, extend that guard; do not add a second copy. A test and a lint rule may enforce the same rule only when one is the declared source of truth and the other a documented backstop.
- **Register it.** Add a row below with the level and how the guard was proven.

### One step above is a domain, not a neighbour

A check that names the value that broke is a second copy of the bug. Move up to the domain the value came from, and let the domain's size do the work.

- **Wrong:** a source check that greps `record(.saved` because one menu forgot to record a save. It knows that menu and nothing else, so the next menu that saves silently passes.
- **Right:** the finite parameter is exercised end to end. `DigestEngagement.Kind` is `CaseIterable`; one test sends every case through `DigestModel.record` and reads the journal back, and asserts one line per `Kind.allCases.count`. A new case fails until the writer handles it, and the test names no case.
- **Wrong:** a test that one view calls one method, or a grep for that method in that view. The interaction is exactly what a source read cannot see; the next view repeats the mistake.
- **Right:** one writer. The save is a value that carries its engagement (`PostAction.saved(engagement)`), and the only writer consumes it, so a save without a journal line does not typecheck. When one writer is not reachable yet, the next best check is the user path (a UI test on the button), never a diff check.

The question for every check: which values can reach this line, where do they come from, and does the check fail when a new one appears? "The function is called somewhere" is not coverage; a function with a finite parameter is covered only when every value of that parameter has gone through it.

## Code shape

- One implementation per query. Do not add a second overload that exists only to accept a cached list (for example `among:` with a fallback to the collecting path). Make the cache once, and let the query read it.
- Every block body is written on separate lines: function and computed-property bodies, initializers, `if`, `else`, `guard … else`, `for`, `while`, `switch` cases, and nested functions. Closures passed as arguments (`sorted { $0 < $1 }`, `map { … }`) may stay on one line when they are a single expression.
- Write one `let`/`var` declaration per line (never comma-chained `let a = 1, b = 2`), format signatures and calls with more than 2–3 parameters vertically, separate logical phases and functions with blank lines, and give local/private variables self-describing domain names that read clearly out of file context.
- Keep an expanded `if`/`else` expanded. Do not condense it back during a formatting pass.
- Write no comments in the code, neither `///` nor `//`. A name or a shape that needs a sentence beside it is the thing to change. `guards.py` refuses a comment on an added line.
- Do not reformat lines or files the change does not need to touch.

## Growing the code that is already there

A feature lands in the shape that already owns the thing: the enum gets a case, the case gets the value, the reducer gets an action. A second type beside the old one is the last resort, and it needs a sentence saying why the old shape could not hold the new fact.

**A case carries the fact that belongs with it.** `phase` and `itemID` as two fields of an import job can disagree: a failed job takes a card, and `finished` closes a failed job. The place belongs inside `Phase` — `preparing(ImportStep, on: Place)`, `failed(String, on: Place)` — with `itemID` read over it. The reducer, the tile and the tests use the same two words, `tile` and `card`.

**A view field moves into the case that already names it.** The collection-name draft was `@State albumName` in the view, beside `LibraryDialog`. The dialog already had `namingAlbum` and `renamingAlbum`, so the draft joined both cases and typing became one more case of the existing `DialogAction` (`typeAlbumName`). The text field now binds to the dialog, and no view remembers to clear anything.

**A boolean becomes a read of the state it described.** `SpeedPlayer.isPlaying` was a stored flag beside a clock task, and the clock could outlive the flag. The player already had one mode of operation, so `isPlaying` became `mode == .playing`, and `enter` — the only writer of `mode` — starts and cancels the clock. The view still reads `isPlaying`; the truth moved into the mode.

**The rule joins the rules that already live together.** "How far is this material read" was answered in four places. The answer belongs beside `isPieceRead`, `readShare` and `openingPiece`, so `ReadingProgress.status(of:)` and `ItemStatus` went there, and Continue, the tile menu and the continue deep link read it. A shared value in `REEDCore` is right when both sides ask the same question; it is wrong when it only saves a line.

**A new small value is right when two screens answer identically.** Two web views each kept a hand-rolled "which page is loaded" latch, so a late message from a replaced page wrote the new page's phase. One `WebGeneration` in the core carries the page's number into the page and back with every message, and the coordinator accepts only the current one. The figure's script and the player's page now report the same kind of number.

**A screen that already does the job is a shape to fill, not a screen to copy.** Digest settings first landed as a second settings `Form` beside `SettingsScreen`, then as its sections inside the library sheet — two wrong answers to "the same settings UI". The sheet, its detents and its toolbar are one code path in `LibraryDialogsModifier`; what differs is data. `LibraryDialog.settings` carries a `SettingsPane`, both toolbar buttons send `.openSettings(pane)`, and `SettingsScreen(pane:)` switches only the `Form` content — the library pane shows the server and the folder, the digest pane shows build times, networks and sources, and appearance stays out because its own toolbar menus invoke it. Before writing a view, find the view that already does the job and name the input it is missing; the answer is a parameter on the existing type, not a sibling type beside it.

What follows from those examples, one line each:

- The name says the rule, so no comment does: `ItemStatus.isStarted`, `Input.place`, `VideoSource.coming`.
- One writer per value: `enter` for the mode and the clock, `send` for a state, `apply` for the library.
- Derive, never store: `itemID` from the phase, the video source from the disk, the continue route from the snapshot at the moment it opens.
- No wrapper that renames one call, no method that ignores `self`, no property that only a test reads. `CloudFolder.isOnDevice` became `isLocal` made internal, `PendingRoute.arriving()` became an assignment, `SpeedPlayer.hasClock` became two tests that watch the words stand still and move on.
- Effects start and stop with a transition, never beside it.

The same work also produced the wrong versions first. They are here because each one looks reasonable while it is being written:

- **Wrong:** a function that renames one call — `CloudFolder.isOnDevice(_:)` wrapping `isLocal(_:)`. **Right:** `isLocal` made internal, and the view calls it.
- **Wrong:** a method that ignores `self` — `PendingRoute.arriving()` always returning `.continueReading`. **Right:** the assignment `pending = .continueReading` at the one place that decides it.
- **Wrong:** a property only the tests read, so a private detail becomes part of the type — `SpeedPlayer.hasClock`. **Right:** two tests that watch the effect: a pause leaves the words standing, playing moves them on.
- **Wrong:** the fact kept beside the state — `itemID` on the job, the draft in the view, `holding` next to `touchStart`. **Right:** the fact inside the case, read back through a computed property.
- **Wrong:** a machine naming a state no screen shows. **Right:** the states are the words of the screen, and every one of them draws something.
- **Wrong:** a comment that explains the name. **Right:** a better name; `guards.py` refuses the comment.

**Sometimes the new type is the right answer, and that is the owner's call.** A new port earns its place when it names an external channel the code cannot reach otherwise: `ImportActivityTask` exists because a `BGTask` cannot be built in a test, and the rule about completing it has to be pinned. A shared value earns its place when two screens must answer the same question the same way: `WebGeneration`, `TextFold`, `PackagePath`. It does not earn its place with one caller, one call site, or a parameter that carries no decision. When the honest answer is a new type, bring it to the owner before building it, and the PR says which sentence the type answers.

## Machines nobody named

Most screen state is already a machine; the fields just do not say so. The signs:

- Two fields must agree: `phase` with `itemID`, `dialog` with `albumName`, `holding` with `touchStart`, `holdTimer` and `playedBeforeHold`.
- One flag means two things: `.opening` was both "the first open, column hidden" and "a later jump, column visible".
- A view's `onChange` or `onAppear` writes state a reducer should own: a draft cleared on cancel and on create but not on dismiss.
- A stop, a wait or a failure lives in the content rather than in a state: `token.isStop` was the only trace of "waiting for Continue", so a pause could rewrite it.

Then:

1. **Name the states in the product's words** — the ones the screen shows: `loading`, `paused`, `playing`, `stopped`, `ended`; `tile`, `card`; `requested`, `running`, `ended`. A state with no screen is not a state of this machine.
2. **Put identity inside the state.** `Phase` carries the place, `WebGeneration` the page's number, `ImportActivity.State.ended(id:success:)` the request it outlived. An identifier beside the state is the defect that keeps coming back.
3. **One writer, effects at the edge.** `enter` starts and cancels the clock; `send` is the only way in; the view reads and sends. An effect that can exist in a state that does not name it is the bug: a paused player with a live clock, a background task nobody bound.
4. **The view switches once, on the value.** `switch library.phase`, `switch source`, `case let .preparing(step, _)`. Computed booleans (`isPlaying`, `isHolding`, `isRead`) are reads for the view, not a second state.
5. **Data that is not state stays out.** `frame`, `furthest` and the saved note text stay plain fields; the machine answers what the screen may do next, not where the tokens are.
6. **Guard the transition table.** A unit test drives the reducer with the illegal combination planted: a failed job given a card, a stop rewritten by `pause()`, a typed note replaced by a synced one, a seek on a failed page, a request adopted after its end completed as success. Prove every one by restoring the old behavior and watching the test fail.

Before, four fields for one gesture:

```swift
@State private var holding = false
@State private var touchStart: Date?
@State private var holdTimer: Task<Void, Never>?
@State private var playedBeforeHold = false
```

After, one value whose transitions say what the view must do:

```swift
struct Press: Equatable {
    enum Phase: Equatable { case idle, down, holding }

    mutating func land()
    mutating func hold(playing: Bool) -> Bool
    mutating func lift() -> Bool
}
```

The view reads `press.isHolding`, calls `press.hold(playing: player.isPlaying)` from the timer, and `press.lift()` decides whether the words run on. A finger that lifted before the timer leaves nothing behind, which the four fields could not promise.

Before, three statics that could disagree (`step`, `backgroundID`, `background`) with a late adoption that completed `background` as success; after, one `ImportActivity.State` — `idle`, `requested`, `running`, `ended` — behind `send`, with the system task behind `ImportActivityTask` so a test binds a fake one and pins the status a late adoption gets.

Not every cluster earns this. The plate's `side` beside the reducer is a gesture leading the state by one animation, on purpose; the file-format migration runs once and its states are the shapes on disk; layout values (`drag`, `stageHeight`, `noteHeight`) only move a view. Naming those would add a type that lives for one frame or one launch.

## Across the boundary

The server and the app model different things. To the server a page is `claude`, `chatgpt`, `substack` or a plain site, because each is parsed differently; to the app it is one article with a title and a text. Do not unify those classifications, their tables or their parsers across the process boundary, and do not share a host table between Swift and Python. The two sides agree on the wire format — `package.json`, the delivery archive, the file names — and on nothing else. A rule that exists only to keep two different models in step is a third model.

## Hot paths: how to keep them fast

- `LibraryQueries` (`Sources/REEDCore/LibraryQueries.swift`) is the read side of the library. Building it walks and sorts the whole catalog, so only `LibraryModel` builds it, once per catalog change, in `refreshQueries()`.
- Screens read `library.queries`: `library.queries.items(matching:)`, `library.queries.albumSummaries`, `library.queries.groups(...)`, and so on. Every query is a filter or a sort over the stored arrays, not a rebuild.
- Do not write `LibraryQueries(` in `App/REED` outside `LibraryModel.swift`.
- `SearchIndex` (`Sources/REEDCore/SearchIndex.swift`) is the full-text read side. Building it folds every search body, so only `LibraryModel` builds it, once per launch and after each reindex, off the main thread; screens call `library.search(_:)`, which awaits it.

## Server architecture

The live Python server under `server/` follows a strict top-down dependency hierarchy enforced by `server/tests/test_architecture.py`, `ruff` (`pyproject.toml`), and `pyright`:

```text
Layer 4  service.py          FastAPI routes, bearer auth, lifespan (never on_event)
           |
Layer 3  jobs.py             Job state machine, durable store under ~/Library/Application Support/REED/jobs, worker pool
         importer.py         URL/file dispatch -> adapter -> Delivery
           |
Layer 2  adapters/           One module per source/platform: read(url, web, report) -> Document | Video
         sources.py          Declarative SPECS table and URL classifier
         markdown.py         Markdown normalization
         publisher.py        Publisher resolution
         package.py          Delivery + USTAR tar wire contract
           |
Layer 1  net/errors.py       Typed FetchError hierarchy (DnsError, NetworkError, HttpStatusError, SizeLimitError, BrowserError)
         net/http.py         Bounded httpx client; the only module in the live server or digest that imports httpx
         net/chrome.py       Thread-safe CDP client and single-owner Chrome lifecycle; the only module that imports websocket
         net/web.py          The one Web port (pure HTTP page, explicit rendered, profile browser)
```

Rules for server changes:

- **One place per platform.** `sources.SPECS` declares every known source's hosts and suffixes; `adapters/registry.py` binds every importable spec to its adapter; shared platform parsing rules live in `adapters/<platform>.py` and are reused by `digest/<platform>.py` (for example `adapters/x.py` owns `HOME`, `SYNDICATION`, `fetch_tweet`, `permalink`, `expand_urls`, and `best_video_stream`).
- **No silent transport fallbacks or blind excepts.** `net/web.py` exposes pure HTTP (`page`) and explicit browser (`rendered`, `browser`) with no hidden fallback loop. Adapters own escalation explicitly and catch only typed `FetchError` / `OSError` / `ValueError`, never blind `except Exception`.
- **Thread-safe, leak-free Chrome.** Every CDP roundtrip holds the connection lock; `Browser.close()` closes the WebSocket unconditionally and terminates/kills any process it started; a dropped connection evicts its pooled session immediately regardless of refcount.
- **Restart after server edits.** `local.reed.service` runs a persistent `uvicorn` process; whenever no active jobs are running, restart it directly with `launchctl kickstart -k "gui/$(id -u)/local.reed.service"` (no need to ask first) so the live daemon picks up server edits.

## Runtime state stays out of the repo

The Xcode project references the repository root as a local package (`"path": ".."`), so Xcode watches every file in the tree. Any process that writes inside the repo — logs, caches, browser profiles, collected data — makes Xcode rebuild on every write. Runtime state lives in `~/Library/Application Support/REED/` (including `jobs/`, `Tailscale/`, and symlinked `server/digest/out` and `server/digest/profiles`); never add a new runtime directory inside the repo. Build artifacts (`.build/`, DerivedData) are fine — they are toolchain-owned and gitignored.

## Local Mac install & product choices

- **Update `/Applications/REED.app` on every push.** Whenever pushing commits, build the signed Release Mac Catalyst app (`xcodebuild -project App/REED.xcodeproj -scheme REED -destination "platform=macOS,variant=Mac Catalyst" -configuration Release build`) and install the built `REED.app` into `/Applications/REED.app` (moving the old bundle to `~/.Trash`) so the owner can test immediately on Mac.
- **Keep Liquid Glass and 2s progress debounce.** Do not remove `.glassEffect` from `Plate` / cards or `.scrollEdgeEffectStyle` as a performance shortcut, and keep `progress.json` save debounce at 2 seconds.
- **Group work by subsystem.** Batch backlog items by the code area they touch (features, performance fixes, and bugs together in one pass) rather than scattering isolated fixes across subsystems.

## Pipeline

Every change follows the same order. Each step leaves an artifact the next step and the owner can check.

| Step | What happens | Artifact |
|---|---|---|
| 1. Intake | One queue entry with the visible result and its acceptance check | `notes/tasks.md` |
| 2. Reproduce | A bug starts with a failing check; a feature starts with the acceptance check | test, source test, or measurement |
| 3. Design | Who owns the state, its shape, what contract changes; `architect` for anything structural | `APP_SPEC.md` in the same commit |
| 4. Implement | The smallest change in the existing forms | code and tests |
| 5. Guard | The strongest level above, proven to fail without the fix; generalize one step above the bug | test, lint or diff, plus the register row |
| 6. Verify | `python3 scripts/guards.py --app`; manual device checks for feel | green run |
| 7. Record | Commit story; PR with what/why/guard/proof/not-in; queue entry closed | PR and `notes/tasks.md` |

A bug never skips step 2, and a fix never skips step 5. When a step cannot be done, the PR says why in the same breath as the claim.

## Before opening a PR

Run from the repository root:

```sh
python3 scripts/guards.py --app   # diff checks, source checks, ruff, pyright, swiftlint --strict, swift test, server tests, REED app build and unit tests
```

Without `--app` the build and the app unit tests are skipped. CI runs the same command with `--app` on each pull request.

## Guard register

Each defect below is closed by the check in the last column.

| Date | Defect | Guard |
|---|---|---|
| 2026-11-02 | Russian text in the agent rules, lint config, and PR description | `guards.py`: `cyrillic` on added lines |
| 2026-11-02 | One-line block bodies in new code, against the expanded style | `guards.py`: `one-line block` on added lines |
| 2026-11-02 | Doc comments added in long blocks (43 added comment lines in one PR) | `guards.py`: `comment`, any comment on an added line |
| 2026-11-02 | A second code path for cached lists (`among:` with a fallback), and duplicate overloads | `guards.py`: `among parameter` on added lines |
| 2026-11-02 | The Add to Collection sheet, search, and every screen rebuilt the whole catalog (~10–20 ms for 1,500 materials) in a view body; frames of the sheet's slide-in and of search typing were dropped | `snapshot_catalog_selector_in_view` in `.swiftlint.yml`; `HotPathGuardTests`; `guards.py` lint self-test, which must see the rule fire on a planted `LibraryQueries(` |
| 2026-11-02 | A change removed `@ViewBuilder` and `public` and broke the app build, while the PR claimed a build that was not run | `guards.py --app`: `xcodebuild` of the REED scheme on every PR |
| 2026-11-02 | Speed check compared two timings with no frame budget | `CollectedCatalogSpeedTests`: best of ten runs under 5 ms |
| 2026-11-02 | Tests read a `LibraryQueries` built before the library changed | `LibraryTests`: queries are rebuilt after each change |
| 2026-11-02 | CI ran Swift 6.3.3 while the package needs tools 6.4 | CI runner `xcode-27` |
| 2026-11-05 | The journal sync and import were moved out of `LibraryModel` with no behavior pinned first | `JournalTests`, `LibraryTests`, `JournalSyncTests` and `LibraryImporterTests`: the disk contract and the moved classes are pinned |
| 2026-11-05 | `LibraryModel` had grown back into the owner of journal and import disk work | `ArchitectureGuardTests`: `LibraryModel` may not call journal or import disk work |
| 2026-11-05 | Reading the Keychain inside `ServerLink.init`, which runs in `REEDApp.init`, delayed the first frame | `ArchitectureGuardTests`: `ServerLink.init` has no `storage.load()`; `ServerLinkTests`: `init` does not touch the storage |
| 2026-11-05 | A view read `server.connection` before the lazy Keychain read had run, so a YouTube embed saw no server | `ServerLinkGuardTests`: a file that reads `server.connection` must call `savedConnection()` |
| 2026-11-07 | The digest tab could have brought a web view into a magazine that must draw with SwiftUI | `ArchitectureGuardTests`: a web view may appear only in `LiveCropView.swift` and `VideoReaderView.swift`, the whole app read; proven by planting an `import WebKit` in a digest card |
| 2026-11-11 | Journal events were consumed before they were applied: `merge` advanced the event clock before `try?` could drop a failed change, `JournalSync.unread` committed read offsets before the merge, and a re-imported delivery restored folder defaults over an explicit "removed from every collection" because `placements[id] == []` and `nil` looked the same | `SyncConvergenceTests`: placement before/after delivery, sticky unsorted through re-import and album deletion, link-stub handoff, album collisions, order-independent convergence; `JournalSyncTests.testAnUnreadJournalIsNotConsumedUntilItIsCommitted`; `LibrarySyncTests`: the FSM walk, a ghost placement waiting for its delivery, catalog refresh on sync, two `LibraryModel`s converging on one folder; proven by the five `SyncConvergenceTests` failures before the fix |
| 2026-11-07 | A digest could ship a post that opens nothing, or name a picture the delivery does not hold | `test_digest_build`: every post has a permalink and text or media, and every named file is in the tar; proven by skipping the media and by letting an empty post through |
| 2026-11-07 | A second build of the same posts would ship a duplicate digest, and a failed source would vanish from the magazine silently | `test_digest_build`: a rerun writes nothing, and a failed source rides in the package with its reason |
| 2026-11-07 | Engagement could be lost or raced: a detached task wrote the journal after the app already read it | `DigestModelTests`: settling writes each event to the device's journal once, and the journal decodes |
| 2026-11-07 | The server's tests never ran in CI, so server-side guards could not fail a pull request | `guards.py`: the server's whole test suite on every run; CI installs `server/requirements.txt` |
| 2026-11-08 | `digest/sources.py` shared its name with the server's root `sources.py`, so `from sources import …` inside the digest read the article link classifier and the parsers failed on an import error | `guards.py`: `source checks`, a module inside a server package may not be named like a module at the server root; self-test plants `server/digest/package.py` |
| 2026-11-08 | A commit swept the monitor's working store and a probe model into git, and a logged-in browser profile would have followed | `guards.py`: `source checks` refuses tracked files under `/out/`, `/profiles/`, `__pycache__`, `.build`, `.venv`; self-test tracks a planted `out/` file |
| 2026-11-08 | A digest of text-only posts could not be unpacked, and that one delivery then blocked every later one | `DigestTests`: a tar with only `package.json` is added; `DigestModelTests`: a text-only delivery is taken; proven by the same tar failing `moveItem` before the staging folder was created |
| 2026-11-08 | The launch sync read no index and wrote it back empty, so every post lost its read mark and every delivery was fetched again | `DigestModelTests`: a saved index and a fresh model keep `seen`/`hidden` through `sync`, and a purged cache is restored; proven by the probe that returned `seen: []` before the single `load` |
| 2026-11-08 | One unreadable delivery set the whole tab to failed and hid the deliveries that did read | `DigestModelTests`: a schema-2 tar beside a good one leaves the good magazine on screen and a `lastError` |
| 2026-11-08 | A package id or a newer schema could name a folder outside the digest or be read as an older one | `DigestTests`: empty, `.`, `..`, absolute and `\` are refused; a slash is written as a dash as before, and schema 2 is refused |
| 2026-11-08 | A hidden post left the sections but stayed in search | `DigestTests`: search takes the hidden set; `DigestModelTests`: the screen's query passes it |
| 2026-11-08 | Save to Library never wrote the `saved` engagement the training weights | `DigestModelTests`: every `Kind` case reaches the journal through `record`, and `DigestModel.save` is the one method the card calls; a second save site is a convention this test cannot see (AGENTS.md, "One step above") |
| 2026-11-08 | One picture with HTTP 403 threw out of the source and lost its whole batch | `test_digest_sources`: a Web that raises `HTTPStatusError` leaves the picture out and keeps the post; proven by the exception escaping `save_photo` before the `httpx.HTTPError` catch |
| 2026-11-08 | One post with neither text nor media stopped every later build | `test_digest_build`: the post is skipped with a reason, the next build runs, and a video without a poster is skipped; proven by two builds on one text-less post raising twice |
| 2026-11-08 | The build test read the machine's live subscriptions | `test_digest_build`: the build reads `--subscriptions` from a temporary file |
| 2026-11-08 | The login window launched Chrome with Playwright's `--no-sandbox`, and X's onboarding hung on the automation protocol | The login opens a plain Chrome process on the profile; `guards.py`: `browser sandbox` covers the headless reader that still uses Playwright; self-test plants a launch without `chromium_sandbox=True` |
| 2026-11-08 | The launchd builder set `Hour` without `Minute`, so it fired every minute of that hour | `guards.py`: `digest schedule` wants a `Minute` beside every `StartCalendarInterval` `Hour`, and the hours to come from `digest.build.BUILD_HOURS`; self-test plants an `Hour` alone and a script with fixed hours |
| 2026-11-08 | CI never reached the tests: the install step ran on the runner's Python 3.9, and `playwright`, `PyMuPDF`, `yt-dlp` and `yt-dlp-ejs` need 3.10 | CI job: `actions/setup-python` 3.12 before the install, the same version the `.venv` and the server tests are written against |
| 2026-11-08 | The library and the digest each had a file-name rule, and they disagreed on `a..b.jpg` | `PackagePathTests`: `..` and `.` refused, `a..b.jpg` kept; proven by the test failing before `PackagePath` existed, when the library refused that name |
| 2026-11-08 | The pdf-book tests passed locally and failed in CI: `ocr_jobs` imported `tqdm` when the module loaded, and the CI Python does not install it | `test_ocr_jobs` imports the module and runs the empty pass without the model's packages; `tqdm` is imported only when there are jobs |
| 2026-11-08 | Random bytes, names and sizes reached the digest reader | `DigestChaosTests` and `FuzzTests`: random tars, traversal names, a 200 KB file, a real package from the Mac, random image bytes and captions |
| 2026-11-08 | A source post without a time was stamped with `now`, so the magazine sorted it as the newest | `test_digest_sources`: a Telegram message and an Instagram page without a time are skipped; the source carries the count as its note |
| 2026-11-08 | A classifier that would not load looked exactly like a digest without one | `DigestModelTests.testABrokenClassifierIsReported`: a missing and a broken model both return an error, and the tab shows it |
| 2026-11-08 | A picture the store no longer held failed the whole build | `test_digest_build`: a missing picture is dropped and the text stays; a post left with nothing is skipped with `missing media` |
| 2026-11-08 | One folder of posts trained a one-class model, which labels every post with that folder | `test_digest_build.test_one_folder_is_not_enough_to_train`: twenty posts in one folder write no model |
| 2026-11-08 | The `_tweet` test handed a fake Web and never looked at the request | `test_digest_sources.test_the_syndication_request_names_the_status`: the URL names the status and the syndication endpoint |
| 2026-11-08 | `seen` and `hidden` were a second copy of the index, so a save could write the older one | The compiler is the guard: both read from `index`, so a copy cannot exist. `DigestModelTests.testRecordingAMarkNotifiesTheReader` proves a mark reaches an observer |
| 2026-11-08 | A refused picture had no state of its own, so the card lost the fact that a picture was expected | `test_digest_sources.PictureTests` asserts `media_errors`; `test_digest_build` keeps a post whose only media failed as a card, and `PostCard` draws the placeholder |
| 2026-11-08 | Media downloads used the article user agent instead of the logged-in page | `test_digest_sources.test_a_media_download_uses_the_page_context`: the page context serves the picture while the article Web refuses it |
| 2026-11-08 | A failed picture could only be recovered by waiting for a new digest | `test_digest_refresh` and `DigestModelTests.testARefreshBringsOnePicture`: one post is fetched again and its files land in the digest folder |
| 2026-11-08 | The library and the digest each listed, downloaded and imported deliveries in their own loop, so a fix in one missed the other | `DeliverySync`: one loop with `LibraryDeliveries` and `DigestDeliveries`; `LibraryImporterTests` and `DigestModelTests` exercise both adapters |
| 2026-11-08 | An import job could be given a card after it failed, and finishing closed a failed job | `ImportJobTests`: `Phase` carries the place, so the card lives in the state; proven by letting `placed` rewrite the phase, which attached a card to a failed job |
| 2026-11-08 | The name field lived in the view beside the dialog that owned the alert | `LibraryDialogsTests`: the draft travels in `LibraryDialog`; proven by building a fresh new-album dialog on each keystroke, which lost a rename |
| 2026-11-08 | A failed server check could not say whether the address and token were stored | `ConnectionCheckTests`: one transition maps a failed save and a failed check to the saved flag; proven by reporting a failed save as saved |
| 2026-11-08 | A deep link that arrived before the library could open it was a one-shot Bool on the view | `PendingRouteTests`: the route waits on `WindowNavigation` and opens once; proven by consuming it while the folder is still missing |
| 2026-11-08 | A background import request adopted after its end was completed as success | `ImportActivityTests`: one activity state over an `ImportActivityTask` port; proven by completing a late adoption as success |
| 2026-11-08 | A web page the app had replaced could write the new page's phase and take its resume | `WebGenerationTests`, `WebPageIdentityTests`: every page reports its generation and only the current one is heard; proven by accepting every number and by dropping it from the height message |
| 2026-11-08 | “Read” meant four things, so Continue hid a marked-read material while the continue deep link opened it | `ItemStatus` and `LibraryTests`: both Continue paths read one status; proven by removing the status check from `continuedID` |
| 2026-11-08 | A paused speed reader kept a clock, a stop was content rather than state, and a lifted finger left its state behind | `SpeedPlayerTests`, `PressTests`: one playback mode owns the clock and one press value owns the gesture; proven by letting `pause()` rewrite a stopped player |
| 2026-11-08 | A note synced from another device replaced the draft the person was typing | `NoteEditTests`: an open changed draft wins; proven by taking every arriving note into the draft |
| 2026-11-08 | A video played a file whose bytes the system had let go, and a seek outlived the page it was asked of | `VideoSourceTests`, `VideoStateTests`: the source is read from the disk and a failed page drops its seek; proven by keeping the seek on `.embed(.failed)` and on `.left` |
| 2026-11-08 | Comments narrated the state machines, the reader column and the post parts: prose beside names that already said it | `guards.py`: `comment` on added lines, proven by planting a `//` in `LoadState.swift` and watching the diff check fail |
| 2026-11-09 | The search of a material could count matches in the Markdown and mark them in the text on screen, so the count and the yellow runs would disagree; a late reply of an older query could take the place of the new one | `ReadingSearchTests` and `TextSpanTests`: matches are found in the text the reader sees and turn into whole characters; `ReaderStateTests.testAFindThatArrivesAfterAnotherQueryIsDropped` takes a reply only for the query on screen, proven by removing that check |
| 2026-11-09 | Speed reading ran from the last word of a paragraph straight into the next one, so the plate the words belonged to was never seen whole; a second launch of the app rewrote the speed the person had chosen for a book | `SpeedTextTests.theLastFrameOfABlockEndsIt` and `SpeedPlayerTests.testAPlateShownWholeStandsBetweenParagraphs` prove the plate stands between paragraphs, by returning no block from `endedBlock`; `SpeedProfileTests.testASecondLaunchLeavesTheProfilesAsTheyAre` proves the move to two profiles happens once, by removing its flag |
| 2026-11-09 | A search across the library that looked in the Markdown would match words nobody sees and point at a block the reader never opens; a result without a range would mark the wrong words in its excerpt | `SearchTests.theBodyKeepsEveryParagraphAtTheBlockTheReaderOpens` builds the index with the same `ArticleBody.blocks` the reader opens; `anExcerptKeepsTheMatchInsideItsWindow` keeps the match inside the window and outside it the window crashes, proven by dropping the shift |
| 2026-11-09 | A colon and a dash paused like a comma, and every pause kind was one slider, so a reader could not slow down at a full stop without slowing down at every number too | `SpeedTextTests.aColonPausesLongerThanACommaAndShorterThanAFullStop` and `eachPauseSettingHoldsBackOnlyItsOwnKind` walk `SpeedPauseKind.allCases`, proven by the same tests failing before `SpeedPause.clause` existed |
| 2026-11-09 | The words a moving highlight marks could come from a rule of their own and slide off the text the reader sees; the mode could keep its clock after it was stopped | `WordSpansTests.theWordsAreTheOnesSpeedReadingShows` compares every word with `SpeedText`, proven by letting stray marks through; `ReaderStateTests.testSpotStartsAtThePlaceMovesAndStops` owns start, pause, move and stop |
| 2026-11-09 | A reading mode could end without leaving a line, and a return to an earlier sentence could go uncounted, so two modes could never be compared | `ReadingModeTests.aReadingModeEventIsWrittenAndReadBack` and `SpeedPlayerTests.testTheSummaryCountsShownWordsAndReturns`, proven by dropping the count of a return |
| 2026-11-09 | A widget could show a list of its own making, drift from Continue, and open a material at the wrong place; a resume after a cold start could lose the route | `WidgetSnapshotTests` keep the half-day spare and the deep link with its plate, and the snapshot round-trips through the app group; `LibraryModelTests` and `ReaderStateTests` hold the same values the screens read; proven by dropping the plate from the link |
| 2026-11-09 | A widget's layout could drift from the size it stands in, showing one item in medium or five in large, and a list where the holder asked for a grid | `WidgetLayoutTests` pin the count and the columns of every family, proven by changing large from three to four |
| 2026-11-10 | A material added before the search index existed was findable by title but not by words from its text until it was opened; an interrupted first-open indexing never resumed | `LibraryModel.reindexSearch` runs at every sync and fills only the missing bodies, resumable by construction; `LibraryModelTests.testAReindexGivesAnOldMaterialItsSearchBodyBack` proves a de-indexed material is found by a body word after the pass, by emptying the pass and watching the material stay unfindable |
| 2026-11-10 | An X link imported a stub through oEmbed, lost photos, quotes and threads, and a post that is only an article card imported as a body of one link | `test_adapters.py` X cases run the syndication payloads saved as fixtures: text with t.co links expanded, the photo in `files` and the Markdown, the quoted post a section, a reply link lifting the thread above it into sections, a video post a `Video`, an article card refused; `test_youtube.py` proves `download` hands any address to yt-dlp, not only named YouTube ids; proven against the live posts of 10 Nov 2026 |
| 2026-11-10 | The server's dynamic-page reads ran in headless Chrome, which X and Instagram refuse, so threads lost their continuation below the linked post and X articles refused outright | `server/reader.py` — one real Chrome per profile over flat CDP: `navigator.webdriver` stays false, the window parks itself off the screen through CDP bounds, the browser starts hidden per job and closes after (a login's browser it attached to keeps running). `web._rendered` and `digest/reading.py` read through it; `adapters/x.py` reads the thread's continuation from the conversation DOM and the article body from the article view, the syndication payload the explicit fallback without a reader. Proven live: the owner's thread imports with sections through [10/10], the article card post imports the whole article; `browser sandbox` guard pins reader.py's flags (no `--no-sandbox`, stealth flag, random debug port), self-test plants a sandbox-less launch and a fixed port || 2026-11-11 | The library search ran on the main actor: it folded every paragraph of every material per keystroke, and two letters froze the app on the loading screen | `SearchIndexTests`: the computation lives in the non-isolated `SearchIndex`, pinned off the main thread by `theComputationRunsOffTheMainThread` and under the frame budget by `hitsOverCollectedBodiesFitTheFrameBudget`; proven by planting `@MainActor` on `hits` and watching the test fail |
| 2026-11-11 | A linked image (`[![alt](img)](href)`) survived the one-pass Markdown strip as raw `![alt](href)` in the tile's description and in server titles | `aLinkedImageLeavesNoMarkupInTheExcerpt` and `test_title_keeps_a_linked_images_alt_text_only` (two passes: images, then links); proven by reverting both passes and watching both tests fail |
| 2026-11-11 | A link that stayed a link was titled by its address (`chatgpt.com/c/…`) | `test_a_link_the_page_still_names_arrives_with_the_pages_title`: the fallback names the link after the page's own title; proven by reverting the `article.title` call and watching the test fail |
| 2026-11-11 | A Chrome DNS-failure page and a soft-404 imported as articles titled with the domain or "404 Not Found" | `test_web.RenderedTests` (a `main-frame-error` page raises like a network error) and `test_an_error_page_is_refused_not_packaged` (an error title with a short body is not packaged); proven by reverting each check and watching the tests fail |
| 2026-11-11 | Every comment stayed in the sources because the diff check only reads a change's added lines | `guards.py`: `comments_in_sources` reads every tracked Swift and Python file (multiline strings and shebangs excepted), self-test plants a comment beside a string that must not read as one |
| 2026-11-11 | The whole library search waited for the whole computation before showing a hit | `SearchIndex.hits` yields each material's hits as they are found and the search screen appends them, with a spinner under the list until the final sorted result; `hitsStreamAsTheyAreFound` proves the first yield carries the material hits |
| 2026-11-11 | A stalled iCloud download alerted on every sync and journals were silently skipped when evicted, so Continue and Unsorted drifted between devices and the alert could not say what it waited for | `DeliverySync` counts pending downloads apart from failures and the sync stays silent about them; `unreadJournalEvents` downloads a journal before reading it; `CloudFolderError.notDownloaded` takes the item's name and counts one file as one file; proven by `anEvictedFileErrorCountsItsFilesAndNamesTheOneItKnows` and `aCatalogThatIsNotOnTheDeviceYetSaysItIsSyncing` |
| 2026-11-11 | Pending iCloud deliveries were anonymous counts, so a pass could not show which archives still needed a later import | `LibraryImporterTests.testAPendingDeliveryIsNamedAndReadByTheNextSync` names the pending URL and imports it on the next pass; proven by removing `pending.append(archive)`, which failed the exact-URL assertion |
| 2026-11-12 | An X video post imported as a video card the reader could not play: the package carried no playable address, the player asked only for a YouTube id, and the failure label sat under the player | `VideoPlaybackTests` pin the three answers — embed, direct stream, unavailable; `test_adapters.py.test_a_video_post_becomes_a_video` pins the syndication stream in the video block's `mediaURL`; proven by the `mediaURL` assertion failing while the package wrote `None` |
| 2026-11-12 | A status link that was only an article card imported the article instead of the post, and a material the batch prepare failed on left no trace in the library | `test_adapters.py.test_a_post_that_links_an_article_stays_a_post` pins the post rendering with the article link inside; `test_prepare.py.test_a_failed_fetch_leaves_a_link_delivery` pins the link delivery a failed fetch leaves and `test_a_failed_refetch_keeps_the_delivery_and_writes_no_link` pins the prepared delivery it must not shadow; both proven by removing the writes and watching the assertions fail |
| 2026-11-12 | An X status with a video became a bare video material, so the thread it belonged to never imported | `test_adapters.py.test_a_video_post_stays_a_post_with_the_video_linked` pins the post kind and the stream link inside the body; proven by the old `_video` branch, which returned `kind: "video"` |
| 2026-11-12 | A link tile replaced by its article kept its delivery archive in iCloud forever — dead tars accumulated with no way to tell live from shadowed | `CloudLibraryTests.anArticleDeliveryRemovesTheArchiveOfTheLinkItReplaces` pins that importing the article removes the link's archive while keeping its own; proven by the archive-exists assertion failing before the sweep in `addCloudDelivery` |
| 2026-11-13 | Journals that iCloud still held as `.jsonl.icloud` placeholders were invisible to sync: `unreadJournalEvents` filtered a raw directory listing by `pathExtension == "jsonl"`, so foreign journals were never downloaded or read and deletions, placements and reading progress never reached a fresh device | `JournalTests.aJournalStillInICloudIsAwaitedInsteadOfSkipped` renames a written journal to its placeholder form and requires it in `waiting`; proven by the empty `waiting` before `unreadJournalEvents` enumerated through `CloudFolder.files` |
| 2026-11-13 | A device never read its own journal, so once local progress lost an own event's effect the event was unrecoverable: the iPad showed the book it had itself marked read as a second Continue item while the phone showed one | `JournalSyncTests.testOwnJournalIsReadBackWhenSyncKnowledgeIsLost` flushes an own event, drops the knowledge, and requires the journal to rebuild it; proven by the test failing while `pendingRead` passed `except: device` |
| 2026-11-14 | An X reply shipped the syndication preview instead of the note body, its parent was never collected, and a context tap left the app for x.com when the parent was not in the digest | `XChainTests` pin the ancestor chain persisted as posts, the gone parent, the five-level limit and the note body off the permalink page; `DigestModelTests.testAContextOnlyPostIsFoundForItsThread` finds a context-only parent; `ArchitectureGuardTests.testAContextTapStaysInsideTheApp` reads `ContextTap` and refuses `openURL(`, proven by planting the external fallback and watching it fail |
| 2026-11-14 | Instagram `_post` opened the bare `/p/` URL, which the logged-in browser answers with a rate-limit error page, so every post read as having no time and the sources reported zero posts | `InstagramTests.test_a_post_page_is_opened_under_its_author` records the URL the collector opens and requires `/{handle}/{kind}/{code}/`; proven by restoring the bare `/p/` URL and watching it fail |
| 2026-11-15 | Telegram "new" meant "not yet in the digest store", so a fully-read channel kept feeding posts the account had already read in Telegram | `TelegramUnreadTests`: `collect` reads the account's `unreadCount` once per run through `tg chats`, keeps only the newest unread tail by message id, and drops ids the store already holds — new means unread in Telegram and absent from the digest; a zero count ships nothing and an unknown channel falls back to recency; proven by making `_unread_tail` return every post and watching the boundary tests fail |
| 2026-11-23 | A container of materials or collections could offer only the tile grid, with no way to read the same content as a list | `ArchitectureGuardTests.testLibraryContainersOfferTheListLayout`: every file that lays out `ItemGrid`/`ArrangedItems`/`AlbumTile`/`PreparingTile` must reference `ItemLayout` and `LayoutPicker`; proven by the test failing on all four container files before the list views existed |
| 2026-11-23 | A delivery import published its staged snapshot only at the end, so a long or interrupted import of ~2,000 archives left the library empty and lost its progress, and a sync ending `.waiting(n)` let the Shelf claim "Nothing on the shelf" while files were still in iCloud | `LibraryImporterTests.testTheStagedImportIsPublishedBeforeItFinishes` and `testAnInterruptedImportResumesAtTheLastCheckpoint` pin the checkpoint publishes and the resume at the last checkpoint; `ShelfScreenTests.testTheShelfSaysItWaitsForICloudInsteadOfClaimingItIsEmpty` pins the waiting phase; proven by removing the per-import publish (publishes `[0, 5]`, all five archives re-read) and the waiting branch (`.empty` instead of `.waiting(3)`) |
| 2026-11-23 | A container of materials offered the card's menu only per item, with no way to act on a set | `ArchitectureGuardTests.testMaterialContainersOfferSelection`: every file laying out `ItemGrid`/`ItemList`/`ItemTile`/`ItemRow` wires `.itemSelection(` and the tile files read `\.itemSelection`; `ItemSelectionTests` pins the selection model and the `itemMenuPlan` mapping over mixed selections; `LibraryDialogsTests.testBatchActionsCarryEverySelectedItem` pins the batch dialog payloads; proven by the guard failing on all five container files before the wiring |
| 2026-12-03 | Annotations whose journals were already read disappeared when the local catalog was lost, and a full replay could erase an annotation not flushed yet | `LibrarySyncTests.testAnnotationsAreRestoredAfterLocalCatalogLossEvenWhenTheirJournalsWereRead` and `testAnAnnotationNotFlushedYetSurvivesAReplay`; proven by the empty restored catalog before replay and by removing `+ pending`, which left the new annotation out |
| 2026-12-03 | A staged import checkpoint published the catalog captured before the batch and overwrote changes made while the archives were read | `LibraryImporterTests.testAnAnnotationMadeDuringAStagedImportSurvivesTheCheckpoint`; proven by applying the batch to the captured snapshot instead of the freshest one |
| 2026-12-03 | A stale duplicate of an already imported archive was treated as new and could replace the newer material | `CloudLibraryTests.aStaleDuplicateWithALateMaterialIDIsSkipped`; proven by returning `true` for a known material regardless of the archive date |
| 2026-12-03 | Background delivery sync waited for every evicted iCloud archive instead of requesting it and continuing with local files | `LibraryImporterTests.testTheDefaultSyncDoesNotWaitForAnICloudDelivery`: a placeholder returns as pending in under one second; proven by restoring the polling downloader with a shortened timeout, which took 1.05 seconds and failed |
| 2026-12-03 | One dropped connection or temporary HTTP 503 failed an import even though a retry would succeed | `ServerClientTests`: a dropped connection and a 503 are followed by a successful reply; both failed when `repeatingDrops` was reduced to one request |
| 2026-12-03 | An HTTP page-read failure had no Chrome fallback, and server jobs vanished or stayed interrupted after a service restart | `PageFallbackTests` pins the browser fallback without opening Chrome after a successful HTTP read; `ServiceTests.test_a_finished_job_survives_a_service_restart` and `test_an_unfinished_job_runs_again_after_a_service_restart` pin restore and resume; all were red before the fallback and persistent job state |
| 2026-12-03 | Negative vertical spacing drew collection labels into the cards beneath them | `ArchitectureGuardTests.testLibraryLabelsDoNotOverlapTheirCards` rejects negative `VStack` spacing across app sources; proven by the original `spacing: -4` |
| 2026-12-03 | Selection from a context menu began with no selected material, so the next tap did not have a stable initial set | `ItemSelectionTests.testSelectionStartsOnlyWhenAskedAndToggleFillsIt` and `testTheContextMenuStartsWithTheChosenItemAndCanAddAnother`; proven by replacing `toggleFromMenu` with an empty selection, which produced four assertion failures |
| 2026-12-06 | Concurrent worker threads shared one unguarded Chrome CDP WebSocket, `Browser.close()` leaked attached sockets, a dead session stayed cached while `users > 1`, `document_status()` read `response["type"]` instead of CDP `params["type"]`, and spawn timeouts leaked Chrome processes | `server/net/chrome.py` locks CDP roundtrips, evicts broken sessions immediately, closes WebSockets unconditionally, and reads `params["type"]`; `test_chrome.py` pins every case; proven by reverting the lock, `params["type"]`, and `_evict` and watching each test fail |
| 2026-12-06 | `chatgpt.py` called `/share/<id>` first with no error handling and crashed on Cloudflare 503 before reaching `/backend-api/share/<id>` | `adapters/chatgpt.py` tries `backend-api/share` first, then HTML share, then Chrome on `FetchError`; `test_adapters.py` pins all three paths; proven by removing `backend-api` from the candidate list and watching the 503 test fail |
| 2026-12-06 | `article.py` opened Chrome first for every web page, stacked three Chrome launches on dead URLs through `_resilient_page`, hid DNS failures behind a Chrome prefix, and swallowed `AssertionError` via blind `except Exception` | `net/web.py` keeps `page` pure HTTP; `net/http.py` maps DNS failures to `DnsError` (`may_need_browser = False`); `adapters/article.py` reads HTTP first and escalates to Chrome at most once; `test_article.py` and `test_web.py` pin DNS/404/503 and pure HTTP; proven by disabling the `may_need_browser` check and watching `test_dns_failure_stops_immediately_without_opening_chrome` fail |
| 2026-12-06 | Server Python had flat cross-layer imports (`httpx` and `reader` leaked into adapters and digest), blind `except Exception` handlers, and no Python linter or type checker in CI | `server/tests/test_architecture.py` enforces the 4-layer AST dependency DAG, `httpx`/`websocket` isolation, zero blind `except Exception`, and `sources.SPECS` <-> `adapters.registry.ADAPTERS` parity; `pyproject.toml` adds strict `ruff` (`BLE001`, `S110`, `S112`) and `pyright` to `guards.py` and `.github/workflows/tests.yml`; proven by planting an `httpx` import, a blind `except`, and a missing registry adapter |
| 2026-12-06 | `ServerClient.delivery` and `ServerClient.videoFile` called `accept` outside `repeatingDrops`, so HTTP 502/503/504 responses on package or video downloads were not retried | `ServerClient.swift` runs `accept` inside `repeatingDrops`; `ServerClientTests` pins 503 retries for both `delivery` and `videoFile` |
| 2026-12-06 | DeepSeek-OCR-2 HTML tables rendered verbatim as text, heading permalinks (`[#]`, `[§]`, `[⁠]`) and glued links leaked into packages, legacy `fnmn-interactive` blocks rendered as code, ad/tracker/image-wrapper divs turned into `reed-interactive` webviews, and YouTube rolling VTT captions duplicated every phrase 2-3x | `markdown.normalize` converts HTML tables to GFM pipe tables, strips permalink anchors, unwraps/deduplicates same-page heading links, spaces glued links, and upgrades `fnmn-*` fences; `export-app-book.py` rejects raw `<table` tags; `page_article.py` filters ad/tracker iframes, hidden/ad/Wix-spacer widgets, code/table figures, and picture-wrapper overlays while preserving custom interactive visuals; `youtube.deduplicate_cues` strips rolling VTT overlap; outside-in fixture tests in `test_markdown.py`, `test_html_markdown.py`, and `test_adapters.py` pin each class |
| 2026-12-06 | Hub URLs (YouTube playlists/channels, X profiles, blog indexes) failed or saved as dead link stubs, and Authors had no library grouping covering archived materials | `package.Hub` (`kind: "hub"`) packages playlists, channels, profiles, and index hubs without crawling their children; `Material.Kind.hub` and `LibraryGrouping.authors` (grouping across `allItems`) expose Sources and Authors in `LibraryQueries` and `LibraryScreen`; pinned by `test_adapters.py` and `LibraryTests.authorsGroupingIncludesArchivedMaterialsAndHubsStayInSources` |
| 2026-12-07 | `Color.accentColor` fell back to system blue in SpeedReader and widgets, `AlbumFan` nested three Liquid Glass plates per tile, Archive sorted oldest-first instead of most recently read/archived, and `ReaderMenu` put `.segmented`/`ControlGroup` inside `Menu` which Mac Catalyst flattened to checkmarks | `ArchitectureGuardTests.testAppUsesSingleRedAccentInsteadOfSystemAccentColor` bans `.accentColor` across `App/`; `ArchitectureGuardTests.testAlbumFanDoesNotNestGlassPlates` bans `.plate(in:` inside `AlbumFan`; `LibraryTests.archiveOrdersMostRecentlyReadAndArchivedFirst` pins archive recency ordering |
| 2026-12-07 | Reader had no nav-bar table of contents jump, materials could not be renamed with journal convergence across re-imports and link stubs, and X thread HLS/MP4 videos arrived as raw `[video](url)` links while `MediaViewer` routed `.m3u8` to `ImageViewer` | `ReaderDocument.headings` and `ReaderStateTests.testJumpingToAHeadingUnfoldsItsParentAndSelfAndStartsAJump` pin TOC headings and unfolding jumps; `LibraryTests.renamingAMaterialUpdatesTitleSearchAndSurvivesReimport`, `SyncConvergenceTests.aMaterialRenameConvergesAcrossOrderGhostDeliveryAndLinkReplacement`, and `LibraryDialogsTests.testRenamingAMaterialKeepsItsIDAndDraftAndIgnoresOtherDialogs` pin rename validation, search index updates, persistence, and LWW journal convergence; `ArticleBodyTests.videoBlocksSupportRemoteStreamsPostersAndLegacyVideoLinks`, `ReaderStateTests.testMediaViewerClassifiesHLSAndMP4StreamsAsVideo`, and `test_adapters.py` pin `reed-video` streams, posters, legacy links, and `.m3u8` video classification |
| 2026-12-07 | Reader hot paths rebuilt annotations, search matches, plain-text markdown, and hidden `MarginNote`/`onTextLinesChange` views on scroll and drag frames, `LiveCropView` ignored `selector` changes and grew `shownHeights` unboundedly, `SpeedReader` left word-step buttons enabled at boundaries, and `ReaderAppearanceModifier` printed size changes | `HotPathGuardTests` bans `Dictionary(grouping:` in `App/REED/`, requires `MarginNote(` in `PlateView.body` to sit inside `if`, requires `selectionMenu` to parse `plainText` inside the closure, and requires `.textual.onTextLinesChange` to sit inside `if active`; `guards.py` adds `comma-chained declarations`; `LibraryTests.queriesIndexAnnotationsByMaterialAndPiece`, `ReaderStateTests`, `SpeedPlayerTests.testTransportBoundaryFlagsMatchWordBounds`, and `WebPageIdentityTests` pin indexed queries, precomputed headings/finds, line-observer gating, transport bounds, and crop target/cache eviction |
| 2026-12-07 | Existing `App/REED/` and `Sources/REEDCore/` files still carried 253 legacy one-line blocks and 7 comma-chained declarations because `guards.py` only checked added diff lines | `scripts/guards.py`: `swift_style_in_sources` enforces zero one-line blocks and zero comma-chained declarations across all tracked Swift files in `App/REED/` and `Sources/REEDCore/`, with a self-test planting both violations |
| 2026-12-07 | `ItemScreen` scanned `snapshot.articles` and called `LibrarySnapshot.source(of:)`, annotation-only changes rebuilt the entire catalog in `refreshQueries()`, `ArrangedItems` re-sorted on unrelated redraws, local screens searched per keystroke without debounce, `failure`/`previewedOriginal` had external writers and `reindex` overlapped, `WidgetItem.deepLink` fell back to `reed://continue`, and `WidgetSnapshotBuilder` did cover/snapshot file I/O on `@MainActor` | `HotPathGuardTests.testViewsDoNotScanSnapshotArticlesDirectly` bans `snapshot.articles.first`/`.contains` in `App/REED/` outside `LibraryModel.swift` (proven by failing on `ItemScreen.swift` lines 12 and 100 before migration); `LibrarySnapshot.source(of:)` removed; `LibraryTests.updatingAnnotationsMatchesFullQueriesAndPreservesCatalog` pins `LibraryQueries.updatingAnnotations(from:)`; `LibraryModelTests.testReportFailureDismissFailureAndClosePreviewUpdateModelState` and `private(set)` enforce single-writer state; `WidgetSnapshotTests.testAWidgetItemWithSpecialCharactersRoundTripsItsID` pins `reed://item` deep links |
| 2026-12-08 | `videoReduce` could crash on out-of-bounds `.jumped(toCue:)`, `VideoReaderView` wrapped the whole screen in `GeometryReader`, `DigestModel` duplicated `loaded`/`deliveryFailed` and re-decoded `package.json` twice per sync while `DigestScreen` and `ThreadScreen` rebuilt sections and scanned posts per redraw, `REEDApp` and `DigestScreen` stacked redundant automatic `digests.sync` triggers, `DigestSettings.hours` accepted unnormalized or swapped/duplicated hours, and `SettingsScreen` read and wrote `DigestSettings` on `@MainActor` | `VideoStateTests.testAnOutOfBoundsJumpLeavesStateUnchanged` pins negative, past-end, and empty-cue jumps; `HotPathGuardTests.testDigestViewsDoNotScanPostsOrRebuildSections` bans `.package.sections(` and `.package.posts.first` outside `DigestModel.swift`; `DigestModel.deliveryFailed` is derived from `lastError` and `DigestModelTests` pins retry-after-failure `.loading`, `deliveryFailed` agreement, and indexed section/post lookups; `DigestSettingsTests.hoursAreClampedDeduplicatedAndSortedOnInitAndDecode` and `DigestModelTests.testDigestSettingsSectionsKeepMorningBeforeEveningWithoutSwapping` pin hour normalization and non-swapping picker slots |
| 2026-12-08 | `ServerClient` used `URLSession.shared` with unbounded polling in `ServerPort.finished` and left failed download temp files behind, `pdf-book` re-ran rejected formula OCR on every rebuild and wrote empty footnote overrides that broke `footnote_links`, and `digest/monitor.py` duplicated retry handling across nested `try` blocks | `ServerClientTests.testDefaultSessionConfiguresConnectivityAndCache` and `testFinishedThrowsTimedOutWhenJobStaysRunningPastMaxWait` pin the dedicated uncached session and `maxWait` timeout; `test_ocr_jobs.py` pins persisted rejected formula/footnote entries, skipped reruns, and valid assembly across empty/rejected overrides; `test_digest_monitor.py` pins X warmup recovery, two-attempt bounds, and uniform `retryable` flags |
| 2026-12-08 | `SearchExcerpt.around` produced negative `TextSpan.start` on empty `NSIntersectionRange` or leading whitespace trimming and crashed `TextSpan.range(in:)` inside `String.UTF16View.index(_:offsetBy:limitedBy:)`; `.tint(.primary)` filled toolbar buttons solid black under Liquid Glass; Mac Catalyst reader omitted `.navigationTitle` and showed the app name instead of live section headings; `AlbumRow` squeezed `AlbumFan` into a clipped 44x60 pill | `SearchTests.negativeTextSpansReturnNilAndExcerptNeverProducesNegativeSpan` pins non-negative spans and safe `TextSpan.range(in:)` handling; `ArchitectureGuardTests.testToolbarButtonsDoNotUsePrimaryTintFill` bans `.tint(.primary)` across `App/REED/` |
| 2026-12-08 | `assemble-book.py` failed fatally when a PDF bookmark (such as an author name) did not match an OCR heading (`outline_headings`); `net/http.py` and `net/web.py` had zero retries on transient timeouts or 503s and dropped Chrome `ERR_*` codes; `ReaderMenu` duplicated `ReaderAppearanceControls` inside a custom popover instead of sharing a native `Menu` with Digest, SpeedReader, and VideoReaderView; `Publishers` split standalone sites away from `Authors` | `test_math.py` pins `outline_headings` as a non-fatal validation warning while keeping `page_count` fatal; `test_web.py` pins bounded HTTP/Chrome retries, non-retry on DNS/404/size-limit, and Chrome `ERR_*` reporting; `ArchitectureGuardTests.testAllReaderMenusShareAppearanceControls` enforces shared native `Menu` + `ReaderAppearanceControls`; `LibraryTests.authorsGroupingFallsBackToSourceNameAndMergesMatchingNames` pins unified `Authors` grouping |
| 2026-12-08 | Retry loops were duplicated across `net/http.py` and `net/web.py` with a brittle browser error allowlist while `jobs.py` video downloads had no retry, and `Settings` toolbar buttons in `LibraryScreen` and `DigestScreen` inherited `WindowRoot`'s red `.tint(Tokens.accent)` fill under Mac Catalyst Liquid Glass (while `.sharedBackgroundVisibility(.hidden)` removed the glass circle altogether) | `server/net/retry.py` provides one `retrying` abstraction reused by `net/http.py`, `net/web.py`, and `jobs.py`, enforced by `test_architecture.py` (`test_http_and_web_delegate_retries_to_net_retry`) and `test_web.py`; `SettingsToolbarButton` sets `.tint(nil)` without hiding the shared glass background, shared by `LibraryScreen` and `DigestScreen` and pinned by `ArchitectureGuardTests.testSettingsToolbarButtonsAvoidAccentFill` plus runtime `UIBarButtonItem` inspection in `LibraryDialogsTests.testSettingsToolbarButtonMatchesAddMenuBarItem` |
