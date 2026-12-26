import Foundation
import REEDCore

public struct ServerControlError: Error, Equatable, Sendable {
    public let diagnostic: UserFacingIssue

    public init(
        summary: String,
        code: String? = nil,
        technicalDetail: String
    ) {
        self.diagnostic = UserFacingIssue(
            code: code ?? "server_error",
            summary: summary,
            detail: technicalDetail
        )
    }

    public static func from(_ error: Error, fallbackSummary: String) -> UserFacingIssue {
        if let controlError = error as? ServerControlError {
            return controlError.diagnostic
        }
        return UserFacingIssue(
            code: "unexpected_error",
            summary: fallbackSummary,
            detail: String(describing: error)
        )
    }
}

public protocol ServerControlPort: Sendable {
    func fetchSnapshot() async throws -> ServerSnapshot
    func startServer() async throws
    func stopServer() async throws
    func restartServer() async throws
    func readToken() async throws -> String
    func ensureToken() async throws -> String
    func rotateToken() async throws -> String
    func submitWebsite(url: URL, folders: [String]) async throws -> ServerJob
    func importFile(at fileURL: URL) async throws -> ServerJob
    func listDiskJobs() async -> [ServerJob]?
    func cancelJob(id: String) async throws
    func installNarration() async throws
    func launchAtLoginStatus() async -> LaunchAtLoginStatus
    func setLaunchAtLogin(enabled: Bool) async throws -> LaunchAtLoginStatus
    func copyToPasteboard(_ text: String) async
    func openCloudFolder() async throws
    func openServerLogs() async throws
}

public enum ServerWireDecoder {
    struct RawTailscaleStatus: Decodable {
        struct SelfNode: Decodable {
            let dnsName: String?
            let online: Bool?

            enum CodingKeys: String, CodingKey {
                case dnsName = "DNSName"
                case online = "Online"
            }
        }

        let backendState: String?
        let selfNode: SelfNode?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState"
            case selfNode = "Self"
        }
    }

    public static func decodeJob(
        from data: Data,
        overrideSource: JobSource? = nil,
        updatedAt: Date = Date()
    ) throws -> ServerJob {
        let raw = try JSONDecoder().decode(REEDCore.ServerJob.self, from: data)
        return mapJob(raw, overrideSource: overrideSource, updatedAt: updatedAt)
    }

    public static func decodeJobs(
        from data: Data,
        updatedAt: Date = Date()
    ) throws -> [ServerJob] {
        let rawJobs = try JSONDecoder().decode([REEDCore.ServerJob].self, from: data)
        return rawJobs.map { raw in
            mapJob(raw, overrideSource: nil, updatedAt: updatedAt)
        }
    }

    private static func mapJob(
        _ raw: REEDCore.ServerJob,
        overrideSource: JobSource?,
        updatedAt: Date
    ) -> ServerJob {
        let source = overrideSource ?? resolveSource(from: raw)
        let phase = resolvePhase(from: raw)
        return ServerJob(
            id: raw.id,
            source: source,
            phase: phase,
            updatedAt: updatedAt
        )
    }

    struct RawHealthStatus: Decodable {
        let status: String
        let modules: [ServerModuleStatus]?
    }

    public static func decodeHealthModules(from data: Data) -> [ServerModuleStatus] {
        guard let decoded = try? JSONDecoder().decode(RawHealthStatus.self, from: data) else {
            return []
        }
        return decoded.modules ?? []
    }

    public static func decodeNarrationStatus(from data: Data) throws -> NarrationBackendStatus {
        let raw = try JSONDecoder().decode(NarrationStatus.self, from: data)
        let model = raw.model ?? ""
        let backend = raw.backend ?? ""
        if raw.available {
            return .ready(model: model, backend: backend)
        }
        let reason = raw.reason ?? "Audio narration backend is not available on this Mac."
        return .unavailable(model: model, backend: backend, reason: reason)
    }

    public static func decodeTailscaleStatus(from data: Data) throws -> TailscaleStatus {
        let raw = try JSONDecoder().decode(RawTailscaleStatus.self, from: data)
        if let dnsName = raw.selfNode?.dnsName {
            let trimmed = dnsName.trimmingCharacters(in: CharacterSet(charactersIn: ". \n\r\t"))
            if !trimmed.isEmpty {
                if raw.backendState == "Running" || raw.selfNode?.online == true {
                    return .connected(address: "https://\(trimmed)")
                }
                let stateName = raw.backendState ?? "Offline"
                return .offline(reason: "Tailscale is \(stateName.lowercased()).")
            }
        }
        let stateName = raw.backendState ?? "not running"
        return .offline(reason: "Tailscale Funnel is \(stateName.lowercased()).")
    }

    private static func resolveSource(from raw: REEDCore.ServerJob) -> JobSource {
        let target = raw.url ?? raw.id
        let kind = raw.kind ?? "import"
        if kind == "import" || kind == "file" {
            if kind == "import", case .success = WebsiteURLValidator.validate(target) {
                return .website(url: target, folders: raw.folders)
            }
            return .remoteFile(fileName: target)
        }
        return .other(kind: kind, target: target)
    }

    private static func resolvePhase(from raw: REEDCore.ServerJob) -> JobPhase {
        let warnings = raw.warningIssues
        switch raw.phase {
        case .queued:
            return .queued
        case .running:
            return .running(stage: raw.stage, done: raw.done, total: raw.total)
        case .done:
            let error = raw.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if error.isEmpty {
                return .succeeded(warnings: warnings)
            }
            fallthrough
        case .failed:
            let summary = raw.error ?? "Server could not complete this import."
            let diagnostic = UserFacingIssue(
                code: raw.errorCode ?? "job_failed",
                summary: summary,
                detail: raw.errorDetail ?? summary
            )
            return .failed(diagnostic, warnings: warnings)
        }
    }
}
