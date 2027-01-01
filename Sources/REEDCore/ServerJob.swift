import Foundation

public struct ImportStep: Equatable, Sendable {
    public let text: String
    public let fraction: Double?
    public let symbol: String

    public init(text: String, fraction: Double?, symbol: String) {
        self.text = text
        self.fraction = fraction
        self.symbol = symbol
    }
}

public struct ServerWarning: Decodable, Equatable, Sendable {
    public let userFacingIssue: UserFacingIssue

    enum CodingKeys: String, CodingKey {
        case code
        case summary
        case message
        case detail
        case retryAction = "retry_action"
    }

    public init(code: String? = nil, message: String, detail: String? = nil) {
        userFacingIssue = UserFacingIssue.from(
            code: code,
            message: message,
            detail: detail,
            severity: .warning
        )
    }

    public init(from decoder: Decoder) throws {
        if let plain = try? decoder.singleValueContainer().decode(String.self) {
            userFacingIssue = UserFacingIssue.from(code: nil, message: plain, severity: .warning)
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        let code = try container.decodeIfPresent(String.self, forKey: .code)
        let summary = try container.decodeIfPresent(String.self, forKey: .summary)
        let message = try container.decodeIfPresent(String.self, forKey: .message)
        let detail = try container.decodeIfPresent(String.self, forKey: .detail)
        let retry: UserFacingIssue.RetryKind? = switch try container.decodeIfPresent(String.self, forKey: .retryAction) {
        case "retry_captions":
            .captions
        case "retry_import":
            .importJob
        case "retry_narration":
            .narration
        default:
            nil
        }
        let issue = UserFacingIssue.from(
            code: code,
            message: summary ?? message,
            detail: detail,
            retryAction: retry,
            severity: .warning
        )
        if let summary, !summary.isEmpty {
            userFacingIssue = UserFacingIssue(
                code: issue.code,
                summary: summary,
                detail: issue.detail,
                retryAction: issue.retryAction,
                severity: .warning
            )
        } else {
            userFacingIssue = issue
        }
    }
}

public struct ServerJob: Decodable, Equatable, Sendable {
    public enum Phase: String, Decodable, Sendable {
        case queued
        case running
        case done
        case failed
    }

    public let id: String
    public let kind: String?
    public let url: String?
    public let folders: [String]
    public let companion: Bool
    public let digest: String?
    public let phase: Phase
    public let stage: String?
    public let done: Int?
    public let total: Int?
    public let error: String?
    public let errorCode: String?
    public let errorDetail: String?
    public let warnings: [ServerWarning]

    enum CodingKeys: String, CodingKey {
        case id
        case jobID = "job_id"
        case kind
        case url
        case folders
        case companion
        case digest
        case phase
        case stage
        case done
        case total
        case error
        case errorCode = "error_code"
        case errorDetail = "error_detail"
        case warnings
    }

    public init(
        id: String,
        phase: Phase,
        stage: String?,
        done: Int?,
        total: Int?,
        error: String?,
        errorCode: String? = nil,
        errorDetail: String? = nil,
        warnings: [ServerWarning] = [],
        kind: String? = nil,
        url: String? = nil,
        folders: [String] = [],
        companion: Bool = false,
        digest: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.url = url
        self.folders = folders
        self.companion = companion
        self.digest = digest
        self.phase = phase
        self.stage = stage
        self.done = done
        self.total = total
        self.error = error
        self.errorCode = errorCode
        self.errorDetail = errorDetail
        self.warnings = warnings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let decodedID = try container.decodeIfPresent(String.self, forKey: .id) {
            id = decodedID
        } else {
            id = try container.decode(String.self, forKey: .jobID)
        }
        kind = try container.decodeIfPresent(String.self, forKey: .kind)
        url = try container.decodeIfPresent(String.self, forKey: .url)
        folders = try container.decodeIfPresent([String].self, forKey: .folders) ?? []
        companion = try container.decodeIfPresent(Bool.self, forKey: .companion) ?? false
        digest = try container.decodeIfPresent(String.self, forKey: .digest)
        phase = try container.decodeIfPresent(Phase.self, forKey: .phase) ?? .queued
        stage = try container.decodeIfPresent(String.self, forKey: .stage)
        done = try container.decodeIfPresent(Int.self, forKey: .done)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        errorCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
        errorDetail = try container.decodeIfPresent(String.self, forKey: .errorDetail)
        warnings = try container.decodeIfPresent([ServerWarning].self, forKey: .warnings) ?? []
    }

    public var isWaiting: Bool {
        phase == .queued || phase == .running
    }

    public var warningIssues: [UserFacingIssue] {
        warnings.map(\.userFacingIssue)
    }

    public func failureIssue(retryAction: UserFacingIssue.RetryKind = .importJob) -> UserFacingIssue {
        UserFacingIssue.from(
            code: errorCode,
            message: error ?? "The server could not prepare this item.",
            detail: errorDetail ?? error,
            retryAction: retryAction,
            severity: .error
        )
    }
}

public struct ServerJobStageDisplay: Equatable, Sendable {
    public let text: String
    public let symbol: String
    public let fraction: Double?

    public init(text: String, symbol: String, fraction: Double? = nil) {
        self.text = text
        self.symbol = symbol
        self.fraction = fraction
    }

    public static func describe(
        isQueued: Bool,
        stage: String?,
        done: Int?,
        total: Int?
    ) -> ServerJobStageDisplay {
        let progressFraction = total.flatMap { totalCount in
            done.map { completedCount in
                totalCount > 0 ? Double(completedCount) / Double(totalCount) : 0
            }
        }
        let progressSuffix = total.map { totalCount in
            " \(done ?? 0) of \(totalCount)"
        } ?? ""

        let stageKey = isQueued ? "queued" : (stage ?? "")
        let text: String
        let symbol: String
        switch stageKey {
        case "queued":
            text = "Waiting for the server"
            symbol = "clock"
        case "fetchingPage":
            text = "Fetching the page"
            symbol = "globe"
        case "fetchingAssets":
            text = "Downloading files" + progressSuffix
            symbol = "arrow.down.circle"
        case "waitingForOCR":
            text = "Waiting for another PDF to finish"
            symbol = "clock"
        case "ocr":
            text = "Reading page" + progressSuffix
            symbol = "doc.text.viewfinder"
        case "assembly":
            text = "Joining OCR with the PDF text"
            symbol = "doc.on.doc"
        case "footnotes":
            text = "Re-reading footnotes" + progressSuffix
            symbol = "doc.text.viewfinder"
        case "formulas":
            text = "Re-reading formulas" + progressSuffix
            symbol = "function"
        case "export":
            text = "Checking the result"
            symbol = "checkmark.seal"
        case "downloadingVideo":
            let megabyteSuffix = total.map { totalMegabytes in
                " \(done ?? 0) of \(totalMegabytes) MB"
            } ?? ""
            text = "Downloading the video" + megabyteSuffix
            symbol = "arrow.down.circle"
        case "captions":
            text = "Fetching captions"
            symbol = "captions.bubble"
        case "narration", "narrating":
            text = "Generating narration" + progressSuffix
            symbol = "waveform"
        case "":
            text = "Working"
            symbol = "gearshape"
        case let customStage:
            text = customStage
            symbol = "gearshape"
        }
        return ServerJobStageDisplay(text: text, symbol: symbol, fraction: progressFraction)
    }
}
