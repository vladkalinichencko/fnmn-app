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

    public var phase: NarrationPhase
    public var requestID: Int
    public var rate: Float

    public init(
        phase: NarrationPhase = .idle,
        requestID: Int = 0,
        rate: Float = 1.0
    ) {
        self.phase = phase
        self.requestID = requestID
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
        nextState.requestID = requestID
        nextState.phase = .preparing(stage: "Starting narration", done: nil, total: nil, jobID: nil)

    case let .progress(requestID, stage, done, total, jobID):
        guard requestID == nextState.requestID, case .preparing = nextState.phase else {
            return nextState
        }
        nextState.phase = .preparing(stage: stage, done: done, total: total, jobID: jobID)

    case let .downloading(requestID):
        guard requestID == nextState.requestID else {
            return nextState
        }
        switch nextState.phase {
        case .preparing, .downloading:
            nextState.phase = .downloading
        case .idle, .playing, .paused, .failed:
            return nextState
        }

    case let .ready(requestID, piece, currentTime, duration):
        guard requestID == nextState.requestID else {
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
        guard case let .playing(piece, _, _, activeRate) = nextState.phase else {
            return nextState
        }
        let clampedDuration = max(duration, 0)
        nextState.phase = .paused(
            piece: piece,
            currentTime: clampedDuration,
            duration: clampedDuration,
            rate: activeRate
        )

    case let .failed(requestID, issue):
        if let requestID, requestID != nextState.requestID {
            return nextState
        }
        nextState.phase = .failed(issue)

    case .stop:
        nextState.requestID += 1
        nextState.phase = .idle
    }

    return nextState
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
