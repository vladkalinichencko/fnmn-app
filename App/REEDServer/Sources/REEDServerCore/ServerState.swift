import Foundation
import struct REEDCore.UserFacingIssue

public enum ServerLifecycleStep: CaseIterable, Equatable, Sendable {
    case runningCommand
    case waitingForHealth
}

public enum ServerLifecycleAction: CaseIterable, Equatable, Sendable {
    case starting
    case stopping
    case restarting

    public var progressLabel: String {
        progressLabel(for: .runningCommand)
    }

    public func progressLabel(for step: ServerLifecycleStep) -> String {
        switch (self, step) {
        case (.starting, .runningCommand):
            return "Starting Server..."
        case (.starting, .waitingForHealth):
            return "Waiting for Server..."
        case (.stopping, .runningCommand):
            return "Stopping Server..."
        case (.stopping, .waitingForHealth):
            return "Confirming Shutdown..."
        case (.restarting, .runningCommand):
            return "Restarting Server..."
        case (.restarting, .waitingForHealth):
            return "Waiting for Server..."
        }
    }

    public func tooltip(for step: ServerLifecycleStep) -> String {
        switch (self, step) {
        case (.starting, .runningCommand):
            return "Starting launch agents for the server and Tailscale..."
        case (.starting, .waitingForHealth):
            return "Launch agents started. Waiting for the local server to respond..."
        case (.stopping, .runningCommand):
            return "Stopping launch agents for the server and Tailscale..."
        case (.stopping, .waitingForHealth):
            return "Waiting for the local server to finish shutting down..."
        case (.restarting, .runningCommand):
            return "Restarting the local server service..."
        case (.restarting, .waitingForHealth):
            return "Restart signal sent. Waiting for the local server to respond..."
        }
    }

    public var retryAction: ServerRetryAction {
        switch self {
        case .starting:
            return .startServer
        case .stopping:
            return .stopServer
        case .restarting:
            return .restartServer
        }
    }
}

public enum ServerRetryAction: Equatable, Sendable {
    case refresh
    case startServer
    case stopServer
    case restartServer

    public var buttonTitle: String {
        switch self {
        case .refresh:
            return "Retry Status Check"
        case .startServer:
            return "Retry Start"
        case .stopServer:
            return "Retry Stop"
        case .restartServer:
            return "Retry Restart"
        }
    }
}

public enum ServerPhase: Equatable, Sendable {
    case idle
    case refreshing(requestID: UUID, previous: ServerSnapshot?)
    case running(ServerSnapshot)
    case offline(ServerSnapshot?)
    case changing(ServerLifecycleAction, step: ServerLifecycleStep, requestID: UUID, previous: ServerSnapshot?)
    case failed(UserFacingIssue, retryAction: ServerRetryAction, previous: ServerSnapshot?)

    public var snapshot: ServerSnapshot? {
        switch self {
        case .idle:
            return nil
        case let .refreshing(_, previous):
            return previous
        case let .running(snapshot):
            return snapshot
        case let .offline(snapshot):
            return snapshot
        case let .changing(_, _, _, previous):
            return previous
        case let .failed(_, _, previous):
            return previous
        }
    }

    public var isBusy: Bool {
        switch self {
        case .refreshing:
            return true
        case .changing:
            return true
        case .idle:
            return false
        case .running:
            return false
        case .offline:
            return false
        case .failed:
            return false
        }
    }
}

public enum WebsiteSubmitPhase: Equatable, Sendable {
    case idle
    case submitting(requestID: UUID, url: String)
    case failed(UserFacingIssue, url: String, collection: String)
}

public enum FileImportPhase: Equatable, Sendable {
    case idle
    case importing(requestID: UUID, fileName: String)
    case failed(UserFacingIssue, fileURL: URL)
}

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
