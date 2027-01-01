import PlateViewer
import REEDCore
import REEDDesignSystem
import SwiftUI
import Textual
import XCTest
@testable import REED

final class ReaderStateTests: XCTestCase {
    private let document = ReaderDocument(
        markdown: "# Book\n\nIntro.\n\n## One\n\nText one.\n\n## Two\n\nText two.",
        title: "Book"
    )

    func testAScrollIsIgnoredUntilTheFirstJumpLands() {
        var state = ReaderState(place: nil)
        state.column = .jumping(to: 3, hiding: true)
        XCTAssertTrue(state.hidesColumn)
        XCTAssertEqual(state.opening, 3)

        state = readerReduce(state, .scrolled(1), document: document)
        XCTAssertNil(state.scrollID)
        XCTAssertNil(state.place)

        state = readerReduce(state, .opened, document: document)
        XCTAssertEqual(state.column, .laidOut)
        XCTAssertEqual(state.scrollID, 3)
        XCTAssertNil(state.opening)
        XCTAssertFalse(state.hidesColumn)

        state = readerReduce(state, .scrolled(1), document: document)
        XCTAssertEqual(state.scrollID, 1)
        XCTAssertEqual(state.place, 1)
    }

    func testAKeptPlaceYieldsToTheFirstRealScroll() {
        var state = ReaderState(place: 0)
        state.keepsPlace = true

        state = readerReduce(state, .scrolled(1), document: document)
        XCTAssertFalse(state.keepsPlace)
        XCTAssertEqual(state.scrollID, 1)
        XCTAssertEqual(state.place, 0)

        state = readerReduce(state, .scrolled(2), document: document)
        XCTAssertEqual(state.place, 2)
    }

    func testASecondOpenedChangesNothing() {
        var state = ReaderState(place: nil)
        state.scrollID = 4
        XCTAssertEqual(readerReduce(state, .opened, document: document), state)
    }

    func testAFindThatArrivesAfterAnotherQueryIsDropped() {
        var state = readerReduce(ReaderState(place: nil), .find(true), document: document)
        state = readerReduce(state, .findQuery("one"), document: document)
        XCTAssertEqual(state.find?.result, .searching)
        state = readerReduce(state, .findQuery("two"), document: document)

        let late = readerReduce(state, .found([TextMatch(piece: 3, span: TextSpan(start: 1, length: 3))], query: "one"), document: document)
        XCTAssertEqual(late.find?.result, .searching)

        let matches = [TextMatch(piece: 7, span: TextSpan(start: 0, length: 3))]
        let taken = readerReduce(late, .found(matches, query: "two"), document: document)
        XCTAssertEqual(taken.find?.result, .matches(matches, current: 0))
        XCTAssertEqual(taken.find?.current, 0)
    }

    func testAnEmptyQuerySearchesForNothing() {
        var state = readerReduce(ReaderState(place: nil), .find(true), document: document)
        state = readerReduce(state, .findQuery("one"), document: document)
        XCTAssertEqual(state.find?.result, .searching)

        state = readerReduce(state, .findQuery("  "), document: document)
        XCTAssertEqual(state.find?.result, .idle)
        XCTAssertNil(state.find?.current)
    }

    func testTheMatchesAreWalkedInACircle() {
        let matches = [3, 5, 7].map { TextMatch(piece: $0, span: TextSpan(start: 0, length: 2)) }
        var state = readerReduce(ReaderState(place: nil), .find(true), document: document)
        state = readerReduce(state, .findQuery("text"), document: document)
        state = readerReduce(state, .found(matches, query: "text"), document: document)

        state = readerReduce(state, .findStep(-1), document: document)
        XCTAssertEqual(state.find?.current, 2)
        state = readerReduce(state, .findStep(1), document: document)
        XCTAssertEqual(state.find?.current, 0)
        XCTAssertEqual(state.find?.matches.count, 3)
    }

    func testASpeedReadThatArrivesAfterSpeedReadingEndedStillLands() {
        var state = readerReduce(ReaderState(place: 2), .speedReading(true), document: document)
        state.showsLine = true
        state = readerReduce(state, .speedReading(false), document: document)

        let shown = ReadingLine(piece: 5, fraction: 0.5)
        let next = readerReduce(state, .speedRead(shown), document: document)
        XCTAssertEqual(next.place, 5)
        XCTAssertEqual(next.line, shown)
        XCTAssertEqual(next.column, .jumping(to: 5, hiding: false))
    }

    func testTheFieldClosesAndTakesItsMatchesWithIt() {
        var state = readerReduce(ReaderState(place: nil), .find(true), document: document)
        state = readerReduce(state, .findQuery("text"), document: document)
        state = readerReduce(state, .found([TextMatch(piece: 3, span: TextSpan(start: 0, length: 2))], query: "text"), document: document)
        XCTAssertNil(readerReduce(state, .find(false), document: document).find)
    }

    func testJumpingToAHeadingUnfoldsItsParentAndSelfAndStartsAJump() {
        let nested = ReaderDocument(
            markdown: "# Book\n\n## Part\n\n### Inner\n\nBody.",
            title: "Book"
        )
        var state = ReaderState(place: nil)
        state.folded = [1, 2]

        let jumped = readerReduce(state, .jumpToHeading(2), document: nested)
        XCTAssertTrue(jumped.folded.isEmpty)
        XCTAssertEqual(jumped.column, .jumping(to: 2, hiding: false))

        XCTAssertEqual(readerReduce(state, .jumpToHeading(0), document: nested), state)
        XCTAssertEqual(readerReduce(state, .jumpToHeading(3), document: nested), state)
        XCTAssertEqual(readerReduce(state, .jumpToHeading(99), document: nested), state)
    }

    func testMediaViewerClassifiesHLSAndMP4StreamsAsVideo() throws {
        XCTAssertTrue(MediaViewer.isVideo(try XCTUnwrap(URL(string: "https://video.twimg.com/pl/stream.m3u8?v=c99"))))
        XCTAssertTrue(MediaViewer.isVideo(try XCTUnwrap(URL(string: "https://video.twimg.com/clip.mp4?tag=12"))))
        XCTAssertFalse(MediaViewer.isVideo(try XCTUnwrap(URL(string: "https://pbs.twimg.com/media/photo.jpg"))))
    }

    @MainActor
    func testCoordinatorIndexesFindsByPieceAndClearsWhenClosed() {
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-finds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: nil,
            opening: nil,
            showsLine: false,
            library: library,
            plainText: { $0 }
        )

        coordinator.send(.find(true))
        coordinator.send(.findQuery("text"))
        let matches = [
            TextMatch(piece: 3, span: TextSpan(start: 0, length: 4)),
            TextMatch(piece: 3, span: TextSpan(start: 5, length: 4)),
            TextMatch(piece: 5, span: TextSpan(start: 1, length: 4)),
        ]
        coordinator.send(.found(matches, query: "text"))

        XCTAssertEqual(
            coordinator.findsByPiece,
            [
                3: [TextSpan(start: 0, length: 4), TextSpan(start: 5, length: 4)],
                5: [TextSpan(start: 1, length: 4)],
            ]
        )

        coordinator.send(.find(false))
        XCTAssertTrue(coordinator.findsByPiece.isEmpty)
    }

    @MainActor
    func testTextLinesChangedIsANoOpWhenReadingLineIsHidden() {
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-lines-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: nil,
            opening: nil,
            showsLine: false,
            library: library,
            plainText: { $0 }
        )

        let initialTick = coordinator.lineLayoutTick
        coordinator.textLinesChanged([0...20, 24...44])
        XCTAssertEqual(coordinator.lineLayoutTick, initialTick)

        coordinator.send(.showLine(true))
        coordinator.textLinesChanged([0...20, 24...44])
        XCTAssertGreaterThan(coordinator.lineLayoutTick, initialTick)
    }

    @MainActor
    func testCoordinatorPrecomputesHeadingAndSectionTitles() {
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-headings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: nil,
            opening: nil,
            showsLine: false,
            library: library,
            plainText: { "plain:\($0)" }
        )

        XCTAssertNil(coordinator.headingTitle(at: 0))
        XCTAssertEqual(coordinator.headingTitle(at: 2), "plain:One")
        XCTAssertEqual(coordinator.headingTitle(at: 4), "plain:Two")
        XCTAssertEqual(coordinator.sectionTitle(before: 1), "Book")
        XCTAssertEqual(coordinator.sectionTitle(before: 3), "plain:One")
        XCTAssertEqual(coordinator.sectionTitle(before: 5), "plain:Two")
    }

    func testCollapseAllFoldsParentAndChildHeadingsAcrossLevels() {
        let nested = ReaderDocument(
            markdown: "# Book\n\nIntro.\n\n## Part One\n\n### Child A\n\nBody A.\n\n### Child B\n\nBody B.\n\n## Part Two\n\nBody Two.",
            title: "Book"
        )

        let collapsed = readerReduce(ReaderState(place: nil), .foldAll(true), document: nested)
        XCTAssertEqual(collapsed.folded, nested.collapsibleHeadings)
        XCTAssertEqual(collapsed.folded, [2, 3, 5, 7])
        XCTAssertEqual(nested.visibleBlocks(folded: collapsed.folded), [1, 2, 7])

        let expanded = readerReduce(collapsed, .foldAll(false), document: nested)
        XCTAssertTrue(expanded.folded.isEmpty)
    }

    func testMovingReadingLineOverCollapsedHeadingUnfoldsOnlyThatHeadingStepByStep() {
        let nested = ReaderDocument(
            markdown: "# Book\n\nIntro.\n\n## Part One\n\n### Child A\n\nBody A.\n\n### Child B\n\nBody B.\n\n## Part Two\n\nBody Two.",
            title: "Book"
        )

        var state = readerReduce(ReaderState(place: 1), .foldAll(true), document: nested)
        state.showsLine = true
        state.line = ReadingLine(piece: 1, fraction: 0.5)

        state = readerReduce(state, .moveLine(ReadingLine(piece: 2, fraction: 0)), document: nested)
        XCTAssertFalse(state.folded.contains(2))
        XCTAssertTrue(state.folded.contains(3))
        XCTAssertTrue(state.folded.contains(5))
        XCTAssertTrue(state.folded.contains(7))

        state = readerReduce(state, .moveLine(ReadingLine(piece: 3, fraction: 0)), document: nested)
        XCTAssertFalse(state.folded.contains(3))
        XCTAssertTrue(state.folded.contains(5))
        XCTAssertTrue(state.folded.contains(7))
    }

    func testFastDownwardMoveUnfoldsCrossedVisibleHeadingsWithoutUnfoldingNestedChildren() {
        let nested = ReaderDocument(
            markdown: "# Book\n\nIntro.\n\n## Part One\n\n### Child A\n\nBody A.\n\n## Part Two\n\nBody Two.",
            title: "Book"
        )

        var state = readerReduce(ReaderState(place: 1), .foldAll(true), document: nested)
        state.showsLine = true
        state.line = ReadingLine(piece: 1, fraction: 0.5)

        state = readerReduce(state, .moveLine(ReadingLine(piece: 5, fraction: 0)), document: nested)
        XCTAssertFalse(state.folded.contains(2))
        XCTAssertFalse(state.folded.contains(5))
        XCTAssertTrue(state.folded.contains(3))
    }

    func testSettlingReadingLineOnCollapsedHeadingUnfoldsIt() {
        let nested = ReaderDocument(
            markdown: "# Book\n\nIntro.\n\n## Part One\n\n### Child A\n\nBody A.",
            title: "Book"
        )

        var state = ReaderState(place: 2)
        state.folded = [2, 3]
        state.showsLine = true
        state.line = ReadingLine(piece: 2, fraction: 0)

        let settled = readerReduce(state, .settleLine, document: nested)
        XCTAssertFalse(settled.folded.contains(2))
        XCTAssertTrue(settled.folded.contains(3))
    }

    @MainActor
    func testFindDeduplicatesPlainTextPreparationDuringRapidTyping() async {
        final class ExtractionCounter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0

            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer {
                    lock.unlock()
                }
                return value
            }
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "reader-dedupe-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let counter = ExtractionCounter()
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: nil,
            opening: nil,
            showsLine: false,
            library: library,
            plainText: { markdown in
                counter.increment()
                Thread.sleep(forTimeInterval: 0.03)
                return markdown
            }
        )

        let initialCount = counter.count
        coordinator.send(.find(true))
        coordinator.send(.findQuery("t"))
        coordinator.send(.findQuery("te"))
        coordinator.send(.find(false))
        coordinator.send(.find(true))
        coordinator.send(.findQuery("text"))

        for _ in 0 ..< 40 {
            if case .matches = coordinator.state.find?.result {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }

        let expectedTextBlocks = document.blocks.filter { block in
            if case .text = block {
                return true
            }
            return false
        }.count
        XCTAssertEqual(counter.count - initialCount, expectedTextBlocks)
        XCTAssertEqual(coordinator.state.find?.query, "text")
        XCTAssertEqual(coordinator.state.find?.matches.count, 2)

        var jumps: [Int] = []
        coordinator.scroll = { piece, _ in
            jumps.append(piece)
        }
        coordinator.send(.findQuery("one"))
        coordinator.send(.findQuery("two"))
        XCTAssertEqual(coordinator.state.find?.result, .searching)
        coordinator.send(.find(false))
        coordinator.send(.find(true))
        coordinator.send(.findQuery("intro"))
        for _ in 0 ..< 40 {
            if !jumps.isEmpty {
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(jumps, [1])
    }

    @MainActor
    func testCachedTextLineStopsResolveLinePositionsAcrossVisibleBlocks() {
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-stops-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: nil,
            opening: nil,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        coordinator.send(.foldAll(false))
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.rowChanged(3, CGRect(x: 0, y: 120, width: 320, height: 100))
        coordinator.shownChanged([1, 3])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52, 130 ... 148, 154 ... 172])

        let nearSecondBlock = coordinator.line(near: 151)
        XCTAssertEqual(nearSecondBlock?.piece, 3)
        XCTAssertNotNil(coordinator.y(of: ReadingLine(piece: 3, fraction: 0.4)))
    }

    @MainActor
    func testReturnTargetAppearsWhenScrolledFarFromReadingLine() {
        let longDocument = ReaderDocument(
            markdown: "# Book\n\nP1.\n\nP2.\n\nP3.\n\nP4.\n\nP5.\n\nP6.\n\nP7.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-return-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: longDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        coordinator.send(.opened)
        coordinator.send(.moveLine(ReadingLine(piece: 6, fraction: 0)))
        coordinator.send(.scrolled(1))
        XCTAssertEqual(coordinator.returnTarget(), ReturnTarget(piece: 6, direction: .down))

        coordinator.send(.scrolled(5))
        XCTAssertNil(coordinator.returnTarget())

        coordinator.send(.moveLine(ReadingLine(piece: 1, fraction: 0)))
        coordinator.send(.scrolled(6))
        XCTAssertEqual(coordinator.returnTarget(), ReturnTarget(piece: 1, direction: .up))
    }

    @MainActor
    func testSettlingAfterMovingLineDoesNotScrollToTop() {
        let longDocument = ReaderDocument(
            markdown: "# Book\n\nP1.\n\nP2.\n\nP3.\n\nP4.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-settle-scroll-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: longDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        var scrolls: [Int] = []
        coordinator.scroll = { piece, _ in
            scrolls.append(piece)
        }
        coordinator.send(.opened)
        scrolls.removeAll()

        coordinator.send(.settleLine)
        XCTAssertTrue(scrolls.isEmpty)

        coordinator.send(.moveLine(ReadingLine(piece: 2, fraction: 0)))
        coordinator.send(.settleLine)
        XCTAssertTrue(scrolls.isEmpty)

        coordinator.send(.moveLine(ReadingLine(piece: 3, fraction: 1)))
        coordinator.send(.settleLine)
        XCTAssertTrue(scrolls.isEmpty)
    }

    @MainActor
    func testTapAdvanceShiftsExactlyOneVisualLineDown() {
        let twoParagraphDocument = ReaderDocument(
            markdown: "# Book\n\nFirst line.\n\nSecond line.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-tap-advance-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: twoParagraphDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.rowChanged(2, CGRect(x: 0, y: 120, width: 320, height: 100))
        coordinator.shownChanged([1, 2])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52, 130 ... 148, 154 ... 172])

        var visitedYs: [CGFloat] = []
        if let startLine = coordinator.state.line, let startY = coordinator.y(of: startLine) {
            visitedYs.append(startY)
        }
        XCTAssertEqual(coordinator.state.line, ReadingLine(piece: 1, fraction: 0))

        for _ in 0 ..< 4 {
            coordinator.send(.advanceLine)
            if let line = coordinator.state.line, let lineY = coordinator.y(of: line) {
                visitedYs.append(lineY)
            }
        }

        XCTAssertEqual(visitedYs.count, 5)
        XCTAssertEqual(visitedYs, [-7, 31, 113, 151, 213])
        XCTAssertEqual(coordinator.state.line, ReadingLine(piece: 2, fraction: 1))
    }

    @MainActor
    func testTapAdvanceClampsCleanlyAtEndOfArticle() {
        let shortDocument = ReaderDocument(
            markdown: "# Book\n\nOnly paragraph.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-tap-clamp-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: shortDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        var scrollTargets: [CGFloat] = []
        coordinator.viewportHeight = { 600 }
        coordinator.scrollToY = { targetY, _, _ in
            scrollTargets.append(targetY)
        }
        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.shownChanged([1])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52])

        coordinator.send(.advanceLine)
        coordinator.send(.advanceLine)
        let endLine = coordinator.state.line
        let endScrollCount = scrollTargets.count
        XCTAssertEqual(endLine, ReadingLine(piece: 1, fraction: 1))

        coordinator.send(.advanceLine)
        coordinator.send(.advanceLine)
        XCTAssertEqual(coordinator.state.line, endLine)
        XCTAssertEqual(scrollTargets.count, endScrollCount)
    }

    @MainActor
    func testTapAdvanceScrollsLineToQuarterViewportHeight() {
        let twoParagraphDocument = ReaderDocument(
            markdown: "# Book\n\nFirst line.\n\nSecond line.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-tap-scroll-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: twoParagraphDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        var scrollTargets: [CGFloat] = []
        coordinator.viewportHeight = { 800 }
        coordinator.scrollToY = { targetY, _, _ in
            scrollTargets.append(targetY)
        }
        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.rowChanged(2, CGRect(x: 0, y: 120, width: 320, height: 100))
        coordinator.shownChanged([1, 2])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52, 130 ... 148, 154 ... 172])

        coordinator.send(.advanceLine)
        XCTAssertEqual(scrollTargets, [31 - 200])

        coordinator.send(.advanceLine)
        XCTAssertEqual(scrollTargets, [31 - 200, 113 - 200])

        XCTAssertEqual(
            ReaderCoordinator.scrollTargetY(forLineY: 400, viewportHeight: 800, viewportFraction: 0.25),
            200
        )
        XCTAssertEqual(
            ReaderCoordinator.scrollTargetY(forLineY: 400, viewportHeight: 0, viewportFraction: 0.25),
            400
        )
        XCTAssertEqual(
            ReaderCoordinator.clampedContentOffsetY(
                forTargetY: 300,
                contentHeight: 2000,
                viewportHeight: 800,
                topInset: 80,
                bottomInset: 40
            ),
            220
        )
        XCTAssertEqual(
            ReaderCoordinator.clampedContentOffsetY(
                forTargetY: -100,
                contentHeight: 2000,
                viewportHeight: 800,
                topInset: 80,
                bottomInset: 40
            ),
            -80
        )
    }

    @MainActor
    func testNarrationTwoWaySyncReusesQuarterViewportScrollAndRespectsManualScroll() {
        let document = ReaderDocument(
            markdown: "# Book\n\nFirst line.\n\nSecond line.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-narration-sync-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: document,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        var scrollTargets: [CGFloat] = []
        var seekCalls: [(Int, Double)] = []
        coordinator.viewportHeight = { 800 }
        coordinator.scrollToY = { targetY, _, _ in
            scrollTargets.append(targetY)
        }
        coordinator.onNarrationSeek = { piece, fraction in
            seekCalls.append((piece, fraction))
        }
        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.rowChanged(2, CGRect(x: 0, y: 120, width: 320, height: 100))
        coordinator.shownChanged([1, 2])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52, 130 ... 148, 154 ... 172])

        coordinator.setNarrationActive(true)
        let firstCursor = NarrationCursor(
            piece: 1,
            time: 1.0,
            segmentFraction: 0.4,
            wordIndex: 0,
            word: nil,
            alignment: .proportional
        )
        coordinator.send(.narratedCursor(firstCursor))
        XCTAssertEqual(coordinator.state.line, ReadingLine(piece: 1, fraction: 0.4))
        XCTAssertEqual(scrollTargets.count, 1)

        coordinator.noteUserScroll()
        XCTAssertEqual(coordinator.narrationScrollMode, .detached)
        coordinator.send(.scrolled(2))
        XCTAssertEqual(coordinator.returnTarget()?.piece, 1)

        let secondCursor = NarrationCursor(
            piece: 2,
            time: 6.0,
            segmentFraction: 0.5,
            wordIndex: 0,
            word: nil,
            alignment: .proportional
        )
        coordinator.send(.narratedCursor(secondCursor))
        XCTAssertEqual(coordinator.state.line, ReadingLine(piece: 2, fraction: 0.5))
        XCTAssertEqual(scrollTargets.count, 1)

        coordinator.resumeNarrationAutoScroll()
        XCTAssertEqual(coordinator.narrationScrollMode, .following)
        XCTAssertEqual(scrollTargets.count, 2)

        coordinator.seekNarration(toPiece: 1, fraction: 0.25)
        XCTAssertEqual(seekCalls.last?.0, 1)
        XCTAssertEqual(seekCalls.last?.1, 0.25)

        coordinator.noteUserScroll()
        coordinator.send(.advanceLine)
        XCTAssertEqual(coordinator.narrationScrollMode, .following)
        XCTAssertEqual(seekCalls.count, 2)
    }

    @MainActor
    func testManualDragDoesNotForceQuarterTapAdvanceJump() {
        let twoParagraphDocument = ReaderDocument(
            markdown: "# Book\n\nFirst line.\n\nSecond line.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-manual-drag-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: twoParagraphDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        var scrollTargets: [CGFloat] = []
        coordinator.viewportHeight = { 800 }
        coordinator.scrollToY = { targetY, _, _ in
            scrollTargets.append(targetY)
        }
        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 100))
        coordinator.rowChanged(2, CGRect(x: 0, y: 120, width: 320, height: 100))
        coordinator.shownChanged([1, 2])
        coordinator.textLinesChanged([10 ... 28, 34 ... 52, 130 ... 148, 154 ... 172])

        coordinator.send(.moveLine(ReadingLine(piece: 2, fraction: 0)))
        coordinator.send(.settleLine)
        XCTAssertTrue(scrollTargets.isEmpty)

        coordinator.send(.moveLine(ReadingLine(piece: 1, fraction: 0)))
        coordinator.send(.settleLine)
        XCTAssertTrue(scrollTargets.isEmpty)

        coordinator.send(.advanceLine)
        XCTAssertEqual(scrollTargets, [31 - 200])
    }

    @MainActor
    func testTapAdvanceNormalizedFractionMatchesExactInterLineStopAndMaskBoundary() throws {
        let twoParagraphDocument = ReaderDocument(
            markdown: "# Book\n\nFirst block.\n\nSecond block.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-stop-invariant-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: twoParagraphDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        let rowFrames: [Int: CGRect] = [
            1: CGRect(x: 0, y: 0, width: 320, height: 120),
            2: CGRect(x: 0, y: 140, width: 320, height: 100),
        ]
        coordinator.send(.opened)
        for (piece, frame) in rowFrames {
            coordinator.rowChanged(piece, frame)
        }
        coordinator.shownChanged([1, 2])
        coordinator.textLinesChanged([
            12 ... 30,
            38 ... 56,
            64 ... 82,
            152 ... 170,
            178 ... 196,
        ])

        let expectedInteriorStops = Set<Double>([34, 60, 174])
        var interiorStopCount = 0

        for _ in 0 ..< 6 {
            coordinator.send(.advanceLine)
            guard let activeLine = coordinator.state.line,
                  let lineY = coordinator.y(of: activeLine),
                  let rowFrame = rowFrames[activeLine.piece] else {
                XCTFail("Expected active reading line with valid Y and row frame")
                return
            }
            XCTAssertEqual(coordinator.normalizedLine(activeLine), activeLine)
            if activeLine.fraction > 0 && activeLine.fraction < 1 {
                interiorStopCount += 1
                let contentHeight = rowFrame.height - REEDSpacing.gap
                let maskSplitY = rowFrame.minY + activeLine.fraction * contentHeight
                XCTAssertEqual(maskSplitY, lineY, accuracy: 0.001)
                XCTAssertTrue(expectedInteriorStops.contains(Double(lineY)))
            }
        }

        XCTAssertEqual(interiorStopCount, 3)

        let driftedLine = ReadingLine(piece: 1, fraction: 0.4)
        let normalizedDrifted = coordinator.normalizedLine(driftedLine)
        let driftedLineY = try XCTUnwrap(coordinator.y(of: driftedLine))
        let rowOneFrame = try XCTUnwrap(rowFrames[1])
        let rowOneContentHeight = rowOneFrame.height - REEDSpacing.gap
        let normalizedMaskSplitY = rowOneFrame.minY + normalizedDrifted.fraction * rowOneContentHeight
        XCTAssertEqual(normalizedMaskSplitY, driftedLineY, accuracy: 0.001)
        XCTAssertEqual(driftedLineY, 34, accuracy: 0.001)
    }

    @MainActor
    func testSingleLineMeasuredBlockSnapsMidBlockFractionToPlateGap() {
        let oneLineDocument = ReaderDocument(
            markdown: "# Book\n\nShort line.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-single-line-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let coordinator = ReaderCoordinator(
            document: oneLineDocument,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 1,
            opening: 1,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        coordinator.send(.opened)
        coordinator.rowChanged(1, CGRect(x: 0, y: 0, width: 320, height: 60))
        coordinator.shownChanged([1])
        coordinator.textLinesChanged([12 ... 30])

        let upperMidLine = ReadingLine(piece: 1, fraction: 0.3)
        XCTAssertEqual(coordinator.normalizedLine(upperMidLine), ReadingLine(piece: 1, fraction: 0))
        XCTAssertEqual(coordinator.y(of: upperMidLine), -REEDSpacing.gap / 2)

        let lowerMidLine = ReadingLine(piece: 1, fraction: 0.7)
        XCTAssertEqual(coordinator.normalizedLine(lowerMidLine), ReadingLine(piece: 1, fraction: 1))
        XCTAssertEqual(coordinator.y(of: lowerMidLine), 60 - REEDSpacing.gap / 2)
    }

    func testReadingLineUsesSingleContentCoordinateSystemInsideContentOverlay() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let readerDir = repoRoot.appending(path: "App/REED/Reader")
        let plateViewerDir = repoRoot.appending(path: "Packages/REEDSurface/Sources/PlateViewer")
        let plateScrollSource = try String(contentsOf: plateViewerDir.appending(path: "PlateScrollList.swift"), encoding: .utf8)
        let lineViewSource = try String(contentsOf: readerDir.appending(path: "ReadingLineHost.swift"), encoding: .utf8)
        let sessionSource = try String(contentsOf: readerDir.appending(path: "ReadingSession.swift"), encoding: .utf8)

        let removedSymbols = [
            "ScrollViewportMetrics",
            "ViewportMetricsModifier",
            "onViewportMetricsChange",
            "displayedY",
        ]
        for symbol in removedSymbols {
            XCTAssertFalse(plateScrollSource.contains(symbol))
            XCTAssertFalse(lineViewSource.contains(symbol))
            XCTAssertFalse(sessionSource.contains(symbol))
        }

        let overlayStart = try XCTUnwrap(sessionSource.range(of: "contentOverlay: {"))
        let overlaySlice = sessionSource[overlayStart.upperBound...]
        let installerRange = try XCTUnwrap(overlaySlice.range(of: "TapAdvanceInstaller("))
        let lineViewRange = try XCTUnwrap(overlaySlice.range(of: "ReadingLineView(reader: reader)"))
        XCTAssertLessThan(lineViewRange.lowerBound, installerRange.lowerBound)
        XCTAssertFalse(lineViewSource.contains("viewportMetrics"))
        XCTAssertTrue(lineViewSource.contains("shouldBeRequiredToFailBy"))
    }

    @MainActor
    func testReopeningPreservesSavedReadingLineWhenTopVisibleBlockDiffers() {
        let multiBlock = ReaderDocument(
            markdown: "# Book\n\nOne.\n\nTwo.\n\nThree.",
            title: "Book"
        )
        let root = FileManager.default.temporaryDirectory.appending(path: "reader-line-persist-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let savedLine = ReadingLine(piece: 3, fraction: 0.5)
        library.apply(.line(savedLine, itemID: "article:book"))

        let reopened = ReaderCoordinator(
            document: multiBlock,
            materialID: "article:book",
            title: "Book",
            source: nil,
            baseURL: root,
            kind: .article,
            place: 2,
            opening: 2,
            showsLine: true,
            library: library,
            plainText: { $0 }
        )

        XCTAssertEqual(reopened.state.line, savedLine)
    }

    func testNextPullStatePullsProportionallyAndArmsAtThreshold() {
        var state = NextPullState()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isVisible)
        XCTAssertFalse(state.isArmed)

        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold * 0.5, isInteracting: true))
        XCTAssertEqual(state.phase, .pulling(progress: 0.5))
        XCTAssertEqual(state.progress, 0.5, accuracy: 0.001)
        XCTAssertTrue(state.isVisible)
        XCTAssertFalse(state.isArmed)

        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold, isInteracting: true))
        XCTAssertEqual(state.phase, .armed)
        XCTAssertEqual(state.progress, 1)
        XCTAssertTrue(state.isVisible)
        XCTAssertTrue(state.isArmed)
    }

    func testNextPullStateTriggersOnceWhenLiftedEvenIfOverscrollAlreadyDropped() {
        var state = NextPullState()
        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold + 6, isInteracting: true))
        XCTAssertEqual(state.phase, .armed)

        XCTAssertTrue(state.update(overscroll: 10, isInteracting: false))
        XCTAssertEqual(state.phase, .triggered)
        XCTAssertFalse(state.isVisible)
        XCTAssertFalse(state.isArmed)

        XCTAssertFalse(state.update(overscroll: 0, isInteracting: false))
        XCTAssertFalse(state.update(overscroll: 80, isInteracting: true))
        XCTAssertEqual(state.phase, .triggered)
    }

    func testNextPullStateAppliesHysteresisWhileInteracting() {
        var state = NextPullState()
        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold + 4, isInteracting: true))
        XCTAssertEqual(state.phase, .armed)

        XCTAssertFalse(state.update(overscroll: NextPullState.unarmThreshold + 4, isInteracting: true))
        XCTAssertEqual(state.phase, .armed)

        XCTAssertFalse(state.update(overscroll: NextPullState.unarmThreshold, isInteracting: true))
        XCTAssertEqual(state.phase, .armed)

        XCTAssertFalse(state.update(overscroll: NextPullState.unarmThreshold - 1, isInteracting: true))
        XCTAssertEqual(state.phase, .pulling(progress: (NextPullState.unarmThreshold - 1) / NextPullState.armThreshold))
        XCTAssertFalse(state.isArmed)
    }

    func testNextPullStateManualTriggerAndReset() {
        var state = NextPullState()
        XCTAssertFalse(state.update(overscroll: 10, isInteracting: true))
        XCTAssertTrue(state.triggerManually())
        XCTAssertEqual(state.phase, .triggered)
        XCTAssertFalse(state.triggerManually())

        state.reset()
        XCTAssertEqual(state.phase, .idle)
        XCTAssertTrue(state.triggerManually())
        XCTAssertEqual(state.phase, .triggered)
    }

    func testNextPullStateIgnoresDecelerationBouncePastThreshold() {
        var state = NextPullState()
        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold + 10, isInteracting: false))
        XCTAssertEqual(state.phase, .idle)
        XCTAssertFalse(state.isArmed)
        XCTAssertFalse(state.isVisible)

        XCTAssertFalse(state.update(overscroll: 12, isInteracting: true))
        XCTAssertEqual(state.phase, .pulling(progress: 12 / NextPullState.armThreshold))
        XCTAssertFalse(state.update(overscroll: NextPullState.armThreshold + 5, isInteracting: false))
        XCTAssertEqual(state.phase, .idle)
    }

    func testScrollViewBottomOverscrollStartsImmediatelyAtRubberBandWithInsets() {
        let topInset: CGFloat = 106
        let bottomInset: CGFloat = 34
        let boundsHeight: CGFloat = 844
        let tallContentHeight: CGFloat = 2000
        let restingBottomY = tallContentHeight + bottomInset - boundsHeight

        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: restingBottomY,
                contentHeight: tallContentHeight,
                boundsHeight: boundsHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: restingBottomY + 1,
                contentHeight: tallContentHeight,
                boundsHeight: boundsHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            1,
            accuracy: 0.001
        )
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: restingBottomY + NextPullState.armThreshold,
                contentHeight: tallContentHeight,
                boundsHeight: boundsHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            NextPullState.armThreshold,
            accuracy: 0.001
        )

        let shortContentHeight: CGFloat = 500
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: -topInset,
                contentHeight: shortContentHeight,
                boundsHeight: boundsHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            scrollViewBottomOverscroll(
                contentOffsetY: -topInset + 5,
                contentHeight: shortContentHeight,
                boundsHeight: boundsHeight,
                topInset: topInset,
                bottomInset: bottomInset
            ),
            5,
            accuracy: 0.001
        )
    }

    @MainActor
    func testReaderAppearanceModifierScalesRenderedBodyHeight() {
        let defaults = UserDefaults.standard
        let savedSize = defaults.object(forKey: ReaderAppearance.typeSizeKey)
        let savedFont = defaults.object(forKey: ReaderAppearance.fontKey)
        defer {
            if let savedSize {
                defaults.set(savedSize, forKey: ReaderAppearance.typeSizeKey)
            } else {
                defaults.removeObject(forKey: ReaderAppearance.typeSizeKey)
            }
            if let savedFont {
                defaults.set(savedFont, forKey: ReaderAppearance.fontKey)
            } else {
                defaults.removeObject(forKey: ReaderAppearance.fontKey)
            }
        }

        defaults.set(ReaderFont.system.rawValue, forKey: ReaderAppearance.fontKey)
        var heights: [CGFloat] = []
        for sizeIndex in [0, 3, 6] {
            defaults.set(sizeIndex, forKey: ReaderAppearance.typeSizeKey)
            let sample = StructuredText(markdown: "Long-form reading works best when text scales clearly.")
                .modifier(ReaderAppearanceModifier())
                .frame(width: 320, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            let renderer = ImageRenderer(content: sample)
            renderer.scale = 1
            let renderedHeight = renderer.cgImage.map { CGFloat($0.height) } ?? 0
            heights.append(renderedHeight)
        }

        XCTAssertGreaterThan(heights[0], 0)
        XCTAssertLessThan(heights[0], heights[1])
        XCTAssertLessThan(heights[1], heights[2])
    }

    @MainActor
    func testTextualHighlightRendersDistinctBackgroundPixelsInLightAndDarkMode() {
        let sampleMarkdown = "Long-form reading works best when highlights are visible."
        let plainParser = MarkedMarkdown(baseURL: nil, marks: [])
        let markedParser = MarkedMarkdown(
            baseURL: nil,
            marks: [QuoteMark(quote: "reading works best", mark: .highlight)]
        )

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let plainImage = renderSample(sampleMarkdown, parser: plainParser, colorScheme: scheme)
            let markedImage = renderSample(sampleMarkdown, parser: markedParser, colorScheme: scheme)
            let changedPixels = differingPixelCount(between: plainImage, and: markedImage)
            XCTAssertGreaterThan(
                changedPixels,
                400,
                "Expected highlight marker pixels to differ clearly in \(scheme)"
            )
        }
    }

    @MainActor
    private func renderSample(
        _ markdown: String,
        parser: MarkedMarkdown,
        colorScheme: ColorScheme
    ) -> CGImage {
        let view = StructuredText(markdown, parser: parser)
            .modifier(ReaderAppearanceModifier())
            .environment(\.colorScheme, colorScheme)
            .padding(12)
            .background(colorScheme == .dark ? Color.black : Color.white)
            .frame(width: 320, alignment: .leading)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.cgImage!
    }

    private func differingPixelCount(between first: CGImage, and second: CGImage) -> Int {
        guard first.width == second.width, first.height == second.height else {
            return max(first.width * first.height, second.width * second.height)
        }
        let width = first.width
        let height = first.height
        let bytesPerRow = width * 4
        var firstBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        var secondBytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let firstContext = CGContext(
            data: &firstBytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ),
        let secondContext = CGContext(
            data: &secondBytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return 0
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        firstContext.draw(first, in: rect)
        secondContext.draw(second, in: rect)
        var count = 0
        for index in stride(from: 0, to: firstBytes.count, by: 4) {
            let deltaR = abs(Int(firstBytes[index]) - Int(secondBytes[index]))
            let deltaG = abs(Int(firstBytes[index + 1]) - Int(secondBytes[index + 1]))
            let deltaB = abs(Int(firstBytes[index + 2]) - Int(secondBytes[index + 2]))
            if deltaR + deltaG + deltaB > 18 {
                count += 1
            }
        }
        return count
    }

    func testReaderWidthModes() {
        XCTAssertEqual(ReaderWidth.comfortable.maxContentWidth(in: 834), 560)
        XCTAssertEqual(ReaderWidth.comfortable.maxContentWidth(in: 1200), 720)
        XCTAssertNil(ReaderWidth.full.maxContentWidth(in: 834))
        XCTAssertNil(ReaderWidth.full.maxContentWidth(in: 1200))
    }

    func testReadThroughLastParagraphAdvancesLineToEnd() {
        let lastPiece = document.blocks.count - 1
        var state = ReaderState(place: 0)
        state.showsLine = true
        state.line = ReadingLine(piece: 0, fraction: 0)
        state = readerReduce(state, .readThrough(lastPiece), document: document)
        XCTAssertEqual(state.line, ReadingLine(piece: lastPiece, fraction: 1))
    }
}
