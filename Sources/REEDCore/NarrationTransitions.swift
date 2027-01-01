import CorePrimitives
import Foundation

public enum NarrationLoad: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case start(requestID: Int)
        case progress(requestID: Int, stage: String, done: Int?, total: Int?, jobID: String?)
        case downloading(requestID: Int)
        case ready(requestID: Int, piece: Int, currentTime: Double, duration: Double)
        case failed(requestID: Int?, UserFacingIssue)
        case stop
    }

    public static func reduce(_ state: inout NarrationState, action: Action) {
        switch action {
        case let .start(requestID):
            state.requestFence.adopt(requestID)
            state.phase = .preparing(stage: "Starting narration", done: nil, total: nil, jobID: nil)

        case let .progress(requestID, stage, done, total, jobID):
            guard state.requestFence.accepts(requestID), case .preparing = state.phase else {
                return
            }
            state.phase = .preparing(stage: stage, done: done, total: total, jobID: jobID)

        case let .downloading(requestID):
            guard state.requestFence.accepts(requestID) else {
                return
            }
            switch state.phase {
            case .preparing, .downloading:
                state.phase = .downloading
            case .idle, .playing, .paused, .failed:
                return
            }

        case let .ready(requestID, piece, currentTime, duration):
            guard state.requestFence.accepts(requestID) else {
                return
            }
            let clampedDuration = max(duration, 0)
            let clampedTime = min(max(currentTime, 0), clampedDuration)
            state.phase = .playing(
                piece: piece,
                currentTime: clampedTime,
                duration: clampedDuration,
                rate: state.rate
            )

        case let .failed(requestID, issue):
            if let requestID, !state.requestFence.accepts(requestID) {
                return
            }
            state.phase = .failed(issue)

        case .stop:
            state.requestFence.invalidate()
            state.phase = .idle
        }
    }
}

public enum NarrationPlayback: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case tick(piece: Int, currentTime: Double, duration: Double)
        case pause
        case resume
        case seek(piece: Int, time: Double, duration: Double)
        case setRate(Float)
        case finished(duration: Double)
    }

    public static func reduce(_ state: inout NarrationState, action: Action) {
        switch action {
        case let .tick(piece, currentTime, duration):
            guard case let .playing(_, _, _, activeRate) = state.phase else {
                return
            }
            let clampedDuration = max(duration, 0)
            let clampedTime = min(max(currentTime, 0), clampedDuration)
            state.phase = .playing(
                piece: piece,
                currentTime: clampedTime,
                duration: clampedDuration,
                rate: activeRate
            )

        case .pause:
            guard case let .playing(piece, currentTime, duration, activeRate) = state.phase else {
                return
            }
            state.phase = .paused(
                piece: piece,
                currentTime: currentTime,
                duration: duration,
                rate: activeRate
            )

        case .resume:
            guard case let .paused(piece, currentTime, duration, activeRate) = state.phase else {
                return
            }
            state.phase = .playing(
                piece: piece,
                currentTime: currentTime,
                duration: duration,
                rate: activeRate
            )

        case let .seek(piece, time, duration):
            let clampedDuration = max(duration, 0)
            let clampedTime = min(max(time, 0), clampedDuration)
            switch state.phase {
            case let .playing(_, _, _, activeRate):
                state.phase = .playing(
                    piece: piece,
                    currentTime: clampedTime,
                    duration: clampedDuration,
                    rate: activeRate
                )
            case let .paused(_, _, _, activeRate):
                state.phase = .paused(
                    piece: piece,
                    currentTime: clampedTime,
                    duration: clampedDuration,
                    rate: activeRate
                )
            case .idle, .preparing, .downloading, .failed:
                return
            }

        case let .setRate(newRate):
            let clampedRate = min(max(newRate, 0.5), 3.0)
            state.rate = clampedRate
            switch state.phase {
            case let .playing(piece, currentTime, duration, _):
                state.phase = .playing(
                    piece: piece,
                    currentTime: currentTime,
                    duration: duration,
                    rate: clampedRate
                )
            case let .paused(piece, currentTime, duration, _):
                state.phase = .paused(
                    piece: piece,
                    currentTime: currentTime,
                    duration: duration,
                    rate: clampedRate
                )
            case .idle, .preparing, .downloading, .failed:
                break
            }

        case let .finished(duration):
            guard let piece = state.phase.activePiece else {
                return
            }
            let clampedDuration = max(duration, 0)
            state.phase = .paused(
                piece: piece,
                currentTime: clampedDuration,
                duration: clampedDuration,
                rate: state.rate
            )
        }
    }
}
