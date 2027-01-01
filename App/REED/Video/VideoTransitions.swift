import CorePrimitives
import Foundation
import REEDCore

enum VideoTranscript: FeatureReducer {
    struct State: Equatable {
        var activeIndex: Int
        var transcript: TranscriptPosition
        var showsCaptions: Bool
    }

    enum Action {
        case syncTo(cueIndex: Int)
        case followPlayback(seconds: Double, cues: [VideoCue])
        case plate(PlateAction, cueCount: Int)
        case scrolledByHand(pinnedCue: String?)
        case resumeFollowing
        case pinned(String?)
        case showCaptions(Bool)
    }

    static func reduce(_ state: inout State, action: Action) {
        switch action {
        case let .syncTo(cueIndex):
            state.activeIndex = cueIndex
            state.transcript = .synced

        case let .followPlayback(playbackSeconds, cues):
            let cueIndex = activeCue(in: cues, at: playbackSeconds)
            if cueIndex != state.activeIndex {
                state.activeIndex = cueIndex
            }

        case let .plate(plateAction, cueCount):
            switch plateAction {
            case let .note(cueIndex):
                guard cueIndex >= 0, cueIndex < cueCount else {
                    return
                }
                state.transcript = .noting(cueIndex)
            case .done:
                if case .noting = state.transcript {
                    state.transcript = .synced
                }
            }

        case let .scrolledByHand(pinnedCue):
            if case .noting = state.transcript {
                return
            }
            state.transcript = .browsing(pinnedCue)

        case .resumeFollowing:
            if case .browsing = state.transcript {
                state.transcript = .synced
            }

        case let .pinned(cueID):
            if case .browsing = state.transcript {
                state.transcript = .browsing(cueID)
            }

        case let .showCaptions(shows):
            state.transcript = .synced
            state.showsCaptions = shows
        }
    }
}

enum VideoSeeking: FeatureReducer {
    struct State: Equatable {
        var pendingSeek: VideoSeek?
        var seekFence: EpochFence
        var seekError: UserFacingIssue?
    }

    enum Action {
        case start(seconds: Double)
        case completed(id: Int)
        case failed(id: Int, message: String)
        case cancel(clearError: Bool)
    }

    static func reduce(_ state: inout State, action: Action) {
        _ = reduceWithCompletedSeconds(&state, action: action)
    }

    static func reduceWithCompletedSeconds(_ state: inout State, action: Action) -> Double? {
        switch action {
        case let .start(seconds):
            state.pendingSeek = VideoSeek(id: state.seekFence.next(), seconds: seconds)
            state.seekError = nil
            return nil

        case let .completed(seekID):
            guard let seek = state.pendingSeek, seek.id == seekID else {
                return nil
            }
            state.pendingSeek = nil
            return seek.seconds

        case let .failed(seekID, message):
            guard state.pendingSeek?.id == seekID else {
                return nil
            }
            state.pendingSeek = nil
            state.seekError = UserFacingIssue.from(
                code: "video_seek_failed",
                message: "Could not jump to that timestamp.",
                detail: message,
                retryAction: .videoLoad
            )
            return nil

        case let .cancel(clearError):
            state.pendingSeek = nil
            if clearError {
                state.seekError = nil
            }
            return nil
        }
    }
}

enum VideoEmbed: FeatureReducer {
    struct State: Equatable {
        var embed: EmbedPhase
        var embedRetryToken: Int
        var aspectRatio: CGFloat?
    }

    enum Action {
        case phase(EmbedPhase)
        case retry
        case aspectRatio(CGFloat)
    }

    static func reduce(_ state: inout State, action: Action) {
        switch action {
        case let .phase(phase):
            state.embed = phase

        case .retry:
            state.embed = .loading
            state.embedRetryToken += 1

        case let .aspectRatio(rawRatio):
            guard rawRatio.isFinite, rawRatio > 0 else {
                return
            }
            if let currentRatio = state.aspectRatio, abs(currentRatio - rawRatio) <= 0.005 {
                return
            }
            state.aspectRatio = rawRatio
        }
    }
}
