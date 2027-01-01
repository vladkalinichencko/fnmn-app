import Foundation
import os

final class ServerKeychainStore: @unchecked Sendable {
    private let service: String
    private let account: String
    private let cachedToken = OSAllocatedUnfairLock<String?>(initialState: nil)

    init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    func invalidateCache() {
        cachedToken.withLock { $0 = nil }
    }

    func readToken() async throws -> String {
        if let existing = cachedToken.withLock({ $0 }) {
            return existing
        }
        let result = try await ServerProcessAdapter.run(
            executable: "/usr/bin/security",
            arguments: [
                "find-generic-password",
                "-s", service,
                "-a", account,
                "-w",
            ]
        )
        if result.exitCode != 0 {
            let lowerStderr = result.stderr.lowercased()
            let isMissing = result.exitCode == 44 || lowerStderr.contains("could not be found")
            throw ServerControlError(
                summary: isMissing
                    ? "Server token was not found in Keychain."
                    : "Could not read server token from Keychain.",
                code: isMissing ? "keychain_missing" : "keychain_error",
                technicalDetail: ServerProcessDiagnostics.failureDetail(
                    command: "security find-generic-password -s \(service) -a \(account) -w",
                    result: result
                )
            )
        }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            throw ServerControlError(
                summary: "Server token in Keychain is empty.",
                code: "keychain_empty",
                technicalDetail: "Keychain entry \(service)/\(account) returned empty output."
            )
        }
        cachedToken.withLock { $0 = token }
        return token
    }

    func ensureToken() async throws -> String {
        do {
            return try await readToken()
        } catch let error as ServerControlError {
            guard error.diagnostic.code == "keychain_missing" else {
                throw error
            }
            let generated = TokenGenerator.generate()
            try await writeToken(generated)
            return generated
        }
    }

    func rotateToken() async throws -> String {
        let generated = TokenGenerator.generate()
        try await writeToken(generated)
        return generated
    }

    private func writeToken(_ token: String) async throws {
        let quotedService = quoteForSecurityCLI(service)
        let quotedAccount = quoteForSecurityCLI(account)
        let quotedSecret = quoteForSecurityCLI(token)
        let script = "add-generic-password -U -s \(quotedService) -a \(quotedAccount) -w \(quotedSecret)\n"
        let result = try await ServerProcessAdapter.run(
            executable: "/usr/bin/security",
            arguments: ["-i"],
            stdin: script
        )
        let stderrText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.exitCode != 0 || !stderrText.isEmpty {
            throw ServerControlError(
                summary: "Could not save server token to Keychain.",
                code: "keychain_write_failed",
                technicalDetail: "security -i add-generic-password failed with exit code \(result.exitCode)."
            )
        }
        invalidateCache()
        let persisted = try await readToken()
        guard persisted == token else {
            throw ServerControlError(
                summary: "Could not verify saved server token in Keychain.",
                code: "keychain_write_failed",
                technicalDetail: "Keychain verification mismatch after writing \(service)/\(account)."
            )
        }
    }

    private func quoteForSecurityCLI(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}

enum ServerProcessDiagnostics {
    static func failureDetail(command: String, result: ProcessResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [
            "Command: \(command)",
            "Exit code: \(result.exitCode)",
        ]
        if !stderr.isEmpty {
            parts.append("stderr: \(stderr)")
        }
        if !stdout.isEmpty {
            parts.append("stdout: \(stdout)")
        }
        return parts.joined(separator: " | ")
    }
}
