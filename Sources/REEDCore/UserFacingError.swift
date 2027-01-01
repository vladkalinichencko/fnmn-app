import Foundation

public struct UserFacingIssue: Error, Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Severity: String, Codable, Equatable, Hashable, Sendable {
        case warning
        case error
    }

    public enum RetryKind: String, Codable, Equatable, Hashable, Sendable {
        case importJob
        case captions
        case articleLoad
        case videoLoad
        case sync
        case settingsSave
        case narration
    }

    public let code: String
    public let summary: String
    public let detail: String
    public let retryAction: RetryKind?
    public let severity: Severity

    public var id: String {
        "\(severity.rawValue):\(code):\(summary)"
    }

    public init(
        code: String,
        summary: String,
        detail: String,
        retryAction: RetryKind? = nil,
        severity: Severity = .error
    ) {
        self.code = code
        self.summary = summary
        self.detail = detail
        self.retryAction = retryAction
        self.severity = severity
    }

    public var developerReport: String {
        var lines: [String] = []
        lines.append("Severity: \(severity.rawValue)")
        lines.append("Code: \(code)")
        lines.append("Summary: \(summary)")
        if let retryAction {
            lines.append("Retry: \(retryAction.rawValue)")
        }
        if !detail.isEmpty {
            lines.append("Detail: \(detail)")
        }
        return lines.joined(separator: "\n")
    }

    public static func combinedSummary(_ issues: [UserFacingIssue]) -> String {
        Set(issues.map(\.summary)).sorted().joined(separator: " ")
    }

    public static func from(
        code: String?,
        message: String?,
        detail: String? = nil,
        retryAction: RetryKind? = nil,
        severity: Severity = .error
    ) -> UserFacingIssue {
        let normalizedCode = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawMessage = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawDetail = (detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveDetail = rawDetail.isEmpty ? rawMessage : rawDetail

        if let mapped = mappedIssue(
            code: normalizedCode,
            detail: effectiveDetail,
            fallbackRetry: retryAction,
            severity: severity
        ) {
            return mapped
        }

        let summary = conciseSummary(from: rawMessage, severity: severity)
        let finalCode = normalizedCode.isEmpty ? defaultCode(for: retryAction, severity: severity) : normalizedCode
        return UserFacingIssue(
            code: finalCode,
            summary: summary,
            detail: effectiveDetail.isEmpty ? summary : effectiveDetail,
            retryAction: retryAction,
            severity: severity
        )
    }

    public static func from(
        error: any Error,
        retryAction: RetryKind? = nil,
        severity: Severity = .error
    ) -> UserFacingIssue {
        if let urlError = error as? URLError {
            return fromURLError(urlError, retryAction: retryAction, severity: severity)
        }
        if let cloudError = error as? CloudFolderError {
            return UserFacingIssue(
                code: "icloud_not_downloaded",
                summary: "Waiting for iCloud to finish downloading this file.",
                detail: cloudError.localizedDescription,
                retryAction: retryAction ?? .sync,
                severity: severity
            )
        }
        if let libraryError = error as? LibraryError {
            return fromLibraryError(libraryError, retryAction: retryAction, severity: severity)
        }
        let nsError = error as NSError
        let detail = "\(nsError.domain) (\(nsError.code)): \(error.localizedDescription)"
        return from(
            code: nil,
            message: error.localizedDescription,
            detail: detail,
            retryAction: retryAction,
            severity: severity
        )
    }

    private static func fromURLError(
        _ error: URLError,
        retryAction: RetryKind?,
        severity: Severity
    ) -> UserFacingIssue {
        let info = RemoteErrorInfo.classify(urlError: error, serviceName: "Companion")
        return UserFacingIssue(
            code: info.code,
            summary: info.summary,
            detail: info.detail,
            retryAction: retryAction,
            severity: severity
        )
    }

    private static func fromLibraryError(
        _ error: LibraryError,
        retryAction: RetryKind?,
        severity: Severity
    ) -> UserFacingIssue {
        switch error {
        case .cloudFolderMissing:
            return UserFacingIssue(
                code: "folder_missing",
                summary: "The REED library folder is not connected.",
                detail: error.localizedDescription,
                retryAction: retryAction,
                severity: severity
            )
        case .catalogSyncing:
            return UserFacingIssue(
                code: "catalog_syncing",
                summary: "The library catalog is still syncing from iCloud.",
                detail: error.localizedDescription,
                retryAction: retryAction ?? .sync,
                severity: severity
            )
        case .emptyDocument:
            return UserFacingIssue(
                code: "empty_document",
                summary: "No readable text was found on this page.",
                detail: error.localizedDescription,
                retryAction: retryAction,
                severity: severity
            )
        case .unsupportedVersion:
            return UserFacingIssue(
                code: "unsupported_version",
                summary: "This item requires a newer version of REED.",
                detail: error.localizedDescription,
                retryAction: nil,
                severity: severity
            )
        default:
            return UserFacingIssue(
                code: "library_error",
                summary: conciseSummary(from: error.localizedDescription, severity: severity),
                detail: error.localizedDescription,
                retryAction: retryAction,
                severity: severity
            )
        }
    }

    private static func mappedIssue(
        code: String,
        detail: String,
        fallbackRetry: RetryKind?,
        severity: Severity
    ) -> UserFacingIssue? {
        let resolved: (code: String, summary: String, fallbackDetail: String, retry: RetryKind?)
        switch code {
        case "captions_unavailable", "captions_missing", "no_captions", "subtitles_unavailable":
            resolved = (code, "Captions were not available for this video.", "Captions could not be fetched.", fallbackRetry ?? .captions)
        case "captions_rate_limited", "youtube_rate_limited":
            resolved = (code, "YouTube temporarily rate-limited captions.", "Rate limited while fetching captions.", fallbackRetry ?? .captions)
        case "timeout", "job_timeout", "server_timeout":
            resolved = ("timeout", "Companion took too long to respond.", "Timed out waiting for server.", fallbackRetry ?? .importJob)
        case "dns_error", "network_error", "server_unreachable", "site_unavailable":
            resolved = (code, "Could not reach the source or Companion.", "Network connection failed.", fallbackRetry ?? .importJob)
        case "http_403", "forbidden", "paywall", "access_denied":
            resolved = (code, "This page blocked automated access.", "Source returned HTTP 403.", fallbackRetry ?? .importJob)
        case "http_404", "not_found":
            resolved = (code, "This page could not be found.", "Source returned HTTP 404.", fallbackRetry)
        case "http_429", "rate_limited":
            resolved = (code, "Too many requests right now. Try again shortly.", "Source returned HTTP 429.", fallbackRetry ?? .importJob)
        case "browser_error", "render_failed":
            resolved = (code, "The page could not be rendered.", "Browser rendering failed.", fallbackRetry ?? .importJob)
        case "not_configured":
            resolved = (code, "Connect REED Companion in Settings.", "Server connection is not configured.", nil)
        case "unauthorized", "http_401":
            resolved = ("unauthorized", "Companion rejected your access token.", "HTTP 401 Unauthorized.", fallbackRetry)
        case "assets_unavailable":
            resolved = (code, "Some images could not be loaded.", "", fallbackRetry ?? .importJob)
        case "narration_failed":
            resolved = (code, "Audio narration could not be generated.", "", fallbackRetry ?? .narration)
        case "narration_unavailable":
            resolved = (code, "Audio narration is not available on Companion.", "Narration backend is unavailable.", fallbackRetry ?? .narration)
        case "video_embed_failed":
            resolved = (code, "This video could not play here.", "Embedded player failed.", fallbackRetry ?? .videoLoad)
        default:
            return nil
        }
        return UserFacingIssue(
            code: resolved.code,
            summary: resolved.summary,
            detail: detail.isEmpty && !resolved.fallbackDetail.isEmpty ? resolved.fallbackDetail : detail,
            retryAction: resolved.retry,
            severity: severity
        )
    }

    private static func defaultCode(for retryAction: RetryKind?, severity: Severity) -> String {
        if severity == .warning {
            return "warning"
        }
        switch retryAction {
        case .importJob:
            return "import_failed"
        case .captions:
            return "captions_failed"
        case .articleLoad:
            return "article_load_failed"
        case .videoLoad:
            return "video_load_failed"
        case .sync:
            return "sync_failed"
        case .settingsSave:
            return "settings_save_failed"
        case .narration:
            return "narration_failed"
        case nil:
            return "unknown_error"
        }
    }

    private static func conciseSummary(from rawMessage: String, severity: Severity) -> String {
        guard !rawMessage.isEmpty else {
            return severity == .warning ? "Completed with a warning." : "Something went wrong."
        }
        let firstLine = rawMessage
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawMessage
        let lowered = firstLine.lowercased()
        if lowered.contains("traceback") || lowered.contains("exception:") || lowered.contains("stack trace") {
            return severity == .warning ? "Completed with a warning." : "Companion hit an unexpected error."
        }
        if firstLine.count > 120 {
            let cutIndex = firstLine.index(firstLine.startIndex, offsetBy: 119)
            return String(firstLine[..<cutIndex]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return firstLine
    }
}
