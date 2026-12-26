import Foundation
import REEDCore

public enum JobSource: Equatable, Sendable {
    case website(url: String, folders: [String])
    case localFile(fileURL: URL)
    case remoteFile(fileName: String)
    case other(kind: String, target: String)

    public var canRetry: Bool {
        switch self {
        case .website:
            return true
        case .localFile:
            return true
        case .remoteFile:
            return false
        case .other:
            return false
        }
    }

    public var displayTitle: String {
        switch self {
        case let .website(url, _):
            return url
        case let .localFile(fileURL):
            return fileURL.lastPathComponent
        case let .remoteFile(fileName):
            return fileName
        case let .other(_, target):
            return target
        }
    }
}

public enum JobPhase: Equatable, Sendable {
    case queued
    case running(stage: String?, done: Int?, total: Int?)
    case retrying(requestID: UUID)
    case succeeded(warnings: [UserFacingIssue])
    case failed(UserFacingIssue, warnings: [UserFacingIssue])

    public var isActive: Bool {
        switch self {
        case .queued, .running, .retrying:
            return true
        case .succeeded, .failed:
            return false
        }
    }

    public var needsPolling: Bool {
        switch self {
        case .queued, .running:
            return true
        case .retrying, .succeeded, .failed:
            return false
        }
    }

    public var diagnosticError: UserFacingIssue? {
        switch self {
        case let .failed(error, _):
            return error
        case .queued, .running, .retrying, .succeeded:
            return nil
        }
    }

    public var warnings: [UserFacingIssue] {
        switch self {
        case let .succeeded(warnings), let .failed(_, warnings):
            return warnings
        case .queued, .running, .retrying:
            return []
        }
    }
}

public struct ServerJob: Equatable, Sendable, Identifiable {
    public let id: String
    public let source: JobSource
    public let phase: JobPhase
    public let updatedAt: Date

    public init(
        id: String,
        source: JobSource,
        phase: JobPhase,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.source = source
        self.phase = phase
        self.updatedAt = updatedAt
    }

    public var title: String {
        source.displayTitle
    }

    public func withPhase(
        _ nextPhase: JobPhase,
        updatedAt: Date = Date()
    ) -> ServerJob {
        ServerJob(
            id: id,
            source: source,
            phase: nextPhase,
            updatedAt: updatedAt
        )
    }

    public func mergingSource(from existing: ServerJob) -> ServerJob {
        let resolvedSource: JobSource
        switch (existing.source, source) {
        case let (.localFile(fileURL), .remoteFile):
            resolvedSource = .localFile(fileURL: fileURL)
        case let (.website(url, folders), .website(newURL, newFolders)):
            let mergedFolders = newFolders.isEmpty ? folders : newFolders
            resolvedSource = .website(url: newURL.isEmpty ? url : newURL, folders: mergedFolders)
        default:
            resolvedSource = source
        }
        return ServerJob(
            id: id,
            source: resolvedSource,
            phase: phase,
            updatedAt: updatedAt
        )
    }
}

public struct ServerModuleStatus: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let available: Bool
    public let required: Bool
    public let reason: String?

    public init(
        id: String,
        name: String,
        available: Bool,
        required: Bool,
        reason: String? = nil
    ) {
        self.id = id
        self.name = name
        self.available = available
        self.required = required
        self.reason = reason
    }
}

public enum NarrationBackendStatus: Equatable, Sendable {
    case ready(model: String, backend: String)
    case unavailable(model: String, backend: String, reason: String)
    case unknown(UserFacingIssue)
}

public enum TailscaleStatus: Equatable, Sendable {
    case connected(address: String)
    case offline(reason: String)
}

public struct ServerSnapshot: Equatable, Sendable {
    public let localAddress: String
    public let isLocalHealthy: Bool
    public let tailscale: TailscaleStatus
    public let narration: NarrationBackendStatus
    public let modules: [ServerModuleStatus]
    public let disk: DiskStatus
    public let checkedAt: Date

    public init(
        localAddress: String = "http://127.0.0.1:8765",
        isLocalHealthy: Bool,
        tailscale: TailscaleStatus,
        narration: NarrationBackendStatus,
        modules: [ServerModuleStatus] = [],
        disk: DiskStatus = .unknown,
        checkedAt: Date = Date()
    ) {
        self.localAddress = localAddress
        self.isLocalHealthy = isLocalHealthy
        self.tailscale = tailscale
        self.narration = narration
        self.modules = modules
        self.disk = disk
        self.checkedAt = checkedAt
    }

    public var preferredAddress: String {
        switch tailscale {
        case let .connected(address):
            return address
        case .offline:
            return localAddress
        }
    }
}

public enum WebsiteURLValidator {
    public static func validate(_ rawInput: String) -> Result<URL, UserFacingIssue> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(UserFacingIssue(
                code: "empty_url",
                summary: "Enter a website address before importing.",
                detail: "URL field was empty."
            ))
        }
        guard !trimmed.contains(where: { $0.isWhitespace }),
              let url = URL(string: trimmed),
              CaptureRoute.source(for: url) != nil else {
            return .failure(UserFacingIssue(
                code: "invalid_url_scheme",
                summary: "Enter a valid website address starting with https:// or http://.",
                detail: "Rejected website address: \(trimmed)"
            ))
        }
        return .success(url)
    }
}
