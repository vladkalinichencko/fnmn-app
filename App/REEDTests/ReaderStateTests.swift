import REEDCore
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
            note: nil,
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
            note: nil,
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
            note: nil,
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
}
