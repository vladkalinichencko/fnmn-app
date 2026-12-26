import Foundation
import struct REEDCore.UserFacingIssue
import Observation

@MainActor
@Observable
public final class ServerCoordinator {
    public private(set) var state = ServerState()
    public private(set) var isInstallingNarration = false
    public private(set) var pairingLink: String?

    @ObservationIgnored private let port: any ServerControlPort
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let noticeDuration: Duration
    @ObservationIgnored private let lifecyclePollInterval: Duration
    @ObservationIgnored private let lifecyclePollAttempts: Int
    @ObservationIgnored private let makeID: @Sendable () -> UUID

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var submitWebsiteTask: Task<Void, Never>?
    @ObservationIgnored private var importFileTask: Task<Void, Never>?
    @ObservationIgnored private var retryJobTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var latestJobRequest: UUID?
    @ObservationIgnored private var noticeDismissTask: Task<Void, Never>?
    @ObservationIgnored private var revealTokenTask: Task<Void, Never>?
    @ObservationIgnored private var rotateTokenTask: Task<Void, Never>?
    @ObservationIgnored private var launchAtLoginTask: Task<Void, Never>?
    @ObservationIgnored private var isPopoverOpen = false

    public init(
        port: any ServerControlPort,
        pollInterval: Duration = .seconds(2),
        noticeDuration: Duration = .seconds(3),
        lifecyclePollInterval: Duration = .milliseconds(250),
        lifecyclePollAttempts: Int = 40,
        makeID: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.port = port
        self.pollInterval = pollInterval
        self.noticeDuration = noticeDuration
        self.lifecyclePollInterval = lifecyclePollInterval
        self.lifecyclePollAttempts = lifecyclePollAttempts
        self.makeID = makeID
    }

    public func bootstrapOnLaunch() {
        refresh()
        refreshLaunchAtLogin()
    }

    public func setPopoverOpen(_ isOpen: Bool) {
        isPopoverOpen = isOpen
        if isOpen {
            refresh()
            refreshLaunchAtLogin()
        } else {
            hideToken()
        }
        syncPollingTask()
    }

    public func refresh() {
        let requestID = makeID()
        apply(.refreshRequested(requestID: requestID))
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.performRefresh(requestID: requestID)
        }
    }

    public func startServer() {
        runLifecycle(.starting)
    }

    public func stopServer() {
        runLifecycle(.stopping)
    }

    public func restartServer() {
        runLifecycle(.restarting)
    }

    public func retryServerAction(_ retryAction: ServerRetryAction) {
        switch retryAction {
        case .refresh:
            refresh()
        case .startServer:
            startServer()
        case .stopServer:
            stopServer()
        case .restartServer:
            restartServer()
        }
    }

    public func updateWebsiteDraft(_ draft: String) {
        apply(.websiteDraftChanged(draft))
    }

    public func updateCollectionDraft(_ collection: String) {
        apply(.collectionDraftChanged(collection))
    }

    public func submitWebsite() {
        let requestID = makeID()
        let folders = ServerSelectors.parsedFolders(from: state.collectionDraft)
        apply(.submitWebsiteRequested(requestID: requestID))
        guard case let .submitting(activeID, urlString) = state.websiteSubmitPhase else {
            return
        }
        guard activeID == requestID else {
            return
        }
        guard let url = URL(string: urlString) else {
            return
        }

        submitWebsiteTask?.cancel()
        submitWebsiteTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let job = try await self.port.submitWebsite(url: url, folders: folders)
                self.apply(.submitWebsiteSucceeded(requestID: requestID, job: job))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not submit website to REED server."
                )
                self.apply(.submitWebsiteFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func retryWebsiteSubmit() {
        if case let .failed(_, url, collection) = state.websiteSubmitPhase {
            apply(.websiteDraftChanged(url))
            apply(.collectionDraftChanged(collection))
        }
        submitWebsite()
    }

    public func importFile(at fileURL: URL) {
        let requestID = makeID()
        apply(.importFileRequested(requestID: requestID, fileURL: fileURL))
        importFileTask?.cancel()
        importFileTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let job = try await self.port.importFile(at: fileURL)
                self.apply(.importFileSucceeded(requestID: requestID, job: job))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not import '\(fileURL.lastPathComponent)'."
                )
                self.apply(.importFileFailed(requestID: requestID, fileURL: fileURL, error: diagnostic))
            }
        }
    }

    public func retryFileImport() {
        guard case let .failed(_, fileURL) = state.fileImportPhase else {
            return
        }
        importFile(at: fileURL)
    }

    public func retryJob(id: String) {
        guard let job = state.jobs.first(where: { $0.id == id }) else {
            return
        }
        guard job.source.canRetry else {
            return
        }
        let requestID = makeID()
        apply(.retryJobRequested(jobID: id, requestID: requestID))
        retryJobTasks[id]?.cancel()
        retryJobTasks[id] = Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                self.retryJobTasks[id] = nil
            }
            do {
                let replacement: ServerJob
                switch job.source {
                case let .website(urlString, folders):
                    switch WebsiteURLValidator.validate(urlString) {
                    case let .success(validURL):
                        replacement = try await self.port.submitWebsite(url: validURL, folders: folders)
                    case let .failure(validationError):
                        self.apply(.retryJobFailed(jobID: id, requestID: requestID, error: validationError))
                        return
                    }
                case let .localFile(fileURL):
                    replacement = try await self.port.importFile(at: fileURL)
                case .remoteFile:
                    return
                case .other:
                    return
                }
                self.apply(
                    .retryJobSucceeded(
                        oldJobID: id,
                        requestID: requestID,
                        replacement: replacement
                    )
                )
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not retry '\(job.title)'."
                )
                self.apply(.retryJobFailed(jobID: id, requestID: requestID, error: diagnostic))
            }
        }
    }

    public func copyServerAddress() {
        guard let address = ServerSelectors.preferredAddress(for: state) else {
            let diagnostic = UserFacingIssue(
                code: "address_unavailable",
                summary: "Server address is not available yet.",
                detail: "No server snapshot has been loaded yet."
            )
            apply(.noticeFailed(error: diagnostic, retryAction: .copyAddress))
            return
        }
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.port.copyToPasteboard(address)
        }
    }

    public func copyToken() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let token = try await self.port.ensureToken()
                await self.port.copyToPasteboard(token)
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not read server token from Keychain."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .copyToken))
            }
        }
    }

    public func revealToken() {
        let requestID = makeID()
        apply(.revealTokenRequested(requestID: requestID))
        guard case let .loadingReveal(activeID) = state.credentialPhase, activeID == requestID else {
            return
        }
        revealTokenTask?.cancel()
        revealTokenTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let token = try await self.port.ensureToken()
                if Task.isCancelled {
                    return
                }
                self.apply(.revealTokenSucceeded(requestID: requestID, token: token))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not read server token from Keychain."
                )
                self.apply(.revealTokenFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func hideToken() {
        revealTokenTask?.cancel()
        revealTokenTask = nil
        apply(.tokenHidden)
    }

    public func toggleTokenVisibility() {
        if state.credentialPhase.isRevealed {
            hideToken()
        } else {
            revealToken()
        }
    }

    public func requestTokenRotation() {
        revealTokenTask?.cancel()
        revealTokenTask = nil
        apply(.tokenRotationRequested)
    }

    public func cancelTokenRotation() {
        apply(.tokenRotationCancelled)
    }

    public func confirmTokenRotation() {
        let requestID = makeID()
        let wasServerRunning: Bool
        switch state.serverPhase {
        case .running:
            wasServerRunning = true
        case let .refreshing(_, previous):
            wasServerRunning = previous?.isLocalHealthy == true
        case .idle, .offline, .changing, .failed:
            wasServerRunning = false
        }
        apply(.tokenRotationConfirmed(requestID: requestID))
        guard case let .rotating(activeID, _) = state.credentialPhase, activeID == requestID else {
            return
        }
        rotateTokenTask?.cancel()
        rotateTokenTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                _ = try await self.port.rotateToken()
                self.pairingLink = nil
                self.apply(.tokenRotationSucceeded(requestID: requestID))
                self.showInfoNotice("Access token rotated. Re-pair connected devices.")
                if wasServerRunning {
                    self.runLifecycle(.restarting)
                } else {
                    self.refresh()
                }
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not rotate server token."
                )
                self.apply(.tokenRotationFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    public func refreshLaunchAtLogin() {
        launchAtLoginTask?.cancel()
        launchAtLoginTask = Task { [weak self] in
            guard let self else {
                return
            }
            let status = await self.port.launchAtLoginStatus()
            if Task.isCancelled {
                return
            }
            self.apply(.launchAtLoginUpdated(status))
        }
    }

    public func setLaunchAtLogin(enabled: Bool) {
        launchAtLoginTask?.cancel()
        launchAtLoginTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let updated = try await self.port.setLaunchAtLogin(enabled: enabled)
                self.apply(.launchAtLoginUpdated(updated))
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not update launch at login."
                )
                self.apply(.launchAtLoginFailed(error: diagnostic))
            }
        }
    }

    public func copyCompanionDiagnostic() {
        Task { [weak self] in
            guard let self else {
                return
            }
            var secrets: [String] = []
            if let pairingLink = self.pairingLink {
                secrets.append(pairingLink)
            }
            if let storedToken = try? await self.port.readToken() {
                secrets.append(storedToken)
            }
            let report = ServerSelectors.diagnosticReport(
                for: self.state,
                redactedSecrets: secrets
            )
            await self.port.copyToPasteboard(report)
        }
    }

    public func copyDiagnostic(_ report: String) {
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.port.copyToPasteboard(report)
        }
    }

    public func openCloudFolder() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.openCloudFolder()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not open REED iCloud folder."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openCloudFolder))
            }
        }
    }

    public func openServerLogs() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.openServerLogs()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not open server logs."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }

    public func retryUtilityAction(_ retryAction: UtilityRetryAction) {
        switch retryAction {
        case .copyAddress:
            copyServerAddress()
        case .copyToken:
            copyToken()
        case .openCloudFolder:
            openCloudFolder()
        case .openServerLogs:
            openServerLogs()
        }
    }

    public func dismissNotice() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        apply(.noticeDismissed(id: nil))
    }

    public func pollActiveJobsOnce() async {
        let requestID = makeID()
        latestJobRequest = requestID
        let previous = state.jobs
        guard let jobs = await port.listDiskJobs(),
              !Task.isCancelled, latestJobRequest == requestID, state.jobs == previous else {
            return
        }
        apply(.diskJobsLoaded(jobs))
    }

    public func cancelJob(id: String) {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await self.port.cancelJob(id: id)
                self.refresh()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not cancel job."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }

    public func clearFailedJobs() {
        let failedIDs = ServerSelectors.failedJobs(in: state).map(\.id)
        guard !failedIDs.isEmpty else {
            return
        }
        apply(.failedJobsCleared)
        Task { [weak self] in
            guard let self else {
                return
            }
            var firstError: UserFacingIssue?
            for id in failedIDs {
                do {
                    try await self.port.cancelJob(id: id)
                } catch {
                    if firstError == nil {
                        firstError = ServerControlError.from(
                            error,
                            fallbackSummary: "Could not clear failed jobs."
                        )
                    }
                }
            }
            if let firstError {
                self.apply(.noticeFailed(error: firstError, retryAction: nil))
            }
            self.refresh()
        }
    }

    public func quitAndStopServer(completion: @escaping @MainActor () -> Void) {
        stopAllTasks()
        Task { [weak self] in
            if let self {
                try? await self.port.stopServer()
            }
            completion()
        }
    }

    public func installNarration() {
        guard !isInstallingNarration else {
            return
        }
        isInstallingNarration = true
        Task { [weak self] in
            guard let self else {
                return
            }
            defer {
                self.isInstallingNarration = false
            }
            do {
                try await self.port.installNarration()
                self.showInfoNotice("Audio narration installed")
                self.refresh()
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not install audio narration."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .openServerLogs))
            }
        }
    }

    public func loadPairingLink() {
        Task { [weak self] in
            guard let self else {
                return
            }
            guard let address = ServerSelectors.preferredAddress(for: self.state),
                  let token = try? await self.port.ensureToken() else {
                self.pairingLink = nil
                return
            }
            var components = URLComponents()
            components.scheme = "reed"
            components.host = "pair"
            components.queryItems = [
                URLQueryItem(name: "server", value: address),
                URLQueryItem(name: "token", value: token)
            ]
            self.pairingLink = components.url?.absoluteString
        }
    }

    public func copyPairingLink() {
        Task { [weak self] in
            guard let self else {
                return
            }
            if let link = self.pairingLink {
                await self.port.copyToPasteboard(link)
            }
        }
    }

    public func stopAllTasks() {
        isPopoverOpen = false
        refreshTask?.cancel()
        refreshTask = nil
        lifecycleTask?.cancel()
        lifecycleTask = nil
        submitWebsiteTask?.cancel()
        submitWebsiteTask = nil
        importFileTask?.cancel()
        importFileTask = nil
        for (_, task) in retryJobTasks {
            task.cancel()
        }
        retryJobTasks.removeAll()
        pollingTask?.cancel()
        pollingTask = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        revealTokenTask?.cancel()
        revealTokenTask = nil
        rotateTokenTask?.cancel()
        rotateTokenTask = nil
        launchAtLoginTask?.cancel()
        launchAtLoginTask = nil
    }

    private func runLifecycle(_ lifecycle: ServerLifecycleAction) {
        let requestID = makeID()
        apply(.lifecycleRequested(lifecycle, requestID: requestID))
        refreshTask?.cancel()
        lifecycleTask?.cancel()
        lifecycleTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let desiredHealthy: Bool
                switch lifecycle {
                case .starting:
                    desiredHealthy = true
                    try await self.port.startServer()
                case .stopping:
                    desiredHealthy = false
                    try await self.port.stopServer()
                case .restarting:
                    desiredHealthy = true
                    try await self.port.restartServer()
                }
                self.apply(.lifecycleStepChanged(.waitingForHealth, requestID: requestID))
                await self.awaitLifecycleHealth(
                    lifecycleRequestID: requestID,
                    desiredHealthy: desiredHealthy
                )
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Server action could not be completed."
                )
                self.apply(.lifecycleFailed(requestID: requestID, error: diagnostic))
            }
        }
    }

    private func awaitLifecycleHealth(
        lifecycleRequestID: UUID,
        desiredHealthy: Bool
    ) async {
        let maxAttempts = max(lifecyclePollAttempts, 1)
        var lastSnapshot: ServerSnapshot?
        for attempt in 0..<maxAttempts {
            if Task.isCancelled {
                return
            }
            do {
                let snapshot = try await port.fetchSnapshot()
                lastSnapshot = snapshot
                if snapshot.isLocalHealthy == desiredHealthy {
                    let nextRefreshID = makeID()
                    apply(.lifecycleSucceeded(requestID: lifecycleRequestID, nextRefreshID: nextRefreshID))
                    apply(.refreshSucceeded(requestID: nextRefreshID, snapshot: snapshot))
                    await pollActiveJobsOnce()
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                if attempt == maxAttempts - 1 {
                    let diagnostic = ServerControlError.from(
                        error,
                        fallbackSummary: "Could not check REED server status."
                    )
                    apply(.lifecycleFailed(requestID: lifecycleRequestID, error: diagnostic))
                    return
                }
            }
            if attempt < maxAttempts - 1 {
                do {
                    try await Task.sleep(for: lifecyclePollInterval)
                } catch {
                    return
                }
            }
        }
        if let lastSnapshot {
            let nextRefreshID = makeID()
            apply(.lifecycleSucceeded(requestID: lifecycleRequestID, nextRefreshID: nextRefreshID))
            apply(.refreshSucceeded(requestID: nextRefreshID, snapshot: lastSnapshot))
            await pollActiveJobsOnce()
        }
    }

    private func performRefresh(requestID: UUID) async {
        let jobsTask = Task { [weak self] in
            guard let self else {
                return
            }
            await self.pollActiveJobsOnce()
        }
        do {
            let snapshot = try await port.fetchSnapshot()
            if Task.isCancelled {
                jobsTask.cancel()
                return
            }
            apply(.refreshSucceeded(requestID: requestID, snapshot: snapshot))
        } catch is CancellationError {
            jobsTask.cancel()
            return
        } catch {
            jobsTask.cancel()
            let diagnostic = ServerControlError.from(
                error,
                fallbackSummary: "Could not check REED server status."
            )
            apply(.refreshFailed(requestID: requestID, error: diagnostic))
            return
        }
        await jobsTask.value
    }

    private func apply(_ action: ServerAction) {
        state = serverReduce(state, action)
        syncPollingTask()
    }

    private func syncPollingTask() {
        let isServerHealthy: Bool
        switch state.serverPhase {
        case .running:
            isServerHealthy = true
        case let .refreshing(_, previous):
            isServerHealthy = previous?.isLocalHealthy == true
        case .idle, .offline, .changing, .failed:
            isServerHealthy = false
        }
        let shouldPoll = (isPopoverOpen && isServerHealthy) || !ServerSelectors.pollingJobIDs(in: state).isEmpty
        if shouldPoll {
            if pollingTask == nil {
                pollingTask = Task { [weak self] in
                    guard let self else {
                        return
                    }
                    while !Task.isCancelled {
                        do {
                            try await Task.sleep(for: self.pollInterval)
                        } catch {
                            return
                        }
                        if Task.isCancelled {
                            return
                        }
                        if !self.isPopoverOpen && ServerSelectors.pollingJobIDs(in: self.state).isEmpty {
                            self.pollingTask = nil
                            return
                        }
                        await self.pollActiveJobsOnce()
                    }
                }
            }
        } else {
            pollingTask?.cancel()
            pollingTask = nil
        }
    }

    private func showInfoNotice(_ message: String) {
        let noticeID = makeID()
        apply(.noticeShown(id: noticeID, message: message))
        noticeDismissTask?.cancel()
        noticeDismissTask = Task { [weak self] in
            guard let self else {
                return
            }
            do {
                try await Task.sleep(for: self.noticeDuration)
            } catch {
                return
            }
            self.apply(.noticeDismissed(id: noticeID))
        }
    }
}
