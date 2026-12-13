import Foundation

public struct DiagnosticError: Error, Equatable, Sendable {
    public let summary: String
    public let code: String?
    public let technicalDetail: String

    public init(
        summary: String,
        code: String? = nil,
        technicalDetail: String
    ) {
        self.summary = summary
        self.code = code
        self.technicalDetail = technicalDetail
    }

    public var copyableReport: String {
        var lines = [
            "REED Server Error",
            "Summary: \(summary)",
        ]
        if let code {
            if !code.isEmpty {
                lines.append("Code: \(code)")
            }
        }
        if !technicalDetail.isEmpty {
            lines.append("Details: \(technicalDetail)")
        }
        return lines.joined(separator: "\n")
    }
}

public struct JobWarning: Equatable, Sendable, Identifiable {
    public let id: String
    public let code: String?
    public let summary: String
    public let detail: String

    public init(
        code: String? = nil,
        summary: String,
        detail: String = ""
    ) {
        self.code = code
        self.summary = summary
        self.detail = detail
        let keyCode = code ?? "warning"
        self.id = "\(keyCode):\(summary)"
    }

    public var copyableReport: String {
        var lines = [
            "REED Import Warning",
            "Summary: \(summary)",
        ]
        if let code {
            if !code.isEmpty {
                lines.append("Code: \(code)")
            }
        }
        if !detail.isEmpty {
            lines.append("Details: \(detail)")
        }
        return lines.joined(separator: "\n")
    }
}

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
    case succeeded(warnings: [JobWarning])
    case failed(DiagnosticError, warnings: [JobWarning])

    public var isActive: Bool {
        switch self {
        case .queued:
            return true
        case .running:
            return true
        case .retrying:
            return true
        case .succeeded:
            return false
        case .failed:
            return false
        }
    }

    public var needsPolling: Bool {
        switch self {
        case .queued:
            return true
        case .running:
            return true
        case .retrying:
            return false
        case .succeeded:
            return false
        case .failed:
            return false
        }
    }

    public var diagnosticError: DiagnosticError? {
        switch self {
        case let .failed(error, _):
            return error
        case .queued:
            return nil
        case .running:
            return nil
        case .retrying:
            return nil
        case .succeeded:
            return nil
        }
    }

    public var warnings: [JobWarning] {
        switch self {
        case let .succeeded(warnings):
            return warnings
        case let .failed(_, warnings):
            return warnings
        case .queued:
            return []
        case .running:
            return []
        case .retrying:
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

public enum NarrationBackendStatus: Equatable, Sendable {
    case ready(model: String, backend: String)
    case unavailable(model: String, backend: String, reason: String)
    case unknown(DiagnosticError)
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
    public let checkedAt: Date

    public init(
        localAddress: String = "http://127.0.0.1:8765",
        isLocalHealthy: Bool,
        tailscale: TailscaleStatus,
        narration: NarrationBackendStatus,
        checkedAt: Date = Date()
    ) {
        self.localAddress = localAddress
        self.isLocalHealthy = isLocalHealthy
        self.tailscale = tailscale
        self.narration = narration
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
    public static func validate(_ rawInput: String) -> Result<URL, DiagnosticError> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .failure(
                DiagnosticError(
                    summary: "Enter a website address before importing.",
                    code: "empty_url",
                    technicalDetail: "URL field was empty."
                )
            )
        }
        if trimmed.contains(where: { $0.isWhitespace }) {
            return .failure(
                DiagnosticError(
                    summary: "Website address cannot contain spaces.",
                    code: "invalid_url",
                    technicalDetail: "Rejected URL with whitespace: \(trimmed)"
                )
            )
        }
        guard let components = URLComponents(string: trimmed) else {
            return .failure(
                DiagnosticError(
                    summary: "Enter a valid website address starting with https:// or http://.",
                    code: "invalid_url",
                    technicalDetail: "URLComponents failed to parse: \(trimmed)"
                )
            )
        }
        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else {
            return .failure(
                DiagnosticError(
                    summary: "Website address must start with https:// or http://.",
                    code: "invalid_url_scheme",
                    technicalDetail: "Unsupported URL scheme '\(scheme)' for input: \(trimmed)"
                )
            )
        }
        guard let host = components.host else {
            return .failure(
                DiagnosticError(
                    summary: "Website address must include a domain name.",
                    code: "missing_url_host",
                    technicalDetail: "URL host was nil for input: \(trimmed)"
                )
            )
        }
        if host.isEmpty {
            return .failure(
                DiagnosticError(
                    summary: "Website address must include a domain name.",
                    code: "missing_url_host",
                    technicalDetail: "URL host was empty for input: \(trimmed)"
                )
            )
        }
        guard let url = components.url else {
            return .failure(
                DiagnosticError(
                    summary: "Website address could not be parsed.",
                    code: "invalid_url",
                    technicalDetail: "URLComponents.url returned nil for input: \(trimmed)"
                )
            )
        }
        return .success(url)
    }
}
