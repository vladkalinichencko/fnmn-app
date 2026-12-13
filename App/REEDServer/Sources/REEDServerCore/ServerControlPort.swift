import Foundation

public struct ServerControlError: Error, Equatable, Sendable {
    public let diagnostic: DiagnosticError

    public init(
        summary: String,
        code: String? = nil,
        technicalDetail: String
    ) {
        self.diagnostic = DiagnosticError(
            summary: summary,
            code: code,
            technicalDetail: technicalDetail
        )
    }

    public init(diagnostic: DiagnosticError) {
        self.diagnostic = diagnostic
    }

    public static func from(_ error: Error, fallbackSummary: String) -> DiagnosticError {
        if let controlError = error as? ServerControlError {
            return controlError.diagnostic
        }
        return DiagnosticError(
            summary: fallbackSummary,
            code: "unexpected_error",
            technicalDetail: String(describing: error)
        )
    }
}

public protocol ServerControlPort: Sendable {
    func fetchSnapshot() async throws -> ServerSnapshot
    func startServer() async throws
    func stopServer() async throws
    func restartServer() async throws
    func readToken() async throws -> String
    func submitWebsite(url: URL, folders: [String]) async throws -> ServerJob
    func importFile(at fileURL: URL) async throws -> ServerJob
    func pollJob(id: String) async throws -> ServerJob
    func listDiskJobs() async -> [ServerJob]
    func copyToPasteboard(_ text: String) async
    func openCloudFolder() async throws
    func openServerLogs() async throws
}

public enum ServerWireDecoder {
    struct RawWarning: Decodable {
        let code: String?
        let summary: String?
        let message: String?
        let detail: String?

        enum CodingKeys: String, CodingKey {
            case code
            case summary
            case message
            case detail
        }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer() {
                if let plain = try? single.decode(String.self) {
                    self.code = nil
                    self.summary = plain
                    self.message = nil
                    self.detail = nil
                    return
                }
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.code = try container.decodeIfPresent(String.self, forKey: .code)
            self.summary = try container.decodeIfPresent(String.self, forKey: .summary)
            self.message = try container.decodeIfPresent(String.self, forKey: .message)
            self.detail = try container.decodeIfPresent(String.self, forKey: .detail)
        }

        func toDomain() -> JobWarning {
            let text = summary ?? message ?? "Completed with a warning"
            return JobWarning(
                code: code,
                summary: text,
                detail: detail ?? ""
            )
        }
    }

    struct RawJob: Decodable {
        let id: String
        let url: String?
        let folders: [String]?
        let kind: String?
        let phase: String
        let stage: String?
        let done: Int?
        let total: Int?
        let error: String?
        let errorCode: String?
        let errorDetail: String?
        let warnings: [RawWarning]?

        enum CodingKeys: String, CodingKey {
            case id
            case jobID = "job_id"
            case url
            case folders
            case kind
            case phase
            case stage
            case done
            case total
            case error
            case errorCode = "error_code"
            case errorDetail = "error_detail"
            case warnings
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let decodedID = try container.decodeIfPresent(String.self, forKey: .id) {
                self.id = decodedID
            } else {
                self.id = try container.decode(String.self, forKey: .jobID)
            }
            self.url = try container.decodeIfPresent(String.self, forKey: .url)
            self.folders = try container.decodeIfPresent([String].self, forKey: .folders)
            self.kind = try container.decodeIfPresent(String.self, forKey: .kind)
            self.phase = try container.decode(String.self, forKey: .phase)
            self.stage = try container.decodeIfPresent(String.self, forKey: .stage)
            self.done = try container.decodeIfPresent(Int.self, forKey: .done)
            self.total = try container.decodeIfPresent(Int.self, forKey: .total)
            self.error = try container.decodeIfPresent(String.self, forKey: .error)
            self.errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
            self.errorDetail = try container.decodeIfPresent(String.self, forKey: .errorDetail)
            self.warnings = try container.decodeIfPresent([RawWarning].self, forKey: .warnings)
        }
    }

    struct RawNarrationStatus: Decodable {
        let available: Bool
        let model: String
        let backend: String
        let reason: String?
    }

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
        let raw = try JSONDecoder().decode(RawJob.self, from: data)
        let source = overrideSource ?? resolveSource(from: raw)
        let warnings = (raw.warnings ?? []).map { $0.toDomain() }
        let phase = resolvePhase(from: raw, warnings: warnings)
        return ServerJob(
            id: raw.id,
            source: source,
            phase: phase,
            updatedAt: updatedAt
        )
    }

    public static func decodeNarrationStatus(from data: Data) throws -> NarrationBackendStatus {
        let raw = try JSONDecoder().decode(RawNarrationStatus.self, from: data)
        if raw.available {
            return .ready(model: raw.model, backend: raw.backend)
        }
        let reason = raw.reason ?? "Audio narration backend is not available on this Mac."
        return .unavailable(model: raw.model, backend: raw.backend, reason: reason)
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

    private static func resolveSource(from raw: RawJob) -> JobSource {
        let target = raw.url ?? raw.id
        let kind = raw.kind ?? "import"
        if kind == "file" {
            return .remoteFile(fileName: target)
        }
        if kind == "import" || kind == "captions" || kind == "videoFile" {
            if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
                return .website(url: target, folders: raw.folders ?? [])
            }
            return .remoteFile(fileName: target)
        }
        return .other(kind: kind, target: target)
    }

    private static func resolvePhase(
        from raw: RawJob,
        warnings: [JobWarning]
    ) -> JobPhase {
        let trimmedError = raw.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch raw.phase {
        case "queued":
            return .queued
        case "running":
            return .running(stage: raw.stage, done: raw.done, total: raw.total)
        case "done":
            if !trimmedError.isEmpty {
                let diagnostic = DiagnosticError(
                    summary: trimmedError,
                    code: raw.errorCode,
                    technicalDetail: raw.errorDetail ?? trimmedError
                )
                return .failed(diagnostic, warnings: warnings)
            }
            return .succeeded(warnings: warnings)
        case "failed":
            let summary = trimmedError.isEmpty ? "Server could not complete this import." : trimmedError
            let diagnostic = DiagnosticError(
                summary: summary,
                code: raw.errorCode ?? "job_failed",
                technicalDetail: raw.errorDetail ?? summary
            )
            return .failed(diagnostic, warnings: warnings)
        default:
            return .running(stage: raw.stage, done: raw.done, total: raw.total)
        }
    }
}
