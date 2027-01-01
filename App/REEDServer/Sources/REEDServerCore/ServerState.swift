import Foundation
import struct REEDCore.UserFacingIssue

public enum UtilityRetryAction: Equatable, Sendable {
    case copyAddress
    case copyToken
    case openCloudFolder
    case openServerLogs

    public var buttonTitle: String {
        switch self {
        case .copyAddress:
            return "Retry Copy Address"
        case .copyToken:
            return "Retry Copy Token"
        case .openCloudFolder:
            return "Retry Open Folder"
        case .openServerLogs:
            return "Retry Open Logs"
        }
    }
}

public enum CredentialPhase: Equatable, Sendable {
    public enum TokenDisplay: Equatable, Sendable {
        case masked
        case revealed(String)
    }

    case masked
    case loadingReveal(requestID: UUID)
    case revealed(String)
    case confirmingRotation(previous: TokenDisplay)
    case rotating(requestID: UUID, previous: TokenDisplay)

    public var currentDisplay: TokenDisplay {
        switch self {
        case .masked, .loadingReveal:
            return .masked
        case let .revealed(token):
            return .revealed(token)
        case let .confirmingRotation(previous):
            return previous
        case let .rotating(_, previous):
            return previous
        }
    }

    public var revealedToken: String? {
        switch currentDisplay {
        case let .revealed(token):
            return token
        case .masked:
            return nil
        }
    }

    public var isRevealed: Bool {
        revealedToken != nil
    }

    public var isConfirmingRotation: Bool {
        if case .confirmingRotation = self {
            return true
        }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .loadingReveal, .rotating:
            return true
        case .masked, .revealed, .confirmingRotation:
            return false
        }
    }
}

public enum NoticePhase: Equatable, Sendable {
    case none
    case info(id: UUID, message: String)
    case failed(UserFacingIssue, retryAction: UtilityRetryAction?)
}

public struct ServerState: Equatable, Sendable {
    public var serverPhase: ServerPhase
    public var websiteDraft: String
    public var collectionDraft: String
    public var websiteSubmitPhase: WebsiteSubmitPhase
    public var fileImportPhase: FileImportPhase
    public var jobs: [ServerJob]
    public var noticePhase: NoticePhase
    public var credentialPhase: CredentialPhase
    public var launchAtLogin: LaunchAtLoginStatus

    public init(
        serverPhase: ServerPhase = .idle,
        websiteDraft: String = "",
        collectionDraft: String = "",
        websiteSubmitPhase: WebsiteSubmitPhase = .idle,
        fileImportPhase: FileImportPhase = .idle,
        jobs: [ServerJob] = [],
        noticePhase: NoticePhase = .none,
        credentialPhase: CredentialPhase = .masked,
        launchAtLogin: LaunchAtLoginStatus = .unknown
    ) {
        self.serverPhase = serverPhase
        self.websiteDraft = websiteDraft
        self.collectionDraft = collectionDraft
        self.websiteSubmitPhase = websiteSubmitPhase
        self.fileImportPhase = fileImportPhase
        self.jobs = jobs
        self.noticePhase = noticePhase
        self.credentialPhase = credentialPhase
        self.launchAtLogin = launchAtLogin
    }
}

public enum ServerAction: Equatable, Sendable {
    case refreshRequested(requestID: UUID)
    case refreshSucceeded(requestID: UUID, snapshot: ServerSnapshot)
    case refreshFailed(requestID: UUID, error: UserFacingIssue)

    case lifecycleRequested(ServerLifecycleAction, requestID: UUID)
    case lifecycleStepChanged(ServerLifecycleStep, requestID: UUID)
    case lifecycleSucceeded(requestID: UUID, nextRefreshID: UUID)
    case lifecycleFailed(requestID: UUID, error: UserFacingIssue)

    case websiteDraftChanged(String)
    case collectionDraftChanged(String)
    case submitWebsiteRequested(requestID: UUID)
    case submitWebsiteSucceeded(requestID: UUID, job: ServerJob)
    case submitWebsiteFailed(requestID: UUID, error: UserFacingIssue)

    case importFileRequested(requestID: UUID, fileURL: URL)
    case importFileSucceeded(requestID: UUID, job: ServerJob)
    case importFileFailed(requestID: UUID, fileURL: URL, error: UserFacingIssue)

    case diskJobsLoaded([ServerJob])
    case failedJobsCleared

    case retryJobRequested(jobID: String, requestID: UUID)
    case retryJobSucceeded(oldJobID: String, requestID: UUID, replacement: ServerJob)
    case retryJobFailed(jobID: String, requestID: UUID, error: UserFacingIssue)

    case revealTokenRequested(requestID: UUID)
    case revealTokenSucceeded(requestID: UUID, token: String)
    case revealTokenFailed(requestID: UUID, error: UserFacingIssue)
    case tokenHidden

    case tokenRotationRequested
    case tokenRotationCancelled
    case tokenRotationConfirmed(requestID: UUID)
    case tokenRotationSucceeded(requestID: UUID)
    case tokenRotationFailed(requestID: UUID, error: UserFacingIssue)

    case launchAtLoginUpdated(LaunchAtLoginStatus)
    case launchAtLoginFailed(error: UserFacingIssue)

    case noticeShown(id: UUID, message: String)
    case noticeFailed(error: UserFacingIssue, retryAction: UtilityRetryAction?)
    case noticeDismissed(id: UUID?)
}
