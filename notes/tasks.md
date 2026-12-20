# REED

REED helps people read, annotate and revisit material they choose. The Mac companion prepares it. [Delivery and sync](viz/system.md) · [Current architecture](../APP_SPEC.md)

Start with delivery, then search and layout. Each checkbox names a result to verify. A verification task can cover an existing feature.

## Library sync and import status

- [ ] Test iPhone and Mac with delayed iCloud delivery. Restart the initiating client after submission, verify the other client never takes over the transfer and confirm both open one readable copy.
- [ ] Disconnect the initiating device, delete the card on another device, then reconnect. Verify cancellation before publication and repeat with an evicted file instead of deletion.
- [ ] Verify recovery when the app closes after writing a material but before acknowledging the server. Keep a failed refresh visible when the existing article predates it.
- [ ] Import directly on the Mac with REED open. Test job first, archive first and no job notification on Mac and iPhone. No relaunch or folder reselection.
- [ ] Replace a URL stub with its article in either arrival order. Check both the physical files and the catalog after restart. Preserve title, notes, progress, archive and explicit collection choices.
- [ ] Reproduce the Dec 19 external edit. Move 21 items into groups of 8 and 13, remove 11 duplicate links and delete obsolete collections. Test same-name archive replacements separately from edits to item state. Rebuild the index and compare.
- [ ] Reconcile the Dec 17 example of three failed sites in the companion and a fourth item downloading in Library. Distinguish unresolved failures, successful retries, client transfers and forgotten attempts by identity.
- [ ] Keep a job visible if saving its placeholder fails. Simulate a full disk, retry and verify the resulting tile opens.
- [ ] Resume a large PDF upload after disconnection. Cancel during retry and verify no orphaned transfer remains.
- [ ] Reproduce “Fetching assets” on Alan Kay’s Programming and Scaling. Keep playable content open, retry the failed asset alone and offer a copyable diagnostic without credentials.
- [ ] Cold-start offline after preparation. Verify downloaded text, illustrations, notes and local video. Distinguish cloud-only assets from lost files.

## Architecture

- [ ] Check repeated refreshes during folder replacement and server polling. An old folder or late response must never replace the active library.
- [ ] Rebind file observation after directory creation, replacement and folder changes. Verify a second write inside items, deliveries and originals, including nested state edits.
- [ ] Reject late results from a previous library. Switch roots during indexing, package download and sync. No old result may write into the new root.
- [ ] Derive queue counts and rows from the same snapshot before limiting history. Exercise over 20 active jobs, unavailable snapshots, retry and an older response arriving last.
- [ ] Verify convergence after conflicting offline edits on two devices. Include explicit Unsorted, renamed and deleted collections, an edited note and an older delivery arriving last.
- [ ] Keep rebuildable caches disposable. Compare a cold rebuild with warm refresh after one edit. Count archive headers, journal bytes, index writes and time to first usable item.
- [ ] Keep one catalog lookup per question. Measure annotation-only changes, grouping, sorting, source lookup and original-file lookup. Avoid rebuilding unrelated derived lists.

## Library, Shelf and search

- [ ] Verify the Mac Catalyst search overlay during live window resizing over a populated grid. Compare with the automated narrow and wide loading checks.
- [ ] Test actual layout on Library, Shelf, collection and search screens after resize, navigation, larger text and empty-to-populated changes. Assert nonzero content bounds and no overlap at each width.
- [ ] Refresh an open search when a material arrives or disappears without editing the query. Finish the older index build last. Distinguish an unreadable index from no matches.
- [ ] Check that search preserves grouping, sorting and card or list layout. Measure time to first hit on a large catalog across Library, Shelf, Archive, sources and collections.
- [ ] From a search hit show all selected collections in the picker. Adding an existing URL should reveal its location without duplicating it.
- [ ] Evaluate automatic categories with manual corrections. Compare full-text and semantic search on the same saved queries before choosing an index.
- [ ] Prefer breaks at dots in domain titles. Test hilbert-meng.github.io with a long path. Preserve the underlying URL and accessibility label.
- [ ] Review text contrast, white-card shadows on gray, list progress insets and matching cover and excerpt titles. Compare the native glass edge on plain and illustrated backgrounds.
- [ ] Profile opening Add to Collection and sustained scrolling on device. Separate first image decode, repeated layout and catalog work. Check frame times and heating.
- [ ] Reopen a collection during dismissal. The tap must not reach the article underneath.
- [ ] Offer a useful action for a link without a ready package, a failed item and Continue with no target. Exercise each entry from the app, a widget and Shortcuts.
- [ ] Verify Continue, Up Next, starred items and hidden passages across devices. Make annotation deletion recoverable or confirm it before removing the note.

## Conversations and sharing

- [ ] Verify public ChatGPT and Claude imports through Share and paste. Preserve prompt and answer order, code blocks, math, citations and supported attachments. Exclude interface controls.
- [ ] Test real shared ChatGPT GenUI and Claude widget pages on device. Compare chart order, controls and missing external dependencies offline. Check each new provider for embedded charts, data-only plots and unavailable widgets.
- [ ] Add Gemini conversation import. Verify a public share, a revoked link and a sign-in page.
- [ ] Add Grok conversation import. Route shared conversations separately from ordinary X posts and threads.
- [ ] Add DeepSeek conversation import. Verify multi-turn text, code and equations with a public example.
- [ ] For each chat source check an actual share URL before promising support. Keep private or unsupported links as links with a reason. Never save a login page as an article.
- [ ] Verify the same passage, provider, prompt and long-text behavior from the reader and Ask About This Passage. Save a separate template per provider and keep keys in Keychain.

## Sources and files

- [ ] Investigate the Dec 19 TeksEdge X card reporting blocked automated access. Recover the full URL before replay. Separate 403, rate limit, unavailable post, incomplete thread and failed media. Keep available text and retry the missing part.
- [ ] Distinguish an intentionally saved YouTube playlist or private link from a video that should have a player. Identify the missing Yandex Education lecture URLs before changing extraction.
- [ ] Recount videos without transcripts before retrying captions. Stop on rate limits, checkpoint each result and preserve manually corrected text.
- [ ] Test standalone images and interactive essays as materials. Record supported formats, preserve original files and provide a source link when an embed cannot run offline.
- [ ] Verify arXiv source and PDF routes with equations and figures. Check DjVu text and scanned samples separately before listing support.
- [ ] Verify simultaneous browser sessions, tab-specific network events, socket failures and profile reuse after a crash. Exercise the current Chrome adapter.
- [ ] Verify bounded uploads, streamed media and expanded arXiv archives. Test duplicate archive paths and interrupted writes. A partial file must never appear as a delivery.

## PDF and agent review

- [ ] Compare contents nesting, page numbers and wrapped titles with the source pages of Learning Theory from First Principles, Deep Learning and Information Theory. Check unnumbered entries and links to chapters.
- [ ] Compare the recognized equation in footnote 2 on PDF page 249 of Deep Learning with the scan. Check the original crop in the reader after a rejected recognition and formula edges at multiple font sizes.
- [ ] Repair split drop caps, hyphenation, line joins and broken math commands. Compare against the original page and keep a fixture for each failure.
- [ ] Distinguish fresh OCR candidates from a previous run after an assembly failure. Resume only stages whose inputs still match. Preserve recoverable work until the archive commits.
- [ ] Verify verbose worker output, interruption, restart and cancellation with a real page. Check that the worker exits and a stale validation report cannot approve a failed export.
- [ ] Send uncertain spans to a Codex CLI review step with page, crop, source text, surrounding context and reason. Test one real page, an unavailable agent and cancellation before any batch.
- [ ] Accept a proposed correction only against its source revision. Reassemble and validate the book, show the difference and keep the original on rejection or failure.
- [ ] Evaluate the same review path for malformed web extraction. Keep deterministic parsing as the baseline and compare omissions, invented text and structural errors on saved pages.
- [ ] Isolate PDF script imports from the running server. Verify direct CLI execution, dynamic test loading and concurrent jobs before changing package layout.

## Reader and narration

- [ ] Resolve long-press selection, horizontal gestures, pull-to-turn and interactive dismissal. Test selection handles, system menus and a finger lifted before the hold timer.
- [ ] Keep only the latest in-book search active. Type two queries, close before the text is ready and verify no delayed scroll or main-thread scan.
- [ ] Profile backward scrolling, partial read masks, red-line dragging, glass composition and per-paragraph gestures in a long illustrated book. Preserve Liquid Glass and the two-second save delay.
- [ ] Check the jump to contents, folded sections, margin notes and position after a font or width change. Returning to a passage should preserve the original anchor.
- [ ] Evaluate two or three OFL families with native Cyrillic, Latin, numerals, bold and italic. Check large sizes and mixed inline math without substituted glyphs.
- [ ] Verify adaptive pacing and replay on difficult sentences. Preserve the chosen base speed and position across RSVP, single-passage and column modes. Test both word boundaries.
- [ ] Open a transcript search hit, a timestamped note and a deep link at the same second. Offer on-device speech transcription for missing captions where available.
- [ ] Save a video seek only after confirmation. Seek from 10 to 60 seconds, reject it and reopen at 10. Ignore a late callback from a previous seek or page and reject invalid cue indices.
- [ ] Distinguish interrupted audio, failed playback and natural completion. Interrupt at 35 seconds, resume there and verify a genuine finish still supports replay.
- [ ] Follow narration with highlighted text over an interactive figure or video. Keep the figure responsive and synchronize text after seek, pause and switching passages.
- [ ] Measure memory across repeated interactive figures, video pages and image-heavy chapters. Verify bounded caches and release of offscreen web views.

## Text tools

- [ ] Explain a selection using its section, adjacent passages and author-defined terms. Include a short account of where the idea applies and why the formula was chosen.
- [ ] Build a document glossary for symbols, abbreviations and local definitions. Flag a term used before definition and preserve the author's meaning.
- [ ] Represent the [editing rules](design/editing-ontology.md) as testable operations. Use source spans for copy, split, merge, trim, delete and reorder. Test each independently.
- [ ] Check paraphrase, definition, explanation and example separately. Protect literal equations, numbers, links, negations and quantifiers. Reject failed F01–F10 checks and retain the original.
- [ ] Compare a whole-passage rewrite with a single edit. Mark added text, show changes, switch back in one tap and keep annotations attached to the source.
- [ ] Support optional read, skip and uncertain labels. Explain each suggestion, accept manual correction and never hide ambiguous text by default.
- [ ] Record the input revision, operation, rule, provider, model and prompt version, validation and reader decision for an edit. Keep personal text and credentials out of diagnostics.
- [ ] Test deterministic detectors and model suggestions against a fixed set of real paragraphs and deliberate corruptions. Measure agreement with manual labels and false skips.
- [ ] Compare on-device, Mac and authorized remote execution per operation. Check Foundation Models, Core ML, Core AI and typed classifiers against the same examples before choosing a runtime.
- [ ] Connect symbols to relevant diagrams and interactive examples. Check whether a native view or an embedded figure preserves the equation and works offline.

## Mac companion and distribution

- [ ] Verify desktop reading, import, shortcuts and window resizing on Catalyst before considering a separate Mac reader.
- [ ] Explain supported sources, generic extraction, site sign-in and what stays local on first launch. Check Chrome, disk space, macOS version and narration support independently.
- [ ] Package the service, PDF tools and network dependencies. Test on a clean Mac without a checkout or Homebrew. Publish a download link with setup instructions when a signed build exists.
- [ ] Generate a Keychain token at first launch. Show address, masked token, reveal and copy actions together. Require a warning before rotating credentials.
- [ ] Pair from one code containing address and token. Change the hostname and offer a new scan rather than leaving the client waiting.
- [ ] Guide Tailscale login and Funnel activation. Test public health separately from localhost over cellular with VPN on and off. Distinguish DNS, TLS and authorization errors.
- [ ] Offer launch at login and independent checks for server, network and narration. Include queue and disk status in a copyable diagnostic without secrets.
- [ ] Bound the initial connection wait separately from long OCR work. Preserve a running job when the client stops waiting.
- [ ] Verify self-hosted folder selection and the App Store iCloud container on two devices. Test a new install, account change and an evicted package.
- [ ] Extend the [device installer](../App/run-device.sh) to update paired iPhones and iPads over Wi-Fi. Build once and report each installation separately.
- [ ] Verify widget snapshot and cover I/O stay off the main actor. Trigger successive edits and confirm only the latest snapshot reaches the widget.
