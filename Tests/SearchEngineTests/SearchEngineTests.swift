import Foundation
import SearchEngine
import XCTest

final class SearchEngineTests: XCTestCase {
    func testFullTextDatabaseIndexesStreamsAndReopensFromDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "search-engine-test-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let dbURL = root.appending(path: "fts.sqlite")
        let records = [
            FullTextRecord(documentID: "doc-1", kind: 0, piece: 1, text: "Swift concurrency uses structured tasks."),
            FullTextRecord(documentID: "doc-2", kind: 1, seconds: 12.5, text: "Structured programming improves clarity.")
        ]

        let database = await FullTextDatabase.load(
            signature: "v1",
            storageURL: dbURL,
            incomplete: false
        ) {
            records
        }
        XCTAssertTrue(database.isCurrent(forManifest: "v1"))

        var hits: [FullTextMatch] = []
        for await batch in database.streamQuery(foldedQuery: TextFold.folded("structured"), originalQuery: "structured") {
            hits.append(contentsOf: batch)
        }
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(Set(hits.map(\.documentID)), ["doc-1", "doc-2"])

        let reopened = await FullTextDatabase.openExisting(storageURL: dbURL, expectedManifestSignature: "v1")
        XCTAssertEqual(reopened?.isUpToDate, true)
        XCTAssertEqual(reopened?.incomplete, false)
    }

    func testTextMatcherHandlesWholeWordsAndFuzzyMatches() {
        let exact = TextMatcher.spans(of: "cat", in: "catalog cat concatenate", wholeWords: true)
        XCTAssertEqual(exact, [TextSpan(start: 8, length: 3)])

        let fuzzy = TextMatcher.fuzzySpans(query: "algoritm", in: "Fast algorithm design")
        XCTAssertEqual(fuzzy.count, 1)
        XCTAssertEqual(fuzzy.first?.range(in: "Fast algorithm design").map { String("Fast algorithm design"[$0]) }, "algorithm")
    }

    func testSearchExcerptCollapsesWhitespaceAndShiftsSpan() {
        let raw = "  Hello\n\n   world   here  "
        let span = TextMatcher.spans(of: "world", in: raw, wholeWords: true).first!
        let excerpt = SearchExcerpt.around(raw, span: span, limit: 180)
        XCTAssertEqual(excerpt.text, "Hello world here")
        XCTAssertEqual(excerpt.span.range(in: excerpt.text).map { String(excerpt.text[$0]) }, "world")
    }

    func testPlainTextExtractorStripsMarkdownAndLatex() {
        let clean = PlainTextExtractor.extract("See [Paper](https://example.com) with **bold** and $\\alpha + \\mathrm{x}$")
        XCTAssertEqual(clean, "See Paper with bold and + x")
    }
}
