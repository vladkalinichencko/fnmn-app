import CorePrimitives
import Foundation
import Observation
import REEDCore

enum SpeedPlayerAction {
    case toggle
    case play(ramping: Bool = true, advanceImmediately: Bool = false)
    case pause
    case scrub(to: Int)
    case scrubRow(to: Int)
    case coast(by: Int)
    case sentenceBack
    case sentenceForward
    case wordBack
    case wordForward
    case jumpToHeading(Int, in: ReaderDocument, onShown: @MainActor (ReadingLine) -> Void)
}

@MainActor @Observable
final class SpeedPlayer {
    private(set) var text: SpeedText?
    private(set) var rows: [SpeedRow] = []
    private(set) var activeRowIndex = 0
    private(set) var frame = 0..<0
    private(set) var mode = SpeedPlayback.loading
    private var furthest: Int?
    var wordsPerMinute = 250
    var pauseProfile = SpeedPauseProfile()
    var orientation = SpeedOrientation.horizontal {
        didSet {
            guard orientation != oldValue else {
                return
            }
            rebuildRows(preservingToken: frame.lowerBound)
        }
    }
    var wordsPerFrame = 1 {
        didSet {
            guard wordsPerFrame != oldValue else {
                return
            }
            rebuildRows(preservingToken: frame.lowerBound)
        }
    }
    @ObservationIgnored private let clock = LatestTask()
    @ObservationIgnored private let coastTask = LatestTask()
    @ObservationIgnored private let jumpTask = LatestTask()
    @ObservationIgnored private var rampStartedAt: Date?
    @ObservationIgnored private var advanceFirstBeat = false
    private(set) var backs = 0
    private(set) var scrubTick = 0
    private(set) var scrubDirection = 1
    private(set) var isCoasting = false
    private(set) var lastStepDuration = 0.09
    @ObservationIgnored private var startIndex = 0
    @ObservationIgnored private var priorShownWords = 0
    @ObservationIgnored private var reportedWords = 0
    @ObservationIgnored private var reportedBacks = 0
    @ObservationIgnored private var reportedAt = Date.now

    var isPlaying: Bool {
        mode == .playing
    }

    func send(_ action: SpeedPlayerAction) {
        switch action {
        case .toggle:
            toggle()
        case let .play(ramping, advanceImmediately):
            play(ramping: ramping, advanceImmediately: advanceImmediately)
        case .pause:
            pause()
        case let .scrub(index):
            scrub(to: index)
        case let .scrubRow(rowIndex):
            scrubRow(to: rowIndex)
        case let .coast(rowDelta):
            coast(by: rowDelta)
        case .sentenceBack:
            sentenceBack()
        case .sentenceForward:
            sentenceForward()
        case .wordBack:
            wordBack()
        case .wordForward:
            wordForward()
        case let .jumpToHeading(piece, document, onShown):
            jumpTask.replace { [weak self] in
                guard let self else {
                    return
                }
                await self.jump(toHeading: piece, in: document)
                if let shownLine = self.shown {
                    onShown(shownLine)
                }
            }
        }
    }

    func load(_ document: ReaderDocument, from start: ReadingLine) async {
        guard text == nil else {
            return
        }
        reportedAt = .now
        let loadedText = await Task.detached(priority: .userInitiated) {
            SpeedText(document: document)
        }.value
        let initialIndex = loadedText.startIndex(for: start)
        startIndex = initialIndex
        text = loadedText
        rebuildRows(preservingToken: initialIndex)
        enter(.paused)
    }

    func jump(toHeading piece: Int, in document: ReaderDocument) async {
        enter(.paused)
        if let currentText = text,
           let targetIndex = currentText.tokens.firstIndex(where: { $0.block >= piece }) {
            let priorCount = furthest.map { max($0 - startIndex + 1, 0) } ?? 0
            priorShownWords += priorCount
            furthest = nil
            startIndex = targetIndex
            show(targetIndex)
            return
        }
        let reloadedText = await Task.detached(priority: .userInitiated) {
            SpeedText(document: document)
        }.value
        let targetIndex = reloadedText.startIndex(for: ReadingLine(piece: piece, fraction: 0))
        priorShownWords += furthest.map { max($0 - startIndex + 1, 0) } ?? 0
        furthest = nil
        startIndex = targetIndex
        text = reloadedText
        rebuildRows(preservingToken: targetIndex)
        markShown()
        enter(.paused)
    }

    var token: SpeedToken? {
        guard let text, text.tokens.indices.contains(frame.lowerBound) else {
            return nil
        }
        return text.tokens[frame.lowerBound]
    }

    var isAtEnd: Bool {
        guard let text else {
            return true
        }
        return frame.upperBound >= text.tokens.count
    }

    var canStepBackward: Bool {
        text != nil && frame.lowerBound > 0
    }

    var canStepForward: Bool {
        guard let text else {
            return false
        }
        return frame.lowerBound + 1 < text.tokens.count
    }

    var shown: ReadingLine? {
        guard furthest != nil, let lastWord = text?.tokens[frame].last else {
            return nil
        }
        return ReadingLine(piece: lastWord.block, fraction: lastWord.share)
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play(ramping: Bool = true, advanceImmediately: Bool = false) {
        guard mode != .playing, let text, !frame.isEmpty else {
            return
        }
        if mode == .ended {
            show(text.sentenceStart(before: frame.upperBound))
            advanceFirstBeat = false
        } else {
            markShown()
            advanceFirstBeat = advanceImmediately
        }
        rampStartedAt = ramping ? .now : nil
        enter(.playing)
    }

    func pause() {
        guard mode == .playing else {
            return
        }
        enter(.paused)
    }

    func scrub(to index: Int) {
        guard let text, !text.tokens.isEmpty else {
            return
        }
        enter(.paused)
        let targetIndex = text.clampedIndex(index)
        guard targetIndex != frame.lowerBound else {
            return
        }
        scrubDirection = targetIndex > frame.lowerBound ? 1 : -1
        scrubTick &+= 1
        show(targetIndex)
    }

    func scrubRow(to rowIndex: Int) {
        guard !rows.isEmpty else {
            return
        }
        enter(.paused)
        let clampedRow = min(max(rowIndex, 0), rows.count - 1)
        guard clampedRow != activeRowIndex else {
            return
        }
        scrubDirection = clampedRow > activeRowIndex ? 1 : -1
        scrubTick &+= 1
        showRow(clampedRow)
    }

    func scrub(by offset: Int) {
        scrub(to: frame.lowerBound + offset)
    }

    func coast(by rowDelta: Int) {
        guard rowDelta != 0, !rows.isEmpty else {
            return
        }
        enter(.paused)
        let direction = rowDelta > 0 ? 1 : -1
        let availableSteps = direction > 0
            ? rows.count - 1 - activeRowIndex
            : activeRowIndex
        let stepCount = min(abs(rowDelta), max(availableSteps, 0))
        guard stepCount > 0 else {
            return
        }
        isCoasting = true
        coastTask.replace { [weak self] in
            await self?.runCoast(direction: direction, steps: stepCount)
        }
    }

    func sentenceBack() {
        guard let text else {
            return
        }
        let targetTokenIndex = text.sentenceStart(before: frame.lowerBound)
        if targetTokenIndex != frame.lowerBound {
            backs += 1
        }
        jump(to: targetTokenIndex)
    }

    func summary(itemID: String, wordsPerMinute: Int, pauses: String) -> ReadingModeEvent {
        let shownTokenCount = priorShownWords + (furthest.map { max($0 - startIndex + 1, 0) } ?? 0)
        let modeEvent = ReadingModeEvent(
            itemID: itemID,
            mode: .rsvp,
            wordsPerMinute: wordsPerMinute,
            pauses: pauses,
            words: max(shownTokenCount - reportedWords, 0),
            backs: max(backs - reportedBacks, 0),
            startedAt: reportedAt,
            endedAt: .now
        )
        reportedWords = shownTokenCount
        reportedBacks = backs
        reportedAt = .now
        return modeEvent
    }

    func sentenceForward() {
        guard let nextSentenceIndex = text?.sentenceStart(after: frame.lowerBound) else {
            return
        }
        jump(to: nextSentenceIndex)
    }

    func wordBack() {
        guard frame.lowerBound > 0 else {
            return
        }
        backs += 1
        jump(to: frame.lowerBound - 1)
    }

    func wordForward() {
        guard let text, frame.lowerBound + 1 < text.tokens.count else {
            return
        }
        jump(to: frame.lowerBound + 1)
    }

    private func rebuildRows(preservingToken tokenIndex: Int) {
        guard let text else {
            rows = []
            activeRowIndex = 0
            frame = 0..<0
            return
        }
        let builtRows = text.rows(for: orientation, wordsPerFrame: wordsPerFrame)
        rows = builtRows
        let clampedToken = text.clampedIndex(tokenIndex)
        let rowIndex = SpeedText.rowIndex(forToken: clampedToken, in: builtRows)
        activeRowIndex = rowIndex
        if builtRows.indices.contains(rowIndex) {
            frame = builtRows[rowIndex].range
        } else {
            frame = 0..<0
        }
    }

    private func enter(_ nextPlayback: SpeedPlayback) {
        clock.cancel()
        coastTask.cancel()
        isCoasting = false
        if nextPlayback != .playing {
            rampStartedAt = nil
            advanceFirstBeat = false
        }
        mode = nextPlayback
        guard nextPlayback == .playing else {
            return
        }
        let shouldAdvanceFirst = advanceFirstBeat
        advanceFirstBeat = false
        clock.replace { [weak self] in
            await self?.run(advanceFirst: shouldAdvanceFirst)
        }
    }

    private func jump(to tokenIndex: Int) {
        let wasPlaying = isPlaying
        enter(.paused)
        show(tokenIndex)
        if wasPlaying {
            play(ramping: false)
        }
    }

    private func show(_ tokenIndex: Int) {
        guard let text else {
            return
        }
        let clampedToken = text.clampedIndex(tokenIndex)
        let rowIndex = SpeedText.rowIndex(forToken: clampedToken, in: rows)
        activeRowIndex = rowIndex
        if rows.indices.contains(rowIndex) {
            frame = rows[rowIndex].range
        } else {
            frame = text.frame(at: clampedToken, words: wordsPerFrame)
        }
        markShown()
    }

    private func showRow(_ rowIndex: Int) {
        guard rows.indices.contains(rowIndex) else {
            return
        }
        activeRowIndex = rowIndex
        frame = rows[rowIndex].range
        markShown()
    }

    private func markShown() {
        guard !frame.isEmpty else {
            return
        }
        furthest = max(furthest ?? startIndex, frame.upperBound - 1)
    }

    private func run(advanceFirst: Bool) async {
        var needsImmediateStep = advanceFirst
        while mode == .playing, let text {
            if needsImmediateStep {
                needsImmediateStep = false
                guard !Task.isCancelled, mode == .playing else {
                    return
                }
                guard !isAtEnd else {
                    enter(.ended)
                    return
                }
                show(frame.upperBound)
            }
            let elapsed = rampStartedAt.map { Date.now.timeIntervalSince($0) }
            let stepSeconds = text.duration(
                of: frame,
                wordsPerMinute: wordsPerMinute,
                pauses: pauseProfile,
                rampElapsed: elapsed
            )
            lastStepDuration = stepSeconds
            try? await Task.sleep(for: .seconds(stepSeconds))
            guard !Task.isCancelled, mode == .playing else {
                return
            }
            guard !isAtEnd else {
                enter(.ended)
                return
            }
            show(frame.upperBound)
        }
    }

    private func runCoast(direction: Int, steps: Int) async {
        let denominator = Double(max(steps - 1, 1))
        for stepIndex in 0..<steps {
            let progress = Double(stepIndex) / denominator
            let delaySeconds = 0.032 + 0.068 * progress * progress
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, mode == .paused, !rows.isEmpty else {
                return
            }
            let nextRow = min(max(activeRowIndex + direction, 0), rows.count - 1)
            guard nextRow != activeRowIndex else {
                isCoasting = false
                return
            }
            scrubDirection = direction
            scrubTick &+= 1
            showRow(nextRow)
        }
        isCoasting = false
    }
}
