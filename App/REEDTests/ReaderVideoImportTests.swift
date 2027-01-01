import CorePrimitives
import Foundation
import REEDCore
import SearchEngine
import XCTest
@testable import REED

final class ReaderVideoImportTests: XCTestCase {
    func testReaderFindCyclesMatchesAndDropsStaleQuery() {
        var find: FindState?
        ReaderFind.reduce(&find, action: .open)
        ReaderFind.reduce(&find, action: .query("alpha"))
        let matches = [
            TextMatch(piece: 0, span: TextSpan(start: 0, length: 5)),
            TextMatch(piece: 2, span: TextSpan(start: 0, length: 5)),
        ]
        ReaderFind.reduce(&find, action: .found(matches, query: "beta"))
        XCTAssertEqual(find?.result, .searching)

        ReaderFind.reduce(&find, action: .found(matches, query: "alpha"))
        ReaderFind.reduce(&find, action: .step(1))
        XCTAssertEqual(find?.current, 1)
    }

    func testVideoSeekingFencesStaleCompletion() {
        var seek = VideoSeeking.State(pendingSeek: nil, seekFence: EpochFence(), seekError: nil)
        VideoSeeking.reduce(&seek, action: .start(seconds: 12))
        let firstID = seek.pendingSeek?.id ?? -1
        VideoSeeking.reduce(&seek, action: .start(seconds: 48))
        let secondID = seek.pendingSeek?.id ?? -1

        XCTAssertNil(VideoSeeking.reduceWithCompletedSeconds(&seek, action: .completed(id: firstID)))
        XCTAssertEqual(VideoSeeking.reduceWithCompletedSeconds(&seek, action: .completed(id: secondID)), 48)
        XCTAssertNil(seek.pendingSeek)
    }

    func testImportJobTransitionsPreparingToFailedAndRetry() {
        var job = ImportJob(
            id: UUID(),
            input: .link(URL(string: "https://example.com")!),
            phase: .preparing(.sending, on: .tile, serverJobID: nil)
        )
        let issue = UserFacingIssue(code: "net", summary: "Offline", detail: "Offline")
        ImportJob.reduce(&job, action: .failed(issue))
        if case .failed = job.phase {
            ImportJob.reduce(&job, action: .retry)
            XCTAssertTrue(job.isPreparing)
        } else {
            XCTFail("Expected failed phase")
        }
    }
}
