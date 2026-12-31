# REED

REED helps people read, annotate and revisit material they choose. The Mac companion prepares it. [Delivery and sync](viz/system.md) · [Current architecture](../APP_SPEC.md)

Start with delivery, then search and layout. Each checkbox names a result to verify. A verification task can cover an existing feature.

## Library sync and import status

- [ ] Test iPhone and Mac with delayed iCloud delivery. Restart the initiating client after submission, verify the other client never takes over the transfer and confirm both open one readable copy.
- [ ] Disconnect the initiating device, delete the card on another device, then reconnect. Verify cancellation before publication and repeat with an evicted file instead of deletion.
- [ ] Import directly on the Mac with REED open. Test job first, archive first and no job notification on Mac and iPhone. No relaunch or folder reselection.
- [ ] Reproduce the Dec 19 external edit. Move 21 items into groups of 8 and 13, remove 11 duplicate links and delete obsolete collections. Test same-name archive replacements separately from edits to item state. Rebuild the index and compare.
- [ ] Reconcile the Dec 17 example of three failed sites in the companion and a fourth item downloading in Library. Distinguish unresolved failures, successful retries, client transfers and forgotten attempts by identity.
- [ ] Exercise a disk filling mid-copy on a size-limited volume. Verify retry after freeing space, including cleanup of partial copies.
- [ ] Resume a large PDF upload after disconnection. Cancel during retry and verify no orphaned transfer remains.
- [ ] Reproduce “Fetching assets” on Alan Kay’s Programming and Scaling. Keep playable content open, retry the failed asset alone and offer a copyable diagnostic without credentials.
- [ ] Cold-start offline after preparation. Verify downloaded text, illustrations, notes and local video. Distinguish cloud-only assets from lost files.

## Architecture

- [ ] Verify changes inside existing item directories, including a second edit to state.json and an atomic replacement. Check iCloud notifications and local writes separately, without opening one file descriptor per material.
- [ ] Keep rebuildable caches disposable. Compare a cold rebuild with warm refresh after one edit. Count archive headers, journal bytes, index writes and time to first usable item.

## Library, Shelf and search

- [ ] Verify the Mac Catalyst search overlay during live window resizing over a populated grid. Compare with the automated narrow and wide loading checks.
- [ ] Test actual layout on Library, Shelf, collection and search screens after resize, navigation, larger text and empty-to-populated changes. Assert nonzero content bounds and no overlap at each width.
- [ ] Check that search preserves grouping, sorting and card or list layout. Measure time to first hit on a large catalog across Library, Shelf, Archive, sources and collections.
- [ ] Check collection membership on device from both search layouts. Verify multiple selections and partial membership.
- [ ] Evaluate automatic categories with manual corrections. Compare full-text and semantic search on the same saved queries before choosing an index.
- [ ] Review text contrast, white-card shadows on gray, list progress insets and matching cover and excerpt titles. Compare the native glass edge on plain and illustrated backgrounds.
- [ ] Profile opening Add to Collection and sustained scrolling on device. Separate first image decode, repeated layout and catalog work. Check frame times and heating.
- [ ] Reopen a collection during dismissal. The tap must not reach the article underneath.
- [ ] Verify Continue, Up Next, starred items and hidden passages across devices.

## Conversations and sharing

- [ ] Verify public ChatGPT and Claude imports through Share and paste. Preserve prompt and answer order, code blocks, math, citations and supported attachments. Exclude interface controls.
- [ ] On iPhone, open saved charts and widgets from all five providers offline. Check order, sizing, gestures and links to unavailable widgets.
- [ ] Verify revoked Gemini shares and short links.
- [ ] Check Grok and DeepSeek attachments, code and equations in the reader.
- [ ] For each chat source check an actual share URL before promising support. Keep private or unsupported links as links with a reason. Never save a login page as an article.
- [ ] Verify the reader and Ask About This Passage on device with all five providers, including clipboard handoff for long passages. Verify API keys remain in Keychain.

## Sources and files

- [ ] Retry only missing X media or thread replies while keeping saved text. Recheck access before replacing the link.
- [ ] Strip raw `https://x.com/i/article/...` URLs from X article card excerpts so tiles show the article text instead of the link.
- [ ] Distinguish an intentionally saved YouTube playlist or private link from a video that should have a player. Identify the missing Yandex Education lecture URLs before changing extraction.
- [ ] Retry only videos still missing transcripts. Stop on rate limits, checkpoint each result and preserve manually corrected text.
- [ ] Open HEIF, WebP and AVIF originals on iPhone. Check the Distill Momentum and GNN essays on device offline, including the source link after reconnecting.
- [ ] Verify arXiv source and PDF routes with equations and figures. Check DjVu text and scanned samples separately before listing support.

## PDF and agent review

- [ ] Map contents entries to chapter anchors in Learning Theory from First Principles, Deep Learning and Information Theory. Compare page numbers and heading depth with the source PDFs. Check unnumbered sections and titles spanning two lines.
- [ ] Preserve vector notation in recognized equations. In Deep Learning, PDF page 249, footnote 2, compare bold w and theta with the scan.
- [ ] Repair split drop caps, hyphenation, line joins and broken math commands. Compare against the original page and keep a fixture for each failure.
- [ ] Send uncertain spans to a Codex CLI review step with page, crop, source text, surrounding context and reason. Test one real page, an unavailable agent and cancellation before any batch.
- [ ] Accept a proposed correction only against its source revision. Reassemble and validate the book, show the difference and keep the original on rejection or failure.
- [ ] Evaluate the same review path for malformed web extraction. Keep deterministic parsing as the baseline and compare omissions, invented text and structural errors on saved pages.

## Reader and narration

- [ ] Resolve long-press selection, horizontal gestures, pull-to-turn and interactive dismissal. Test selection handles, system menus and a finger lifted before the hold timer.
- [ ] Profile backward scrolling, partial read masks, red-line dragging, glass composition and per-paragraph gestures in a long illustrated book. Preserve Liquid Glass and the two-second save delay.
- [ ] Check the jump to contents, folded sections, margin notes and position after a font or width change. Returning to a passage should preserve the original anchor.
- [ ] Evaluate two or three OFL families with native Cyrillic, Latin, numerals, bold and italic. Check large sizes and mixed inline math without substituted glyphs.
- [ ] Audit `ReaderFont` options (`San Francisco`, `New York`, `Libron`, `Literata`, `Atkinson Hyperlegible`) for full Cyrillic glyph coverage and replace or remove incomplete fonts.
- [ ] Fix Mac Catalyst reader font resizing (`Smaller` / `Larger`) so body text, headings, and plates visibly scale identically to iPhone, backed by a numeric rendered-height UI/unit check.
- [ ] Fix invisible highlights in the Mac Catalyst reader (and evaluate replacing `AttributedString.backgroundColor` inside `StructuredText` / `Textual` with an explicit layout-backed highlight layer or native text surface so highlights render identically across iPhone and Mac Catalyst).
- [ ] Verify adaptive pauses on difficult sentences and position when switching between single-passage and column modes on device.
- [ ] Follow narration with highlighted text over an interactive figure or video. Keep the figure responsive and synchronize text after seek, pause and switching passages.
- [ ] Measure memory across repeated interactive figures, video pages and image-heavy chapters. Verify bounded caches and release of offscreen web views.

## Text tools

- [ ] Use author-defined terms from elsewhere in the document when explaining a passage.
- [ ] Build a document glossary for symbols, abbreviations and local definitions. Flag a term used before definition and preserve the author's meaning.
- [ ] Represent the [editing rules](design/editing-ontology.md) as testable operations. Use source spans for copy, split, merge, trim, delete and reorder. Test each independently.
- [ ] Check paraphrase, definition, explanation and example separately. Protect literal equations, numbers, links, negations and quantifiers. Reject failed F01–F10 checks and retain the original.
- [ ] Compare a whole-passage rewrite with a single edit. Mark added text, show changes, switch back in one tap and keep annotations attached to the source.
- [ ] Support optional read, skip and uncertain labels. Explain each suggestion, accept manual correction and never hide ambiguous text by default.
- [ ] Record the input revision, operation, rule, provider, model and prompt version, validation and reader decision for an edit. Keep personal text and credentials out of diagnostics.
- [ ] Test deterministic detectors and model suggestions against a fixed set of real paragraphs and deliberate corruptions. Measure agreement with manual labels and false skips.
- [ ] Compare on-device, Mac and authorized remote execution per operation. Check Foundation Models, Core ML, Core AI and typed classifiers against the same examples before choosing a runtime.
- [ ] Connect symbols to relevant diagrams and interactive examples. Check whether a native view or an embedded figure preserves the equation and works offline.

## Onboarding

- [ ] Show a short contextual onboarding sheet or overlay on the first visit to each screen and mode (first app launch, Library and Shelf, normal reading, line-guide reading, speed reading, narration, annotations and notes, and video reader). Explain only the gestures and controls that apply in that exact place, using the same left-aligned layout and hierarchy as `REEDStateMessage`.
- [ ] Persist per-surface onboarding completion so each guide shows once (with an option in Settings to reset and replay them), and verify no guide interrupts repeat opens or blocks content after dismissal.

## Mac companion and distribution

- [ ] Verify desktop reading, import, shortcuts and window resizing on Catalyst before considering a separate Mac reader.
- [ ] Explain supported sources, generic extraction, site sign-in and what stays local on first launch. Check Chrome, disk space, macOS version and narration support independently.
- [ ] Package the service, PDF tools and network dependencies. Test on a clean Mac without a checkout or Homebrew. Publish a download link with setup instructions when a signed build exists.
- [ ] Generate a Keychain token at first launch. Show address, masked token, reveal and copy actions together. Require a warning before rotating credentials.
- [ ] Pair from one code containing address and token. Change the hostname and offer a new scan rather than leaving the client waiting.
- [ ] Guide Tailscale login and Funnel activation. Test public health separately from localhost over cellular with VPN on and off. Distinguish DNS, TLS and authorization errors.
- [ ] Offer launch at login and independent checks for server, network and narration. Include queue and disk status in a copyable diagnostic without secrets.
- [ ] Verify self-hosted folder selection and the App Store iCloud container on two devices. Test a new install, account change and an evicted package.
- [ ] Evaluate a guided Mac installer app for GitHub users (step-by-step setup and iPhone install) vs TestFlight beta distribution (External Testing requires lightweight beta review).
