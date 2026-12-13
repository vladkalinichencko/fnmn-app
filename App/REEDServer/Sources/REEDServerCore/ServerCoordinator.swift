import Foundation
import struct REEDCore.UserFacingIssue
import Observation

@MainActor
@Observable
public final class ServerCoordinator {
    public private(set) var state = ServerState()

    @ObservationIgnored private let port: any ServerControlPort
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let noticeDuration: Duration
    @ObservationIgnored private let makeID: @Sendable () -> UUID

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var submitWebsiteTask: Task<Void, Never>?
    @ObservationIgnored private var importFileTask: Task<Void, Never>?
    @ObservationIgnored private var retryJobTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var deliveries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var noticeDismissTask: Task<Void, Never>?

    public init(
        port: any ServerControlPort,
        pollInterval: Duration = .seconds(2),
        noticeDuration: Duration = .seconds(3),
        makeID: @escaping @Sendable () -> UUID = { UUID() }
    ) {
        self.port = port
        self.pollInterval = pollInterval
        self.noticeDuration = noticeDuration
        self.makeID = makeID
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
        if case let .deliveryFailed(_, warnings) = job.phase {
            apply(.deliveryUpdated(job.withPhase(.delivering(warnings: warnings))))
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
            self.showInfoNotice("Server address copied")
        }
    }

    public func copyToken() {
        Task { [weak self] in
            guard let self else {
                return
            }
            do {
                let token = try await self.port.readToken()
                await self.port.copyToPasteboard(token)
                self.showInfoNotice("Server token copied")
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Could not read server token from Keychain."
                )
                self.apply(.noticeFailed(error: diagnostic, retryAction: .copyToken))
            }
        }
    }

    public func copyDiagnostic(
        _ report: String,
        label: String = "Error details copied"
    ) {
        Task { [weak self] in
            guard let self else {
                return
            }
            await self.port.copyToPasteboard(report)
            self.showInfoNotice(label)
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
        let activeIDs = ServerSelectors.pollingJobIDs(in: state)
        for jobID in activeIDs {
            if Task.isCancelled {
                return
            }
            do {
                let updated = try await port.pollJob(id: jobID)
                apply(.jobPolled(updated))
            } catch is CancellationError {
                return
            } catch {
                let diagnostic = ServerControlError.from(
                    error,
                    fallbackSummary: "Lost contact while checking job status."
                )
                apply(.jobPollFailed(jobID: jobID, error: diagnostic))
            }
        }
    }

    public func stopAllTasks() {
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
        for task in deliveries.values {
            task.cancel()
        }
        deliveries.removeAll()
        pollingTask?.cancel()
        pollingTask = nil
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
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
                switch lifecycle {
                case .starting:
                    try await self.port.startServer()
                case .stopping:
                    try await self.port.stopServer()
                case .restarting:
                    try await self.port.restartServer()
                }
                let nextRefreshID = self.makeID()
                self.apply(.lifecycleSucceeded(requestID: requestID, nextRefreshID: nextRefreshID))
                await self.performRefresh(requestID: nextRefreshID)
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

    private func performRefresh(requestID: UUID) async {
        let diskJobs = await port.listDiskJobs()
        if Task.isCancelled {
            return
        }
        if !diskJobs.isEmpty {
            apply(.diskJobsLoaded(diskJobs))
        }
        do {
            let snapshot = try await port.fetchSnapshot()
            if Task.isCancelled {
                return
            }
            apply(.refreshSucceeded(requestID: requestID, snapshot: snapshot))
            if snapshot.isLocalHealthy {
                await pollActiveJobsOnce()
            }
        } catch is CancellationError {
            return
        } catch {
            let diagnostic = ServerControlError.from(
                error,
                fallbackSummary: "Could not check REED server status."
            )
            apply(.refreshFailed(requestID: requestID, error: diagnostic))
        }
    }

    private func apply(_ action: ServerAction) {
        state = serverReduce(state, action)
        syncPollingTask()
        for job in state.jobs where deliveries[job.id] == nil {
            guard case let .delivering(warnings) = job.phase else {
                continue
            }
            deliveries[job.id] = Task { [weak self, port] in
                defer {
                    self?.deliveries[job.id] = nil
                }
                do {
                    try await port.deliver(job)
                    try Task.checkCancellation()
                    try await port.forget(id: job.id)
                    self?.apply(.deliveryUpdated(job.withPhase(.succeeded(warnings: warnings))))
                } catch {
                    guard !Task.isCancelled else {
                        return
                    }
                    let issue = ServerControlError.from(error, fallbackSummary: "Could not finish saving this import.")
                    self?.apply(.deliveryUpdated(job.withPhase(.deliveryFailed(issue, warnings: warnings))))
                }
            }
        }
    }

    private func syncPollingTask() {
        let hasActivePoll = !ServerSelectors.pollingJobIDs(in: state).isEmpty
        if hasActivePoll {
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
                        if ServerSelectors.pollingJobIDs(in: self.state).isEmpty {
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
