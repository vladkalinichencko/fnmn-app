import REEDCore
import XCTest
@testable import REED

@MainActor
final class SpeedPlayerTests: XCTestCase {
    private func loaded(_ markdown: String = "One two three.\n\nFour five six.\n\nSeven eight nine.") async -> SpeedPlayer {
        let player = SpeedPlayer()
        player.wordsPerMinute = 600
        player.pauseProfile = SpeedPauseProfile(.off)
        let document = ReaderDocument(markdown: markdown, title: "Text")
        await player.load(document, from: ReadingLine(piece: 0, fraction: 0))
        return player
    }

    func testAPlayerWithNoTextDoesNothing() {
        let player = SpeedPlayer()
        XCTAssertEqual(player.mode, .loading)

        player.play()
        XCTAssertEqual(player.mode, .loading)
    }

    func testLoadingWaitsAndPlayingRuns() async {
        let player = await loaded()
        XCTAssertEqual(player.mode, .paused)

        player.play()
        XCTAssertEqual(player.mode, .playing)

        player.pause()
        XCTAssertEqual(player.mode, .paused)
    }

    func testPausedWordsStandStill() async {
        let player = await loaded()
        let before = player.frame
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(player.frame, before)
    }

    func testPlayingWordsMoveOn() async {
        let player = await loaded()
        player.play()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertGreaterThan(player.frame.lowerBound, 0)
        player.pause()
    }

    func testPlayingTwiceChangesNothing() async {
        let player = await loaded()
        player.play()
        player.play()
        XCTAssertEqual(player.mode, .playing)
    }

    func testPausingAWaitingPlayerChangesNothing() async {
        let player = await loaded()
        player.pause()
        XCTAssertEqual(player.mode, .paused)
    }

    func testTheSpeedReaderSkipsWhatItCannotSay() async {
        let player = await loaded("$$\nx^2\n$$\n\nText after.")
        XCTAssertEqual(player.mode, .paused)
        XCTAssertEqual(player.token?.text, "Text")

        player.play()
        XCTAssertEqual(player.mode, .playing)
        player.pause()
    }

    func testTheSummaryCountsOnlyWhatCameSinceTheLast() async {
        let player = await loaded()
        player.play()
        try? await Task.sleep(for: .milliseconds(350))
        player.sentenceBack()
        player.pause()
        let first = player.summary(itemID: "text", wordsPerMinute: 600, pauses: SpeedPauseProfile(.off).json)
        XCTAssertGreaterThan(first.words, 0)
        XCTAssertEqual(first.backs, 1)

        let second = player.summary(itemID: "text", wordsPerMinute: 600, pauses: SpeedPauseProfile(.off).json)
        XCTAssertEqual(second.words, 0)
        XCTAssertEqual(second.backs, 0)
    }

    func testTheSummaryCountsShownWordsAndReturns() async {
        let player = await loaded("One two three. Four five six. Seven eight nine.")
        player.play()
        try? await Task.sleep(for: .milliseconds(350))
        player.sentenceBack()
        let summary = player.summary(itemID: "text", wordsPerMinute: 600, pauses: SpeedPauseProfile(.off).json)
        XCTAssertGreaterThan(summary.words, 0)
        XCTAssertEqual(summary.backs, 1)
        XCTAssertEqual(summary.mode, .rsvp)
        XCTAssertLessThanOrEqual(summary.startedAt, summary.endedAt)
        player.pause()
    }

    func testTheWordsFinishAtTheEnd() async {
        let player = await loaded("One.")
        player.play()
        XCTAssertEqual(player.mode, .playing)

        for _ in 0..<40 where player.mode == .playing {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(player.mode, .ended)
    }

    func testReturningToTheReaderUsesTheReplayedPassageWithoutCountingItTwice() async {
        let player = await loaded()
        player.play()
        player.pause()
        let first = player.shown
        player.sentenceForward()
        XCTAssertNotEqual(player.shown, first)
        player.sentenceBack()
        XCTAssertEqual(player.shown, first)
        XCTAssertEqual(player.summary(itemID: "text", wordsPerMinute: 600, pauses: "").words, 4)
    }

    func testPlayAfterTheEndRepeatsTheLastSentenceAtTheChosenSpeed() async {
        for width in 1 ... 2 {
            let player = await loaded("First. Last long sentence.")
            player.wordsPerFrame = width
            player.sentenceForward()
            player.play()
            for _ in 0..<40 where player.isPlaying {
                try? await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(player.mode, .ended)
            player.toggle()
            XCTAssertEqual(player.token?.text, "Last")
            XCTAssertEqual(player.wordsPerMinute, 600)
            XCTAssertTrue(player.isPlaying)
            player.pause()
        }
    }

    func testTheTransportStepsOneWordAtATime() async {
        let player = await loaded("Alpha beta gamma. Delta epsilon zeta.")
        XCTAssertEqual(player.token?.text, "Alpha")

        player.wordForward()
        XCTAssertEqual(player.token?.text, "beta")
        player.wordForward()
        XCTAssertEqual(player.token?.text, "gamma.")
        player.wordForward()
        XCTAssertEqual(player.token?.text, "Delta")

        player.wordBack()
        XCTAssertEqual(player.token?.text, "gamma.")
        XCTAssertEqual(player.backs, 1)
    }

    func testTheTransportStopsAtTheFirstWord() async {
        let player = await loaded()
        player.wordBack()
        XCTAssertEqual(player.token?.text, "One")
        XCTAssertEqual(player.backs, 0)
    }

    func testTheTransportStepsOverWhatItCannotSay() async {
        let player = await loaded("One.\n\n$$\nx^2\n$$\n\nTwo.")
        player.wordForward()
        XCTAssertEqual(player.token?.text, "Two.")
        XCTAssertEqual(player.mode, .paused)

        player.wordBack()
        XCTAssertEqual(player.token?.text, "One.")
    }

    func testTheTransportKeepsPlaying() async {
        let player = await loaded()
        player.play()
        player.wordForward()
        XCTAssertEqual(player.mode, .playing)
        player.pause()
    }

    func testTransportBoundaryFlagsMatchWordBounds() async {
        let unloaded = SpeedPlayer()
        XCTAssertFalse(unloaded.canStepBackward)
        XCTAssertFalse(unloaded.canStepForward)

        let player = await loaded("Alpha beta.")
        XCTAssertFalse(player.canStepBackward)
        XCTAssertTrue(player.canStepForward)

        player.wordForward()
        XCTAssertTrue(player.canStepBackward)
        XCTAssertFalse(player.canStepForward)

        player.wordBack()
        XCTAssertFalse(player.canStepBackward)
        XCTAssertTrue(player.canStepForward)
    }

    func testImmediatePlayAdvancesFirstWordWithoutLongSleepAtSlowSpeed() async {
        let player = await loaded("One. Two. Three.")
        player.wordsPerMinute = 150
        player.pauseProfile = SpeedPauseProfile(.regular)

        player.play(ramping: true, advanceImmediately: true)
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertGreaterThan(player.frame.lowerBound, 0)
        player.pause()
    }

    func testScrubbingBackwardUpdatesShownReadingLine() async {
        let player = await loaded("Alpha beta gamma delta epsilon.")
        player.scrub(to: 4)
        let farLine = player.shown
        XCTAssertEqual(player.token?.text, "epsilon.")

        player.scrub(to: 1)
        let backLine = player.shown
        XCTAssertEqual(player.token?.text, "beta")
        XCTAssertNotNil(farLine)
        XCTAssertNotNil(backLine)
        XCTAssertLessThan(backLine?.fraction ?? 1, farLine?.fraction ?? 0)
    }

    func testSwitchingOrientationPreservesCurrentToken() async {
        let player = await loaded("We walked in the dark forest.")
        player.scrub(to: 3)
        XCTAssertEqual(player.rows[player.activeRowIndex].text, "in the")
        XCTAssertTrue(player.rows[player.activeRowIndex].range.contains(3))

        player.orientation = .vertical
        XCTAssertEqual(player.rows[player.activeRowIndex].text, "in the")
        XCTAssertTrue(player.rows[player.activeRowIndex].range.contains(3))

        player.orientation = .horizontal
        XCTAssertEqual(player.rows[player.activeRowIndex].text, "in the")
        XCTAssertTrue(player.rows[player.activeRowIndex].range.contains(3))
    }
}
