import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerNoticeNode: FeatureReducer {
    public struct State: Equatable, Sendable {
        public var noticePhase: NoticePhase
        public var launchAtLogin: LaunchAtLoginStatus

        public init(
            noticePhase: NoticePhase = .none,
            launchAtLogin: LaunchAtLoginStatus = .unknown
        ) {
            self.noticePhase = noticePhase
            self.launchAtLogin = launchAtLogin
        }
    }

    public enum Action: Equatable, Sendable {
        case launchAtLoginUpdated(LaunchAtLoginStatus)
        case launchAtLoginFailed(error: UserFacingIssue)
        case shown(id: UUID, message: String)
        case failed(error: UserFacingIssue, retryAction: UtilityRetryAction?)
        case dismissed(id: UUID?)
    }

    public static func reduce(_ state: inout State, action: Action) {
        switch action {
        case let .launchAtLoginUpdated(status):
            state.launchAtLogin = status

        case let .launchAtLoginFailed(error):
            state.noticePhase = .failed(error, retryAction: nil)

        case let .shown(id, message):
            state.noticePhase = .info(id: id, message: message)

        case let .failed(error, retryAction):
            state.noticePhase = .failed(error, retryAction: retryAction)

        case let .dismissed(id):
            guard let targetID = id else {
                state.noticePhase = .none
                return
            }
            if case let .info(currentID, _) = state.noticePhase, currentID == targetID {
                state.noticePhase = .none
            }
        }
    }
}
