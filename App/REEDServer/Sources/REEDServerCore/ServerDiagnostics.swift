import Foundation
import Security

public enum TokenGenerator {
    public static func generate(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with status \(status)")
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum DiskStatus: Equatable, Sendable {
    case available(freeBytes: Int64, totalBytes: Int64?)
    case unavailable(reason: String)
    case unknown
}

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case unknown
    case disabled
    case enabled
    case requiresApproval
    case unavailable(reason: String)

    public var isEnabled: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .unknown, .disabled, .unavailable:
            return false
        }
    }

    public var isAvailable: Bool {
        if case .unavailable = self {
            return false
        }
        return true
    }

    public var label: String {
        switch self {
        case .unknown:
            return "Checking"
        case .disabled:
            return "Off"
        case .enabled:
            return "On"
        case .requiresApproval:
            return "Needs Approval"
        case .unavailable:
            return "Unavailable"
        }
    }
}

public enum HealthCheckKind: String, CaseIterable, Equatable, Sendable {
    case server
    case network
    case modules
}

public enum HealthCheckState: Equatable, Sendable {
    case checking
    case ok
    case attention
    case offline
}

public struct CompanionHealthCheck: Equatable, Sendable, Identifiable {
    public let kind: HealthCheckKind
    public let title: String
    public let symbolName: String
    public let state: HealthCheckState
    public let value: String
    public let detail: String

    public init(
        kind: HealthCheckKind,
        title: String,
        symbolName: String,
        state: HealthCheckState,
        value: String,
        detail: String
    ) {
        self.kind = kind
        self.title = title
        self.symbolName = symbolName
        self.state = state
        self.value = value
        self.detail = detail
    }

    public var id: HealthCheckKind {
        kind
    }
}

public struct QueueSummary: Equatable, Sendable {
    public let activeCount: Int
    public let queuedCount: Int
    public let failedCount: Int
    public let succeededCount: Int

    public init(
        activeCount: Int,
        queuedCount: Int,
        failedCount: Int,
        succeededCount: Int
    ) {
        self.activeCount = activeCount
        self.queuedCount = queuedCount
        self.failedCount = failedCount
        self.succeededCount = succeededCount
    }
}

public enum CompanionDiagnosticFormatter {
    public static func format(
        serverPhase: ServerPhase,
        checks: [CompanionHealthCheck],
        modules: [ServerModuleStatus] = [],
        launchAtLogin: LaunchAtLoginStatus,
        queue: QueueSummary,
        disk: DiskStatus,
        redactedSecrets: [String] = [],
        generatedAt: Date = Date()
    ) -> String {
        let timestamp = formatTimestamp(generatedAt)
        var lines: [String] = [
            "REED Companion Diagnostic",
            "Generated: \(timestamp)",
            "Launch at login: \(formatLaunchAtLogin(launchAtLogin))",
            "",
            "Checks:",
        ]

        for check in checks {
            lines.append("- \(check.title): \(check.value) (\(check.detail))")
        }

        if !modules.isEmpty {
            lines.append("")
            lines.append("Modules:")
            for module in modules {
                let requirement = module.required ? "required" : "optional"
                if module.available {
                    lines.append("- \(module.name): Ready (\(requirement))")
                } else {
                    let reason = module.reason ?? "Not installed."
                    lines.append("- \(module.name): Missing (\(requirement)) - \(reason)")
                }
            }
        }

        if case let .failed(error, _, _) = serverPhase {
            lines.append("- Last error code: \(error.code)")
            lines.append("- Last error summary: \(error.summary)")
        }

        lines.append("")
        lines.append("Queue:")
        lines.append("- Active: \(queue.activeCount)")
        lines.append("- Queued: \(queue.queuedCount)")
        lines.append("- Failed: \(queue.failedCount)")
        lines.append("- Completed (recent): \(queue.succeededCount)")

        lines.append("")
        lines.append("Disk:")
        for diskLine in formatDisk(disk) {
            lines.append("- \(diskLine)")
        }

        let report = lines.joined(separator: "\n")
        return redact(report, secrets: redactedSecrets)
    }

    public static func redact(
        _ input: String,
        secrets: [String]
    ) -> String {
        var output = input

        let uniqueSecrets = Set(
            secrets
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        let orderedSecrets = uniqueSecrets.sorted { lhs, rhs in
            lhs.count > rhs.count
        }
        for secret in orderedSecrets {
            output = output.replacingOccurrences(of: secret, with: "[REDACTED]")
        }

        output = replacingMatches(
            in: output,
            pattern: "(?i)bearer\\s+[^\\s,;\"'\\)]+",
            replacement: "Bearer [REDACTED]"
        )
        output = replacingMatches(
            in: output,
            pattern: "(?i)(authorization\\s*[:=]\\s*)[^\\n]+",
            replacement: "$1[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            pattern: "(?i)([?&]token=)[^&\\s\"'\\)]+",
            replacement: "$1[REDACTED]"
        )
        output = replacingMatches(
            in: output,
            pattern: "(?i)\\btoken\\s*[:=]\\s*[^\\s,;\"'\\)]+",
            replacement: "token=[REDACTED]"
        )
        return output
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func formatLaunchAtLogin(_ status: LaunchAtLoginStatus) -> String {
        switch status {
        case let .unavailable(reason):
            return "\(status.label) (\(reason))"
        case .unknown, .disabled, .enabled, .requiresApproval:
            return status.label
        }
    }

    private static func formatDisk(_ status: DiskStatus) -> [String] {
        switch status {
        case let .available(freeBytes, totalBytes):
            let freeText = formatByteCount(freeBytes)
            if let totalBytes {
                let totalText = formatByteCount(totalBytes)
                return [
                    "Status: Available",
                    "Free: \(freeText) of \(totalText)",
                ]
            }
            return [
                "Status: Available",
                "Free: \(freeText)",
            ]
        case let .unavailable(reason):
            return [
                "Status: Unavailable (\(reason))",
            ]
        case .unknown:
            return [
                "Status: Unknown (Not checked yet)",
            ]
        }
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter.string(fromByteCount: max(bytes, 0))
    }

    private static func replacingMatches(
        in input: String,
        pattern: String,
        replacement: String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(
            in: input,
            range: range,
            withTemplate: replacement
        )
    }
}
