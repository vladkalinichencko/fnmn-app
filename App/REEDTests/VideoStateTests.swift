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

    func testNotingKeepsThePlateInViewWhilePlaybackContinues() {
        let noting = videoReduce(state, .plate(.note(0)), cues: cues)
        XCTAssertNil(noting.pendingSeek)
        XCTAssertEqual(noting.transcript, .noting(0))
        XCTAssertEqual(noting.pinnedCue(in: cues), "one")

        let advanced = videoReduce(noting, .played(30), cues: cues)
        XCTAssertEqual(advanced.activeIndex, 1)
        XCTAssertEqual(advanced.transcript, .noting(0))
        XCTAssertEqual(advanced.pinnedCue(in: cues), "one")

        let closed = videoReduce(advanced, .plate(.done), cues: cues)
        XCTAssertEqual(closed.transcript, .synced)
        XCTAssertEqual(closed.pinnedCue(in: cues), "two")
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
        XCTAssertEqual(first.activeIndex, 1)

        let staleTick = videoReduce(first, .played(0), cues: cues)
        XCTAssertEqual(staleTick.activeIndex, 1)

        let second = videoReduce(staleTick, .jumped(toCue: 2), cues: cues)
        XCTAssertEqual(second.seekTo, 60)
        XCTAssertEqual(second.pendingSeek?.id, 2)
        XCTAssertEqual(second.activeIndex, 2)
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

    func testAspectRatioUpdatesIgnoreInvalidValuesAndSmallJitter() {
        let initial = videoReduce(state, .aspectRatio(0), cues: cues)
        XCTAssertNil(initial.aspectRatio)
        XCTAssertNil(videoReduce(state, .aspectRatio(-1), cues: cues).aspectRatio)
        XCTAssertNil(videoReduce(state, .aspectRatio(.nan), cues: cues).aspectRatio)
        XCTAssertNil(videoReduce(state, .aspectRatio(.infinity), cues: cues).aspectRatio)

        let fourByThree = videoReduce(state, .aspectRatio(4.0 / 3.0), cues: cues)
        XCTAssertEqual(fourByThree.aspectRatio ?? 0, 4.0 / 3.0, accuracy: 0.0001)

        let jitter = videoReduce(fourByThree, .aspectRatio(4.0 / 3.0 + 0.001), cues: cues)
        XCTAssertEqual(jitter.aspectRatio, fourByThree.aspectRatio)

        let portrait = videoReduce(fourByThree, .aspectRatio(9.0 / 16.0), cues: cues)
        XCTAssertEqual(portrait.aspectRatio ?? 0, 9.0 / 16.0, accuracy: 0.0001)
    }

    func testStageLayoutHugsVideoAspectRatioInLandscapeWithoutMargins() {
        let landscapeSize = CGSize(width: 844, height: 330)
        let gutter: CGFloat = 16
        let ratios: [CGFloat] = [4.0 / 3.0, 16.0 / 9.0, 1.0, 9.0 / 16.0, 21.0 / 9.0]

        for showsCaptions in [false, true] {
            for ratio in ratios {
                let layout = VideoStageLayout.compute(
                    containerSize: landscapeSize,
                    aspectRatio: ratio,
                    showsCaptions: showsCaptions,
                    gutter: gutter
                )
                XCTAssertTrue(layout.isSideBySide)
                XCTAssertEqual(layout.stageColumnWidth + layout.captionsColumnWidth, landscapeSize.width, accuracy: 0.01)
                XCTAssertLessThanOrEqual(layout.stageSize.width + gutter * 2, layout.stageColumnWidth + 0.01)
                XCTAssertLessThanOrEqual(layout.stageSize.height + gutter * 2, landscapeSize.height + 0.01)
                XCTAssertEqual(layout.stageSize.width / layout.stageSize.height, ratio, accuracy: 0.001)
            }
        }
    }

    func testStageLayoutKeepsPortraitBoundsAndCaptionRoomAcrossAspects() {
        let portraitSize = CGSize(width: 390, height: 750)
        let gutter: CGFloat = 16
        let ratios: [CGFloat] = [4.0 / 3.0, 16.0 / 9.0, 1.0, 9.0 / 16.0]

        for ratio in ratios {
            let withCaptions = VideoStageLayout.compute(
                containerSize: portraitSize,
                aspectRatio: ratio,
                showsCaptions: true,
                gutter: gutter
            )
            XCTAssertFalse(withCaptions.isSideBySide)
            XCTAssertEqual(withCaptions.stageColumnWidth, portraitSize.width)
            XCTAssertEqual(withCaptions.captionsColumnWidth, portraitSize.width)
            XCTAssertEqual(withCaptions.portraitHeaderHeight, withCaptions.stageSize.height)
            XCTAssertLessThanOrEqual(withCaptions.stageSize.width + gutter * 2, portraitSize.width + 0.01)
            XCTAssertLessThanOrEqual(withCaptions.stageSize.height, portraitSize.height * 0.55 + 0.01)
            XCTAssertEqual(withCaptions.stageSize.width / withCaptions.stageSize.height, ratio, accuracy: 0.001)

            let withoutCaptions = VideoStageLayout.compute(
                containerSize: portraitSize,
                aspectRatio: ratio,
                showsCaptions: false,
                gutter: gutter
            )
            XCTAssertFalse(withoutCaptions.isSideBySide)
            XCTAssertEqual(withoutCaptions.captionsColumnWidth, 0)
            XCTAssertLessThanOrEqual(withoutCaptions.stageSize.height + gutter * 2, portraitSize.height + 0.01)
            XCTAssertEqual(withoutCaptions.stageSize.width / withoutCaptions.stageSize.height, ratio, accuracy: 0.001)
        }
    }

    func testYouTubeOEmbedAspectRatioParsesFourByThreeAndSnapsRoundedSixteenByNine() {
        let fourByThreeJSON = Data("{\"width\":200,\"height\":150}".utf8)
        XCTAssertEqual(YouTubeEmbedView.aspectRatio(fromOEmbedData: fourByThreeJSON) ?? 0, 4.0 / 3.0, accuracy: 0.0001)

        let roundedWideJSON = Data("{\"width\":200,\"height\":113}".utf8)
        XCTAssertEqual(YouTubeEmbedView.aspectRatio(fromOEmbedData: roundedWideJSON) ?? 0, 16.0 / 9.0, accuracy: 0.0001)

        let invalidJSON = Data("{\"width\":0,\"height\":150}".utf8)
        XCTAssertNil(YouTubeEmbedView.aspectRatio(fromOEmbedData: invalidJSON))
    }

    func testStageLayoutHandlesZeroContainerSizeSafely() {
        let layout = VideoStageLayout.compute(
            containerSize: .zero,
            aspectRatio: nil,
            showsCaptions: true,
            gutter: 16
        )
        XCTAssertEqual(layout.stageSize, .zero)
        XCTAssertEqual(layout.stageColumnWidth, 0)
        XCTAssertEqual(layout.captionsColumnWidth, 0)
        XCTAssertEqual(layout.portraitHeaderHeight, 0)
    }
}
