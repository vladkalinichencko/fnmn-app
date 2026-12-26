import AppKit
import Foundation
import os
import REEDCore
import ServiceManagement

public struct LiveServerControlConfig: Sendable {
    public let localBaseURL: URL
    public let tailscaleSocketPath: String
    public let keychainService: String
    public let keychainAccount: String
    public let launchdServiceLabel: String
    public let serverScriptURL: URL?
    public let jobsStateDirectory: URL
    public let cloudFolderURL: URL
    public let serverLogURL: URL

    public init(
        localBaseURL: URL = URL(string: "http://127.0.0.1:8765")!,
        tailscaleSocketPath: String = "/private/tmp/reed-tailscaled.sock",
        keychainService: String = "local.reed.mac-service",
        keychainAccount: String = "reed",
        launchdServiceLabel: String = "local.reed.service",
        serverScriptURL: URL? = nil,
        jobsStateDirectory: URL? = nil,
        cloudFolderURL: URL? = nil,
        serverLogURL: URL? = nil
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.localBaseURL = localBaseURL
        self.tailscaleSocketPath = tailscaleSocketPath
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
        self.launchdServiceLabel = launchdServiceLabel
        self.serverScriptURL = serverScriptURL ?? LiveServerControlConfig.locateServerScript(home: home)
        self.jobsStateDirectory = jobsStateDirectory ?? home
            .appendingPathComponent("Library/Application Support/REED/jobs/state", isDirectory: true)
        self.cloudFolderURL = cloudFolderURL ?? DevFolderStorage.defaultMacRootURL(homeDirectory: home)
        self.serverLogURL = serverLogURL ?? home
            .appendingPathComponent("Library/Logs/REED/local.reed.service.log", isDirectory: false)
    }

    private static func locateServerScript(home: URL) -> URL? {
        let fileManager = FileManager.default
        if let infoPath = Bundle.main.object(forInfoDictionaryKey: "REEDServerScriptPath") as? String {
            let trimmed = infoPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if fileManager.isExecutableFile(atPath: trimmed) {
                    return URL(fileURLWithPath: trimmed)
                }
            }
        }
        var searchRoots: [URL] = [
            URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true),
            Bundle.main.bundleURL,
        ]
        if let executableURL = Bundle.main.executableURL {
            searchRoots.append(executableURL.deletingLastPathComponent())
        }
        for start in searchRoots {
            var cursor = start.standardizedFileURL
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent("server/reed-server.sh", isDirectory: false)
                if fileManager.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path {
                    break
                }
                cursor = parent
            }
        }
        let defaultRepoScript = home.appendingPathComponent("VSCodeProjects/REED/server/reed-server.sh", isDirectory: false)
        if fileManager.isExecutableFile(atPath: defaultRepoScript.path) {
            return defaultRepoScript
        }
        return nil
    }
}

public final class LiveServerControlAdapter: ServerControlPort, @unchecked Sendable {
    private static let maxUploadBytes = 500 * 1024 * 1024

    private let config: LiveServerControlConfig
    private let session: URLSession
    private let healthSession: URLSession
    private let cachedToken = OSAllocatedUnfairLock<String?>(initialState: nil)

    public init(config: LiveServerControlConfig = LiveServerControlConfig()) {
        self.config = config
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 15
        sessionConfig.timeoutIntervalForResource = 120
        self.session = URLSession(configuration: sessionConfig)

        let healthConfig = URLSessionConfiguration.ephemeral
        healthConfig.timeoutIntervalForRequest = 2.5
        healthConfig.timeoutIntervalForResource = 5
        self.healthSession = URLSession(configuration: healthConfig)
    }

    public func fetchSnapshot() async throws -> ServerSnapshot {
        let token = try await ensureToken()
        let disk = queryDiskStatus()
        async let tailscaleTask = queryTailscaleStatus()
        let healthResult = try await checkLocalHealth(token: token)
        let tailscale = await tailscaleTask

        if !healthResult.healthy {
            let narrationOffline = NarrationBackendStatus.unavailable(
                model: "",
                backend: "mlx-audio",
                reason: "Start the REED server to check audio narration availability."
            )
            return ServerSnapshot(
                localAddress: config.localBaseURL.absoluteString,
                isLocalHealthy: false,
                tailscale: tailscale,
                narration: narrationOffline,
                modules: [],
                disk: disk,
                checkedAt: Date()
            )
        }

        let narration: NarrationBackendStatus
        if let narrationModule = healthResult.modules.first(where: { $0.id == "narration" }) {
            if narrationModule.available {
                narration = .ready(model: "", backend: "mlx-audio")
            } else {
                narration = .unavailable(
                    model: "",
                    backend: "mlx-audio",
                    reason: narrationModule.reason ?? "mlx-audio is not installed on Mac."
                )
            }
        } else {
            narration = await queryNarrationStatus(token: token)
        }

        return ServerSnapshot(
            localAddress: config.localBaseURL.absoluteString,
            isLocalHealthy: true,
            tailscale: tailscale,
            narration: narration,
            modules: healthResult.modules,
            disk: disk,
            checkedAt: Date()
        )
    }

    public func startServer() async throws {
        let script = try requireServerScript()
        let result = try await runProcess(
            executable: "/bin/zsh",
            arguments: [script.path, "on"]
        )
        if result.exitCode != 0 {
            throw ServerControlError(
                summary: "Could not start the REED server.",
                code: "start_failed",
                technicalDetail: processFailureDetail(
                    command: "\(script.path) on",
                    result: result
                )
            )
        }
    }

    public func stopServer() async throws {
        let script = try requireServerScript()
        let result = try await runProcess(
            executable: "/bin/zsh",
            arguments: [script.path, "off"]
        )
        if result.exitCode != 0 {
            throw ServerControlError(
                summary: "Could not stop the REED server.",
                code: "stop_failed",
                technicalDetail: processFailureDetail(
                    command: "\(script.path) off",
                    result: result
                )
            )
        }
    }

    public func restartServer() async throws {
        let uid = getuid()
        let target = "gui/\(uid)/\(config.launchdServiceLabel)"
        let result = try await runProcess(
            executable: "/bin/launchctl",
            arguments: ["kickstart", "-k", target]
        )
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
                technicalDetail: processFailureDetail(
                    command: "launchctl kickstart -k \(target)",
                    result: result
                )
            )
        }
    }

    public func readToken() async throws -> String {
        if let existing = cachedToken.withLock({ $0 }) {
            return existing
        }
        let result = try await runProcess(
            executable: "/usr/bin/security",
            arguments: [
                "find-generic-password",
                "-s", config.keychainService,
                "-a", config.keychainAccount,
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
                technicalDetail: processFailureDetail(
                    command: "security find-generic-password -s \(config.keychainService) -a \(config.keychainAccount) -w",
                    result: result
                )
            )
        }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            throw ServerControlError(
                summary: "Server token in Keychain is empty.",
                code: "keychain_empty",
                technicalDetail: "Keychain entry \(config.keychainService)/\(config.keychainAccount) returned empty output."
            )
        }
        cachedToken.withLock { $0 = token }
        return token
    }

    public func ensureToken() async throws -> String {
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

    public func rotateToken() async throws -> String {
        let generated = TokenGenerator.generate()
        try await writeToken(generated)
        return generated
    }

    private func writeToken(_ token: String) async throws {
        let service = quoteForSecurityCLI(config.keychainService)
        let account = quoteForSecurityCLI(config.keychainAccount)
        let secret = quoteForSecurityCLI(token)
        let script = "add-generic-password -U -s \(service) -a \(account) -w \(secret)\n"
        let result = try await runProcess(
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
        cachedToken.withLock { $0 = nil }
        let persisted = try await readToken()
        guard persisted == token else {
            throw ServerControlError(
                summary: "Could not verify saved server token in Keychain.",
                code: "keychain_write_failed",
                technicalDetail: "Keychain verification mismatch after writing \(config.keychainService)/\(config.keychainAccount)."
            )
        }
    }

    private func quoteForSecurityCLI(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    public func launchAtLoginStatus() async -> LaunchAtLoginStatus {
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

    public func setLaunchAtLogin(enabled: Bool) async throws -> LaunchAtLoginStatus {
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

    public func submitWebsite(
        url: URL,
        folders: [String]
    ) async throws -> ServerJob {
        let token = try await readToken()
        let endpoint = config.localBaseURL.appendingPathComponent("jobs").appending(queryItems: [URLQueryItem(name: "companion", value: "true")])
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = SubmitWebsitePayload(url: url.absoluteString, folders: folders)
        request.httpBody = try JSONEncoder().encode(body)

        let data = try await performAuthorizedRequest(
            request,
            failureSummary: "Could not submit website to REED server."
        )
        do {
            return try ServerWireDecoder.decodeJob(
                from: data,
                overrideSource: .website(url: url.absoluteString, folders: folders)
            )
        } catch {
            throw ServerControlError(
                summary: "REED server returned an unexpected response.",
                code: "invalid_response",
                technicalDetail: "POST /jobs decode failed: \(error)"
            )
        }
    }

    public func importFile(at fileURL: URL) async throws -> ServerJob {
        let fileSize: Int
        do {
            fileSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        } catch {
            throw ServerControlError(
                summary: "Could not read '\(fileURL.lastPathComponent)'.",
                code: "file_unreadable",
                technicalDetail: "Reading \(fileURL.path) failed: \(error)"
            )
        }
        if fileSize > LiveServerControlAdapter.maxUploadBytes {
            throw ServerControlError(
                summary: "File is larger than the 500 MB upload limit.",
                code: "file_too_large",
                technicalDetail: "\(fileURL.lastPathComponent) is \(fileSize) bytes."
            )
        }

        let token = try await readToken()
        guard var components = URLComponents(
            url: config.localBaseURL.appendingPathComponent("files"),
            resolvingAgainstBaseURL: false
        ) else {
            throw ServerControlError(
                summary: "Could not prepare upload address.",
                code: "invalid_endpoint",
                technicalDetail: "Failed to create URLComponents for /files."
            )
        }
        components.queryItems = [
            URLQueryItem(name: "name", value: fileURL.lastPathComponent),
            URLQueryItem(name: "companion", value: "true")
        ]
        guard let endpoint = components.url else {
            throw ServerControlError(
                summary: "Could not prepare upload address.",
                code: "invalid_endpoint",
                technicalDetail: "URLComponents.url was nil for file \(fileURL.lastPathComponent)."
            )
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let data = try await performAuthorizedRequest(
            request,
            upload: fileURL,
            failureSummary: "Could not upload '\(fileURL.lastPathComponent)' to REED server."
        )
        do {
            return try ServerWireDecoder.decodeJob(
                from: data,
                overrideSource: .localFile(fileURL: fileURL)
            )
        } catch {
            throw ServerControlError(
                summary: "REED server returned an unexpected response.",
                code: "invalid_response",
                technicalDetail: "POST /files decode failed: \(error)"
            )
        }
    }

    public func listDiskJobs() async -> [ServerJob]? {
        if let liveJobs = await fetchLiveJobs() {
            return liveJobs
        }
        let directory = config.jobsStateDirectory
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let jsonFiles = entries.filter { $0.pathExtension == "json" }
        var loaded: [ServerJob] = []
        for file in jsonFiles {
            guard let data = try? Data(contentsOf: file) else {
                return nil
            }
            let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
            let modifiedAt = values?.contentModificationDate ?? Date.distantPast
            guard let job = try? ServerWireDecoder.decodeJob(from: data, updatedAt: modifiedAt) else {
                return nil
            }
            loaded.append(job)
        }
        return loaded
    }

    private func fetchLiveJobs() async -> [ServerJob]? {
        guard let token = try? await readToken() else {
            return nil
        }
        let endpoint = config.localBaseURL.appendingPathComponent("jobs")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let data = try? await performAuthorizedRequest(
            request,
            using: healthSession,
            failureSummary: "Could not list server jobs."
        ) else {
            return nil
        }
        guard let decoded = try? ServerWireDecoder.decodeJobs(from: data, updatedAt: Date()) else {
            return nil
        }
        return decoded.map { job in
            let stateFile = config.jobsStateDirectory.appendingPathComponent("\(job.id).json", isDirectory: false)
            let values = try? stateFile.resourceValues(forKeys: [.contentModificationDateKey])
            if let modifiedAt = values?.contentModificationDate {
                return ServerJob(
                    id: job.id,
                    source: job.source,
                    phase: job.phase,
                    updatedAt: modifiedAt
                )
            }
            return job
        }
    }

    public func cancelJob(id: String) async throws {
        let token = try await readToken()
        let endpoint = config.localBaseURL
            .appendingPathComponent("jobs")
            .appendingPathComponent(id)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await performAuthorizedRequest(
            request,
            failureSummary: "Could not cancel job on REED server."
        )
    }

    public func installNarration() async throws {
        let script = try requireServerScript()
        let repoRoot = script.deletingLastPathComponent().deletingLastPathComponent()
        let pipPath = repoRoot
            .appendingPathComponent(".venv/bin/pip", isDirectory: false)
            .path
        let result = try await runProcess(
            executable: pipPath,
            arguments: ["install", "mlx-audio"]
        )
        if result.exitCode != 0 {
            let detail = result.stderr.isEmpty ? result.stdout : result.stderr
            throw ServerControlError(
                summary: "Could not install audio narration backend.",
                code: "narration_install_failed",
                technicalDetail: detail
            )
        }
    }

    public func copyToPasteboard(_ text: String) async {
        await MainActor.run {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    public func openCloudFolder() async throws {
        let target = config.cloudFolderURL
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw ServerControlError(
                summary: "REED iCloud folder does not exist yet.",
                code: "folder_missing",
                technicalDetail: "Expected folder at \(target.path)"
            )
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(target)
        }
        if !opened {
            throw ServerControlError(
                summary: "Finder could not open the REED iCloud folder.",
                code: "open_failed",
                technicalDetail: "NSWorkspace.open returned false for \(target.path)"
            )
        }
    }

    public func openServerLogs() async throws {
        let fileManager = FileManager.default
        let logFile = config.serverLogURL
        let logsFolder = logFile.deletingLastPathComponent()
        let target: URL
        if fileManager.fileExists(atPath: logFile.path) {
            target = logFile
        } else if fileManager.fileExists(atPath: logsFolder.path) {
            target = logsFolder
        } else {
            throw ServerControlError(
                summary: "Server log file has not been created yet.",
                code: "logs_missing",
                technicalDetail: "Neither \(logFile.path) nor \(logsFolder.path) exists."
            )
        }
        let opened = await MainActor.run {
            NSWorkspace.shared.open(target)
        }
        if !opened {
            throw ServerControlError(
                summary: "macOS could not open the REED server logs.",
                code: "open_failed",
                technicalDetail: "NSWorkspace.open returned false for \(target.path)"
            )
        }
    }

    private func checkLocalHealth(token: String) async throws -> (healthy: Bool, modules: [ServerModuleStatus]) {
        let endpoint = config.localBaseURL.appendingPathComponent("health")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await healthSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw ServerControlError(
                    summary: "Received an invalid response from the local server.",
                    code: "invalid_response",
                    technicalDetail: "GET \(endpoint.absoluteString) did not return an HTTPURLResponse."
                )
            }
            if http.statusCode == 200 {
                return (true, ServerWireDecoder.decodeHealthModules(from: data))
            }
            if http.statusCode == 401 {
                cachedToken.withLock { $0 = nil }
                throw ServerControlError(
                    summary: "Server rejected the Keychain token.",
                    code: "unauthorized",
                    technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
                )
            }
            throw ServerControlError(
                summary: "Local server returned HTTP \(http.statusCode).",
                code: "http_\(http.statusCode)",
                technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
            )
        } catch let error as ServerControlError {
            throw error
        } catch let urlError as URLError {
            if isServerOfflineError(urlError) {
                return (false, [])
            }
            throw ServerControlError(
                summary: "Could not reach the local REED server.",
                code: "network_error",
                technicalDetail: "GET \(endpoint.absoluteString): \(urlError)"
            )
        } catch {
            throw ServerControlError(
                summary: "Could not reach the local REED server.",
                code: "network_error",
                technicalDetail: "GET \(endpoint.absoluteString): \(error)"
            )
        }
    }

    private func queryNarrationStatus(token: String) async -> NarrationBackendStatus {
        let endpoint = config.localBaseURL
            .appendingPathComponent("narration")
            .appendingPathComponent("status")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let data = try await performAuthorizedRequest(
                request,
                failureSummary: "Could not read audio narration status."
            )
            return try ServerWireDecoder.decodeNarrationStatus(from: data)
        } catch {
            let diagnostic = ServerControlError.from(
                error,
                fallbackSummary: "Could not read audio narration status."
            )
            return .unknown(diagnostic)
        }
    }

    private func queryDiskStatus() -> DiskStatus {
        let fileManager = FileManager.default
        var candidate = config.jobsStateDirectory
        while !fileManager.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                return .unavailable(reason: "Could not locate storage volume.")
            }
            candidate = parent
        }
        do {
            let values = try candidate.resourceValues(
                forKeys: [
                    .volumeAvailableCapacityForImportantUsageKey,
                    .volumeAvailableCapacityKey,
                    .volumeTotalCapacityKey,
                ]
            )
            let freeBytes: Int64?
            if let important = values.volumeAvailableCapacityForImportantUsage {
                freeBytes = important
            } else if let standard = values.volumeAvailableCapacity {
                freeBytes = Int64(standard)
            } else {
                freeBytes = nil
            }
            guard let freeBytes else {
                return .unavailable(reason: "Volume did not report available space.")
            }
            let totalBytes = values.volumeTotalCapacity.map { Int64($0) }
            return .available(freeBytes: freeBytes, totalBytes: totalBytes)
        } catch {
            return .unavailable(reason: "Could not read disk capacity.")
        }
    }

    private func queryTailscaleStatus() async -> TailscaleStatus {
        guard let executable = locateTailscaleExecutable() else {
            return .offline(reason: "tailscale CLI is not installed.")
        }
        guard FileManager.default.fileExists(atPath: config.tailscaleSocketPath) else {
            return .offline(reason: "Tailscale daemon socket is not active.")
        }
        do {
            let result = try await runProcess(
                executable: executable,
                arguments: [
                    "--socket=\(config.tailscaleSocketPath)",
                    "status",
                    "--json",
                ]
            )
            if result.exitCode != 0 {
                return .offline(reason: "Tailscale is offline.")
            }
            let data = Data(result.stdout.utf8)
            return try ServerWireDecoder.decodeTailscaleStatus(from: data)
        } catch {
            return .offline(reason: "Could not query Tailscale status.")
        }
    }

    private func locateTailscaleExecutable() -> String? {
        let candidates = [
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
        for candidate in candidates {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func requireServerScript() throws -> URL {
        guard let script = config.serverScriptURL else {
            throw ServerControlError(
                summary: "Could not locate server/reed-server.sh.",
                code: "script_missing",
                technicalDetail: "server/reed-server.sh was not found in Info.plist or repository paths."
            )
        }
        return script
    }

    private func performAuthorizedRequest(
        _ request: URLRequest,
        upload: URL? = nil,
        using activeSession: URLSession? = nil,
        failureSummary: String
    ) async throws -> Data {
        let transport = activeSession ?? session
        do {
            let (data, response) = if let upload {
                try await transport.upload(for: request, fromFile: upload)
            } else {
                try await transport.data(for: request)
            }
            guard let http = response as? HTTPURLResponse else {
                throw ServerControlError(
                    summary: failureSummary,
                    code: "invalid_response",
                    technicalDetail: "Non-HTTP response for \(request.url?.absoluteString ?? "unknown")"
                )
            }
            if (200..<300).contains(http.statusCode) {
                return data
            }
            let summary: String
            let code: String
            switch http.statusCode {
            case 401:
                cachedToken.withLock { $0 = nil }
                summary = "Server rejected the Keychain token."
                code = "unauthorized"
            case 404:
                summary = "Requested server item was not found."
                code = "not_found"
            case 413:
                summary = "File is larger than the server upload limit."
                code = "file_too_large"
            case 503:
                summary = "Server token is not configured on the running daemon."
                code = "service_unavailable"
            default:
                summary = "\(failureSummary) (HTTP \(http.statusCode))"
                code = "http_\(http.statusCode)"
            }
            throw ServerControlError(
                summary: summary,
                code: code,
                technicalDetail: httpDetail(request: request, status: http.statusCode, data: data)
            )
        } catch let error as ServerControlError {
            throw error
        } catch let urlError as URLError {
            let summary = isServerOfflineError(urlError)
                ? "REED server is offline. Start the server first."
                : failureSummary
            throw ServerControlError(
                summary: summary,
                code: isServerOfflineError(urlError) ? "server_offline" : "network_error",
                technicalDetail: "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? ""): \(urlError)"
            )
        } catch {
            throw ServerControlError(
                summary: failureSummary,
                code: "network_error",
                technicalDetail: "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? ""): \(error)"
            )
        }
    }

    private func isServerOfflineError(_ error: URLError) -> Bool {
        switch error.code {
        case .cannotConnectToHost:
            return true
        case .networkConnectionLost:
            return true
        case .notConnectedToInternet:
            return true
        case .timedOut:
            return true
        default:
            return false
        }
    }

    private func httpDetail(
        request: URLRequest,
        status: Int,
        data: Data
    ) -> String {
        let method = request.httpMethod ?? "GET"
        let urlString = request.url?.absoluteString ?? "unknown"
        let bodyText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if bodyText.isEmpty {
            return "\(method) \(urlString) returned HTTP \(status)"
        }
        return "\(method) \(urlString) returned HTTP \(status): \(bodyText)"
    }

    private func processFailureDetail(
        command: String,
        result: ProcessResult
    ) -> String {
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

private struct SubmitWebsitePayload: Encodable {
    let url: String
    let folders: [String]
}
