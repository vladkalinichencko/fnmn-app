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
        VideoState(activeIndex: 0)
    }

    func testNotingPausesAndSyncsVideoWithTheSelectedPlate() throws {
        let notingCurrent = videoReduce(state, .plate(.note(0)), cues: cues)
        XCTAssertEqual(notingCurrent.pauseToken, 1)
        XCTAssertNil(notingCurrent.pendingSeek)
        XCTAssertEqual(notingCurrent.transcript, .noting(0))
        XCTAssertEqual(notingCurrent.pinnedCue(in: cues), "one")

        let strayTick = videoReduce(notingCurrent, .played(30), cues: cues)
        XCTAssertEqual(strayTick.activeIndex, 0)
        XCTAssertEqual(strayTick.pinnedCue(in: cues), "one")

        let resumed = videoReduce(strayTick, .resumed, cues: cues)
        XCTAssertEqual(resumed.transcript, .synced)
        let advanced = videoReduce(resumed, .played(60), cues: cues)
        XCTAssertEqual(advanced.activeIndex, 2)
        XCTAssertEqual(advanced.pinnedCue(in: cues), "three")

        let notingOther = videoReduce(state, .plate(.note(2)), cues: cues)
        XCTAssertEqual(notingOther.pauseToken, 1)
        let seek = try XCTUnwrap(notingOther.pendingSeek)
        XCTAssertEqual(seek.seconds, 60)
        XCTAssertTrue(seek.pause)
        let aligned = videoReduce(notingOther, .seekCompleted(id: seek.id), cues: cues)
        XCTAssertEqual(aligned.activeIndex, 2)
        XCTAssertEqual(aligned.transcript, .noting(2))
        XCTAssertEqual(aligned.pinnedCue(in: cues), "three")
    }

    func testResumingAfterHandScrollSnapsBackToTheVideoPosition() {
        var current = videoReduce(state, .scrolledByHand, cues: cues)
        current = videoReduce(current, .pinned("three"), cues: cues)
        XCTAssertEqual(current.pinnedCue(in: cues), "three")
        current = videoReduce(current, .played(30), cues: cues)
        XCTAssertEqual(current.activeIndex, 1)
        XCTAssertEqual(current.pinnedCue(in: cues), "three")

        let synced = videoReduce(current, .resumeFollowing, cues: cues)
        XCTAssertEqual(synced.transcript, .synced)
        XCTAssertEqual(synced.pinnedCue(in: cues), "two")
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

    private func clip(_ itemID: String, cues: [VideoCue]) -> ImportPackage {
        ImportPackage(
            material: Material(id: itemID, kind: .video, title: "Clip", sourceURL: nil),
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
    }

    @MainActor
    func testNoteSearchAndLinkOpenTheSameMoment() async throws {
        let itemID = "video:clip&part=2"
        let cue = VideoCue(id: "two", index: 1, startSeconds: 30.25, text: "Second line")
        let package = clip(itemID, cues: [cues[0], cue])
        let target = cue.target(in: itemID)
        let saved = try LibrarySnapshot().applying(.note("Second example", target))
        let edited = try saved.applying(.note("Second edit", target))
        XCTAssertEqual(edited.annotations.count, 1)
        let note = try XCTUnwrap(edited.annotations.first)
        let index = await SearchIndex.load(bodies: [itemID: SearchBody(package)], plainText: { $0 })
        let hits = await index.hits(query: "Second", articles: [], annotations: [note], addedAt: [:])
        let moment = Route.item(itemID, at: ReadingPosition(blockID: itemID, videoSeconds: cue.startSeconds))
        XCTAssertEqual(note.route, moment)
        let link = try XCTUnwrap(URL(string: "reed://item?id=video:clip%26part%3D2&seconds=30.25"))
        XCTAssertEqual(Route(itemURL: link), moment)
        XCTAssertEqual(hits.map(\.route), [moment, moment])
        let cleared = try edited.applying(.note("", target))
        XCTAssertTrue(cleared.annotations.isEmpty)
    }

    @MainActor
    func testReopeningUsesOnlyConfirmedSeeks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
        }
        let library = LibraryModel(storageURL: root.appending(path: "app"), cacheURL: root.appending(path: "cache"))
        let package = clip("clip", cues: cues)
        func reopen(at target: ReadingPosition? = nil) -> VideoCoordinator {
            let opening = library.opening("clip", at: target, textCount: nil, showsLine: false)
            return VideoCoordinator(package: package, library: library, startSeconds: opening.destination?.videoSeconds ?? 0)
        }

        let video = reopen()
        video.send(.played(10))
        video.send(.jumped(toCue: 2))
        let rejected = try XCTUnwrap(video.state.pendingSeek)
        video.send(.seekFailed(id: rejected.id, message: "Interrupted"))
        video.send(.paused)
        XCTAssertEqual(video.pinnedCue, "one")
        XCTAssertEqual(reopen().start, 10)

        let linked = reopen(at: ReadingPosition(blockID: "clip", videoSeconds: 60))
        XCTAssertEqual(linked.start, 60)
        XCTAssertEqual(linked.pinnedCue, "three")

        video.send(.jumped(toCue: 1))
        let accepted = try XCTUnwrap(video.state.pendingSeek)
        video.send(.seekCompleted(id: rejected.id))
        XCTAssertEqual(reopen().start, 10)
        video.send(.seekCompleted(id: accepted.id))
        XCTAssertEqual(video.pinnedCue, "two")
        XCTAssertEqual(reopen().start, 30)
        video.send(.jumped(toCue: 2))
        let oldPage = try XCTUnwrap(video.state.pendingSeek)
        video.send(.retryEmbed)
        video.send(.seekCompleted(id: oldPage.id))
        XCTAssertEqual(reopen().start, 30)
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
