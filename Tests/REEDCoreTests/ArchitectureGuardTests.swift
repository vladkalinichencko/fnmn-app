import Foundation
import XCTest

final class ArchitectureGuardTests: XCTestCase {
    private func contents(of file: String) throws -> String {
        try String(contentsOf: try AppSources.file(named: file), encoding: .utf8)
    }

    private func body(of declaration: String, in source: String) -> String? {
        guard let start = source.range(of: declaration),
              let open = source[start.upperBound...].firstIndex(of: "{") else {
            return nil
        }
        var depth = 0
        var index = open
        while index < source.endIndex {
            let character = source[index]
            if character == "{" {
                depth += 1
            }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[open...index])
                }
            }
            index = source.index(after: index)
        }
        return nil
    }

    func testLibraryModelDoesNotOwnTheJournalOrTheImportDiskWork() throws {
        let source = try contents(of: "LibraryModel.swift")
        let banned = [
            "appendJournal(", "unreadJournalEvents(", "changedDeliveries(",
            "addCloudDelivery(", "applyBrowserCatalog(", "storeArticle(", "storeMade(", "moveIntoCloud(",
            "holdsMaterialsInApp(", "package(ofFile",
        ]
        let lines = source.components(separatedBy: "\n")
        let hits = lines.enumerated().flatMap { index, line in
            banned.filter { line.contains($0) }.map { "LibraryModel.swift:\(index + 1) — \($0)" }
        }
        XCTAssertTrue(hits.isEmpty, "LibraryModel took back journal or import disk work:\n\(hits.joined(separator: "\n"))")
    }

    func testServerLinkReadsTheKeychainOnlyWhenAsked() throws {
        let source = try contents(of: "ServerLink.swift")
        let initBody = try XCTUnwrap(body(of: "init(port:", in: source))
        XCTAssertFalse(initBody.contains("storage.load()"), "ServerLink.init reads the Keychain while the app starts")
        let saved = try XCTUnwrap(body(of: "func savedConnection(", in: source))
        XCTAssertTrue(saved.contains("storage.load()"), "savedConnection() no longer reads the saved connection")
    }

    func testMediaCoverIsOfferedTheZoomNamespace() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains(".presentsMedia(") else {
                continue
            }
            guard let cover = source.range(of: ".presentsMedia("),
                  let zoom = source.range(of: ".environment(\\.mediaZoom") else {
                continue
            }
            XCTAssertLessThan(
                cover.lowerBound,
                zoom.lowerBound,
                "\(file.lastPathComponent) presents media above the mediaZoom injection, so the cover never sees the namespace and zoom falls back to a slide"
            )
        }
    }

    func testAccessibleOverlayControlsAreNotDuplicated() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            var controls: Set<String> = []
            for range in source.ranges(of: ".overlay(") {
                let overlay = body(of: ".overlay(", in: String(source[range.lowerBound...]))
                guard let overlay, overlay.contains(".accessibilityLabel(") else {
                    continue
                }
                let control = overlay.filter { !$0.isWhitespace }
                XCTAssertTrue(controls.insert(control).inserted, "\(file.lastPathComponent) repeats an accessible overlay")
            }
        }
    }

    func testCredentialsAndSyncEachHaveOneWriter() throws {
        let operations = ["SecItemAdd(", "SecItemCopyMatching(", "SecItemUpdate(", "SecItemDelete(", "var pendingSyncFolderURL"]
        var owners: [String: [String]] = [:]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            for operation in operations {
                for _ in source.ranges(of: operation) {
                    owners[operation, default: []].append(file.lastPathComponent)
                }
            }
        }
        for (operation, files) in owners {
            XCTAssertEqual(files.count, 1, "\(operation) has multiple owners in \(files)")
        }
    }

    func testFolderPickersRespectTheStorageMode() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("ChooseLibraryFolderButton(") else {
                continue
            }
            let picker = body(of: "if library.requiresUserFolderSelection", in: source)
            XCTAssertTrue(picker?.contains("ChooseLibraryFolderButton(") == true, "\(file.lastPathComponent) offers a picker for managed storage")
        }
    }

    func testTabSearchSharesOneOverlay() throws {
        for file in ["LibraryScreen.swift", "ShelfScreen.swift"] {
            XCTAssertTrue(try contents(of: file).contains(".searchResults(query:"), "\(file) builds its own search overlay")
        }
        for file in ["SearchResults.swift"] {
            XCTAssertTrue(try contents(of: file).contains("SearchResultsList("), "\(file) draws its own results chrome")
        }
        for file in try AppSources.files() where file.lastPathComponent != "ScreenSearch.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("ContentUnavailableView.search"), "\(file.lastPathComponent) draws its own empty-search view")
            XCTAssertFalse(source.contains("scrollContentBackground(.hidden)"), "\(file.lastPathComponent) hides a list background outside the shared results chrome")
        }
    }

    func testLibraryContainersOfferTheListLayout() throws {
        let cards = ["ItemGrid(", "ArrangedItems(", "AlbumTile(", "PreparingTile("]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard cards.contains(where: { source.contains($0) }) else {
                continue
            }
            XCTAssertTrue(source.contains("ItemLayout"), "\(file.lastPathComponent) lays out library cards without the list layout")
        }
        let settings = try contents(of: "SettingsScreen.swift")
        XCTAssertTrue(settings.contains("LayoutPicker("), "SettingsScreen.swift must expose LayoutPicker for global layout switching")
        let library = try contents(of: "LibraryScreen.swift")
        XCTAssertFalse(library.contains("LayoutPicker("), "LibraryScreen.swift must not duplicate LayoutPicker inside CollectionOptions")
    }

    func testMaterialContainersOfferSelection() throws {
        let tiles = ["ItemGrid(", "ItemList(", "ItemCollection(", "ItemTile(", "ItemRow(", "SearchResults("]
        let components: Set<String> = ["ItemTile.swift", "ItemList.swift"]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard tiles.contains(where: { source.contains($0) }) else {
                continue
            }
            if source.contains("struct SearchResults:") {
                XCTAssertFalse(source.contains(".itemSelection("), "Search results must inherit their screen's selection")
                continue
            }
            if let search = source.range(of: "SearchResults(") {
                let selection = try XCTUnwrap(source.range(of: ".itemSelection("), file.lastPathComponent)
                XCTAssertLessThan(search.lowerBound, selection.lowerBound, "\(file.lastPathComponent) leaves search outside selection")
            }
            if components.contains(file.lastPathComponent) {
                XCTAssertTrue(source.contains("\\.itemSelection"), "\(file.lastPathComponent) draws material cards without reading the selection")
                continue
            }
            if source.contains("CardContextMenus.menu(") {
                XCTAssertFalse(
                    source.contains("selection: nil"),
                    "\(file.lastPathComponent) must pass the environment ItemSelection into CardContextMenus.menu("
                )
            }
            XCTAssertTrue(source.contains(".itemSelection("), "\(file.lastPathComponent) lays out material cards without multi-selection")
        }
    }

    func testLibraryLabelsDoNotOverlapTheirCards() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            for line in source.components(separatedBy: .newlines) where line.contains("VStack(") && line.contains("spacing: -") {
                XCTFail("\(file.lastPathComponent) uses negative vertical spacing: \(line)")
            }
        }
    }

    func testDeliverySyncRequestsDownloadsWithoutPolling() throws {
        let source = try String(contentsOf: AppSources.file(named: "DeliverySync.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("port.requestDownload("), "DeliverySync must request evicted iCloud files without blocking")
        XCTAssertFalse(source.contains("CloudFolder.download("), "DeliverySync must not call the polling CloudFolder.download")
    }

    func testWebViewsAppearOnlyInTheLiveCropAndThePlayer() throws {
        let allowed: Set<String> = ["LiveCropWebView.swift", "YouTubeEmbedPlayer.swift"]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("import WebKit") || source.contains("WKWebView") else {
                continue
            }
            XCTAssertTrue(
                allowed.contains(file.lastPathComponent),
                "\(file.lastPathComponent) opens a web view; only the live crop and the embedded player may, and a third place is a decision to write down here"
            )
        }
    }

    func testAppUsesSingleRedAccentInsteadOfSystemAccentColor() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                source.contains(".accentColor"),
                "\(file.lastPathComponent) uses .accentColor instead of Tokens.accent, which falls back to system blue without an AccentColor asset"
            )
        }
    }

    func testAlbumFanDoesNotNestGlassPlates() throws {
        let source = try contents(of: "Collections.swift")
        let fan = try XCTUnwrap(body(of: "private struct AlbumFan", in: source))
        XCTAssertFalse(
            fan.contains(".plate(in:") || fan.contains(".reedPlate(in:"),
            "AlbumFan nests Liquid Glass plates on its three mini-cards, which stalls sheet scrolling on macOS"
        )
        XCTAssertFalse(
            fan.contains(".drawingGroup("),
            "AlbumFan uses .drawingGroup(), which clips rotated and offset mini-cards at container bounds"
        )
    }

    func testCardListStaysDividerlessWithoutGiantGlassSlab() throws {
        let source = try contents(of: "ItemLayout.swift")
        let cardList = try XCTUnwrap(body(of: "struct CardList", in: source))
        XCTAssertFalse(cardList.contains("Divider("), "CardList must stay dividerless")
        XCTAssertFalse(cardList.contains(".plate("), "CardList must not wrap rows in one giant glass slab")
    }

    func testUnifiedArticleCardsShareOneLayout() throws {
        let source = try contents(of: "ItemTile.swift")
        let itemTile = try XCTUnwrap(body(of: "struct ItemTile:", in: source))
        XCTAssertFalse(itemTile.contains("TileCard("), "ItemTile must use one unified layout for cover and text-only cards")
        XCTAssertTrue(itemTile.contains("REEDTile("), "ItemTile must render through REEDTile with its Liquid Glass caption pill")
    }

    func testPullToRefreshUsesTheSameSyncAsForegroundActivation() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            for action in source.components(separatedBy: ".refreshable").dropFirst() {
                let refresh = try XCTUnwrap(body(of: "refreshable", in: "refreshable" + action))
                XCTAssertTrue(refresh.contains("await lifecycle.sync("), file.lastPathComponent)
            }
        }
    }

    func testMacCatalystAppRefreshPairsTitleAndSyncIndicator() throws {
        let chromeSource = try contents(of: "NavigationChrome.swift")
        let refreshSource = try contents(of: "AppRefresh.swift")
        XCTAssertFalse(
            chromeSource.contains("ToolbarItem(placement: .navigation)"),
            "NavigationChrome.swift must not place the Mac Catalyst sync spinner in .navigation between Settings and the tab bar"
        )
        XCTAssertTrue(
            chromeSource.contains("ToolbarItem(placement: .title)"),
            "NavigationChrome.swift must pair the Mac Catalyst title and sync indicator in .title"
        )
        XCTAssertTrue(
            try XCTUnwrap(body(of: "var syncIndicator:", in: refreshSource)).contains("lifecycle.requestSync("),
            "AppRefresh.swift must let the user tap the waiting iCloud icon to retry downloads"
        )
    }

    func testToolbarButtonsDoNotUsePrimaryTintFill() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                source.contains(".tint(.primary)"),
                "\(file.lastPathComponent) uses .tint(.primary), which renders toolbar buttons as solid black circles under Liquid Glass; style the label with .foregroundStyle(.primary) instead"
            )
        }
    }

    func testAllReaderMenusShareAppearanceControls() throws {
        let readerSettings = try contents(of: "ReaderSettings.swift")
        let readerMenu = try XCTUnwrap(body(of: "struct ReaderMenu", in: readerSettings))
        XCTAssertTrue(
            readerMenu.contains("ReaderAppearanceControls("),
            "ReaderMenu must reuse ReaderAppearanceControls instead of duplicating appearance controls"
        )
        XCTAssertTrue(
            readerMenu.contains("Menu {"),
            "ReaderMenu must stay a native Menu matching SpeedReader and VideoReaderView"
        )
        XCTAssertFalse(
            readerSettings.contains("ReaderOptionsPopover"),
            "ReaderSettings must not reintroduce a divergent custom popover alongside ReaderAppearanceControls"
        )
        for fileName in ["VideoReaderView.swift"] {
            let source = try contents(of: fileName)
            XCTAssertTrue(
                source.contains("ReaderAppearanceControls("),
                "\(fileName) must reuse ReaderAppearanceControls"
            )
        }
        let speedReader = try contents(of: "SpeedReader.swift")
        XCTAssertTrue(
            speedReader.contains("struct SpeedReaderMenuControls"),
            "SpeedReader must expose SpeedReaderMenuControls for ReaderMenu"
        )
        XCTAssertTrue(
            readerMenu.contains("SpeedReaderMenuControls("),
            "ReaderMenu must embed SpeedReaderMenuControls inline in Fast mode"
        )
        XCTAssertFalse(
            readerSettings.contains("Line Spacing") || readerSettings.contains("Column Width") || readerSettings.contains("SpeedSetting"),
            "ReaderSettings must not expose removed Line Spacing, Column Width, or per-kind speed profiles"
        )
        XCTAssertFalse(
            speedReader.contains("Menu(\"Pauses\""),
            "SpeedReader must not expose the removed Pauses submenu"
        )
        XCTAssertTrue(
            speedReader.contains("REEDSegmentedProgressLine("),
            "SpeedReader must render per-paragraph progress with REEDSegmentedProgressLine"
        )
    }

    func testSettingsToolbarButtonsAvoidAccentFill() throws {
        let chrome = try contents(of: "NavigationChrome.swift")
        let settingsButton = try XCTUnwrap(body(of: "struct SettingsToolbarButton", in: chrome))
        XCTAssertTrue(settingsButton.contains(".tint(nil)"))
        XCTAssertFalse(settingsButton.contains(".buttonStyle(.glass)"))
        for fileName in ["LibraryScreen.swift"] {
            let source = try contents(of: fileName)
            XCTAssertTrue(
                source.contains("SettingsToolbarButton {"),
                "\(fileName) must reuse SettingsToolbarButton"
            )
            XCTAssertFalse(
                source.contains(".sharedBackgroundVisibility(.hidden)"),
                "\(fileName) must keep the standard Liquid Glass toolbar circle on SettingsToolbarButton"
            )
        }
    }

    func testFolderFirstPrimaryStateNeverReadsJournalsOrWritesSyncedIndex() throws {
        let modelSource = try contents(of: "LibraryModel.swift") + "\n" + contents(of: "LibraryModel+Sync.swift")
        let syncSource = try contents(of: "LibrarySync.swift")
        let libraryFile = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/REEDCore/LibraryFile+LegacyDeliveries.swift")
        let diskSource = try String(contentsOf: libraryFile, encoding: .utf8)
        let deliveries = try XCTUnwrap(body(of: "func changedDeliveries(", in: diskSource))
        XCTAssertFalse(deliveries.contains("unreadJournalEvents("))
        XCTAssertFalse(syncSource.contains("refreshLocalCatalogCache("))
        XCTAssertFalse(modelSource.contains("PerArticleStateStore("))
        XCTAssertFalse(try contents(of: "LibraryImporter.swift").contains("scopeController"))
        for forbidden in ["unreadJournalEvents(", "replayingAnnotations(", "pendingRead(", "journal.merging("] {
            XCTAssertFalse(
                modelSource.contains(forbidden),
                "LibraryModel.swift reads journal state via \(forbidden)"
            )
            XCTAssertFalse(
                syncSource.contains(forbidden),
                "LibrarySync.swift reads journal state via \(forbidden) instead of per-article state.json"
            )
        }
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                source.contains("\"index.json\""),
                "\(file.lastPathComponent) references synced index.json"
            )
        }
    }

    func testLibraryDeliveriesParsesEachArchiveOnce() throws {
        let source = try contents(of: "LibraryImporter.swift")
        XCTAssertFalse(
            source.contains("validateDelivery("),
            "LibraryImporter.swift still performs a separate dry-validation TAR parse before importing"
        )
        XCTAssertTrue(
            source.contains("prepareCloudDelivery("),
            "LibraryImporter.swift must use single-parse prepareCloudDelivery"
        )
    }

    func testRemoteImagesUseBoundedImagePipeline() throws {
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("AsyncImage("), "\(file.lastPathComponent) bypasses ImageFiles")
        }
    }

    func testImportActivityDoesNotSwallowTaskSubmissionFailure() throws {
        let activityURL = try AppSources.file(named: "ImportActivity.swift")
        let source = try String(contentsOf: activityURL, encoding: .utf8)
        XCTAssertFalse(
            source.contains("try? await BGTaskScheduler.shared.submitTaskRequest"),
            "ImportActivity.swift swallows submitTaskRequest errors and leaves state stuck in .requested"
        )
    }

    func testVideoTranscriptDoesNotRebuildEnumeratedArrayOnRender() throws {
        let source = try contents(of: "VideoReaderView.swift")
        XCTAssertFalse(
            source.contains("video.cues.enumerated()"),
            "VideoReaderView.swift allocates a new enumerated array on every cue update"
        )
    }

    func testWindowRootHasSingleStartupRouteResolver() throws {
        let source = try contents(of: "REEDApp.swift")
        let occurrences = source.components(separatedBy: ".onChange(of: library.phase)").count - 1
        XCTAssertEqual(
            occurrences,
            1,
            "REEDApp.swift must resolve startup routes in one deterministic .onChange(of: library.phase) handler"
        )
    }

    func testErrorSurfacesStayQuietAndAvoidInlineDeveloperChrome() throws {
        let itemTile = try contents(of: "ItemTile.swift")
        let importJobTile = try contents(of: "ImportJobTile.swift")
        let itemList = try contents(of: "ItemList.swift")
        let libraryScreen = try contents(of: "LibraryScreen.swift")
        let audioBar = try contents(of: "AudioNarrationView.swift")

        XCTAssertFalse(itemTile.contains("JobInlineActions"), "ItemTile.swift must keep secondary job actions in contextMenu")
        XCTAssertFalse(importJobTile.contains("JobInlineActions"), "ImportJobTile.swift must keep secondary job actions in contextMenu")
        XCTAssertFalse(itemList.contains("JobInlineActions"), "ItemList.swift must keep secondary job actions in contextMenu")
        XCTAssertFalse(itemTile.contains("WarningBanner"), "ItemTile.swift must not define full-width WarningBanner chrome")
        XCTAssertFalse(importJobTile.contains("WarningBanner"), "ImportJobTile.swift must not define full-width WarningBanner chrome")
        XCTAssertFalse(libraryScreen.contains("WarningBanner"), "LibraryScreen.swift must not render WarningBanner above the grid")
        XCTAssertFalse(
            importJobTile.contains("exclamationmark.triangle.fill"),
            "JobStatus must not duplicate the tile corner warning icon"
        )
        XCTAssertFalse(
            audioBar.contains(".buttonStyle(.bordered)"),
            "AudioNarrationView.swift must not use inline bordered buttons"
        )
    }

    func testDesignSystemIsSingleSourceOfUIPrimitives() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let coreFiles = try FileManager.default.subpathsOfDirectory(atPath: root.appending(path: "Sources/REEDCore").path)
        for relative in coreFiles where relative.hasSuffix(".swift") {
            let source = try String(contentsOf: root.appending(path: "Sources/REEDCore/\(relative)"), encoding: .utf8)
            XCTAssertFalse(
                source.contains("import SwiftUI"),
                "Sources/REEDCore/\(relative) must not import SwiftUI; UI primitives belong in Packages/REEDDesignSystem"
            )
        }

        let serverTheme = root.appending(path: "App/REEDServer/Sources/REEDServer/ServerTheme.swift")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: serverTheme.path),
            "ServerTheme.swift must stay removed; REEDServer consumes Packages/REEDDesignSystem directly"
        )

        let tokensFile = root.appending(path: "App/REED/App/Tokens.swift")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tokensFile.path),
            "Tokens.swift must stay removed; App/REED consumes Packages/REEDDesignSystem directly"
        )

        let designFiles = try FileManager.default.subpathsOfDirectory(
            atPath: root.appending(path: "Packages/REEDDesignSystem/Sources").path
        )
        for relative in designFiles where relative.hasSuffix(".swift") {
            let source = try String(
                contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/\(relative)"),
                encoding: .utf8
            )
            XCTAssertFalse(
                source.contains("#available"),
                "Packages/REEDDesignSystem/Sources/\(relative) must not carry #available Liquid Glass fallbacks"
            )
        }

        let widgetLayout = try String(
            contentsOf: root.appending(path: "App/Activity/WidgetLayout.swift"),
            encoding: .utf8
        )
        for forbidden in ["struct ProgressLine", "struct WidgetSectionHeader"] {
            XCTAssertFalse(
                widgetLayout.contains(forbidden),
                "WidgetLayout.swift must not redefine \(forbidden); import it from REEDDesignSystem"
            )
        }
    }

    func testFirstTextBaselineHStacksDoNotContainSpinners() throws {
        let marker = "HStack(alignment: .firstTextBaseline"
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            var cursor = source.startIndex
            while let range = source.range(of: marker, range: cursor ..< source.endIndex) {
                let blockEnd = source.index(
                    range.upperBound,
                    offsetBy: 400,
                    limitedBy: source.endIndex
                ) ?? source.endIndex
                let snippet = String(source[range.lowerBound ..< blockEnd])
                XCTAssertFalse(
                    snippet.contains("ProgressView("),
                    "\(file.lastPathComponent) puts ProgressView inside HStack(alignment: .firstTextBaseline); use .center"
                )
                cursor = range.upperBound
            }
        }
    }

    func testPopoverScrollViewsConstrainTheirSize() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let serverMenuURL = root.appending(path: "App/REEDServer/Sources/REEDServer/ServerMenuView.swift")
        let serverMenu = try String(contentsOf: serverMenuURL, encoding: .utf8)
        if serverMenu.contains("ScrollView") {
            XCTAssertTrue(
                serverMenu.contains(".frame(height:") || serverMenu.contains(".frame(minHeight:"),
                "ServerMenuView.swift ScrollView must constrain explicit height so MenuBarExtra does not collapse it"
            )
        }
    }

    func testDestructiveIconButtonsMatchTheirTintAndContextLinksCarryIcons() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appRoot = root.appending(path: "App/REED")
        let enumerator = FileManager.default.enumerator(at: appRoot, includingPropertiesForKeys: nil)
        var untintedDestructive: [String] = []
        var iconlessLinks: [String] = []

        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else {
                continue
            }
            let lines = try String(contentsOf: fileURL, encoding: .utf8).components(separatedBy: "\n")
            for index in lines.indices {
                let line = lines[index]
                if line.contains("role: .destructive"), line.contains("systemImage:") {
                    let window = lines[index ..< min(index + 8, lines.count)].joined(separator: "\n")
                    if !window.contains(".tint(REEDColor.destructive)") {
                        untintedDestructive.append("\(fileURL.lastPathComponent):\(index + 1)")
                    }
                }
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("Link(\""),
                   !line.contains("systemImage:") {
                    let preceding = lines[max(0, index - 8) ... index].joined(separator: "\n")
                    if preceding.contains(".contextMenu") {
                        iconlessLinks.append("\(fileURL.lastPathComponent):\(index + 1)")
                    }
                }
            }
        }

        XCTAssertEqual(
            untintedDestructive,
            [],
            "Destructive buttons with icons must set .tint(REEDColor.destructive) so icon and text match"
        )
        XCTAssertEqual(
            iconlessLinks,
            [],
            "Context-menu Links must render a Label with an icon"
        )
    }

    func testCardsReuseDesignSystemWidthAndScaledThumbnail() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scanRoots = [
            root.appending(path: "App/REED"),
            root.appending(path: "App/Activity"),
            root.appending(path: "Packages/REEDDesignSystem/Sources"),
        ]
        let forbiddenTokens = [
            "idealWidth: 170",
            "width / 170",
            "?? 170",
            "REEDRadius.cover",
            "coverRadius",
        ]
        var violations: [String] = []

        for scanRoot in scanRoots {
            let enumerator = FileManager.default.enumerator(at: scanRoot, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else {
                    continue
                }
                let lines = try String(contentsOf: fileURL, encoding: .utf8).components(separatedBy: "\n")
                for index in lines.indices {
                    let line = lines[index]
                    for token in forbiddenTokens where line.contains(token) {
                        violations.append("\(fileURL.lastPathComponent):\(index + 1): \(token)")
                    }
                }
            }
        }

        let widgetSource = try String(
            contentsOf: root.appending(path: "App/Activity/ContinueWidget.swift"),
            encoding: .utf8
        ) + "\n" + String(
            contentsOf: root.appending(path: "App/Activity/ContinueWidgetViews.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            widgetSource.contains("REEDCardThumbnail("),
            "ContinueWidget must reuse REEDCardThumbnail instead of reimplementing card cover geometry"
        )
        XCTAssertTrue(
            widgetSource.contains("REEDRow("),
            "ContinueWidget must reuse REEDRow for cover and label layout"
        )
        XCTAssertTrue(
            widgetSource.contains("REEDTypography.widgetTitle"),
            "ContinueWidget must reuse REEDTypography widget tokens"
        )
        XCTAssertTrue(
            widgetSource.contains("REEDTypography.widgetMeta"),
            "ContinueWidget must reuse REEDTypography.widgetMeta"
        )
        XCTAssertFalse(
            widgetSource.contains("alignment: .center"),
            "ContinueWidget rows must align to the top of each slot like ItemRow"
        )
        XCTAssertFalse(
            widgetSource.contains("if item.progress > 0"),
            "ContinueWidget must show a progress bar for every Continue item including 0%"
        )
        let readerSource = try String(contentsOf: root.appending(path: "App/REED/Reader/ReaderContentsOverlay.swift"), encoding: .utf8)
        XCTAssertFalse(
            readerSource.contains("Text(\"Contents\")"),
            "ContentsOverlay must not duplicate a Contents header beneath the navigation title"
        )
        let statusSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStatus.swift"),
            encoding: .utf8
        )
        let tileSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDTile.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            statusSource.contains("\\u{00A0}\\u{00A0}\\(count.formatted(.number))"),
            "REEDCountTitle must render counts inline immediately after the last line of wrapped titles"
        )
        if let pillRange = tileSource.range(of: "func reedCaptionPill(") {
            let pillEnd = tileSource.index(
                pillRange.lowerBound,
                offsetBy: min(900, tileSource.distance(from: pillRange.lowerBound, to: tileSource.endIndex))
            )
            let pillSlice = tileSource[pillRange.lowerBound ..< pillEnd]
            XCTAssertTrue(
                pillSlice.contains(".glassEffect("),
                "reedCaptionPill must keep its Liquid Glass effect for readability over card covers and excerpts"
            )
            if let glassRange = pillSlice.range(of: ".glassEffect("),
               let progressRange = pillSlice.range(of: ".reedProgressLine(") {
                XCTAssertLessThan(
                    glassRange.lowerBound,
                    progressRange.lowerBound,
                    "reedCaptionPill must apply .glassEffect before .reedProgressLine so Liquid Glass vibrancy does not mute the progress bar"
                )
            }
        } else {
            XCTFail("Missing reedCaptionPill definition in REEDTile.swift")
        }
        XCTAssertEqual(
            violations,
            [],
            "Card width and scaled corner radius must come from REEDMetrics.cardIdealWidth and REEDRadius.scaledTile(forWidth:)"
        )
    }

    func testTitleCountsReuseREEDCountTitleWithSingleAxisColorHierarchy() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let searchSource = try String(contentsOf: AppSources.file(named: "SearchResults.swift"), encoding: .utf8)
        let shelfSource = try String(contentsOf: AppSources.file(named: "ShelfScreen.swift"), encoding: .utf8)
        let blockSource = try String(contentsOf: AppSources.file(named: "BlockView.swift"), encoding: .utf8)

        XCTAssertTrue(
            searchSource.contains("REEDCountTitle("),
            "SearchResults must reuse REEDCountTitle for title and hit count headers"
        )
        XCTAssertTrue(
            shelfSource.contains("REEDCountTitle("),
            "ShelfScreen must reuse REEDCountTitle for title and annotation count headers"
        )
        XCTAssertFalse(
            searchSource.contains("format: .number"),
            "SearchResults must not hand-roll inline numeric counts outside REEDCountTitle"
        )
        XCTAssertFalse(
            shelfSource.contains("format: .number"),
            "ShelfScreen must not hand-roll inline numeric counts outside REEDCountTitle"
        )
        if let headingStart = blockSource.range(of: "struct HeadingView:") {
            let headingSlice = blockSource[headingStart.lowerBound...]
            XCTAssertFalse(
                headingSlice.prefix(1200).contains(".font(.subheadline.monospacedDigit())"),
                "HeadingView folded count must match the heading font and vary only color"
            )
        } else {
            XCTFail("Missing HeadingView in BlockView.swift")
        }
        if let noteStart = shelfSource.range(of: "private func note(") {
            let noteSlice = shelfSource[noteStart.lowerBound...]
            XCTAssertTrue(
                noteSlice.prefix(600).contains(".fill(.thickMaterial)"),
                "Shelf annotation comment must keep its blurred material background"
            )
        } else {
            XCTFail("Missing note(_:alone:) in ShelfScreen.swift")
        }
    }

    func testAnnotationCardFollowsReaderFontAndReadSwipeKeepsSmoothIdentity() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let shelfSource = try String(contentsOf: AppSources.file(named: "ShelfScreen.swift"), encoding: .utf8)
        let blockSource = try String(contentsOf: AppSources.file(named: "PlateView.swift"), encoding: .utf8)
        let coordinatorSource = try String(contentsOf: AppSources.file(named: "ReaderCoordinator.swift"), encoding: .utf8)

        XCTAssertTrue(
            shelfSource.contains("@AppStorage(ReaderAppearance.fontKey)"),
            "AnnotationCard must read ReaderAppearance.fontKey so Shelf annotations follow the reader font"
        )
        XCTAssertFalse(
            shelfSource.contains(".font(.system(.callout, design: .serif))"),
            "AnnotationCard must not hardcode a serif font instead of the selected reader font"
        )
        XCTAssertTrue(
            shelfSource.contains(".font(readerFont.font(.callout))"),
            "AnnotationCard quote must apply readerFont.font(.callout)"
        )
        XCTAssertTrue(
            shelfSource.contains(".font(readerFont.font(.callout).weight(.semibold))"),
            "AnnotationCard note must apply readerFont.font(.callout).weight(.semibold)"
        )

        if let grayedStart = blockSource.range(of: "func grayed(") {
            let grayedSlice = blockSource[grayedStart.lowerBound...]
            XCTAssertFalse(
                grayedSlice.prefix(900).contains("else if readShare >= 1"),
                "grayed(_:) must keep readShare 0 and 1 in the same opacity branch so view identity stays stable during read swipes"
            )
        } else {
            XCTFail("Missing grayed(_:) in BlockView.swift")
        }

        XCTAssertFalse(
            blockSource.contains("if offset > 0 {\n                readButton"),
            "PlateView must keep readButton mounted so releasing a swipe collapses it smoothly with the plate spring"
        )

        let readerSettingsSource = try String(contentsOf: AppSources.file(named: "ReaderSettings.swift"), encoding: .utf8)
        let readerAppearanceSource = try String(contentsOf: AppSources.file(named: "ReaderAppearance.swift"), encoding: .utf8)
            + "\n"
            + String(contentsOf: AppSources.file(named: "ReaderAppearanceViews.swift"), encoding: .utf8)
        let lineSource = try String(contentsOf: AppSources.file(named: "ReadingLineView.swift"), encoding: .utf8)
        XCTAssertFalse(
            readerSettingsSource.contains("Scroll Line to Top"),
            "ReaderMenu must not expose the removed Scroll Line to Top toggle"
        )
        XCTAssertFalse(
            readerAppearanceSource.contains("lineAutoScrollKey"),
            "ReaderAppearance must not define the removed lineAutoScrollKey"
        )
        XCTAssertFalse(
            lineSource.contains("lineAutoScrollKey"),
            "ReadingLineView must not reference the removed lineAutoScrollKey"
        )
        let fontScaleRange = try XCTUnwrap(readerAppearanceSource.range(of: ".textual.fontScale(scale)"))
        let bodyFontRange = try XCTUnwrap(readerAppearanceSource.range(of: ".font(font.font(.body))"))
        XCTAssertLessThan(
            fontScaleRange.lowerBound,
            bodyFontRange.lowerBound,
            "ReaderAppearanceModifier must apply .textual.fontScale(scale) inside .font(font.font(.body)) so scaling is never overwritten"
        )

        if let animationStart = coordinatorSource.range(of: "private func animation(for action: ReaderAction)") {
            let animationSlice = coordinatorSource[animationStart.lowerBound...]
            let nilCase = try XCTUnwrap(animationSlice.range(of: "case .toggleSection"))
            let animatedCases = String(animationSlice[..<nilCase.lowerBound])
            XCTAssertTrue(
                animatedCases.contains("case .readThrough:"),
                "ReaderCoordinator must animate .readThrough instead of overriding the swipe spring with nil"
            )
        } else {
            XCTFail("Missing animation(for:) in ReaderCoordinator.swift")
        }
    }

    func testContinueWidgetRestoresTwoQuarterLeadAndSkipsLeadCoverSlot() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let widgetSource = try String(contentsOf: root.appending(path: "App/Activity/ContinueWidgetViews.swift"), encoding: .utf8)

        XCTAssertTrue(
            widgetSource.contains("unit * 2 + REEDSpacing.md"),
            "Featured Continue widget row must take two row units (2/4 of the large widget)"
        )
        XCTAssertTrue(
            widgetSource.contains("reserveCoverSlot: !isFeatured && reservesCompactCoverSlot"),
            "Featured Continue widget row must not reserve an empty cover slot when it has no cover"
        )
        XCTAssertTrue(
            widgetSource.contains("skipFeatured: true"),
            "Extra-large Continue widget left column must exclude the featured row from compact cover-slot reservation"
        )
    }

    func testSearchStreamsWithoutDuplicatingMaterialHeadersAndBinarySettingsMatch() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let searchSource = try String(contentsOf: AppSources.file(named: "SearchResults.swift"), encoding: .utf8)
        let settingsSource = try String(contentsOf: AppSources.file(named: "SettingsScreen.swift"), encoding: .utf8)

        if let articleSectionStart = searchSource.range(of: "private func articleSection(") {
            let sectionSlice = searchSource[articleSectionStart.lowerBound...]
            let emptyBranch = try XCTUnwrap(sectionSlice.range(of: "if visibleWells.isEmpty"))
            let elseBranch = try XCTUnwrap(sectionSlice.range(of: "} else {"))
            XCTAssertFalse(
                sectionSlice[..<emptyBranch.lowerBound].contains("articleHeader(articleGroup)"),
                "SearchResults must not draw articleHeader above a bare ItemTile card"
            )
            XCTAssertTrue(
                sectionSlice[elseBranch.upperBound...].prefix(200).contains("articleHeader(articleGroup)"),
                "SearchResults must draw articleHeader only when match wells are shown"
            )
        } else {
            XCTFail("Missing articleSection in SearchResults.swift")
        }

        let searchRunnerSource = try String(contentsOf: AppSources.file(named: "SearchExecutionRunner.swift"), encoding: .utf8)
        XCTAssertTrue(
            searchRunnerSource.contains("library.search(query) { incomingHits in"),
            "SearchExecutionRunner must pass a streaming yield closure to library.search"
        )
        XCTAssertTrue(
            settingsSource.contains("LayoutPicker(selection: $layout, presentation: .segmented)"),
            "SettingsScreen must present the binary Layout choice as a segmented control matching Reading Line Handle"
        )
    }

    func testVideoStageHugsFittedAspectRatioFromLiveGeometry() throws {
        let source = try contents(of: "VideoReaderView.swift")
        XCTAssertFalse(
            source.contains(".aspectRatio(16 / 9"),
            "VideoReaderView.swift must size the stage from VideoStageLayout and reported video aspect ratio, not hardcoded 16 / 9"
        )
        XCTAssertTrue(
            source.contains("VideoStageLayout.compute("),
            "VideoReaderView.swift must compute layout synchronously from GeometryReader via VideoStageLayout"
        )
        XCTAssertFalse(
            source.contains("@State private var containerSize"),
            "VideoReaderView.swift must not cache containerSize in @State across rotations"
        )
        XCTAssertFalse(
            source.contains("@State private var stageHeight"),
            "VideoReaderView.swift must not cache stageHeight in @State across rotations"
        )
        XCTAssertTrue(
            source.contains("GeometryReader"),
            "VideoReaderView.swift must drive stage and captions geometry directly from GeometryReader"
        )
    }

    func testContentsOverlayStaysTranslucentWithTrailingCountsAndTitleMorph() throws {
        let source = try contents(of: "MaterialReader.swift")
        let overlaySource = try contents(of: "ReaderContentsOverlay.swift")
        let sectionTitleStart = try XCTUnwrap(source.range(of: "private struct SectionTitleButton:"))
        let overlayStart = try XCTUnwrap(overlaySource.range(of: "struct ContentsOverlay:"))
        let revealStart = try XCTUnwrap(overlaySource.range(of: "private struct ContentsRevealRow:"))

        let sectionTitleSlice = String(source[sectionTitleStart.lowerBound...])
        let overlaySlice = String(overlaySource[overlayStart.lowerBound ..< revealStart.lowerBound])

        XCTAssertFalse(
            overlaySlice.contains("ultraThinMaterial"),
            "ContentsOverlay must keep blurred article text visible instead of an opaque frosted backdrop"
        )
        XCTAssertFalse(
            overlaySlice.contains("checkmark"),
            "ContentsOverlay must not render a checkmark next to the active heading"
        )
        XCTAssertFalse(
            overlaySlice.contains(".move(edge: .top)"),
            "ContentsOverlay must use progressive top-to-bottom reveal instead of a top-slide transition"
        )
        let contentsMountSlice = try XCTUnwrap(source.range(of: "if isContentsMounted")).upperBound
        let findBarSlice = try XCTUnwrap(source.range(of: "if reader.state.speedStart == nil, reader.state.find != nil")).lowerBound
        XCTAssertFalse(
            String(source[contentsMountSlice ..< findBarSlice]).contains(".move(edge: .top)"),
            "MaterialReader must mount ContentsOverlay without a top-slide transition"
        )
        XCTAssertTrue(
            overlaySlice.contains("REEDTypography.sectionTitle"),
            "ContentsOverlay must display the article title as the largest header"
        )
        XCTAssertTrue(
            overlaySlice.contains("ContentsChapterBars("),
            "ContentsOverlay must render horizontal scrollable chapter read-progress bars instead of inline counts"
        )
        let barsStart = try XCTUnwrap(overlaySource.range(of: "private struct ContentsChapterBars:"))
        let barsSlice = String(overlaySource[barsStart.lowerBound ..< revealStart.lowerBound])
        XCTAssertTrue(
            barsSlice.contains("Circle()"),
            "ContentsChapterBars must render circular chapter progress dots"
        )
        XCTAssertFalse(
            barsSlice.contains("dotSize * share"),
            "ContentsChapterBars must render binary read or unread dots instead of half-filled dots"
        )
        XCTAssertFalse(
            source.contains("ContentsTitleFlight"),
            "MaterialReader must not run cross-bar flying heading animations"
        )
        XCTAssertTrue(
            source.contains("private func dismissAndJump(to headingPiece: Int)"),
            "MaterialReader must close Contents cleanly via dismissAndJump when jumping to a heading"
        )
        XCTAssertTrue(
            overlaySlice.contains("disablesScrollToTop: true"),
            "ContentsOverlay must disable UIKit scrollsToTop inside its own scroll list"
        )
        XCTAssertFalse(
            overlaySlice.contains(".lineLimit(3)"),
            "ContentsOverlay must let long heading titles wrap without truncation"
        )
        XCTAssertTrue(
            sectionTitleSlice.contains("ContentsChevronButton"),
            "MaterialReader must separate the leading title from the trailing disclosure chevron button"
        )
        let sessionSource = try contents(of: "ReadingSession.swift")
        XCTAssertTrue(
            sessionSource.contains(".setRead(true, itemID:"),
            "ReadingSession.completeArticle must mark items read via the single read state"
        )
        XCTAssertFalse(
            sessionSource.contains(".setArchived"),
            "ReadingSession must not write a separate archive flag"
        )
        let itemActionsSource = try contents(of: "ItemActions.swift")
        XCTAssertTrue(
            itemActionsSource.contains("menuPlan.markRead ? \"Mark Read\" : \"Mark Unread\""),
            "ItemActions must expose one Mark Read / Mark Unread action"
        )
        XCTAssertFalse(
            itemActionsSource.contains("\"Unarchive\"") || itemActionsSource.contains("\"Archive\"") || itemActionsSource.contains(".setArchived"),
            "ItemActions must not expose a duplicate Archive / Unarchive action"
        )
        let shelfSource = try contents(of: "ShelfScreen.swift")
        XCTAssertTrue(shelfSource.contains("struct ReadScreen: View"))
        XCTAssertFalse(shelfSource.contains("ArchiveScreen") || shelfSource.contains("ShelfSection(\"Archive\""))
        XCTAssertFalse(
            overlaySlice.contains("format: .number"),
            "ContentsOverlay must not render numeric paragraph counts next to headings"
        )
        XCTAssertFalse(
            overlaySlice.contains("matchedGeometryEffect("),
            "ContentsOverlay must not rely on matchedGeometryEffect across the UIKit navigation bar boundary"
        )
        XCTAssertTrue(
            sessionSource.contains("disablesScrollToTop: true"),
            "ReadingSession must disable UIKit scrollsToTop so taps near the navigation bar title never jump to the top"
        )
    }

    func testFloatingBarAndAudioNarrationIsolateVibrancyAndUseDesignTokens() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let surfaceSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDSurface.swift"),
            encoding: .utf8
        )
        let floatingStart = try XCTUnwrap(surfaceSource.range(of: "case let .floatingBar(cornerRadius):"))
        let floatingEnd = try XCTUnwrap(surfaceSource.range(of: "case .floatingCapsule:"))
        let floatingSlice = surfaceSource[floatingStart.lowerBound ..< floatingEnd.lowerBound]
        let backgroundRange = try XCTUnwrap(floatingSlice.range(of: ".background {"))
        let glassRange = try XCTUnwrap(floatingSlice.range(of: ".glassEffect("))
        XCTAssertLessThan(
            backgroundRange.lowerBound,
            glassRange.lowerBound,
            "REEDSurface.floatingBar must place .glassEffect inside .background so content stays outside vibrancy"
        )

        let controlsSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDControls.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(
            controlsSource.contains("case plainSecondary"),
            "REEDIconButtonVariant must expose plainSecondary so callers do not override .primary from outside"
        )

        let narrationSource = try contents(of: "AudioNarrationView.swift")
        let closeBody = try XCTUnwrap(body(of: "private var closeButton: some View", in: narrationSource))
        XCTAssertTrue(
            closeBody.contains("variant: .plainSecondary"),
            "AudioNarrationBar closeButton must use variant: .plainSecondary"
        )
        XCTAssertFalse(
            closeBody.contains(".foregroundStyle(.secondary)"),
            "AudioNarrationBar closeButton must not attach .foregroundStyle(.secondary) outside REEDIconButton"
        )
        let preparingBody = try XCTUnwrap(body(of: "private func preparingContent(", in: narrationSource))
        XCTAssertTrue(
            preparingBody.contains("REEDProgressLine("),
            "AudioNarrationBar preparingContent must use REEDProgressLine for determinate progress"
        )
        let playbackBody = try XCTUnwrap(body(of: "private func playbackContent(", in: narrationSource))
        XCTAssertTrue(
            playbackBody.contains("gobackward.10") && playbackBody.contains("goforward.10"),
            "AudioNarrationBar must use 10-second skip controls"
        )
        XCTAssertFalse(
            playbackBody.contains("gobackward.15") || playbackBody.contains("goforward.15"),
            "AudioNarrationBar must not keep legacy 15-second skip controls"
        )
        XCTAssertTrue(
            playbackBody.contains("NarrationState.skipInterval"),
            "AudioNarrationBar must drive skip buttons from NarrationState.skipInterval"
        )
        let sessionSource = try contents(of: "ReadingSession.swift")
        XCTAssertTrue(
            sessionSource.contains("ReaderCoordinator.clampedContentOffsetY("),
            "ReadingSession must reuse ReaderCoordinator.clampedContentOffsetY for scroll clamping"
        )
        XCTAssertTrue(
            sessionSource.contains("reader.noteUserScroll()"),
            "ReadingSession must notify ReaderCoordinator when the user scrolls manually"
        )
    }

    func testProgressLinesReuseREEDProgressLineWithoutLinearProgressViewOrAlias() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scanRoots = [
            root.appending(path: "App/REED"),
            root.appending(path: "Packages/REEDDesignSystem/Sources"),
        ]
        var linearViolations: [String] = []
        var aliasViolations: [String] = []

        for scanRoot in scanRoots {
            let enumerator = FileManager.default.enumerator(at: scanRoot, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else {
                    continue
                }
                let lines = try String(contentsOf: fileURL, encoding: .utf8).components(separatedBy: "\n")
                for index in lines.indices {
                    let line = lines[index]
                    if line.contains(".progressViewStyle(.linear)") || line.contains("ProgressView(value:") {
                        linearViolations.append("\(fileURL.lastPathComponent):\(index + 1)")
                    }
                    if scanRoot.lastPathComponent == "REED" {
                        if line.contains("ProgressLine(") || line.contains("ProgressLine.") {
                            if !line.contains("REEDProgressLine") && !line.contains("REEDSegmentedProgressLine") {
                                aliasViolations.append("\(fileURL.lastPathComponent):\(index + 1)")
                            }
                        }
                    }
                }
            }
        }

        XCTAssertEqual(
            linearViolations,
            [],
            "App/REED and REEDDesignSystem must use REEDProgressLine instead of linear ProgressView"
        )
        XCTAssertEqual(
            aliasViolations,
            [],
            "App/REED must use REEDProgressLine directly instead of the widget ProgressLine alias"
        )
    }

    func testViewOptionsMenusShareOneComponentWithGroupBeforeSort() throws {
        let menuSource = try contents(of: "ViewOptionsMenu.swift")
        let menuBody = try XCTUnwrap(body(of: "struct ViewOptionsMenu<", in: menuSource))
        let groupIndex = try XCTUnwrap(menuBody.range(of: "groupSection"))
        let sortIndex = try XCTUnwrap(menuBody.range(of: "Section(\"Sort By\")"))
        XCTAssertLessThan(
            groupIndex.lowerBound,
            sortIndex.lowerBound,
            "ViewOptionsMenu must order Group By before Sort By"
        )
        XCTAssertTrue(
            menuBody.contains("\"eye\""),
            "ViewOptionsMenu must use the eye system image"
        )
        XCTAssertTrue(
            menuBody.contains("REEDIconButtonSize.control.points"),
            "ViewOptionsMenu inline button must use REEDIconButtonSize.control.points square frame"
        )

        let librarySource = try contents(of: "LibraryScreen.swift")
        let searchSource = try contents(of: "SearchResults.swift")
        let arrangedSource = try contents(of: "ArrangedItems.swift")

        XCTAssertTrue(librarySource.contains("ViewOptionsMenu("))
        XCTAssertTrue(searchSource.contains("ViewOptionsMenu("))
        XCTAssertTrue(arrangedSource.contains("ViewOptionsMenu("))
        XCTAssertFalse(librarySource.contains("struct CollectionOptions"))
        XCTAssertFalse(searchSource.contains("arrow.up.arrow.down"))
        XCTAssertFalse(arrangedSource.contains("Menu(\"View Options\""))
    }

    private func closure(from openBrace: String.Index, in source: String) -> String? {
        var depth = 0
        var index = openBrace
        while index < source.endIndex {
            let character = source[index]
            if character == "{" {
                depth += 1
            }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[openBrace...index])
                }
            }
            index = source.index(after: index)
        }
        return nil
    }

    func testStateMessagesReuseREEDStateMessageAndDropCopyErrorDetails() throws {
        var unavailableViolations: [String] = []
        var copyErrorViolations: [String] = []

        for fileURL in try AppSources.files() {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            if source.contains("ContentUnavailableView") {
                unavailableViolations.append(fileURL.lastPathComponent)
            }
            if source.contains("Copy Error Details") {
                copyErrorViolations.append(fileURL.lastPathComponent)
            }
        }

        XCTAssertEqual(
            unavailableViolations,
            [],
            "App screens must reuse REEDStateMessage instead of ContentUnavailableView"
        )
        XCTAssertEqual(
            copyErrorViolations,
            [],
            "Copy Error Details has been removed across App/REED"
        )

        var deliveryURLViolations: [String] = []
        for fileURL in try AppSources.files() {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            if source.contains("deliveryURL(") {
                deliveryURLViolations.append(fileURL.lastPathComponent)
            }
        }
        XCTAssertEqual(
            deliveryURLViolations,
            [],
            "App/REED must read items/<hash>/package.json via packageFileURL instead of legacy deliveryURL"
        )

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let componentsURL = root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStateMessage.swift")
        let componentsSource = try String(contentsOf: componentsURL, encoding: .utf8)
        let stateMessageBody = try XCTUnwrap(body(of: "public struct REEDStateMessage<", in: componentsSource))
        XCTAssertTrue(stateMessageBody.contains("alignment: .leading"))
        XCTAssertTrue(stateMessageBody.contains(".multilineTextAlignment(.leading)"))
    }

    func testScrollToTopDisablerLivesInsideScrollViewContent() throws {
        let source = try contents(of: "PlateScrollList.swift")
        let scrollRange = try XCTUnwrap(source.range(of: "ScrollView {"))
        let edgeEffectRange = try XCTUnwrap(source.range(of: ".scrollEdgeEffectStyle("))
        let disablerRange = try XCTUnwrap(source.range(of: "ScrollToTopDisabler("))
        XCTAssertGreaterThan(
            disablerRange.lowerBound,
            scrollRange.upperBound,
            "ScrollToTopDisabler must live inside ScrollView so its ancestor walk finds the UIScrollView"
        )
        XCTAssertLessThan(
            disablerRange.lowerBound,
            edgeEffectRange.lowerBound,
            "ScrollToTopDisabler must be placed before ScrollView closes, not on ScrollView's outer background"
        )
    }

    func testCornerBadgesOverflowIconsSectionTitlesAndPlaceholderToken() throws {
        let selectionSource = try contents(of: "ItemSelectionViews.swift")
        let collectionsSource = try contents(of: "Collections.swift")
        let arrangedSource = try contents(of: "ArrangedItems.swift")
        let itemTileSource = try contents(of: "ItemTile.swift")

        XCTAssertTrue(selectionSource.contains("REEDCornerBadge("))
        XCTAssertTrue(collectionsSource.contains("REEDCornerBadge("))
        XCTAssertFalse(selectionSource.contains(".background(.ultraThinMaterial"))
        XCTAssertTrue(arrangedSource.contains("REEDTypography.sectionTitle"))
        XCTAssertFalse(arrangedSource.contains(".font(.title2.weight(.black))"))
        XCTAssertTrue(itemTileSource.contains("REEDColor.imagePlaceholder"))

        var ellipsisViolations: [String] = []
        var placeholderViolations: [String] = []
        for fileURL in try AppSources.files() {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            if source.contains("\"ellipsis.circle\"") {
                ellipsisViolations.append(fileURL.lastPathComponent)
            }
            if source.contains("Color.secondary.opacity(0.1)") {
                placeholderViolations.append(fileURL.lastPathComponent)
            }
        }

        XCTAssertEqual(
            ellipsisViolations,
            [],
            "Toolbar overflow menus must standardize on ellipsis instead of ellipsis.circle"
        )
        XCTAssertEqual(
            placeholderViolations,
            [],
            "App/REED must use REEDColor.imagePlaceholder instead of hardcoded Color.secondary.opacity(0.1)"
        )
    }

    func testContentsOverlayDerivesReadStateFromSectionShares() throws {
        let source = try contents(of: "ReaderContentsOverlay.swift")
        let overlayStart = try XCTUnwrap(source.range(of: "struct ContentsOverlay:"))
        let revealStart = try XCTUnwrap(source.range(of: "private struct ContentsRevealRow:"))
        let overlaySlice = String(source[overlayStart.lowerBound ..< revealStart.lowerBound])

        let helperBody = try XCTUnwrap(
            body(of: "private func isSectionRead(", in: overlaySlice),
            "ContentsOverlay must define one isSectionRead helper for both heading rows and the article title header"
        )
        XCTAssertTrue(
            helperBody.contains("shares.contains { $0 >= 1 }"),
            "isSectionRead must dim a heading once at least one dot in its section is fully read"
        )
        XCTAssertTrue(
            helperBody.contains("furthestReadPiece"),
            "isSectionRead must dim an empty heading or title when content after it has already been read"
        )
        XCTAssertTrue(
            helperBody.contains("activeHeadingPiece.map { headingPiece < $0 } ?? false"),
            "isSectionRead must fall back to activeHeadingPiece only when shares is empty"
        )
        XCTAssertFalse(
            overlaySlice.contains("let isRead = activeHeadingPiece.map { heading.piece < $0 } ?? false"),
            "ContentsOverlay must not compute heading isRead from activeHeadingPiece separately from sectionShares"
        )

        let rowBody = try XCTUnwrap(body(of: "} row:", in: overlaySlice))
        XCTAssertTrue(
            rowBody.contains("shares: sectionShares"),
            "Heading rows must pass sectionShares into isSectionRead"
        )
        XCTAssertTrue(
            rowBody.contains(".opacity(isRead ? REEDColor.readOpacity : 1)"),
            "Heading rows must dim with REEDColor.readOpacity when isRead is true"
        )

        let headerBody = try XCTUnwrap(body(of: "private func articleTitleHeader(", in: overlaySlice))
        XCTAssertTrue(
            headerBody.contains("shares: introShares"),
            "articleTitleHeader must pass introShares into isSectionRead"
        )
        XCTAssertTrue(
            headerBody.contains(".opacity(isRead ? REEDColor.readOpacity : 1)"),
            "articleTitleHeader must dim with REEDColor.readOpacity when any intro dot has started"
        )
    }

    func testNavigationScreensShareLeadingTitleModifier() throws {
        let chrome = try contents(of: "NavigationChrome.swift")
        let appRefresh = try contents(of: "AppRefresh.swift")
        XCTAssertTrue(
            chrome.contains("func leadingNavigationTitle("),
            "NavigationChrome.swift must expose leadingNavigationTitle(_:)"
        )
        XCTAssertTrue(
            chrome.contains("struct LeadingNavigationTitle<"),
            "NavigationChrome.swift must centralize leading title chrome in LeadingNavigationTitle"
        )
        let appRefreshBody = try XCTUnwrap(body(of: "private struct AppRefresh:", in: appRefresh))
        XCTAssertTrue(
            appRefreshBody.contains("LeadingNavigationTitle("),
            "AppRefresh must reuse LeadingNavigationTitle instead of duplicating title chrome"
        )

        var bareNavigationTitles: [String] = []
        for fileURL in try AppSources.files() where fileURL.lastPathComponent != "NavigationChrome.swift" {
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            guard source.contains(".navigationTitle(") else {
                continue
            }
            let segments = source.components(separatedBy: "\nstruct ")
            for segment in segments.dropFirst() {
                guard let nameEnd = segment.firstIndex(where: { $0 == ":" || $0 == "<" || $0 == " " }) else {
                    continue
                }
                let typeName = String(segment[..<nameEnd])
                guard let structBody = body(of: "struct \(typeName)", in: "struct \(segment)") else {
                    continue
                }
                guard structBody.contains(".navigationTitle(") else {
                    continue
                }
                let usesAppRefresh = structBody.contains(".appRefresh(title:")
                let usesInlineMode = structBody.contains(".navigationBarTitleDisplayMode(.inline)")
                if !usesAppRefresh && !usesInlineMode {
                    bareNavigationTitles.append("\(fileURL.lastPathComponent):\(typeName)")
                }
            }
        }

        XCTAssertEqual(
            bareNavigationTitles,
            [],
            "Pushed screens must use .leadingNavigationTitle(_:) or .appRefresh(title:) instead of bare .navigationTitle(_:)"
        )

        let shelfSource = try contents(of: "ShelfScreen.swift")
        for (screen, title) in [("AnnotationsScreen", "\"Annotations\""), ("ReadScreen", "\"Read\"")] {
            let screenBody = try XCTUnwrap(body(of: "struct \(screen): View", in: shelfSource))
            XCTAssertTrue(
                screenBody.contains(".leadingNavigationTitle(\(title))"),
                "\(screen) must use .leadingNavigationTitle(\(title))"
            )
        }

        let collectionsSource = try contents(of: "CollectionScreens.swift")
        for screen in ["GroupScreen", "AlbumScreen", "SourceScreen"] {
            let screenBody = try XCTUnwrap(body(of: "struct \(screen): View", in: collectionsSource))
            XCTAssertTrue(
                screenBody.contains(".leadingNavigationTitle("),
                "\(screen) must use .leadingNavigationTitle(_:)"
            )
        }
    }

    func testCompanionReusesUnifiedStatusRowsAndSilentCopyButtons() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let menuSource = try String(
            contentsOf: root.appending(path: "App/REEDServer/Sources/REEDServer/ServerMenuView.swift"),
            encoding: .utf8
        ) + "\n" + String(
            contentsOf: root.appending(path: "App/REEDServer/Sources/REEDServer/ServerMenuSections.swift"),
            encoding: .utf8
        )
        let componentsSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStatus.swift"),
            encoding: .utf8
        )
        let coordinatorSource = try String(
            contentsOf: root.appending(path: "App/REEDServer/Sources/REEDServerCore/ServerCoordinator.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(menuSource.contains("REEDStatusRow("))
        XCTAssertTrue(menuSource.contains("REEDCopyIconButton("))
        XCTAssertTrue(menuSource.contains("isBusy: action.isBusy"))
        XCTAssertTrue(menuSource.contains("tooltip: action.tooltip"))
        XCTAssertFalse(menuSource.contains("REEDGlassSpinner("))
        XCTAssertFalse(menuSource.contains("struct CompanionCheckRow"))
        XCTAssertFalse(menuSource.contains("struct CopyIconButton"))
        XCTAssertFalse(menuSource.contains("\"eye\""))
        XCTAssertFalse(menuSource.contains("\"eye.slash\""))
        XCTAssertFalse(coordinatorSource.contains("Diagnostic copied"))
        XCTAssertFalse(coordinatorSource.contains("Error details copied"))
        XCTAssertFalse(coordinatorSource.contains("Setup link copied"))

        let statusRowBody = try XCTUnwrap(body(of: "public struct REEDStatusRow: View", in: componentsSource))
        let foregroundLines = statusRowBody.components(separatedBy: "\n").filter { $0.contains(".foregroundStyle(") }
        XCTAssertEqual(foregroundLines.count, 1)
        XCTAssertTrue(foregroundLines[0].contains("tone.color"))

        let statusLineBody = try XCTUnwrap(body(of: "public struct REEDStatusLine: View", in: componentsSource))
        let statusLineForegrounds = statusLineBody.components(separatedBy: "\n").filter { $0.contains(".foregroundStyle(") }
        XCTAssertEqual(statusLineForegrounds.count, 1)
        XCTAssertFalse(statusLineBody.contains(".imageScale("))
    }

    func testSearchResultsInheritGlobalLayoutAndHeadingFrameMeasuresTextDirectly() throws {
        let searchResults = try contents(of: "SearchResults.swift")
        XCTAssertTrue(
            searchResults.contains("ItemCollection("),
            "SearchResults must reuse ItemCollection so item-only results honor the global grid or list layout"
        )
        XCTAssertTrue(
            searchResults.contains("CardList(items: visibleWells)"),
            "SearchResults must render match wells as rows in list layout"
        )
        XCTAssertFalse(
            searchResults.contains("REEDCardColumns(items: [item]"),
            "SearchResults must not hardcode a grid card for item-only results"
        )

        let blockView = try contents(of: "BlockView.swift")
        XCTAssertFalse(
            blockView.contains("struct HeadingFrameReporter"),
            "BlockView must not keep removed HeadingFrameReporter machinery"
        )
        let readingSession = try contents(of: "ReadingSession.swift")
        XCTAssertFalse(
            readingSession.contains("\\.headingFrameReporter"),
            "ReadingSession must not reference removed headingFrameReporter"
        )
    }

    func testMaterialReaderUsesTitlePlacementAndSharedTrailingChevron() throws {
        let materialReader = try contents(of: "MaterialReader.swift")
        let speedReader = try contents(of: "SpeedReader.swift")
        XCTAssertFalse(
            materialReader.contains("ToolbarItem(placement: .principal)"),
            "MaterialReader must use .title placement instead of centered .principal"
        )
        XCTAssertFalse(
            materialReader.contains(".fullScreenCover("),
            "MaterialReader must swap SpeedReader in place instead of presenting a fullScreenCover"
        )
        XCTAssertTrue(
            materialReader.contains("ToolbarItem(placement: .title)"),
            "MaterialReader must left-align the title with .title placement"
        )
        XCTAssertTrue(
            materialReader.contains("idealWidth: 1000, maxWidth: .infinity, alignment: .leading"),
            "MaterialReader must keep short navigation titles left-aligned with an expanding ideal width"
        )
        let headerChrome = try contents(of: "ReaderHeaderChrome.swift")
        XCTAssertTrue(
            headerChrome.contains("CATransition()") && headerChrome.contains("transition.type = .fade"),
            "ReaderHeaderTitleView must crossfade title changes with a native UIKit fade transition"
        )
        XCTAssertTrue(
            headerChrome.contains("UIView.animate(") && headerChrome.contains("CGAffineTransform(rotationAngle: .pi)"),
            "ReaderHeaderChevronView must animate its rotation with UIKit so ToolbarItem updates stay smooth"
        )
        XCTAssertTrue(
            materialReader.contains(".sharedBackgroundVisibility(.hidden)"),
            "MaterialReader must keep the disclosure chevron outside the trailing glass pill"
        )
        XCTAssertFalse(
            speedReader.contains("NavigationStack") || speedReader.contains(".toolbar {"),
            "SpeedReader must reuse MaterialReader's navigation bar and contents overlay"
        )
        let scrollDrivers = try contents(of: "ReadingScrollDrivers.swift")
        let coordinator = try contents(of: "ReaderCoordinator.swift")
        XCTAssertFalse(
            coordinator.contains("tapAdvanceLineY"),
            "ReaderCoordinator must not drive the reading line through SwiftUI state during scroll"
        )
        XCTAssertTrue(
            scrollDrivers.contains("CATransaction.setDisableActions(true)") && scrollDrivers.contains("setDirectLineY"),
            "TapAdvanceScrollDriver must update contentOffset and reading line inside one CATransaction"
        )
        let markedMarkdown = try contents(of: "MarkedMarkdown.swift")
        let blockView = try contents(of: "BlockView.swift")
        XCTAssertFalse(
            markedMarkdown.contains(".backgroundColor"),
            "MarkedMarkdown must emit textual.highlightColor instead of SwiftUI AttributedString.backgroundColor"
        )
        XCTAssertTrue(
            markedMarkdown.contains("var cacheKey: AnyHashable?"),
            "MarkedMarkdown must supply cacheKey so Textual re-parses when highlights or finds change"
        )
        XCTAssertFalse(
            blockView.contains("ParagraphRenderKey"),
            "ArticleParagraph must rely on Textual cache keys instead of tearing down StructuredText with .id"
        )
    }

    func testStateMessageActionsAndSystemButtonsResetFont() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = try XCTUnwrap(
            sequence(first: testFileURL.deletingLastPathComponent(), next: { $0.deletingLastPathComponent() })
                .first(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("App").path) })
        )
        let componentsURL = repoRoot
            .appendingPathComponent("Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStateMessage.swift")
        let controlsURL = repoRoot
            .appendingPathComponent("Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDControls.swift")
        let components = try String(contentsOf: componentsURL, encoding: .utf8)
        let controls = try String(contentsOf: controlsURL, encoding: .utf8)
        let stateMessage = try XCTUnwrap(body(of: "public struct REEDStateMessage<", in: components))
        let systemButton = try XCTUnwrap(body(of: "func reedSystemButton(", in: controls))

        XCTAssertTrue(
            stateMessage.contains(".font(.system(.body, design: .default))"),
            "REEDStateMessage must explicitly reset action buttons to the system font so reading fonts never leak"
        )
        XCTAssertTrue(
            systemButton.contains("font(.system(.body, design: .default))"),
            "reedSystemButton must explicitly reset its label to the system font"
        )
    }
}
