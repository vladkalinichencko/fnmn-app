import Foundation
import ServiceManagement

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ServerProcessAdapter {
    static func run(
        executable: String,
        arguments: [String],
        stdin: String? = nil
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let inputPipe: Pipe?
        if stdin != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            inputPipe = pipe
        } else {
            inputPipe = nil
        }

        do {
            try process.run()
        } catch {
            throw ServerControlError(
                summary: "Could not run system tool '\(URL(fileURLWithPath: executable).lastPathComponent)'.",
                code: "process_launch_failed",
                technicalDetail: "Launching \(executable) \(arguments.joined(separator: " ")) failed: \(error)"
            )
        }

        if let inputPipe, let stdin {
            let data = Data(stdin.utf8)
            inputPipe.fileHandleForWriting.write(data)
            try? inputPipe.fileHandleForWriting.close()
        }

        async let output = readStream(stdout.fileHandleForReading)
        async let errors = readStream(stderr.fileHandleForReading)
        let streams = await (output, errors)
        process.waitUntilExit()
        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: streams.0,
            stderr: streams.1
        )
    }

    static func launchAtLoginStatus() async -> LaunchAtLoginStatus {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return .unavailable(reason: "Install REED Companion as an app bundle to enable launch at login.")
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .disabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .unavailable(reason: "App registration was not found by macOS.")
        @unknown default:
            return .unknown
        }
    }

    static func setLaunchAtLogin(enabled: Bool) async throws -> LaunchAtLoginStatus {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            throw ServerControlError(
                summary: "Launch at login requires running REED Companion from an app bundle.",
                code: "launch_at_login_unavailable",
                technicalDetail: "Bundle URL \(Bundle.main.bundleURL.path) is not an .app bundle."
            )
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try await SMAppService.mainApp.unregister()
            }
        } catch {
            throw ServerControlError(
                summary: enabled
                    ? "Could not enable launch at login."
                    : "Could not disable launch at login.",
                code: "launch_at_login_failed",
                technicalDetail: "SMAppService.mainApp.\(enabled ? "register" : "unregister") failed: \(error)"
            )
        }
        return await launchAtLoginStatus()
    }

    static func runScript(scriptPath: String, verb: String, failureSummary: String, code: String) async throws {
        let result = try await run(executable: "/bin/zsh", arguments: [scriptPath, verb])
        if result.exitCode != 0 {
            throw ServerControlError(
                summary: failureSummary,
                code: code,
                technicalDetail: ServerProcessDiagnostics.failureDetail(
                    command: "\(scriptPath) \(verb)",
                    result: result
                )
            )
        }
    }

    static func kickstartService(label: String) async throws {
        let uid = getuid()
        let target = "gui/\(uid)/\(label)"
        let result = try await run(executable: "/bin/launchctl", arguments: ["kickstart", "-k", target])
        if result.exitCode != 0 {
            let combined = (result.stderr + "\n" + result.stdout).lowercased()
            let summary: String
            if combined.contains("could not find service") || combined.contains("no such process") {
                summary = "REED server service is not loaded. Use Start Server instead."
            } else {
                summary = "Could not restart the REED server."
            }
            throw ServerControlError(
                summary: summary,
                code: "restart_failed",
                technicalDetail: ServerProcessDiagnostics.failureDetail(
                    command: "launchctl kickstart -k \(target)",
                    result: result
                )
            )
        }
    }

    static func installNarration(pipPath: String) async throws {
        let result = try await run(executable: pipPath, arguments: ["install", "mlx-audio"])
        if result.exitCode != 0 {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            throw ServerControlError(
                summary: "Could not install audio narration backend.",
                code: "narration_install_failed",
                technicalDetail: detail
            )
        }
    }

    static func queryTailscaleStatus(executable: String, socketPath: String) async -> TailscaleStatus {
        do {
            let result = try await run(
                executable: executable,
                arguments: ["--socket=\(socketPath)", "status", "--json"]
            )
            if result.exitCode != 0 {
                return .offline(reason: "Tailscale is offline.")
            }
            return try ServerWireDecoder.decodeTailscaleStatus(from: Data(result.stdout.utf8))
        } catch {
            return .offline(reason: "Could not query Tailscale status.")
        }
    }

    private static func readStream(_ stream: FileHandle) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let data = stream.readDataToEndOfFile()
                continuation.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }
}
