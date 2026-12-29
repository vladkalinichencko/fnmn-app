import CoreGraphics
import REEDCore
import XCTest
@testable import REED

@MainActor
final class SpeedGestureTests: XCTestCase {
    private func loaded(_ markdown: String = "One two three. Four five six. Seven eight nine.") async -> SpeedPlayer {
        let player = SpeedPlayer()
        player.wordsPerMinute = 600
        player.pauseProfile = SpeedPauseProfile(.off)
        let document = ReaderDocument(markdown: markdown, title: "Text")
        await player.load(document, from: ReadingLine(piece: 0, fraction: 0))
        return player
    }

    func testHoldStartsPlayingWithRampAndReleasePausesCleanly() async {
        let player = await loaded()
        var press = SpeedPress()

        let landUpdate = press.land(at: CGPoint(x: 100, y: 200))
        XCTAssertTrue(landUpdate.startsHoldTimer)
        XCTAssertTrue(press.isDown)

        let holdUpdate = press.hold(baseWordsPerMinute: 600)
        XCTAssertTrue(holdUpdate.startsPlayback)
        XCTAssertTrue(press.isHolding)
        XCTAssertEqual(press.bubbleLocation, CGPoint(x: 100, y: 200))

        player.play(ramping: true)
        XCTAssertEqual(player.mode, .playing)
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(player.frame.lowerBound, 0)

        let endUpdate = press.end(predictedLocation: CGPoint(x: 100, y: 200))
        XCTAssertTrue(endUpdate.pausesPlayback)
        XCTAssertEqual(press.phase, .idle)
        XCTAssertNil(press.bubbleLocation)

        player.pause()
        let pausedFrame = player.frame
        XCTAssertEqual(player.mode, .paused)
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(player.frame, pausedFrame)
    }

    func testHorizontalDragWhileHoldingUpdatesSpeedWithinBounds() {
        var press = SpeedPress()
        _ = press.land(at: CGPoint(x: 150, y: 250))
        _ = press.hold(baseWordsPerMinute: 300)

        let jitter = press.move(
            to: CGPoint(x: 158, y: 250),
            currentIndex: 0,
            tokenCount: 10
        )
        XCTAssertNil(jitter.wordsPerMinute)
        XCTAssertFalse(press.isAdjustingSpeed)

        let faster = press.move(
            to: CGPoint(x: 192, y: 250),
            currentIndex: 0,
            tokenCount: 10
        )
        XCTAssertTrue(press.isAdjustingSpeed)
        XCTAssertGreaterThan(faster.wordsPerMinute ?? 0, 350)
        XCTAssertEqual(press.bubbleLocation, CGPoint(x: 192, y: 250))

        let fastFlick = SpeedPress.adjustedSpeed(from: 300, deltaX: 30, velocityX: 600)
        let slowDrag = SpeedPress.adjustedSpeed(from: 300, deltaX: 30, velocityX: 0)
        XCTAssertGreaterThan(fastFlick, slowDrag)

        let clampedHigh = press.move(
            to: CGPoint(x: 900, y: 250),
            currentIndex: 0,
            tokenCount: 10
        )
        XCTAssertEqual(clampedHigh.wordsPerMinute, SpeedPress.speedRange.upperBound)

        let clampedLow = press.move(
            to: CGPoint(x: -900, y: 250),
            currentIndex: 0,
            tokenCount: 10
        )
        XCTAssertEqual(clampedLow.wordsPerMinute, SpeedPress.speedRange.lowerBound)
    }

    func testHorizontalSwipeWhenNotHoldingScrubsAndClampsToBounds() async {
        let player = await loaded("One two three four five.")
        var press = SpeedPress()
        _ = press.land(at: CGPoint(x: 200, y: 300))

        let startScrub = press.move(
            to: CGPoint(x: 164, y: 300),
            currentIndex: player.frame.lowerBound,
            tokenCount: player.text?.tokens.count ?? 0
        )
        XCTAssertTrue(startScrub.cancelsHoldTimer)
        XCTAssertTrue(press.isScrubbing)
        XCTAssertNil(press.bubbleLocation)
        XCTAssertEqual(startScrub.scrubIndex, 2)

        if let scrubIndex = startScrub.scrubIndex {
            player.scrub(to: scrubIndex)
        }
        XCTAssertEqual(player.token?.text, "three")
        XCTAssertEqual(player.mode, .paused)

        let pastEnd = press.move(
            to: CGPoint(x: -400, y: 300),
            currentIndex: player.frame.lowerBound,
            tokenCount: player.text?.tokens.count ?? 0
        )
        XCTAssertEqual(pastEnd.scrubIndex, 4)

        let pastStart = press.move(
            to: CGPoint(x: 800, y: 300),
            currentIndex: player.frame.lowerBound,
            tokenCount: player.text?.tokens.count ?? 0
        )
        XCTAssertEqual(pastStart.scrubIndex, 0)

        let lateHold = press.hold(baseWordsPerMinute: 300)
        XCTAssertFalse(lateHold.startsPlayback)

        let endUpdate = press.end(predictedLocation: CGPoint(x: 728, y: 300))
        XCTAssertEqual(endUpdate.coastBy, 4)
        XCTAssertEqual(press.phase, .idle)

        player.coast(by: 99)
        try? await Task.sleep(for: .milliseconds(350))
        XCTAssertEqual(player.frame.lowerBound, 4)
        XCTAssertEqual(player.mode, .paused)
    }

    func testChapterProgressComputesCleanlyPerChapter() {
        let markdown = """
        # Guide

        ## Alpha

        One two.

        Three four.

        ## Beta

        Five six.
        """
        let document = ReaderDocument(markdown: markdown, title: "Guide")
        XCTAssertEqual(SpeedText.chapterProgress(at: 2, share: 0.5, in: document), 0.25, accuracy: 0.001)
        XCTAssertEqual(SpeedText.chapterProgress(at: 3, share: 1.0, in: document), 1.0, accuracy: 0.001)
        XCTAssertEqual(SpeedText.chapterProgress(at: 5, share: 0.5, in: document), 0.5, accuracy: 0.001)
    }

    func testJumpToEarlierHeadingReloadsAndPauses() async {
        let markdown = """
        # Guide

        ## Alpha

        First chapter words.

        ## Beta

        Second chapter words.
        """
        let document = ReaderDocument(markdown: markdown, title: "Guide")
        let player = SpeedPlayer()
        player.pauseProfile = SpeedPauseProfile(.off)
        await player.load(document, from: ReadingLine(piece: 4, fraction: 0))
        XCTAssertEqual(player.token?.text, "Second")
        XCTAssertTrue(player.canStepBackward)

        let totalTokens = player.text?.tokens.count
        player.scrub(to: 0)
        XCTAssertEqual(player.token?.text, "First")
        XCTAssertEqual(player.text?.tokens.count, totalTokens)

        await player.jump(toHeading: 3, in: document)
        XCTAssertEqual(player.token?.text, "Second")
        await player.jump(toHeading: 1, in: document)
        XCTAssertEqual(player.token?.text, "First")
        XCTAssertEqual(player.text?.tokens.count, totalTokens)
        XCTAssertEqual(player.mode, .paused)
    }
}