import CorePrimitives
import Foundation
import struct REEDCore.UserFacingIssue
import Observation

@MainActor
@Observable
public final class ServerCoordinator {
    public private(set) var state = ServerState()
    public internal(set) var isInstallingNarration = false
    public internal(set) var pairingLink: String?

    @ObservationIgnored let port: any ServerControlPort
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let noticeDuration: Duration
    @ObservationIgnored private let lifecyclePollInterval: Duration
    @ObservationIgnored private let lifecyclePollAttempts: Int
    @ObservationIgnored let makeID: @Sendable () -> UUID

    @ObservationIgnored private let refreshTask = LatestTask()
    @ObservationIgnored private let lifecycleTask = LatestTask()
    @ObservationIgnored let submitWebsiteTask = LatestTask()
    @ObservationIgnored let importFileTask = LatestTask()
    @ObservationIgnored var retryJobTasks: [String: LatestTask] = [:]
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored var latestJobRequest: UUID?
    @ObservationIgnored let noticeDismissTask = LatestTask()
    @ObservationIgnored let revealTokenTask = LatestTask()
    @ObservationIgnored let rotateTokenTask = LatestTask()
    @ObservationIgnored let launchAtLoginTask = LatestTask()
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
        refreshTask.replace { [weak self] in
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

    public func stopAllTasks() {
        isPopoverOpen = false
        refreshTask.cancel()
        lifecycleTask.cancel()
        submitWebsiteTask.cancel()
        importFileTask.cancel()
        for (_, task) in retryJobTasks {
            task.cancel()
        }
        retryJobTasks.removeAll()
        pollingTask?.cancel()
        pollingTask = nil
        noticeDismissTask.cancel()
        revealTokenTask.cancel()
        rotateTokenTask.cancel()
        launchAtLoginTask.cancel()
    }

    func runLifecycle(_ lifecycle: ServerLifecycleAction) {
        let requestID = makeID()
        apply(.lifecycleRequested(lifecycle, requestID: requestID))
        refreshTask.cancel()
        lifecycleTask.replace { [weak self] in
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

    func apply(_ action: ServerAction) {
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
        guard shouldPoll else {
            pollingTask?.cancel()
            pollingTask = nil
            return
        }
        guard pollingTask == nil else {
            return
        }
        pollingTask = Task { [weak self] in
            await self?.runPollingLoop()
        }
    }

    private func runPollingLoop() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                return
            }
            if Task.isCancelled {
                return
            }
            if !isPopoverOpen && ServerSelectors.pollingJobIDs(in: state).isEmpty {
                pollingTask = nil
                return
            }
            await pollActiveJobsOnce()
        }
    }

    func showInfoNotice(_ message: String) {
        let noticeID = makeID()
        apply(.noticeShown(id: noticeID, message: message))
        noticeDismissTask.schedule(after: noticeDuration) { [weak self] in
            self?.apply(.noticeDismissed(id: noticeID))
        }
    }
}
