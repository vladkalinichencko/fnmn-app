import CorePrimitives
import Foundation

public enum NarrationPhase: Equatable, Sendable {
    case idle
    case preparing(stage: String, done: Int?, total: Int?, jobID: String?)
    case downloading
    case playing(piece: Int, currentTime: Double, duration: Double, rate: Float)
    case paused(piece: Int, currentTime: Double, duration: Double, rate: Float)
    case failed(UserFacingIssue)

    public var isActive: Bool {
        self != .idle
    }

    public var isPlaying: Bool {
        if case .playing = self {
            return true
        }
        return false
    }

    public var activePiece: Int? {
        switch self {
        case let .playing(piece, _, _, _), let .paused(piece, _, _, _):
            return piece
        case .idle, .preparing, .downloading, .failed:
            return nil
        }
    }

    public var currentTime: Double? {
        switch self {
        case let .playing(_, currentTime, _, _), let .paused(_, currentTime, _, _):
            return currentTime
        case .idle, .preparing, .downloading, .failed:
            return nil
        }
    }

    public var duration: Double? {
        switch self {
        case let .playing(_, _, duration, _), let .paused(_, _, duration, _):
            return duration
        case .idle, .preparing, .downloading, .failed:
            return nil
        }
    }

    public var issue: UserFacingIssue? {
        if case let .failed(issue) = self {
            return issue
        }
        return nil
    }
}

public struct NarrationState: Equatable, Sendable {
    public static let supportedRates: [Float] = [0.8, 1.0, 1.25, 1.5, 2.0]
    public static let skipInterval: TimeInterval = 10

    public var phase: NarrationPhase
    public var requestFence: EpochFence
    public var rate: Float

    public var requestID: Int {
        requestFence.current
    }

    public init(
        phase: NarrationPhase = .idle,
        requestID: Int = 0,
        rate: Float = 1.0
    ) {
        self.phase = phase
        self.requestFence = EpochFence(initial: requestID)
        self.rate = rate
    }
}

public enum NarrationAction: Equatable, Sendable {
    case start(requestID: Int)
    case progress(requestID: Int, stage: String, done: Int?, total: Int?, jobID: String?)
    case downloading(requestID: Int)
    case ready(requestID: Int, piece: Int, currentTime: Double, duration: Double)
    case tick(piece: Int, currentTime: Double, duration: Double)
    case pause
    case resume
    case seek(piece: Int, time: Double, duration: Double)
    case setRate(Float)
    case finished(duration: Double)
    case failed(requestID: Int?, UserFacingIssue)
    case stop
}

public func narrationReduce(_ state: NarrationState, _ action: NarrationAction) -> NarrationState {
    var nextState = state

    switch action {
    case let .start(requestID):
        nextState.requestFence.adopt(requestID)
        nextState.phase = .preparing(stage: "Starting narration", done: nil, total: nil, jobID: nil)

    case let .progress(requestID, stage, done, total, jobID):
        guard nextState.requestFence.accepts(requestID), case .preparing = nextState.phase else {
            return nextState
        }
        nextState.phase = .preparing(stage: stage, done: done, total: total, jobID: jobID)

    case let .downloading(requestID):
        guard nextState.requestFence.accepts(requestID) else {
            return nextState
        }
        switch nextState.phase {
        case .preparing, .downloading:
            nextState.phase = .downloading
        case .idle, .playing, .paused, .failed:
            return nextState
        }

    case let .ready(requestID, piece, currentTime, duration):
        guard nextState.requestFence.accepts(requestID) else {
            return nextState
        }
        let clampedDuration = max(duration, 0)
        let clampedTime = min(max(currentTime, 0), clampedDuration)
        nextState.phase = .playing(
            piece: piece,
            currentTime: clampedTime,
            duration: clampedDuration,
            rate: nextState.rate
        )

    case let .tick(piece, currentTime, duration):
        guard case let .playing(_, _, _, activeRate) = nextState.phase else {
            return nextState
        }
        let clampedDuration = max(duration, 0)
        let clampedTime = min(max(currentTime, 0), clampedDuration)
        nextState.phase = .playing(
            piece: piece,
            currentTime: clampedTime,
            duration: clampedDuration,
            rate: activeRate
        )

    case .pause:
        guard case let .playing(piece, currentTime, duration, activeRate) = nextState.phase else {
            return nextState
        }
        nextState.phase = .paused(
            piece: piece,
            currentTime: currentTime,
            duration: duration,
            rate: activeRate
        )

    case .resume:
        guard case let .paused(piece, currentTime, duration, activeRate) = nextState.phase else {
            return nextState
        }
        nextState.phase = .playing(
            piece: piece,
            currentTime: currentTime,
            duration: duration,
            rate: activeRate
        )

    case let .seek(piece, time, duration):
        let clampedDuration = max(duration, 0)
        let clampedTime = min(max(time, 0), clampedDuration)
        switch nextState.phase {
        case let .playing(_, _, _, activeRate):
            nextState.phase = .playing(
                piece: piece,
                currentTime: clampedTime,
                duration: clampedDuration,
                rate: activeRate
            )
        case let .paused(_, _, _, activeRate):
            nextState.phase = .paused(
                piece: piece,
                currentTime: clampedTime,
                duration: clampedDuration,
                rate: activeRate
            )
        case .idle, .preparing, .downloading, .failed:
            return nextState
        }

    case let .setRate(newRate):
        let clampedRate = min(max(newRate, 0.5), 3.0)
        nextState.rate = clampedRate
        switch nextState.phase {
        case let .playing(piece, currentTime, duration, _):
            nextState.phase = .playing(
                piece: piece,
                currentTime: currentTime,
                duration: duration,
                rate: clampedRate
            )
        case let .paused(piece, currentTime, duration, _):
            nextState.phase = .paused(
                piece: piece,
                currentTime: currentTime,
                duration: duration,
                rate: clampedRate
            )
        case .idle, .preparing, .downloading, .failed:
            break
        }

    case let .finished(duration):
        guard let piece = nextState.phase.activePiece else {
            return nextState
        }
        let clampedDuration = max(duration, 0)
        nextState.phase = .paused(
            piece: piece,
            currentTime: clampedDuration,
            duration: clampedDuration,
            rate: nextState.rate
        )

    case let .failed(requestID, issue):
        if let requestID, !nextState.requestFence.accepts(requestID) {
            return nextState
        }
        nextState.phase = .failed(issue)

    case .stop:
        nextState.requestFence.invalidate()
        nextState.phase = .idle
    }

    return nextState
}

public struct NarrationCursor: Equatable, Sendable {
    public let piece: Int
    public let time: Double
    public let segmentFraction: Double
    public let wordIndex: Int?
    public let word: NarrationWord?
    public let alignment: NarrationAlignment

    public init(
        piece: Int,
        time: Double,
        segmentFraction: Double,
        wordIndex: Int?,
        word: NarrationWord?,
        alignment: NarrationAlignment
    ) {
        self.piece = piece
        self.time = time
        self.segmentFraction = segmentFraction
        self.wordIndex = wordIndex
        self.word = word
        self.alignment = alignment
    }
}

public struct NarrationWordHighlight: Equatable, Hashable, Sendable {
    public let spokenEnd: Int
    public let activeSpan: TextSpan?

    public init(spokenEnd: Int, activeSpan: TextSpan?) {
        self.spokenEnd = spokenEnd
        self.activeSpan = activeSpan
    }
}

public enum NarrationAligner {
    private static let sentenceEndings = Set<Character>([".", "!", "?", "…"])
    private static let clauseEndings = Set<Character>([",", ";", ":", "—", "–"])

    public static func resolvedWords(for segment: NarrationSegment) -> (words: [NarrationWord], alignment: NarrationAlignment) {
        if !segment.words.isEmpty {
            return (segment.words, segment.alignment ?? .model)
        }
        return (proportionalWords(for: segment.text, start: segment.start, end: segment.end), .proportional)
    }

    public static func proportionalWords(
        for text: String,
        start: Double,
        end: Double
    ) -> [NarrationWord] {
        let safeStart = max(start, 0)
        let safeDuration = max(end - safeStart, 0)
        let tokenRanges = wordRanges(in: text)
        guard !tokenRanges.isEmpty else {
            return []
        }

        let weights = tokenRanges.map { range in
            wordWeight(String(text[range]))
        }
        let totalWeight = weights.reduce(0, +)
        let denominator = totalWeight > 0 ? totalWeight : Double(tokenRanges.count)

        var cursor = safeStart
        var result: [NarrationWord] = []
        result.reserveCapacity(tokenRanges.count)

        for index in tokenRanges.indices {
            let tokenRange = tokenRanges[index]
            let tokenText = String(text[tokenRange])
            let wordEnd = index == tokenRanges.count - 1
                ? safeStart + safeDuration
                : cursor + safeDuration * (weights[index] / denominator)
            let clampedEnd = max(wordEnd, cursor)
            let charStart = text.distance(from: text.startIndex, to: tokenRange.lowerBound)
            let charEnd = text.distance(from: text.startIndex, to: tokenRange.upperBound)
            result.append(
                NarrationWord(
                    text: tokenText,
                    start: cursor,
                    end: clampedEnd,
                    charStart: charStart,
                    charEnd: charEnd
                )
            )
            cursor = clampedEnd
        }

        return result
    }

    public static func highlight(
        for cursor: NarrationCursor,
        in segment: NarrationSegment,
        renderedText: String
    ) -> NarrationWordHighlight? {
        guard cursor.piece == segment.piece else {
            return nil
        }

        let totalLength = renderedText.utf16.count
        guard totalLength > 0 else {
            return nil
        }

        let resolved = resolvedWords(for: segment).words
        guard !resolved.isEmpty else {
            let clampedFraction = min(max(cursor.segmentFraction, 0), 1)
            let offset = min(max(Int((Double(totalLength) * clampedFraction).rounded(.down)), 0), totalLength)
            return NarrationWordHighlight(spokenEnd: offset, activeSpan: nil)
        }

        let targetWordIndex = cursor.wordIndex.flatMap { resolved.indices.contains($0) ? $0 : nil }
            ?? wordIndex(at: cursor.time, in: resolved)
            ?? 0
        let mappedSpans = mapWords(resolved, to: renderedText)

        if let activeSpan = mappedSpans[targetWordIndex] {
            return NarrationWordHighlight(
                spokenEnd: min(max(activeSpan.end, 0), totalLength),
                activeSpan: activeSpan
            )
        }

        let clampedFraction = min(max(cursor.segmentFraction, 0), 1)
        let approximateOffset = min(max(Int((Double(totalLength) * clampedFraction).rounded()), 0), totalLength)
        let fallbackSpan = wordSpan(nearUTF16Offset: approximateOffset, in: renderedText)
        let spokenEnd = fallbackSpan.map { min(max($0.end, 0), totalLength) } ?? approximateOffset
        return NarrationWordHighlight(spokenEnd: spokenEnd, activeSpan: fallbackSpan)
    }

    public static func wordIndex(at time: TimeInterval, in words: [NarrationWord]) -> Int? {
        guard !words.isEmpty else {
            return nil
        }
        if time < words[0].start {
            return 0
        }
        if let containingIndex = words.firstIndex(where: { time >= $0.start && time < $0.end }) {
            return containingIndex
        }
        if let precedingIndex = words.lastIndex(where: { $0.start <= time }) {
            return precedingIndex
        }
        return words.indices.last
    }

    private static func mapWords(_ words: [NarrationWord], to renderedText: String) -> [TextSpan?] {
        let nsText = renderedText as NSString
        var searchLocation = 0
        var spans: [TextSpan?] = []
        spans.reserveCapacity(words.count)

        for word in words {
            if let span = findWordSpan(word.text, in: nsText, from: searchLocation) {
                spans.append(span)
                searchLocation = span.end
            } else {
                spans.append(nil)
            }
        }

        return spans
    }

    private static func findWordSpan(_ rawWord: String, in text: NSString, from location: Int) -> TextSpan? {
        let searchRange = NSRange(location: location, length: max(text.length - location, 0))
        guard searchRange.length > 0 else {
            return nil
        }

        let exactMatch = text.range(
            of: rawWord,
            options: [.caseInsensitive, .diacriticInsensitive],
            range: searchRange
        )
        if exactMatch.location != NSNotFound, exactMatch.length > 0 {
            return TextSpan(start: exactMatch.location, length: exactMatch.length)
        }

        let trimmedWord = rawWord.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard !trimmedWord.isEmpty else {
            return nil
        }
        let trimmedMatch = text.range(
            of: trimmedWord,
            options: [.caseInsensitive, .diacriticInsensitive],
            range: searchRange
        )
        guard trimmedMatch.location != NSNotFound, trimmedMatch.length > 0 else {
            return nil
        }
        return TextSpan(start: trimmedMatch.location, length: trimmedMatch.length)
    }

    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex

        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else {
                break
            }
            let wordStart = index
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
            ranges.append(wordStart ..< index)
        }

        return ranges
    }

    private static func wordSpan(nearUTF16Offset offset: Int, in text: String) -> TextSpan? {
        let ranges = wordRanges(in: text)
        guard !ranges.isEmpty else {
            return nil
        }
        let utf16View = text.utf16
        for range in ranges {
            let start = utf16View.distance(from: utf16View.startIndex, to: range.lowerBound)
            let end = utf16View.distance(from: utf16View.startIndex, to: range.upperBound)
            if offset <= end {
                return TextSpan(start: start, length: max(end - start, 0))
            }
        }
        guard let lastRange = ranges.last else {
            return nil
        }
        let start = utf16View.distance(from: utf16View.startIndex, to: lastRange.lowerBound)
        let end = utf16View.distance(from: utf16View.startIndex, to: lastRange.upperBound)
        return TextSpan(start: start, length: max(end - start, 0))
    }

    private static func wordWeight(_ word: String) -> Double {
        let baseWeight = Double(max(word.count, 1))
        guard let trailing = word.last else {
            return baseWeight
        }
        if sentenceEndings.contains(trailing) {
            return baseWeight + 2.5
        }
        if clauseEndings.contains(trailing) {
            return baseWeight + 1.2
        }
        return baseWeight
    }
}

extension NarrationTimeline {
    public func segment(at time: TimeInterval) -> NarrationSegment? {
        guard let index = segmentIndex(at: time) else {
            return nil
        }
        return segments[index]
    }

    public func segment(forPiece piece: Int) -> NarrationSegment? {
        segments.first { $0.piece == piece }
    }

    public func cursor(at time: TimeInterval) -> NarrationCursor? {
        guard let activeSegment = segment(at: time) else {
            return nil
        }
        let clampedTime = min(max(time, activeSegment.start), max(activeSegment.end, activeSegment.start))
        let resolved = NarrationAligner.resolvedWords(for: activeSegment)
        let activeWordIndex = NarrationAligner.wordIndex(at: clampedTime, in: resolved.words)
        let activeWord = activeWordIndex.map { resolved.words[$0] }
        let fraction = segmentFraction(at: clampedTime, in: activeSegment, activeWord: activeWord)
        return NarrationCursor(
            piece: activeSegment.piece,
            time: clampedTime,
            segmentFraction: fraction,
            wordIndex: activeWordIndex,
            word: activeWord,
            alignment: resolved.alignment
        )
    }

    public func time(forPiece piece: Int, fraction: Double = 0) -> TimeInterval? {
        guard let targetSegment = segment(forPiece: piece) else {
            return nil
        }
        let clampedFraction = min(max(fraction, 0), 1)
        let duration = max(targetSegment.end - targetSegment.start, 0)
        guard duration > 0 else {
            return targetSegment.start
        }
        let resolved = NarrationAligner.resolvedWords(for: targetSegment).words
        if !resolved.isEmpty, clampedFraction > 0, clampedFraction < 1 {
            let wordPosition = Int((Double(resolved.count - 1) * clampedFraction).rounded(.down))
            let safeIndex = min(max(wordPosition, 0), resolved.count - 1)
            return min(max(resolved[safeIndex].start, targetSegment.start), targetSegment.end)
        }
        return targetSegment.start + duration * clampedFraction
    }

    private func segmentFraction(
        at time: TimeInterval,
        in segment: NarrationSegment,
        activeWord: NarrationWord?
    ) -> Double {
        let totalLength = segment.text.count
        if let activeWord,
           let charEnd = activeWord.charEnd,
           totalLength > 0 {
            return min(max(Double(charEnd) / Double(totalLength), 0), 1)
        }
        let duration = segment.end - segment.start
        guard duration > 0 else {
            return 0
        }
        return min(max((time - segment.start) / duration, 0), 1)
    }

    public func nextSegment(after time: TimeInterval) -> NarrationSegment? {
        guard let currentIndex = segmentIndex(at: time) else {
            return nil
        }
        let nextIndex = currentIndex + 1
        guard segments.indices.contains(nextIndex) else {
            return nil
        }
        return segments[nextIndex]
    }

    public func previousSegment(before time: TimeInterval, restartThreshold: TimeInterval = 2.0) -> NarrationSegment? {
        guard let currentIndex = segmentIndex(at: time) else {
            return nil
        }
        let currentSegment = segments[currentIndex]
        if time - currentSegment.start > restartThreshold {
            return currentSegment
        }
        if currentIndex > 0 {
            return segments[currentIndex - 1]
        }
        return currentSegment
    }

    private func segmentIndex(at time: TimeInterval) -> Int? {
        guard !segments.isEmpty else {
            return nil
        }
        if time < segments[0].start {
            return 0
        }
        if let containingIndex = segments.firstIndex(where: { time >= $0.start && time < $0.end }) {
            return containingIndex
        }
        if let precedingIndex = segments.lastIndex(where: { $0.start <= time }) {
            return precedingIndex
        }
        return segments.indices.last
    }
}
