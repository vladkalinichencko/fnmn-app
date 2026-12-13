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

    func testSearchGroupingFollowsActiveCollectionOrderAndKeepsUnsortedLast() {
        let groups: [(key: String, name: String)] = [
            (key: "Design", name: "Design"),
            (key: "AI", name: "AI")
        ]
        let hits = [
            SearchHit(itemID: "u1", source: .material, text: "Unsorted match"),
            SearchHit(itemID: "a1", source: .text, piece: 2, text: "AI match"),
            SearchHit(itemID: "d1", source: .material, text: "Design and AI match")
        ]
        let albumsByItem: [String: [String]] = [
            "a1": ["AI"],
            "d1": ["Design", "AI"],
            "u1": []
        ]

        let sections = SearchResultGrouping.groupByCollections(
            hits: hits,
            groups: groups,
            grouping: .albums,
            item: { _ in nil },
            albumsOf: { itemID in
                albumsByItem[itemID] ?? []
            }
        )

        XCTAssertEqual(sections.map(\.title), ["Design", "AI", "Unsorted"])
        XCTAssertEqual(sections[0].hits.map(\.itemID), ["d1"])
        XCTAssertEqual(sections[1].hits.map(\.itemID), ["a1", "d1"])
        XCTAssertEqual(sections[2].hits.map(\.itemID), ["u1"])
    }

    func testSearchGroupingSupportsTypesAndAuthors() {
        let article = makeItem(id: "a1", kind: .article, title: "Essay", byline: "Ada")
        let video = makeItem(id: "v1", kind: .video, title: "Talk", byline: nil)
        let itemsByID = ["a1": article, "v1": video]
        let hits = [
            SearchHit(itemID: "v1", source: .transcript, seconds: 12, text: "Hello"),
            SearchHit(itemID: "a1", source: .material, text: "Essay")
        ]

        let typeGroups: [(key: String, name: String)] = [
            (key: "video", name: "Videos"),
            (key: "article", name: "Articles")
        ]
        let byType = SearchResultGrouping.groupByCollections(
            hits: hits,
            groups: typeGroups,
            grouping: .types,
            item: { itemsByID[$0] },
            albumsOf: { _ in [] }
        )
        XCTAssertEqual(byType.map(\.title), ["Videos", "Articles"])

        let authorGroups: [(key: String, name: String)] = [
            (key: TextFold.folded("Ada"), name: "Ada")
        ]
        let byAuthor = SearchResultGrouping.groupByCollections(
            hits: hits,
            groups: authorGroups,
            grouping: .authors,
            item: { itemsByID[$0] },
            albumsOf: { _ in [] }
        )
        XCTAssertEqual(byAuthor.map(\.title), ["Ada", "Other"])
        XCTAssertEqual(byAuthor[0].hits.map(\.itemID), ["a1"])
        XCTAssertEqual(byAuthor[1].hits.map(\.itemID), ["v1"])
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

        let entries = SearchResultGrouping.gridEntries(
            for: [materialHit, textHit, secondItemHit],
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
