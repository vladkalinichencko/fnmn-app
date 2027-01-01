import CardSurface
import REEDCore
import XCTest
import REEDDesignSystem
@testable import REED

@MainActor
final class LibraryUITests: XCTestCase {
    func testCollectionMembershipDetectsNonePartialAndAll() {
        let albumsByItem: [String: [String]] = [
            "a": ["AI", "Reading"],
            "b": ["AI"],
            "c": []
        ]
        let lookup: (String) -> [String] = { itemID in
            albumsByItem[itemID] ?? []
        }

        XCTAssertEqual(CollectionMembership.state(of: [], in: "AI", albumsOf: lookup), .none)
        XCTAssertEqual(CollectionMembership.state(of: ["c"], in: "AI", albumsOf: lookup), .none)
        XCTAssertEqual(CollectionMembership.state(of: ["a", "b"], in: "AI", albumsOf: lookup), .all)
        XCTAssertEqual(CollectionMembership.state(of: ["a", "b"], in: "Reading", albumsOf: lookup), .partial)
        XCTAssertEqual(CollectionMembership.state(of: ["a", "c"], in: "AI", albumsOf: lookup), .partial)
    }

    func testSearchGridEntriesCollapseRepeatedHitsPerItemAndPreferExcerptHit() {
        let materialHit = SearchHit(itemID: "a1", source: .material, text: "Summary")
        let textHit = SearchHit(
            itemID: "a1",
            source: .text,
            piece: 4,
            text: "Matched paragraph",
            span: TextSpan(start: 0, length: 7)
        )
        let secondItemHit = SearchHit(itemID: "a2", source: .material, text: "Other")

        let entries = SearchGridEntry.grouped(
            [materialHit, textHit, secondItemHit],
            sectionPrefix: "0:AI"
        )

        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].itemID, "a1")
        XCTAssertEqual(entries[0].primaryHit, textHit)
        XCTAssertEqual(entries[0].matchCount, 2)
        XCTAssertEqual(entries[1].itemID, "a2")
        XCTAssertEqual(entries[1].matchCount, 1)
    }

    func testInProgressKeepsActiveJobsVisibleAlongsideMaterialCards() {
        let folderPreparing = ImportJob(
            id: UUID(),
            input: .libraryFolder(URL(fileURLWithPath: "/tmp/REED")),
            phase: .preparing(.readingLibraryFolder, on: .tile)
        )
        let folderFailed = ImportJob(
            id: UUID(),
            input: .libraryFolder(URL(fileURLWithPath: "/tmp/REED")),
            phase: .failed("Folder unavailable", on: .tile)
        )
        let sortedVideoJob = ImportJob(
            id: UUID(),
            input: .videoFile(itemID: "vid-1", url: URL(string: "https://example.com/v")!),
            phase: .preparing(.sending, on: .card("vid-1"))
        )
        let unsortedStubJob = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com/a")!),
            phase: .preparing(.sending, on: .card("stub-1"))
        )

        let visible = InProgressFilter.visibleJobs(
            from: [folderPreparing, folderFailed, sortedVideoJob, unsortedStubJob]
        )
        XCTAssertEqual(visible.map(\.id), [folderFailed.id, sortedVideoJob.id, unsortedStubJob.id])
    }

    func testImportActionsMatchTheCard() {
        let captionsIssue = UserFacingIssue.from(
            code: "captions_unavailable",
            message: "No captions",
            detail: "yt-dlp returned no tracks",
            retryAction: .captions
        )
        let captionsJob = ImportJob(
            id: UUID(),
            input: .retryCaptions(itemID: "v1", url: URL(string: "https://youtube.com/watch?v=1")!),
            phase: .failed(captionsIssue, on: .card("v1"), serverJobID: "srv-1")
        )
        XCTAssertEqual(captionsJob.primaryAction?.title, "Retry Captions")
        XCTAssertEqual(captionsJob.primaryAction?.symbol, "captions.bubble")
        XCTAssertEqual(captionsJob.issue?.developerReport, captionsIssue.developerReport)
        XCTAssertNotNil(captionsJob.serverJobID)

        let stoppedJob = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com")!),
            phase: .stopped(on: .tile, serverJobID: nil)
        )
        XCTAssertEqual(stoppedJob.primaryAction?.title, "Resume")
        XCTAssertNil(stoppedJob.issue?.developerReport)

        let duplicateJob = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com")!),
            phase: .duplicate(itemID: "existing-1")
        )
        XCTAssertEqual(duplicateJob.primaryAction?.title, "Open Existing")
    }

    func testProgressLineAndShadowTokensStaySubtle() {
        XCTAssertEqual(ProgressLine.thickness, 3)
        XCTAssertLessThanOrEqual(ProgressLine.rowMaxWidth, 180)
        XCTAssertEqual(REEDMetrics.cardShadowOpacity, 0)
        XCTAssertEqual(REEDMetrics.cardShadowRadius, 0)
        XCTAssertGreaterThan(REEDColor.readOpacity, 0)
        XCTAssertLessThan(REEDColor.readOpacity, 1)
        XCTAssertGreaterThan(REEDColor.ribbonNeighborOpacity, REEDColor.ribbonMinOpacity)
        XCTAssertLessThan(REEDColor.ribbonNeighborOpacity, REEDColor.ribbonActiveOpacity)
        XCTAssertGreaterThan(REEDColor.lineGlowLightOpacity, REEDColor.lineGlowDarkOpacity)
    }

    func testDomainTitlesBreakAtDotsAndSlashesWhilePreservingProseAndSearchHighlights() {
        let domainTitle = "hilbert-meng.github.io/posts/a-very-long-article-slug"
        XCTAssertEqual(
            DisplayTitle.breakable(domainTitle),
            "hilbert-meng.\u{200B}github.\u{200B}io/\u{200B}posts/\u{200B}a-very-long-article-slug"
        )
        XCTAssertEqual(DisplayTitle.breakable("Why Momentum Really Works."), "Why Momentum Really Works.")
        XCTAssertEqual(DisplayTitle.breakable("Release v2.0"), "Release v2.0")

        let spans = ReadingSearch.spans(of: "github.io", in: domainTitle)
        XCTAssertEqual(spans.count, 1)
        let highlighted = AttributedString.highlighted(domainTitle, spans: spans, breakDomains: true)
        let matched = highlighted.runs
            .filter { $0.backgroundColor == .find }
            .map { String(highlighted[$0.range].characters) }
            .joined()
        XCTAssertEqual(matched, "github.\u{200B}io")
    }

    func testItemOpenerRoutesFailedAndMissingLinksToLinkScreen() throws {
        let pageURL = try XCTUnwrap(URL(string: "https://hilbert-meng.github.io/post"))
        let linkItem = REEDCore.LibraryItem(
            id: "link:1",
            kind: .link,
            title: "hilbert-meng.github.io/post",
            byline: nil,
            source: nil,
            originalURL: pageURL,
            addedAt: nil,
            excerpt: nil,
            cover: nil,
            textDigest: ""
        )
        let failedJob = ImportJob(
            id: UUID(),
            input: .link(pageURL),
            phase: .failed("Timed out", on: .card(linkItem.id))
        )

        XCTAssertEqual(
            ItemOpener.target(for: linkItem, original: .web(pageURL), job: nil),
            .web(pageURL)
        )
        XCTAssertEqual(
            ItemOpener.target(for: linkItem, original: .web(pageURL), job: failedJob),
            .screen(.item(linkItem.id))
        )
        XCTAssertEqual(
            ItemOpener.target(for: linkItem, original: nil, job: nil),
            .screen(.item(linkItem.id))
        )
        let article = makeItem(id: "article:1", kind: .article, title: "Essay")
        XCTAssertEqual(
            ItemOpener.target(for: article, original: .web(pageURL), job: nil),
            .screen(.item(article.id))
        )
    }

    private func makeItem(
        id: String,
        kind: REEDCore.LibraryItem.Kind,
        title: String,
        byline: String? = nil
    ) -> REEDCore.LibraryItem {
        REEDCore.LibraryItem(
            id: id,
            kind: kind,
            title: title,
            byline: byline,
            source: nil,
            originalURL: nil,
            addedAt: nil,
            excerpt: nil,
            cover: nil,
            textDigest: ""
        )
    }
}
