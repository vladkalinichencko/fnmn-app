import Foundation
import REEDServerCore

actor FakeServerControlPort: ServerControlPort {
    var snapshotHandler: @Sendable () async throws -> ServerSnapshot
    var startHandler: @Sendable () async throws -> Void
    var stopHandler: @Sendable () async throws -> Void
    var restartHandler: @Sendable () async throws -> Void
    var tokenHandler: @Sendable () async throws -> String
    var submitWebsiteHandler: @Sendable (URL, [String]) async throws -> ServerJob
    var importFileHandler: @Sendable (URL) async throws -> ServerJob
    var pollJobHandler: @Sendable (String) async throws -> ServerJob
    var deliveryHandler: @Sendable () async throws -> Void = {
    }
    var diskJobsHandler: @Sendable () async -> [ServerJob]
    var openCloudFolderHandler: @Sendable () async throws -> Void
    var openServerLogsHandler: @Sendable () async throws -> Void

    private(set) var copiedStrings: [String] = []
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var restartCalls = 0
    private(set) var submittedWebsites: [(url: URL, folders: [String])] = []
    private(set) var importedFiles: [URL] = []
    private(set) var polledJobIDs: [String] = []
    private(set) var deliveries: [ServerJob] = []
    private(set) var forgottenIDs: [String] = []
    private(set) var openCloudFolderCalls = 0
    private(set) var openServerLogsCalls = 0

    init(
        snapshot: ServerSnapshot = ServerSnapshot(
            isLocalHealthy: true,
            tailscale: .connected(address: "https://mac.tailnet.ts.net"),
            narration: .ready(
                model: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
                backend: "mlx-audio"
            )
        )
    ) {
        self.snapshotHandler = {
            snapshot
        }
        self.startHandler = {}
        self.stopHandler = {}
        self.restartHandler = {}
        self.tokenHandler = {
            "secret-reed-token"
        }
        self.submitWebsiteHandler = { url, folders in
            ServerJob(
                id: "job-url-1",
                source: .website(url: url.absoluteString, folders: folders),
                phase: .queued
            )
        }
        self.importFileHandler = { fileURL in
            ServerJob(
                id: "job-file-1",
                source: .localFile(fileURL: fileURL),
                phase: .queued
            )
        }
        self.pollJobHandler = { id in
            ServerJob(
                id: id,
                source: .website(url: "https://example.com", folders: []),
                phase: .succeeded(warnings: [])
            )
        }
        self.diskJobsHandler = {
            []
        }
        self.openCloudFolderHandler = {}
        self.openServerLogsHandler = {}
    }

    func setSnapshotHandler(_ handler: @escaping @Sendable () async throws -> ServerSnapshot) {
        snapshotHandler = handler
    }

    func setStartHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        startHandler = handler
    }

    func setStopHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        stopHandler = handler
    }

    func setRestartHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        restartHandler = handler
    }

    func setTokenHandler(_ handler: @escaping @Sendable () async throws -> String) {
        tokenHandler = handler
    }

    func setSubmitWebsiteHandler(_ handler: @escaping @Sendable (URL, [String]) async throws -> ServerJob) {
        submitWebsiteHandler = handler
    }

    func setImportFileHandler(_ handler: @escaping @Sendable (URL) async throws -> ServerJob) {
        importFileHandler = handler
    }

    func setPollJobHandler(_ handler: @escaping @Sendable (String) async throws -> ServerJob) {
        pollJobHandler = handler
    }

    func setDiskJobsHandler(_ handler: @escaping @Sendable () async -> [ServerJob]) {
        diskJobsHandler = handler
    }

    func setDeliveryHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        deliveryHandler = handler
    }

    func setOpenCloudFolderHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        openCloudFolderHandler = handler
    }

    func setOpenServerLogsHandler(_ handler: @escaping @Sendable () async throws -> Void) {
        openServerLogsHandler = handler
    }

    func fetchSnapshot() async throws -> ServerSnapshot {
        try await snapshotHandler()
    }

    func startServer() async throws {
        startCalls += 1
        try await startHandler()
    }

    func stopServer() async throws {
        stopCalls += 1
        try await stopHandler()
    }

    func restartServer() async throws {
        restartCalls += 1
        try await restartHandler()
    }

    func readToken() async throws -> String {
        try await tokenHandler()
    }

    func submitWebsite(
        url: URL,
        folders: [String]
    ) async throws -> ServerJob {
        submittedWebsites.append((url: url, folders: folders))
        return try await submitWebsiteHandler(url, folders)
    }

    func importFile(at fileURL: URL) async throws -> ServerJob {
        importedFiles.append(fileURL)
        return try await importFileHandler(fileURL)
    }

    func pollJob(id: String) async throws -> ServerJob {
        polledJobIDs.append(id)
        return try await pollJobHandler(id)
    }

    func listDiskJobs() async -> [ServerJob] {
        await diskJobsHandler()
    }

    func deliver(_ job: ServerJob) async throws {
        deliveries.append(job)
        try await deliveryHandler()
    }

    func forget(id: String) async throws {
        forgottenIDs.append(id)
    }

    func copyToPasteboard(_ text: String) async {
        copiedStrings.append(text)
    }

    func openCloudFolder() async throws {
        openCloudFolderCalls += 1
        try await openCloudFolderHandler()
    }

    func openServerLogs() async throws {
        openServerLogsCalls += 1
        try await openServerLogsHandler()
    }
}

actor AsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        if isOpen {
            return
        }
        await withCheckedContinuation { cont in
            continuation = cont
        }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
