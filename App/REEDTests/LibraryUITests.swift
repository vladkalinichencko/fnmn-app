import REEDCore
import XCTest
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

    func testInProgressFilterShowsSortedJobsAndAvoidsDuplicatingActiveUnsortedStubs() {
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

        let stubItem = makeItem(id: "stub-1", kind: .link, title: "Pending")
        let settledItem = makeItem(id: "art-2", kind: .article, title: "Settled")
        let remainingUnsorted = InProgressFilter.unsortedExcludingActive(
            unsorted: [stubItem, settledItem],
            jobs: [unsortedStubJob]
        )
        XCTAssertEqual(remainingUnsorted.map(\.id), ["art-2"])
    }

    func testJobActionPlanProducesTargetedRetryAndDeveloperReport() {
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
        let captionsPlan = JobActionPlan(job: captionsJob)
        XCTAssertEqual(captionsPlan.retryTitle, "Retry Captions")
        XCTAssertEqual(captionsPlan.retrySymbol, "captions.bubble")
        XCTAssertEqual(captionsPlan.developerReport, captionsIssue.developerReport)
        XCTAssertTrue(captionsPlan.canCancelOnServer)
        XCTAssertTrue(captionsPlan.canDismiss)

        let stoppedJob = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com")!),
            phase: .stopped(on: .tile, serverJobID: nil)
        )
        let stoppedPlan = JobActionPlan(job: stoppedJob)
        XCTAssertEqual(stoppedPlan.retryTitle, "Resume")
        XCTAssertNil(stoppedPlan.developerReport)
        XCTAssertTrue(stoppedPlan.canDismiss)

        let duplicateJob = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com")!),
            phase: .duplicate(itemID: "existing-1", notice: "Already in your library.")
        )
        let duplicatePlan = JobActionPlan(job: duplicateJob)
        XCTAssertEqual(duplicatePlan.duplicateItemID, "existing-1")
        XCTAssertNil(duplicatePlan.retryTitle)
        XCTAssertTrue(duplicatePlan.canDismiss)
    }

    func testProgressLineAndShadowTokensStaySubtle() {
        XCTAssertEqual(ProgressLine.thickness, 3)
        XCTAssertLessThanOrEqual(ProgressLine.rowMaxWidth, 180)
        XCTAssertLessThanOrEqual(Tokens.cardShadowOpacity, 0.05)
        XCTAssertLessThanOrEqual(Tokens.cardShadowRadius, 2)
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
