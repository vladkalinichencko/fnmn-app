import REEDCore
import XCTest
@testable import REED

final class VideoSourceTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/originals/video.mp4")

    func testAFileOnTheDevicePlays() {
        let source = VideoSource.of(original: file, downloading: nil) { _ in true }
        XCTAssertEqual(source, .local(file))
    }

    func testAFileListedOnlyByICloudComesDownFirst() {
        let source = VideoSource.of(original: file, downloading: nil) { _ in false }
        XCTAssertEqual(source, .coming(file))
    }

    func testAFileBeingFetchedIsNotPlayedYet() {
        let source = VideoSource.of(original: file, downloading: file) { _ in true }
        XCTAssertEqual(source, .coming(file))
    }

    func testAVideoWithoutAFilePlaysEmbedded() {
        XCTAssertEqual(VideoSource.of(original: nil, downloading: nil) { _ in true }, .embed)
    }
}

final class VideoStateTests: XCTestCase {
    private let cues = [
        VideoCue(id: "one", index: 0, startSeconds: 0, text: "One."),
        VideoCue(id: "two", index: 1, startSeconds: 30, text: "Two."),
        VideoCue(id: "three", index: 2, startSeconds: 60, text: "Three.")
    ]

    private var state: VideoState {
        VideoState(activeIndex: 0, pinnedCue: "one")
    }

    func testTappingALineAsksForThatSecondWithMonotonicSeekID() {
        let first = videoReduce(state, .jumped(toCue: 1), cues: cues)
        XCTAssertEqual(first.seekTo, 30)
        XCTAssertEqual(first.pendingSeek?.id, 1)
        XCTAssertEqual(first.activeIndex, state.activeIndex)

        let second = videoReduce(first, .jumped(toCue: 2), cues: cues)
        XCTAssertEqual(second.seekTo, 60)
        XCTAssertEqual(second.pendingSeek?.id, 2)
    }

    @MainActor
    func testReopeningUsesOnlyConfirmedSeeks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let package = ImportPackage(
            material: Material(id: "clip", kind: .article, title: "Clip", sourceURL: nil),
            sections: [],
            blocks: cues.map {
                Block(
                    id: $0.id,
                    sectionID: nil,
                    kind: .transcript,
                    html: $0.text,
                    startSeconds: $0.startSeconds
                )
            }
        )
        let video = VideoCoordinator(package: package, library: library)
        video.send(.played(10))
        video.send(.jumped(toCue: 2))
        let rejected = try XCTUnwrap(video.state.pendingSeek)
        video.send(.seekFailed(id: rejected.id, message: "Interrupted"))
        video.send(.paused)
        XCTAssertEqual(video.state.pinnedCue, "one")
        XCTAssertEqual(VideoCoordinator(package: package, library: library).start, 10)

        video.send(.jumped(toCue: 1))
        let accepted = try XCTUnwrap(video.state.pendingSeek)
        video.send(.seekCompleted(id: rejected.id))
        XCTAssertEqual(VideoCoordinator(package: package, library: library).start, 10)
        video.send(.seekCompleted(id: accepted.id))
        XCTAssertEqual(video.state.pinnedCue, "two")
        XCTAssertEqual(VideoCoordinator(package: package, library: library).start, 30)
        video.send(.jumped(toCue: 2))
        let oldPage = try XCTUnwrap(video.state.pendingSeek)
        video.send(.retryEmbed)
        video.send(.seekCompleted(id: oldPage.id))
        XCTAssertEqual(VideoCoordinator(package: package, library: library).start, 30)
    }

    func testAPlayerThatTookTheSeekLeavesNonePending() throws {
        let asked = videoReduce(state, .jumped(toCue: 1), cues: cues)
        let seekID = try XCTUnwrap(asked.pendingSeek?.id)
        XCTAssertNil(videoReduce(asked, .seekCompleted(id: seekID), cues: cues).seekTo)
    }

    func testLateAckFromSeekACannotClearSeekB() throws {
        let seekA = videoReduce(state, .jumped(toCue: 1), cues: cues)
        let seekAID = try XCTUnwrap(seekA.pendingSeek?.id)

        let seekB = videoReduce(seekA, .jumped(toCue: 2), cues: cues)
        let seekBID = try XCTUnwrap(seekB.pendingSeek?.id)
        XCTAssertNotEqual(seekAID, seekBID)

        let afterStaleAck = videoReduce(seekB, .seekCompleted(id: seekAID), cues: cues)
        XCTAssertEqual(afterStaleAck.pendingSeek, VideoSeek(id: seekBID, seconds: 60))

        let afterCurrentAck = videoReduce(afterStaleAck, .seekCompleted(id: seekBID), cues: cues)
        XCTAssertNil(afterCurrentAck.pendingSeek)
    }

    func testSeekFailureRecordsErrorInsteadOfSucceeding() throws {
        let asked = videoReduce(state, .jumped(toCue: 1), cues: cues)
        let seekID = try XCTUnwrap(asked.pendingSeek?.id)
        let failed = videoReduce(asked, .seekFailed(id: seekID, message: "Player not ready"), cues: cues)
        XCTAssertNil(failed.pendingSeek)
        XCTAssertEqual(failed.seekError?.code, "video_seek_failed")
        XCTAssertEqual(failed.seekError?.detail, "Player not ready")
    }

    func testRetryEmbedResetsFailedPhaseAndIncrementsRetryToken() {
        let failed = videoReduce(state, .embed(.failed("refused")), cues: cues)
        let retried = videoReduce(failed, .retryEmbed, cues: cues)
        XCTAssertEqual(retried.embed, .loading)
        XCTAssertEqual(retried.embedRetryToken, failed.embedRetryToken + 1)
    }

    func testAFailedPlayerDropsTheSeekInsteadOfApplyingItLater() {
        let asked = videoReduce(state, .jumped(toCue: 1), cues: cues)
        let failed = videoReduce(asked, .embed(.failed("refused")), cues: cues)
        XCTAssertNil(failed.seekTo)
        XCTAssertEqual(failed.embed, .failed("refused"))
    }

    func testAPlayerStillComingUpKeepsTheSeek() {
        let asked = videoReduce(state, .jumped(toCue: 1), cues: cues)
        XCTAssertEqual(videoReduce(asked, .embed(.loading), cues: cues).seekTo, 30)
        XCTAssertEqual(videoReduce(asked, .embed(.ready), cues: cues).seekTo, 30)
    }

    func testLeavingTheScreenDropsTheSeek() {
        let asked = videoReduce(state, .jumped(toCue: 1), cues: cues)
        XCTAssertNil(videoReduce(asked, .left, cues: cues).seekTo)
    }

    func testAnOutOfBoundsJumpLeavesStateUnchanged() {
        XCTAssertEqual(videoReduce(state, .jumped(toCue: -1), cues: cues), state)
        XCTAssertEqual(videoReduce(state, .jumped(toCue: cues.count), cues: cues), state)
        XCTAssertEqual(videoReduce(state, .jumped(toCue: 0), cues: []), state)
    }
}
