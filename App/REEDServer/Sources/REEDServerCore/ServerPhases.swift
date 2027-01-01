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
