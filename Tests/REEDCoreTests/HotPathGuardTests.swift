@testable import REEDCore
import Foundation
import XCTest

final class HotPathGuardTests: XCTestCase {
    private static let allowed = "LibraryModel.swift"

    func testViewBodiesDoNotBuildTheCatalog() throws {
        let files = try AppSources.files()
            .filter { $0.lastPathComponent != Self.allowed }

        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("LibraryQueries(") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(hits.isEmpty, "The catalog is built in view code:\n\(hits.joined(separator: "\n"))")
    }

    func testViewsDoNotScanSnapshotArticlesDirectly() throws {
        let files = try AppSources.files()

        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where ["first", "contains", "compactMap"].contains(where: { line.contains("snapshot.articles." + $0) }) {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(
            hits.isEmpty,
            "View code scans snapshot.articles instead of reading library.queries:\n\(hits.joined(separator: "\n"))"
        )
    }

    func testFastPlainTextUsesPrecompiledRegexes() throws {
        let searchIndexURL = try repoRoot()
            .appending(path: "Sources/REEDCore/SearchIndex.swift")
        let source = try String(contentsOf: searchIndexURL, encoding: .utf8)
        let body = try XCTUnwrap(declarationBody("public static func fastPlainText(", in: source))
        XCTAssertFalse(
            body.contains(".replacing(/") || body.contains("NSRegularExpression("),
            "fastPlainText must reuse precompiled static regexes instead of rebuilding patterns per call"
        )
    }

    func testLibraryImporterDoesNotHashFolderNamesInsideWriteClosure() throws {
        let importerURL = try AppSources.file(named: "LibraryImporter.swift")
        let source = try String(contentsOf: importerURL, encoding: .utf8)
        let computeBody = try XCTUnwrap(declarationBody("private func computeMissingItemIDs(", in: source))
        XCTAssertTrue(
            computeBody.contains("Task.detached"),
            "computeMissingItemIDs must compute folder hashes off the main actor"
        )
        XCTAssertFalse(
            source.contains("write("),
            "LibraryImporter must return plain data instead of entering a write closure"
        )
    }

    func testCoverImagesDoNotUseLiveBlurFilter() throws {
        let itemTileURL = try AppSources.file(named: "ItemTile.swift")
        let source = try String(contentsOf: itemTileURL, encoding: .utf8)
        XCTAssertFalse(
            source.contains(".blur("),
            "CoverImage must use REEDCardVignette gradients instead of a live blur filter"
        )
    }

    func testCollectionCaptionReadsDesignSystemWidthAndInsetTokens() throws {
        let thumbnailURL = try repoRoot()
            .appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCardThumbnail.swift")
        let tileURL = try repoRoot()
            .appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDTile.swift")
        let thumbnailSource = try String(contentsOf: thumbnailURL, encoding: .utf8)
        let tileSource = try String(contentsOf: tileURL, encoding: .utf8)
        let captionLayout = try XCTUnwrap(declarationBody("private struct CollectionCaptionWidthLayout:", in: thumbnailSource))
        XCTAssertTrue(
            captionLayout.contains("REEDMetrics.captionWidth(in:"),
            "REEDCollectionCaption must derive its width from REEDMetrics.captionWidth(in:)"
        )
        let pillModifier = try XCTUnwrap(declarationBody("func reedCaptionPill(", in: tileSource))
        XCTAssertTrue(
            pillModifier.contains("REEDMetrics.captionInset"),
            "reedCaptionPill must derive its inset from REEDMetrics.captionInset"
        )
    }

    func testImageFilesMaterializesBitmapsAndVignetteUsesNineSlice() throws {
        let pipelineURL = try repoRoot()
            .appending(path: "Sources/MediaPipeline/ImagePipeline.swift")
        let source = try String(contentsOf: pipelineURL, encoding: .utf8)
        let defaultDecodeBody = try XCTUnwrap(declarationBody("public static func decode(", in: source))
        XCTAssertTrue(
            defaultDecodeBody.contains("materializeBitmap("),
            "ImagePipeline.decode must materialize thumbnails into a flat bitmap so CoreAnimation never decodes JPEGs on the main thread"
        )
        let diskImageBody = try XCTUnwrap(declarationBody("public static func decodeDiskImage(", in: source))
        XCTAssertTrue(
            diskImageBody.contains("materializeBitmap("),
            "ImagePipeline.decodeDiskImage must materialize cached thumbnails into a flat bitmap so CoreAnimation never calls CopyIOSurface on the main thread"
        )
        let cellURL = try AppSources.file(named: "CardCollectionCell.swift")
        let cellSource = try String(contentsOf: cellURL, encoding: .utf8)
        XCTAssertTrue(
            cellSource.contains("REEDCardVignette.nineSlice("),
            "CardCollectionCell must reuse REEDCardVignette.nineSlice instead of overlapping straight gradients"
        )
    }

    func testCardCollectionCellClampsTextWithoutFullCountScan() throws {
        let cellURL = try AppSources.file(named: "CardCollectionCell.swift")
        let source = try String(contentsOf: cellURL, encoding: .utf8)
        XCTAssertFalse(
            source.contains("excerptLabel.numberOfLines = 0"),
            "CardCollectionCell must bound excerptLabel.numberOfLines to prevent CoreText cluster-scan stalls"
        )
        let configureBody = try XCTUnwrap(declarationBody("func configure(", in: source))
        XCTAssertTrue(
            configureBody.contains("prefix("),
            "CardCollectionCell.configure must clamp displayed text with prefix"
        )
        XCTAssertFalse(
            configureBody.contains(".count >"),
            "CardCollectionCell.configure must call prefix directly without an O(N) .count scan"
        )
        XCTAssertFalse(
            source.contains("static let fadeColors"),
            "CardCollectionCell must resolve fade gradient colors dynamically for Light/Dark appearance changes"
        )
        XCTAssertTrue(
            source.contains(".systemUltraThinMaterial"),
            "CardCollectionCell badge backing must match REEDCornerBadge's blurred material"
        )
        XCTAssertFalse(
            source.contains("secondarySystemBackground.withAlphaComponent"),
            "CardCollectionCell badge backing must not use a hardcoded flat translucent fill"
        )
    }

    func testReaderPreservesSoftEdgeContentsAnchorAndSharedReadingAnchor() throws {
        let itemScreenSource = try String(contentsOf: AppSources.file(named: "ItemScreen.swift"), encoding: .utf8)
        let itemScreenBody = try XCTUnwrap(declarationBody("struct ItemScreen:", in: itemScreenSource))
        XCTAssertFalse(
            itemScreenBody.contains(".clipped()"),
            "ItemScreen must not clip ArticleOpener to the safe-area frame or it cuts off the reader background and soft edge effect under the navigation bar"
        )

        let overlaySource = try String(contentsOf: AppSources.file(named: "ReaderContentsOverlay.swift"), encoding: .utf8)
        let contentsOverlay = try XCTUnwrap(declarationBody("struct ContentsOverlay:", in: overlaySource))
        XCTAssertTrue(
            contentsOverlay.contains("followID: activeHeadingPiece") && contentsOverlay.contains("followAnchor: .center"),
            "ContentsOverlay must center on the active heading when opened"
        )

        let coordinatorSource = try String(contentsOf: AppSources.file(named: "ReaderCoordinator.swift"), encoding: .utf8)
        XCTAssertTrue(
            coordinatorSource.contains("REEDMetrics.readingAnchorFraction"),
            "ReaderCoordinator must read its viewport fraction from REEDMetrics.readingAnchorFraction"
        )

        let chromeSource = try String(contentsOf: AppSources.file(named: "ReadingSessionChrome.swift"), encoding: .utf8)
        let returnButton = try XCTUnwrap(declarationBody("struct ReturnToReadingButton:", in: chromeSource))
        XCTAssertTrue(
            returnButton.contains("REEDMetrics.readingAnchor") && returnButton.contains("scrollToReadingLine("),
            "ReturnToReadingButton must scroll to the shared REEDMetrics.readingAnchor instead of the top edge"
        )

        let gridSource = try String(contentsOf: AppSources.file(named: "CardGridController.swift"), encoding: .utf8)
        XCTAssertTrue(
            gridSource.contains("topEdgeEffect.style = .soft") && gridSource.contains("bottomEdgeEffect.style = .soft"),
            "CardGridViewController must opt into soft scroll edge effects matching SwiftUI ScrollViews"
        )

        let settingsSource = try String(contentsOf: AppSources.file(named: "ReaderAppearanceViews.swift"), encoding: .utf8)
        XCTAssertTrue(
            settingsSource.contains(".reedCanvasBackground(background.canvas)"),
            "ReaderAppearanceModifier must attach its canvas directly without an identity-splitting branch"
        )
        let sessionGuardSource = try String(contentsOf: AppSources.file(named: "ReadingSession.swift"), encoding: .utf8)
        XCTAssertTrue(
            sessionGuardSource.contains("upcomingArticleSection(for:"),
            "ReadingSession must append the next article inside the same ScrollView instead of using snapshot proxies"
        )
        let completeBody = try XCTUnwrap(declarationBody("private func completeArticle(", in: sessionGuardSource))
        XCTAssertTrue(
            completeBody.contains("offsetLocker.lock(") && completeBody.contains("heldReleaseOffsetY = releaseOffsetY"),
            "completeArticle must lock the release scroll offset immediately via ReleaseOffsetLocker before waiting on markReadConfirmHold or disk load"
        )
        let bubbleBody = try XCTUnwrap(declarationBody("struct NextArticleBubble:", in: chromeSource))
        XCTAssertTrue(
            bubbleBody.contains("bottomOverscroll > NextPullState.showThreshold") && !bubbleBody.contains("nextArticleRevealDistance"),
            "NextArticleBubble must stay hidden until rubber-band overscroll begins and track the pull directly"
        )
        let listSource = try String(contentsOf: AppSources.file(named: "ScrollToTopDisabler.swift"), encoding: .utf8)
        XCTAssertTrue(
            listSource.contains("observe(\\.contentOffset") && listSource.contains("scrollViewBottomOverscroll("),
            "PlateScrollList must measure bottom overscroll from the real UIScrollView instead of ScrollGeometry.containerSize"
        )
        XCTAssertFalse(
            listSource.contains("geometry.containerSize"),
            "PlateScrollList must not derive bottom overscroll from ScrollGeometry.containerSize, which excludes insets and adds a dead zone"
        )
        XCTAssertTrue(
            sessionGuardSource.contains("computedUpcomingTopGap("),
            "ReadingSession must compute the upcoming article top gap dynamically so the next article always starts below the visible bottom edge"
        )
        let driversSource = try String(contentsOf: AppSources.file(named: "ReadingScrollDrivers.swift"), encoding: .utf8)
        XCTAssertTrue(
            driversSource.contains("panGestureRecognizer") && driversSource.contains("handlePan("),
            "ReadingSession must capture the pull-up release offset synchronously from UIScrollView.panGestureRecognizer before UIKit bounce-back"
        )

        XCTAssertTrue(
            sessionGuardSource.contains("canMarkReadAndAdvance"),
            "ReadingSession must gate next-article pull on ItemStatus.canMarkReadAndAdvance so read articles never show Mark Read & Next"
        )

        let cropSource = try String(contentsOf: AppSources.file(named: "LiveCropWebView.swift"), encoding: .utf8)
        XCTAssertTrue(
            cropSource.contains("MutationObserver") && cropSource.contains("setTimeout"),
            "LiveCropView must wait with a bounded MutationObserver for late JS-rendered widgets before reporting missing"
        )

        let appSource = try String(contentsOf: AppSources.file(named: "REEDApp.swift"), encoding: .utf8)
        let windowRoot = try XCTUnwrap(declarationBody("private struct WindowRoot:", in: appSource))
        XCTAssertTrue(
            windowRoot.contains("REEDToastOverlay("),
            "WindowRoot must host REEDToastOverlay above all screens and tabs"
        )
    }

    func testAppDoesNotGroupDictionariesInViewCode() throws {
        var hits: [String] = []
        for file in try AppSources.files() {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("Dictionary(grouping:") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(hits.isEmpty, "Dictionary(grouping:) belongs in REEDCore or state transitions, not in App/REED:\n\(hits.joined(separator: "\n"))")
    }

    func testPlateViewMountsMarginNoteConditionallyAndParsesPlainTextLazily() throws {
        let plateSource = try String(contentsOf: AppSources.file(named: "PlateView.swift"), encoding: .utf8)
        let source = try String(contentsOf: AppSources.file(named: "BlockView.swift"), encoding: .utf8)
        let plateView = try XCTUnwrap(declarationBody("struct PlateView<", in: plateSource))
        let body = try XCTUnwrap(declarationBody("var body: some View", in: plateView))

        XCTAssertTrue(body.contains("MarginNote("), "PlateView.body no longer mounts MarginNote")
        XCTAssertTrue(
            allOccurrencesGuardedByIf("MarginNote(", in: body),
            "MarginNote( in PlateView.body must be mounted conditionally inside an if block"
        )

        let selectionMenu = try XCTUnwrap(declarationBody("private var selectionMenu: TextSelectionMenu", in: source))
        let closureHeader = try XCTUnwrap(selectionMenu.range(of: "{ selected in"))
        let beforeClosure = String(selectionMenu[..<closureHeader.lowerBound])
        let insideClosure = String(selectionMenu[closureHeader.upperBound...])

        XCTAssertFalse(
            beforeClosure.contains("plainText"),
            "selectionMenu evaluates plainText eagerly before the TextSelectionMenu closure"
        )
        XCTAssertTrue(
            insideClosure.contains("MarkedMarkdown.plainText("),
            "selectionMenu should parse plainText lazily inside the TextSelectionMenu closure"
        )
    }

    func testReadingSessionAttachesTextLinesObserverConditionally() throws {
        let sessionSource = try String(contentsOf: AppSources.file(named: "ReadingSession.swift"), encoding: .utf8)
        let listSource = try String(contentsOf: AppSources.file(named: "PlateScrollList.swift"), encoding: .utf8)
        let session = try XCTUnwrap(declarationBody("struct ReadingSession:", in: sessionSource))
        let sessionBody = try XCTUnwrap(declarationBody("var body: some View", in: session))

        XCTAssertFalse(
            sessionBody.contains(".textual.onTextLinesChange"),
            "ReadingSession.body must not attach .textual.onTextLinesChange outside PlateScrollList"
        )
        XCTAssertTrue(
            sessionBody.contains("TextLinesListModifier(isActive: reader.tracksLineLayout"),
            "ReadingSession must gate text line tracking on reader.tracksLineLayout"
        )
        let coordinatorSource = try String(contentsOf: AppSources.file(named: "ReaderCoordinator.swift"), encoding: .utf8)
        let tracksLineLayout = try XCTUnwrap(declarationBody("var tracksLineLayout: Bool", in: coordinatorSource))
        XCTAssertTrue(
            tracksLineLayout.contains("state.showsLine") && tracksLineLayout.contains("isNarrationActive"),
            "ReaderCoordinator.tracksLineLayout must gate on state.showsLine or isNarrationActive"
        )
        let chromeSource = try String(contentsOf: AppSources.file(named: "ReadingSessionChrome.swift"), encoding: .utf8)
        XCTAssertTrue(
            chromeSource.contains(".textual.onTextLinesChange(isActive: isActive)"),
            "TextLinesListModifier must pass isActive to onTextLinesChange so toggling preserves ScrollView identity"
        )
        XCTAssertTrue(
            listSource.contains(".modifier(contentModifier)"),
            "PlateScrollList must attach contentModifier inside the scroll content coordinate space"
        )
        XCTAssertFalse(
            chromeSource.contains("if let onChange {\n            content.textual.onTextLinesChange"),
            "TextLinesListModifier must keep onTextLinesChange always attached instead of branching on optional closure"
        )
        let contentsSource = try String(contentsOf: AppSources.file(named: "ReaderContentsOverlay.swift"), encoding: .utf8)
        let contentsOverlay = try XCTUnwrap(declarationBody("struct ContentsOverlay:", in: contentsSource))
        XCTAssertTrue(
            contentsOverlay.contains("PlateScrollList("),
            "ContentsOverlay must reuse PlateScrollList instead of duplicating ScrollViewReader and LazyVStack"
        )
        XCTAssertFalse(
            contentsOverlay.contains("ScrollViewReader"),
            "ContentsOverlay must not duplicate ScrollViewReader outside PlateScrollList"
        )
        let textLinesURL = try AppSources.file(named: "ReadingSession.swift")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Vendor/Textual/Sources/Textual/Internal/TextLines.swift")
        let textLinesSource = try String(contentsOf: textLinesURL, encoding: .utf8)
        XCTAssertTrue(
            allOccurrencesGuardedByIf("GeometryReader", in: textLinesSource, requiredCondition: "if isActive"),
            "TextLines must guard its GeometryReader preference overlays with `if isActive`"
        )
    }

    func testAppDoesNotDecodeUIImagesSynchronouslyFromDataOrFiles() throws {
        var hits: [String] = []
        for file in try AppSources.files() {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where line.contains("UIImage(data:") || line.contains("UIImage(contentsOfFile:") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(
            hits.isEmpty,
            "Decode images eagerly off-main with CGImageSource instead of UIImage(data:/contentsOfFile:):\n\(hits.joined(separator: "\n"))"
        )
    }

    func testReusableScrollItemsAvoidGeometryReaderAndAnyHashableIDs() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let root = try XCTUnwrap(
            sequence(first: testFile.deletingLastPathComponent(), next: { $0.deletingLastPathComponent() })
                .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("App").path) }
        )
        let scrollItemFiles = [
            try AppSources.file(named: "BlockView.swift"),
            try AppSources.file(named: "ItemTile.swift"),
            try AppSources.file(named: "ImportJobTile.swift"),
            try AppSources.file(named: "ItemList.swift"),
            try AppSources.file(named: "Collections.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDTile.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCardThumbnail.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCollectionStack.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDRow.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDJobRow.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDProgress.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStatus.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStateMessage.swift"),
            root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCardVignette.swift"),
        ]
        var hits: [String] = []
        for file in scrollItemFiles {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("GeometryReader") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        for file in try AppSources.files() {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(".id([AnyHashable(") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(
            hits.isEmpty,
            "Reusable scroll items must avoid GeometryReader and .id([AnyHashable(...)]):\n\(hits.joined(separator: "\n"))"
        )
    }

    func testBlockViewTakesPerRowNotingFlagInsteadOfWholePlateMode() throws {
        let source = try String(contentsOf: AppSources.file(named: "BlockView.swift"), encoding: .utf8)
        let blockView = try XCTUnwrap(declarationBody("struct BlockView:", in: source))
        XCTAssertFalse(blockView.contains("PlateMode"), "BlockView must receive isNoting: Bool instead of PlateMode")
        XCTAssertTrue(blockView.contains("let isNoting: Bool"), "BlockView must store let isNoting: Bool")
    }

    func testLayoutPickerHidesInlineSectionLabel() throws {
        let source = try String(contentsOf: AppSources.file(named: "ItemLayout.swift"), encoding: .utf8)
        let layoutPicker = try XCTUnwrap(declarationBody("struct LayoutPicker:", in: source))
        XCTAssertTrue(layoutPicker.contains(".pickerStyle(.inline)"))
        XCTAssertTrue(layoutPicker.contains(".labelsHidden()"))
    }

    func testLibrarySyncReadsStatesOutsideWriteLock() throws {
        let syncSource = try String(contentsOf: AppSources.file(named: "LibrarySync.swift"), encoding: .utf8)
        let modelSyncSource = try String(contentsOf: AppSources.file(named: "LibraryModel+Sync.swift"), encoding: .utf8)
        let readBody = try XCTUnwrap(declarationBody("func readArticleStates(", in: syncSource))
        XCTAssertTrue(readBody.contains("scanItemsFolder()"))
        XCTAssertFalse(syncSource.contains("write("))
        let applyBody = try XCTUnwrap(declarationBody("private func syncArticleStates(", in: modelSyncSource))
        let readRange = try XCTUnwrap(applyBody.range(of: "readArticleStates("))
        let writeRange = try XCTUnwrap(applyBody.range(of: "write(saving: true)"))
        XCTAssertLessThan(readRange.lowerBound, writeRange.lowerBound)
    }

    func testWindowRootObservesRevisionsInsteadOfWholeCatalogAndProgress() throws {
        let source = try String(contentsOf: AppSources.file(named: "REEDApp.swift"), encoding: .utf8)
        let root = try XCTUnwrap(declarationBody("private struct WindowRoot:", in: source))
        XCTAssertFalse(root.contains(".onChange(of: library.snapshot)"))
        XCTAssertFalse(root.contains(".onChange(of: library.progress)"))
        XCTAssertTrue(root.contains(".onChange(of: library.snapshotRevision)"))
        XCTAssertTrue(root.contains(".onChange(of: library.progressRevision)"))
    }

    func testUniformCardColumnsUsesLazyVGrid() throws {
        let root = try repoRoot()
        let layoutURL = root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDLayout.swift")
        let source = try String(contentsOf: layoutURL, encoding: .utf8)
        let cardColumns = try XCTUnwrap(declarationBody("public struct REEDCardColumns<", in: source))
        XCTAssertTrue(cardColumns.contains("LazyVGrid("))
        XCTAssertTrue(cardColumns.contains("public var height: ((Item, CGFloat) -> Double)?"))
    }

    func testSourcesSectionUsesStandaloneSourcesWithoutHoverHighlight() throws {
        let source = try String(contentsOf: AppSources.file(named: "LibraryScreen.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("library.queries.standaloneSources"))
        let sourceGrid = try XCTUnwrap(declarationBody("private struct SourceGrid:", in: source))
        XCTAssertTrue(sourceGrid.contains("REEDCardColumns("))
        XCTAssertTrue(sourceGrid.contains("idealWidth: 420"))
        let arrowRange = try XCTUnwrap(sourceGrid.range(of: "arrow.up.right"))
        let spacerRange = try XCTUnwrap(sourceGrid.range(of: "Spacer("))
        XCTAssertLessThan(arrowRange.lowerBound, spacerRange.lowerBound)
        XCTAssertFalse(sourceGrid.contains(".reedHoverRow()"))
    }

    func testCardsShareFlatShellAndSameSlotGeometry() throws {
        let root = try repoRoot()
        let tileSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDTile.swift"),
            encoding: .utf8
        )
        let thumbnailSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCardThumbnail.swift"),
            encoding: .utf8
        )
        let stackSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDCollectionStack.swift"),
            encoding: .utf8
        )
        let statusSource = try String(
            contentsOf: root.appending(path: "Packages/REEDDesignSystem/Sources/REEDDesignSystem/REEDStatus.swift"),
            encoding: .utf8
        )
        let tile = try XCTUnwrap(declarationBody("public struct REEDTile<", in: tileSource))
        let tileCard = try XCTUnwrap(declarationBody("public struct REEDTileCard<", in: thumbnailSource))
        let stack = try XCTUnwrap(declarationBody("public struct REEDCollectionStack<", in: stackSource))
        let statusLine = try XCTUnwrap(declarationBody("public struct REEDStatusLine:", in: statusSource))

        XCTAssertTrue(tile.contains("SingleCardInSlotLayout("))
        XCTAssertTrue(tile.contains(".reedCardShell(in:"))
        XCTAssertFalse(tile.contains(".reedPlate("))

        XCTAssertTrue(tileCard.contains("SingleCardInSlotLayout("))
        XCTAssertTrue(tileCard.contains(".reedCardShell(in:"))
        XCTAssertFalse(tileCard.contains(".reedPlate("))

        XCTAssertTrue(stack.contains("CollectionFanLayout("))
        XCTAssertTrue(stack.contains(".reedCardShell(in:"))
        XCTAssertTrue(stack.contains("REEDColor.stackCardTint(depth:"))
        XCTAssertFalse(stack.contains(".scaleEffect("))
        XCTAssertFalse(stack.contains(".glassEffect("))

        XCTAssertTrue(statusLine.contains("HStack(alignment: .center,"))
        XCTAssertFalse(statusLine.contains(".firstTextBaseline"))
    }

    func testFormatAgainRefreshesExistingCardDirectly() throws {
        let source = try String(contentsOf: AppSources.file(named: "ItemActions.swift"), encoding: .utf8)
        let method = try XCTUnwrap(declarationBody("private func formatAgain(_ entry: MenuEntry)", in: source))
        XCTAssertTrue(method.contains(".refresh(itemID: entry.id, url: webURL)"))
        XCTAssertFalse(method.contains(".link(webURL)"))
    }

    func testRefreshDoesNotWaitOnImportsAndLibraryChangesApplyOptimistically() throws {
        let appSource = try String(contentsOf: AppSources.file(named: "AppLifecycleCoordinator.swift"), encoding: .utf8)
        let syncBody = try XCTUnwrap(declarationBody("func sync() async", in: appSource))
        XCTAssertTrue(syncBody.contains("await library.syncWithOtherDevices()"))
        XCTAssertFalse(syncBody.contains("\n        await checkImports()"), "AppLifecycleCoordinator.sync must not block pull-to-refresh on import server checks")

        let modelSource = try String(contentsOf: AppSources.file(named: "LibraryModel.swift"), encoding: .utf8)
        let applyBody = try XCTUnwrap(declarationBody("func apply(_ change: LibraryChange) async", in: modelSource))
        let updateRange = try XCTUnwrap(applyBody.range(of: "applySnapshotUpdate("))
        let writeRange = try XCTUnwrap(applyBody.range(of: "try await writeTask.value"))
        XCTAssertLessThan(updateRange.lowerBound, writeRange.lowerBound, "LibraryModel.apply must update snapshot and queries before awaiting disk persistence")
    }

    func testScanPerArticleStatesUsesLstatAndSkipsPerItemCloudQueriesOnCacheHit() throws {
        let root = try repoRoot()
        let libraryFileURL = root.appending(path: "Sources/REEDCore/LibraryFile+PerArticleSync.swift")
        let source = try String(contentsOf: libraryFileURL, encoding: .utf8)
        let scanMethod = try XCTUnwrap(declarationBody("private nonisolated static func scanPerArticleStates(", in: source))
        let stateReadMethod = try XCTUnwrap(declarationBody("private nonisolated static func readScannedArticleState(", in: source))
        let itemScan = scanMethod + "\n" + stateReadMethod

        let scannerURL = root.appending(path: "Sources/FolderSync/PosixStatScanner.swift")
        let scannerSource = try String(contentsOf: scannerURL, encoding: .utf8)
        let inspectHelper = try XCTUnwrap(declarationBody("public static func inspectFile(", in: scannerSource))
        XCTAssertTrue(inspectHelper.contains("lstat("), "PosixStatScanner.inspectFile must stat files via POSIX lstat")
        XCTAssertTrue(inspectHelper.contains("SF_DATALESS"), "PosixStatScanner.inspectFile must detect dataless files via SF_DATALESS")
        XCTAssertTrue(itemScan.contains("PosixStatScanner.inspectFile("), "scanPerArticleStates must stat files via PosixStatScanner.inspectFile")
        XCTAssertTrue(itemScan.contains("store.readStateFast("), "scanPerArticleStates must decode non-conflicted files via readStateFast")
        XCTAssertTrue(itemScan.contains("CloudConflictQuery.unresolvedConflictURLs(in:"), "scanPerArticleStates must batch conflict detection via CloudConflictQuery.unresolvedConflictURLs")
        XCTAssertFalse(itemScan.contains("store.allStateFiles()"), "scanPerArticleStates must not enumerate folders via URL resource properties")
        XCTAssertFalse(itemScan.contains("CloudFolder.isLocal("), "scanPerArticleStates must not call CloudFolder.isLocal per item")
        XCTAssertFalse(itemScan.contains(".ubiquitousItemDownloadingStatusKey"), "scanPerArticleStates must not query ubiquitousItemDownloadingStatusKey per item")

        let cacheBranch = try XCTUnwrap(itemScan.range(of: "if !hasCommonDuplicate,"))
        let afterCacheCheck = String(itemScan[cacheBranch.lowerBound...])
        let elseRange = try XCTUnwrap(afterCacheCheck.range(of: "} else {"))
        let hitBranch = String(afterCacheCheck[..<elseRange.lowerBound])
        XCTAssertFalse(hitBranch.contains("resourceValues("), "cache hits in scanPerArticleStates must not query URL resourceValues")

        let conflictQueryURL = root.appending(path: "Sources/FolderSync/CloudConflictQuery.swift")
        let conflictQuerySource = try String(contentsOf: conflictQueryURL, encoding: .utf8)
        let conflictHelper = try XCTUnwrap(declarationBody("public static func unresolvedConflictURLs(", in: conflictQuerySource))
        XCTAssertTrue(conflictHelper.contains("queryUnresolvedConflicts(scope:"), "CloudConflictQuery.unresolvedConflictURLs must delegate to queryUnresolvedConflicts")
        let conflictBox = try XCTUnwrap(declarationBody("private final class ConflictQueryBox", in: conflictQuerySource))
        XCTAssertTrue(conflictBox.contains("NSMetadataQuery()"), "ConflictQueryBox must use one NSMetadataQuery instead of per-file IPC")

        let perArticleURL = root.appending(path: "Sources/REEDCore/PerArticleStateMigration.swift")
        let perArticleSource = try String(contentsOf: perArticleURL, encoding: .utf8)
        let applyBody = try XCTUnwrap(declarationBody("public static func apply(", in: perArticleSource))
        XCTAssertFalse(applyBody.contains("nextSnapshot.archived.removeAll"), "PerArticleStateMigration.apply must not scan archived array per item")
        XCTAssertFalse(applyBody.contains("nextSnapshot.annotations.removeAll"), "PerArticleStateMigration.apply must not scan annotations array per item")
        XCTAssertFalse(applyBody.contains("nextSnapshot.articles.first"), "PerArticleStateMigration.apply must index articles instead of scanning per item")

        let portURL = root.appending(path: "Sources/REEDCore/LibraryStoragePort.swift")
        let portSource = try String(contentsOf: portURL, encoding: .utf8)
        let scannerBody = try XCTUnwrap(declarationBody("public enum StorageEntryScanner", in: portSource))
        XCTAssertTrue(scannerBody.contains("lstat("), "StorageEntryScanner.scan must use POSIX lstat")
        XCTAssertTrue(scannerBody.contains("SF_DATALESS"), "StorageEntryScanner.scan must detect dataless files via SF_DATALESS")
        XCTAssertFalse(scannerBody.contains(".ubiquitousItemDownloadingStatusKey"), "StorageEntryScanner.scan must not query ubiquitousItemDownloadingStatusKey per file")
        XCTAssertFalse(scannerBody.contains(".isUbiquitousItemKey"), "StorageEntryScanner.scan must not query isUbiquitousItemKey per file")
    }

    private func repoRoot() throws -> URL {
        let testFile = URL(fileURLWithPath: #filePath)
        return try XCTUnwrap(
            sequence(first: testFile.deletingLastPathComponent(), next: { $0.deletingLastPathComponent() })
                .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("App").path) }
        )
    }

    private func declarationBody(_ declaration: String, in source: String) -> String? {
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

    private func allOccurrencesGuardedByIf(_ needle: String, in source: String, requiredCondition: String = "if ") -> Bool {
        var braceContexts: [String] = []
        var sawNeedle = false
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(needle) {
                sawNeedle = true
                let guarded = braceContexts.contains { $0.contains(requiredCondition) }
                if !guarded {
                    return false
                }
            }
            let opens = trimmed.filter { $0 == "{" }.count
            let closes = trimmed.filter { $0 == "}" }.count
            if closes > 0 {
                let drop = min(closes, braceContexts.count)
                braceContexts.removeLast(drop)
            }
            if opens > 0 {
                for offset in 0..<opens {
                    braceContexts.append(offset == 0 ? trimmed : "")
                }
            }
        }
        return sawNeedle
    }
}
