import AppKit
import Foundation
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
            if !trimmed.isEmpty, fileManager.isExecutableFile(atPath: trimmed) {
                return URL(fileURLWithPath: trimmed)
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
    private let config: LiveServerControlConfig
    private let keychain: ServerKeychainStore
    private let http: ServerHTTPTransport

    public init(config: LiveServerControlConfig = LiveServerControlConfig()) {
        self.config = config
        let keychainStore = ServerKeychainStore(
            service: config.keychainService,
            account: config.keychainAccount
        )
        self.keychain = keychainStore
        self.http = ServerHTTPTransport(
            baseURL: config.localBaseURL,
            jobsStateDirectory: config.jobsStateDirectory,
            keychain: keychainStore
        )
    }

    public func fetchSnapshot() async throws -> ServerSnapshot {
        let token = try await ensureToken()
        let disk = queryDiskStatus()
        async let tailscaleTask = queryTailscaleStatus()
        let healthResult = try await http.checkLocalHealth(token: token)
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
            narration = await http.queryNarrationStatus(token: token)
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
                technicalDetail: ServerProcessDiagnostics.failureDetail(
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
                technicalDetail: ServerProcessDiagnostics.failureDetail(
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
                technicalDetail: ServerProcessDiagnostics.failureDetail(
                    command: "launchctl kickstart -k \(target)",
                    result: result
                )
            )
        }
    }

    public func readToken() async throws -> String {
        try await keychain.readToken()
    }

    public func ensureToken() async throws -> String {
        try await keychain.ensureToken()
    }

    public func rotateToken() async throws -> String {
        try await keychain.rotateToken()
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

    public func submitWebsite(url: URL, folders: [String]) async throws -> ServerJob {
        try await http.submitWebsite(url: url, folders: folders)
    }

    public func importFile(at fileURL: URL) async throws -> ServerJob {
        try await http.importFile(at: fileURL)
    }

    public func listDiskJobs() async -> [ServerJob]? {
        if let liveJobs = await http.fetchLiveJobs() {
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

    public func cancelJob(id: String) async throws {
        try await http.cancelJob(id: id)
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
}
