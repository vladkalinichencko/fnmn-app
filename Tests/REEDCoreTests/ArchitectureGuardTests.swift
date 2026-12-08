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
            "appendJournal(", "loadSync(", "saveSync(", "unreadJournalEvents(", "changedDeliveries(",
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

    func testPostCardsShareTheirParts() throws {
        for file in ["PostCard.swift", "ThreadScreen.swift"] {
            let source = try contents(of: file)
            XCTAssertTrue(source.contains("PostText("), "\(file) builds its own post text")
            XCTAssertTrue(source.contains("PostOpenButton("), "\(file) builds its own open button")
        }
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("PostAuthorLine"), "\(file.lastPathComponent) still draws its own author line")
        }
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

    func testTabSearchSharesOneOverlay() throws {
        for file in ["LibraryScreen.swift", "DigestScreen.swift", "ShelfScreen.swift"] {
            XCTAssertTrue(try contents(of: file).contains(".searchResults(query:"), "\(file) builds its own search overlay")
        }
        for file in ["SearchResults.swift", "DigestSearchResults.swift"] {
            XCTAssertTrue(try contents(of: file).contains("SearchResultsList("), "\(file) draws its own results chrome")
        }
        for file in try AppSources.files() where file.lastPathComponent != "ScreenSearch.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("ContentUnavailableView.search"), "\(file.lastPathComponent) draws its own empty-search view")
            XCTAssertFalse(source.contains("scrollContentBackground(.hidden)"), "\(file.lastPathComponent) hides a list background outside the shared results chrome")
        }
    }

    func testAContextTapStaysInsideTheApp() throws {
        let source = try contents(of: "PostCard.swift")
        let tap = try XCTUnwrap(body(of: "private struct ContextTap", in: source))
        XCTAssertTrue(tap.contains("navigation.open(.thread("), "a context tap no longer opens the thread inside the app")
        XCTAssertFalse(tap.contains("openURL("), "a context tap leaves the app; the external link stays in the card's menu")
    }

    func testLibraryContainersOfferTheListLayout() throws {
        let cards = ["ItemGrid(", "ArrangedItems(", "AlbumTile(", "PreparingTile("]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard cards.contains(where: { source.contains($0) }) else {
                continue
            }
            XCTAssertTrue(source.contains("ItemLayout"), "\(file.lastPathComponent) lays out library cards without the list layout")
            XCTAssertTrue(source.contains("LayoutPicker("), "\(file.lastPathComponent) lays out library cards without a way to switch layouts")
        }
    }

    func testMaterialContainersOfferSelection() throws {
        let tiles = ["ItemGrid(", "ItemList(", "ItemTile(", "ItemRow("]
        let components: Set<String> = ["ItemTile.swift", "ItemList.swift"]
        for file in try AppSources.files() {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard tiles.contains(where: { source.contains($0) }) else {
                continue
            }
            if components.contains(file.lastPathComponent) {
                XCTAssertTrue(source.contains("\\.itemSelection"), "\(file.lastPathComponent) draws material cards without reading the selection")
                continue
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
        XCTAssertTrue(source.contains("CloudFolder.requestDownload("), "DeliverySync must request evicted iCloud files without blocking")
        XCTAssertFalse(source.contains("CloudFolder.download("), "DeliverySync must not call the polling CloudFolder.download")
    }

    func testWebViewsAppearOnlyInTheLiveCropAndThePlayer() throws {
        let allowed: Set<String> = ["LiveCropView.swift", "VideoReaderView.swift"]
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
            fan.contains(".plate(in:"),
            "AlbumFan nests Liquid Glass plates on its three mini-cards, which stalls sheet scrolling on macOS"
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
            "ReaderMenu must stay a native Menu matching Digest, SpeedReader, and VideoReaderView"
        )
        XCTAssertFalse(
            readerSettings.contains("ReaderOptionsPopover"),
            "ReaderSettings must not reintroduce a divergent custom popover alongside ReaderAppearanceControls"
        )
        for fileName in ["DigestScreen.swift", "SpeedReader.swift", "VideoReaderView.swift"] {
            let source = try contents(of: fileName)
            XCTAssertTrue(
                source.contains("ReaderAppearanceControls("),
                "\(fileName) must reuse ReaderAppearanceControls"
            )
        }
    }

    func testSettingsToolbarButtonsAvoidAccentFill() throws {
        let appRefresh = try contents(of: "AppRefresh.swift")
        let settingsButton = try XCTUnwrap(body(of: "struct SettingsToolbarButton", in: appRefresh))
        XCTAssertTrue(settingsButton.contains(".tint(nil)"))
        XCTAssertFalse(settingsButton.contains(".buttonStyle(.glass)"))
        for fileName in ["LibraryScreen.swift", "DigestScreen.swift"] {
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
}
