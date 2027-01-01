import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerCredentialsNode: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case revealRequested(requestID: UUID)
        case revealSucceeded(requestID: UUID, token: String)
        case revealFailed(requestID: UUID, error: UserFacingIssue)
        case hidden
        case rotationRequested
        case rotationCancelled
        case rotationConfirmed(requestID: UUID)
        case rotationSucceeded(requestID: UUID)
        case rotationFailed(requestID: UUID, error: UserFacingIssue)
    }

    public struct NoticeSignal: Equatable, Sendable {
        public let error: UserFacingIssue
        public let retryAction: UtilityRetryAction?

        public init(error: UserFacingIssue, retryAction: UtilityRetryAction?) {
            self.error = error
            self.retryAction = retryAction
        }
    }

    public static func reduce(_ state: inout CredentialPhase, action: Action) {
        _ = reduceWithSignal(&state, action: action)
    }

    public static func reduceWithSignal(
        _ state: inout CredentialPhase,
        action: Action
    ) -> NoticeSignal? {
        switch action {
        case let .revealRequested(requestID):
            switch state {
            case .masked, .loadingReveal:
                state = .loadingReveal(requestID: requestID)
            case .revealed, .confirmingRotation, .rotating:
                break
            }
            return nil

        case let .revealSucceeded(requestID, token):
            guard case let .loadingReveal(activeID) = state, activeID == requestID else {
                return nil
            }
            state = .revealed(token)
            return nil

        case let .revealFailed(requestID, error):
            guard case let .loadingReveal(activeID) = state, activeID == requestID else {
                return nil
            }
            state = .masked
            return NoticeSignal(error: error, retryAction: .copyToken)

        case .hidden:
            switch state {
            case .loadingReveal, .revealed, .confirmingRotation:
                state = .masked
            case .masked, .rotating:
                break
            }
            return nil

        case .rotationRequested:
            switch state {
            case .masked, .revealed:
                state = .confirmingRotation(previous: state.currentDisplay)
            case .loadingReveal, .confirmingRotation, .rotating:
                break
            }
            return nil

        case .rotationCancelled:
            guard case let .confirmingRotation(previous) = state else {
                return nil
            }
            state = restored(from: previous)
            return nil

        case let .rotationConfirmed(requestID):
            guard case let .confirmingRotation(previous) = state else {
                return nil
            }
            state = .rotating(requestID: requestID, previous: previous)
            return nil

        case let .rotationSucceeded(requestID):
            guard case let .rotating(activeID, _) = state, activeID == requestID else {
                return nil
            }
            state = .masked
            return nil

        case let .rotationFailed(requestID, error):
            guard case let .rotating(activeID, previous) = state, activeID == requestID else {
                return nil
            }
            state = restored(from: previous)
            return NoticeSignal(error: error, retryAction: nil)
        }
    }

    private static func restored(from display: CredentialPhase.TokenDisplay) -> CredentialPhase {
        switch display {
        case .masked:
            return .masked
        case let .revealed(token):
            return .revealed(token)
        }
    }
}
