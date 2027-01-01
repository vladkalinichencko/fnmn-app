import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerHealthNode: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case refreshRequested(requestID: UUID)
        case refreshSucceeded(requestID: UUID, snapshot: ServerSnapshot)
        case refreshFailed(requestID: UUID, error: UserFacingIssue)
        case lifecycleRequested(ServerLifecycleAction, requestID: UUID)
        case lifecycleStepChanged(ServerLifecycleStep, requestID: UUID)
        case lifecycleSucceeded(requestID: UUID, nextRefreshID: UUID)
        case lifecycleFailed(requestID: UUID, error: UserFacingIssue)
    }

    public static func reduce(_ state: inout ServerPhase, action: Action) {
        switch action {
        case let .refreshRequested(requestID):
            state = .refreshing(requestID: requestID, previous: state.snapshot)

        case let .refreshSucceeded(requestID, snapshot):
            guard case let .refreshing(activeID, _) = state, activeID == requestID else {
                return
            }
            state = snapshot.isLocalHealthy ? .running(snapshot) : .offline(snapshot)

        case let .refreshFailed(requestID, error):
            guard case let .refreshing(activeID, previous) = state, activeID == requestID else {
                return
            }
            state = .failed(error, retryAction: .refresh, previous: previous)

        case let .lifecycleRequested(lifecycle, requestID):
            state = .changing(
                lifecycle,
                step: .runningCommand,
                requestID: requestID,
                previous: state.snapshot
            )

        case let .lifecycleStepChanged(step, requestID):
            guard case let .changing(lifecycle, _, activeID, previous) = state, activeID == requestID else {
                return
            }
            state = .changing(lifecycle, step: step, requestID: activeID, previous: previous)

        case let .lifecycleSucceeded(requestID, nextRefreshID):
            guard case let .changing(_, _, activeID, previous) = state, activeID == requestID else {
                return
            }
            state = .refreshing(requestID: nextRefreshID, previous: previous)

        case let .lifecycleFailed(requestID, error):
            guard case let .changing(lifecycle, _, activeID, previous) = state, activeID == requestID else {
                return
            }
            state = .failed(error, retryAction: lifecycle.retryAction, previous: previous)
        }
    }
}
