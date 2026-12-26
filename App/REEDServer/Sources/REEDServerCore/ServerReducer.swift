import Foundation

public func serverReduce(
    _ state: ServerState,
    _ action: ServerAction
) -> ServerState {
    var next = state

    switch action {
    case let .refreshRequested(requestID):
        next.serverPhase = .refreshing(
            requestID: requestID,
            previous: state.serverPhase.snapshot
        )

    case let .refreshSucceeded(requestID, snapshot):
        guard case let .refreshing(activeID, _) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        if snapshot.isLocalHealthy {
            next.serverPhase = .running(snapshot)
        } else {
            next.serverPhase = .offline(snapshot)
        }

    case let .refreshFailed(requestID, error):
        guard case let .refreshing(activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .failed(
            error,
            retryAction: .refresh,
            previous: previous
        )

    case let .lifecycleRequested(lifecycle, requestID):
        next.serverPhase = .changing(
            lifecycle,
            step: .runningCommand,
            requestID: requestID,
            previous: state.serverPhase.snapshot
        )

    case let .lifecycleStepChanged(step, requestID):
        guard case let .changing(lifecycle, _, activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .changing(
            lifecycle,
            step: step,
            requestID: activeID,
            previous: previous
        )

    case let .lifecycleSucceeded(requestID, nextRefreshID):
        guard case let .changing(_, _, activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .refreshing(
            requestID: nextRefreshID,
            previous: previous
        )

    case let .lifecycleFailed(requestID, error):
        guard case let .changing(lifecycle, _, activeID, previous) = state.serverPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.serverPhase = .failed(
            error,
            retryAction: lifecycle.retryAction,
            previous: previous
        )

    case let .websiteDraftChanged(draft):
        next.websiteDraft = draft
        if case .failed = state.websiteSubmitPhase {
            next.websiteSubmitPhase = .idle
        }

    case let .collectionDraftChanged(collection):
        next.collectionDraft = collection

    case let .submitWebsiteRequested(requestID):
        switch WebsiteURLValidator.validate(state.websiteDraft) {
        case let .success(validURL):
            next.websiteSubmitPhase = .submitting(
                requestID: requestID,
                url: validURL.absoluteString
            )
        case let .failure(validationError):
            next.websiteSubmitPhase = .failed(
                validationError,
                url: state.websiteDraft,
                collection: state.collectionDraft
            )
        }

    case let .submitWebsiteSucceeded(requestID, job):
        guard case let .submitting(activeID, _) = state.websiteSubmitPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.websiteSubmitPhase = .idle
        next.websiteDraft = ""
        next.jobs = upsertJob(job, into: state.jobs)

    case let .submitWebsiteFailed(requestID, error):
        guard case let .submitting(activeID, url) = state.websiteSubmitPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.websiteSubmitPhase = .failed(
            error,
            url: url,
            collection: state.collectionDraft
        )

    case let .importFileRequested(requestID, fileURL):
        next.fileImportPhase = .importing(
            requestID: requestID,
            fileName: fileURL.lastPathComponent
        )

    case let .importFileSucceeded(requestID, job):
        guard case let .importing(activeID, _) = state.fileImportPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.fileImportPhase = .idle
        next.jobs = upsertJob(job, into: state.jobs)

    case let .importFileFailed(requestID, fileURL, error):
        guard case let .importing(activeID, _) = state.fileImportPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.fileImportPhase = .failed(error, fileURL: fileURL)

    case let .diskJobsLoaded(loaded):
        next.jobs = mergeDiskJobs(loaded, into: state.jobs)

    case .failedJobsCleared:
        next.jobs = state.jobs.filter { job in
            if case .failed = job.phase {
                return false
            }
            return true
        }

    case let .retryJobRequested(jobID, requestID):
        if let index = state.jobs.firstIndex(where: { $0.id == jobID }) {
            let existing = state.jobs[index]
            if existing.source.canRetry {
                next.jobs[index] = existing.withPhase(.retrying(requestID: requestID))
            }
        }

    case let .retryJobSucceeded(oldJobID, requestID, replacement):
        guard let index = state.jobs.firstIndex(where: { $0.id == oldJobID }) else {
            return state
        }
        guard case let .retrying(activeID) = state.jobs[index].phase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        var updatedJobs = state.jobs
        updatedJobs.remove(at: index)
        next.jobs = upsertJob(replacement, into: updatedJobs)

    case let .retryJobFailed(jobID, requestID, error):
        guard let index = state.jobs.firstIndex(where: { $0.id == jobID }) else {
            return state
        }
        guard case let .retrying(activeID) = state.jobs[index].phase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        let existing = state.jobs[index]
        next.jobs[index] = existing.withPhase(
            .failed(error, warnings: existing.phase.warnings)
        )

    case let .revealTokenRequested(requestID):
        switch state.credentialPhase {
        case .masked, .loadingReveal:
            next.credentialPhase = .loadingReveal(requestID: requestID)
        case .revealed, .confirmingRotation, .rotating:
            return state
        }

    case let .revealTokenSucceeded(requestID, token):
        guard case let .loadingReveal(activeID) = state.credentialPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.credentialPhase = .revealed(token)

    case let .revealTokenFailed(requestID, error):
        guard case let .loadingReveal(activeID) = state.credentialPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.credentialPhase = .masked
        next.noticePhase = .failed(error, retryAction: .copyToken)

    case .tokenHidden:
        switch state.credentialPhase {
        case .masked:
            return state
        case .loadingReveal, .revealed, .confirmingRotation:
            next.credentialPhase = .masked
        case .rotating:
            return state
        }

    case .tokenRotationRequested:
        switch state.credentialPhase {
        case .masked, .revealed:
            next.credentialPhase = .confirmingRotation(previous: state.credentialPhase.currentDisplay)
        case .loadingReveal, .confirmingRotation, .rotating:
            return state
        }

    case .tokenRotationCancelled:
        guard case let .confirmingRotation(previous) = state.credentialPhase else {
            return state
        }
        switch previous {
        case .masked:
            next.credentialPhase = .masked
        case let .revealed(token):
            next.credentialPhase = .revealed(token)
        }

    case let .tokenRotationConfirmed(requestID):
        guard case let .confirmingRotation(previous) = state.credentialPhase else {
            return state
        }
        next.credentialPhase = .rotating(requestID: requestID, previous: previous)

    case let .tokenRotationSucceeded(requestID):
        guard case let .rotating(activeID, _) = state.credentialPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        next.credentialPhase = .masked

    case let .tokenRotationFailed(requestID, error):
        guard case let .rotating(activeID, previous) = state.credentialPhase else {
            return state
        }
        guard activeID == requestID else {
            return state
        }
        switch previous {
        case .masked:
            next.credentialPhase = .masked
        case let .revealed(token):
            next.credentialPhase = .revealed(token)
        }
        next.noticePhase = .failed(error, retryAction: nil)

    case let .launchAtLoginUpdated(status):
        next.launchAtLogin = status

    case let .launchAtLoginFailed(error):
        next.noticePhase = .failed(error, retryAction: nil)

    case let .noticeShown(id, message):
        next.noticePhase = .info(id: id, message: message)

    case let .noticeFailed(error, retryAction):
        next.noticePhase = .failed(error, retryAction: retryAction)

    case let .noticeDismissed(id):
        if let targetID = id {
            if case let .info(currentID, _) = state.noticePhase {
                if currentID == targetID {
                    next.noticePhase = .none
                }
            }
        } else {
            next.noticePhase = .none
        }
    }

    return next
}

private func upsertJob(
    _ incoming: ServerJob,
    into current: [ServerJob]
) -> [ServerJob] {
    var updated = current
    if let index = updated.firstIndex(where: { $0.id == incoming.id }) {
        let merged = incoming.mergingSource(from: updated[index])
        updated[index] = merged
    } else {
        updated.insert(incoming, at: 0)
    }
    return sortedJobs(updated)
}

private func mergeDiskJobs(
    _ diskJobs: [ServerJob],
    into current: [ServerJob]
) -> [ServerJob] {
    var byID: [String: ServerJob] = [:]
    let incomingIDs = Set(diskJobs.map(\.id))
    for job in current {
        if case .retrying = job.phase {
            byID[job.id] = job
        } else if incomingIDs.contains(job.id) {
            byID[job.id] = job
        }
    }
    for diskJob in diskJobs {
        if let existing = byID[diskJob.id] {
            if case .retrying = existing.phase {
                continue
            }
            byID[diskJob.id] = diskJob.mergingSource(from: existing)
        } else {
            byID[diskJob.id] = diskJob
        }
    }
    return sortedJobs(Array(byID.values))
}

private func sortedJobs(_ jobs: [ServerJob]) -> [ServerJob] {
    let sorted = jobs.sorted { lhs, rhs in
        let lhsRank = phaseSortRank(lhs.phase)
        let rhsRank = phaseSortRank(rhs.phase)
        if lhsRank != rhsRank {
            return lhsRank < rhsRank
        }
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.id < rhs.id
    }
    var remainingHistory = 20
    return sorted.filter { job in
        if case .succeeded = job.phase {
            remainingHistory -= 1
            return remainingHistory >= 0
        }
        return true
    }
}

private func phaseSortRank(_ phase: JobPhase) -> Int {
    switch phase {
    case .running:
        return 0
    case .retrying:
        return 1
    case .queued:
        return 2
    case .failed, .succeeded:
        return 3
    }
}

public enum ServerHeaderActionKind: Equatable, Sendable {
    case refresh
    case start
    case stop
    case restart
    case stopAndQuit
}

public struct ServerHeaderAction: Equatable, Sendable, Identifiable {
    public let kind: ServerHeaderActionKind
    public let title: String
    public let tooltip: String
    public let symbolName: String
    public let isProminent: Bool
    public let isBusy: Bool
    public let isDisabled: Bool

    public init(
        kind: ServerHeaderActionKind,
        title: String,
        tooltip: String? = nil,
        symbolName: String,
        isProminent: Bool = false,
        isBusy: Bool = false,
        isDisabled: Bool = false
    ) {
        self.kind = kind
        self.title = title
        self.tooltip = tooltip ?? title
        self.symbolName = symbolName
        self.isProminent = isProminent
        self.isBusy = isBusy
        self.isDisabled = isDisabled
    }

    public var id: ServerHeaderActionKind {
        kind
    }
}

public enum MenuBarIconKind: Equatable, Sendable {
    case idle
    case active
    case attention
}

public enum ServerSelectors {
    public static let failedJobMaxAge: TimeInterval = 7 * 24 * 60 * 60

    public static func activeJobs(in state: ServerState) -> [ServerJob] {
        state.jobs.filter { $0.phase.isActive }
    }

    public static func failedJobs(in state: ServerState) -> [ServerJob] {
        state.jobs.filter { job in
            if case .failed = job.phase {
                return true
            }
            return false
        }
    }

    public static func visibleFailedJobs(
        in state: ServerState,
        now: Date = Date()
    ) -> [ServerJob] {
        state.jobs.filter { job in
            guard case .failed = job.phase else {
                return false
            }
            return now.timeIntervalSince(job.updatedAt) < failedJobMaxAge
        }
    }

    public static func visibleJobs(
        in state: ServerState,
        now: Date = Date()
    ) -> [ServerJob] {
        state.jobs.filter { job in
            switch job.phase {
            case .running, .retrying, .queued:
                return true
            case .failed:
                return now.timeIntervalSince(job.updatedAt) < failedJobMaxAge
            case .succeeded:
                return false
            }
        }
    }

    public static func pollingJobIDs(in state: ServerState) -> [String] {
        state.jobs.filter { $0.phase.needsPolling }.map { $0.id }
    }

    public static func menuBarIconKind(
        for state: ServerState,
        now: Date = Date()
    ) -> MenuBarIconKind {
        switch state.serverPhase {
        case .changing:
            return .active
        case .refreshing:
            return activeJobs(in: state).isEmpty ? .idle : .active
        case .failed:
            return .attention
        case .offline, .idle:
            return .idle
        case .running:
            if !activeJobs(in: state).isEmpty {
                return .active
            }
            if !visibleFailedJobs(in: state, now: now).isEmpty {
                return .attention
            }
            return .idle
        }
    }

    public static func menuBarSymbolName(for state: ServerState) -> String {
        switch menuBarIconKind(for: state) {
        case .idle:
            return "circle.fill"
        case .active:
            return "arrow.down.circle.fill"
        case .attention:
            return "exclamationmark.circle.fill"
        }
    }

    public static func statusTitle(for state: ServerState) -> String {
        switch state.serverPhase {
        case .idle:
            return "Checking"
        case .refreshing:
            return "Checking..."
        case .running:
            return "Running"
        case .offline:
            return "Offline"
        case let .changing(action, step, _, _):
            return action.progressLabel(for: step)
        case .failed:
            return "Attention Needed"
        }
    }

    public static func statusReason(for state: ServerState) -> String? {
        switch state.serverPhase {
        case .offline:
            return "Local server is stopped. Press Start to launch."
        case let .changing(action, step, _, _):
            return action.tooltip(for: step)
        case .failed:
            let serverDetail = healthChecks(for: state)
                .first { $0.kind == .server }?
                .detail
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !serverDetail.isEmpty {
                return serverDetail
            }
            return "Server needs attention. Check diagnostics or try again."
        case .idle, .refreshing, .running:
            return nil
        }
    }

    public static func headerActions(for state: ServerState) -> [ServerHeaderAction] {
        switch state.serverPhase {
        case .idle, .offline:
            return [
                ServerHeaderAction(
                    kind: .start,
                    title: "Start Server",
                    tooltip: "Start the local server and Tailscale Funnel.",
                    symbolName: "play.fill",
                    isProminent: true
                ),
                ServerHeaderAction(
                    kind: .refresh,
                    title: "Refresh Status",
                    tooltip: "Check local server and network status.",
                    symbolName: "arrow.clockwise"
                ),
                ServerHeaderAction(
                    kind: .stopAndQuit,
                    title: "Quit REED Companion",
                    tooltip: "Quit REED Companion.",
                    symbolName: "power"
                ),
            ]
        case let .refreshing(_, previous):
            if previous?.isLocalHealthy == true {
                return [
                    ServerHeaderAction(
                        kind: .restart,
                        title: "Restart Server",
                        tooltip: "Restart the local server service.",
                        symbolName: "arrow.trianglehead.2.clockwise"
                    ),
                    ServerHeaderAction(
                        kind: .stop,
                        title: "Stop Server",
                        tooltip: "Stop the local server and Tailscale Funnel.",
                        symbolName: "stop.fill"
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Stop Server and Quit",
                        tooltip: "Stop the server and quit REED Companion.",
                        symbolName: "power"
                    ),
                ]
            }
            return [
                ServerHeaderAction(
                    kind: .start,
                    title: "Start Server",
                    tooltip: "Start the local server and Tailscale Funnel.",
                    symbolName: "play.fill",
                    isProminent: true
                ),
                ServerHeaderAction(
                    kind: .refresh,
                    title: "Checking Status",
                    tooltip: "Checking local server and network status...",
                    symbolName: "arrow.clockwise",
                    isBusy: true
                ),
                ServerHeaderAction(
                    kind: .stopAndQuit,
                    title: "Quit REED Companion",
                    tooltip: "Quit REED Companion.",
                    symbolName: "power"
                ),
            ]
        case .running:
            return [
                ServerHeaderAction(
                    kind: .restart,
                    title: "Restart Server",
                    tooltip: "Restart the local server service.",
                    symbolName: "arrow.trianglehead.2.clockwise"
                ),
                ServerHeaderAction(
                    kind: .stop,
                    title: "Stop Server",
                    tooltip: "Stop the local server and Tailscale Funnel.",
                    symbolName: "stop.fill"
                ),
                ServerHeaderAction(
                    kind: .stopAndQuit,
                    title: "Stop Server and Quit",
                    tooltip: "Stop the server and quit REED Companion.",
                    symbolName: "power"
                ),
            ]
        case let .changing(action, step, _, _):
            let activeTooltip = action.tooltip(for: step)
            switch action {
            case .starting:
                return [
                    ServerHeaderAction(
                        kind: .start,
                        title: action.progressLabel(for: step),
                        tooltip: activeTooltip,
                        symbolName: "play.fill",
                        isProminent: true,
                        isBusy: true
                    ),
                    ServerHeaderAction(
                        kind: .refresh,
                        title: "Refresh Status",
                        tooltip: "Wait for the server to finish starting before refreshing.",
                        symbolName: "arrow.clockwise",
                        isDisabled: true
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Quit REED Companion",
                        tooltip: "Wait for the current action to finish before quitting.",
                        symbolName: "power",
                        isDisabled: true
                    ),
                ]
            case .restarting:
                return [
                    ServerHeaderAction(
                        kind: .restart,
                        title: action.progressLabel(for: step),
                        tooltip: activeTooltip,
                        symbolName: "arrow.trianglehead.2.clockwise",
                        isProminent: true,
                        isBusy: true
                    ),
                    ServerHeaderAction(
                        kind: .stop,
                        title: "Stop Server",
                        tooltip: "Wait for the restart to finish before stopping.",
                        symbolName: "stop.fill",
                        isDisabled: true
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Stop Server and Quit",
                        tooltip: "Wait for the restart to finish before quitting.",
                        symbolName: "power",
                        isDisabled: true
                    ),
                ]
            case .stopping:
                return [
                    ServerHeaderAction(
                        kind: .restart,
                        title: "Restart Server",
                        tooltip: "Wait for the server to stop before restarting.",
                        symbolName: "arrow.trianglehead.2.clockwise",
                        isDisabled: true
                    ),
                    ServerHeaderAction(
                        kind: .stop,
                        title: action.progressLabel(for: step),
                        tooltip: activeTooltip,
                        symbolName: "stop.fill",
                        isProminent: true,
                        isBusy: true
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Stop Server and Quit",
                        tooltip: "Wait for shutdown to finish before quitting.",
                        symbolName: "power",
                        isDisabled: true
                    ),
                ]
            }
        case let .failed(error, retryAction, previous):
            let wasHealthy = previous?.isLocalHealthy == true
            let retryTooltip = "Last attempt failed: \(error.summary) Click to retry."
            switch retryAction {
            case .startServer:
                return [
                    ServerHeaderAction(
                        kind: .start,
                        title: "Start Server",
                        tooltip: retryTooltip,
                        symbolName: "play.fill",
                        isProminent: true
                    ),
                    ServerHeaderAction(
                        kind: .refresh,
                        title: "Refresh Status",
                        tooltip: "Check local server and network status.",
                        symbolName: "arrow.clockwise"
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Quit REED Companion",
                        tooltip: "Quit REED Companion.",
                        symbolName: "power"
                    ),
                ]
            case .stopServer:
                return [
                    ServerHeaderAction(
                        kind: .stop,
                        title: "Stop Server",
                        tooltip: retryTooltip,
                        symbolName: "stop.fill",
                        isProminent: true
                    ),
                    ServerHeaderAction(
                        kind: .refresh,
                        title: "Refresh Status",
                        tooltip: "Check local server and network status.",
                        symbolName: "arrow.clockwise"
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Stop Server and Quit",
                        tooltip: "Stop the server and quit REED Companion.",
                        symbolName: "power"
                    ),
                ]
            case .restartServer:
                return [
                    ServerHeaderAction(
                        kind: .restart,
                        title: "Restart Server",
                        tooltip: retryTooltip,
                        symbolName: "arrow.trianglehead.2.clockwise",
                        isProminent: true
                    ),
                    ServerHeaderAction(
                        kind: .stop,
                        title: "Stop Server",
                        tooltip: "Stop the local server and Tailscale Funnel.",
                        symbolName: "stop.fill"
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Stop Server and Quit",
                        tooltip: "Stop the server and quit REED Companion.",
                        symbolName: "power"
                    ),
                ]
            case .refresh:
                if wasHealthy {
                    return [
                        ServerHeaderAction(
                            kind: .refresh,
                            title: "Retry Status Check",
                            tooltip: retryTooltip,
                            symbolName: "arrow.clockwise",
                            isProminent: true
                        ),
                        ServerHeaderAction(
                            kind: .stop,
                            title: "Stop Server",
                            tooltip: "Stop the local server and Tailscale Funnel.",
                            symbolName: "stop.fill"
                        ),
                        ServerHeaderAction(
                            kind: .stopAndQuit,
                            title: "Stop Server and Quit",
                            tooltip: "Stop the server and quit REED Companion.",
                            symbolName: "power"
                        ),
                    ]
                }
                return [
                    ServerHeaderAction(
                        kind: .start,
                        title: "Start Server",
                        tooltip: "Start the local server and Tailscale Funnel.",
                        symbolName: "play.fill",
                        isProminent: true
                    ),
                    ServerHeaderAction(
                        kind: .refresh,
                        title: "Retry Status Check",
                        tooltip: retryTooltip,
                        symbolName: "arrow.clockwise"
                    ),
                    ServerHeaderAction(
                        kind: .stopAndQuit,
                        title: "Quit REED Companion",
                        tooltip: "Quit REED Companion.",
                        symbolName: "power"
                    ),
                ]
            }
        }
    }

    public static func queueSummary(in state: ServerState) -> QueueSummary {
        var activeCount = 0
        var queuedCount = 0
        var failedCount = 0
        var succeededCount = 0
        for job in state.jobs {
            switch job.phase {
            case .running, .retrying:
                activeCount += 1
            case .queued:
                queuedCount += 1
            case .failed:
                failedCount += 1
            case .succeeded:
                succeededCount += 1
            }
        }
        return QueueSummary(
            activeCount: activeCount,
            queuedCount: queuedCount,
            failedCount: failedCount,
            succeededCount: succeededCount
        )
    }

    public static func jobsSummary(in state: ServerState) -> String? {
        let queue = queueSummary(in: state)
        if queue.activeCount > 0, queue.queuedCount > 0 {
            return "\(queue.activeCount) active, \(queue.queuedCount) queued"
        }
        if queue.activeCount > 0 {
            return "\(queue.activeCount) active"
        }
        if queue.queuedCount > 0 {
            return "\(queue.queuedCount) queued"
        }
        return nil
    }

    public static func healthChecks(for state: ServerState) -> [CompanionHealthCheck] {
        return HealthCheckKind.allCases.map { kind in
            switch kind {
            case .server:
                return serverHealthCheck(for: state.serverPhase)
            case .network:
                return networkHealthCheck(for: state.serverPhase.snapshot)
            case .modules:
                return modulesHealthCheck(for: state.serverPhase.snapshot)
            }
        }
    }

    public static func moduleStatuses(for state: ServerState) -> [ServerModuleStatus] {
        guard let snapshot = state.serverPhase.snapshot else {
            return []
        }
        return resolvedModules(for: snapshot)
    }

    public static func diagnosticReport(
        for state: ServerState,
        redactedSecrets: [String] = [],
        generatedAt: Date = Date()
    ) -> String {
        var secrets = redactedSecrets
        if let revealed = state.credentialPhase.revealedToken {
            secrets.append(revealed)
        }
        let disk = state.serverPhase.snapshot?.disk ?? .unknown
        let modules = moduleStatuses(for: state)
        return CompanionDiagnosticFormatter.format(
            serverPhase: state.serverPhase,
            checks: healthChecks(for: state),
            modules: modules,
            launchAtLogin: state.launchAtLogin,
            queue: queueSummary(in: state),
            disk: disk,
            redactedSecrets: secrets,
            generatedAt: generatedAt
        )
    }

    private static func serverHealthCheck(for phase: ServerPhase) -> CompanionHealthCheck {
        switch phase {
        case .idle:
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .checking,
                value: "Checking",
                detail: "Checking local REED server status."
            )
        case let .refreshing(_, previous):
            if let previous {
                return CompanionHealthCheck(
                    kind: .server,
                    title: "Server",
                    symbolName: "server.rack",
                    state: previous.isLocalHealthy ? .ok : .offline,
                    value: previous.isLocalHealthy ? "Running" : "Offline",
                    detail: "Refreshing status for \(previous.localAddress)."
                )
            }
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .checking,
                value: "Checking",
                detail: "Checking local REED server status."
            )
        case let .running(snapshot):
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .ok,
                value: "Running",
                detail: "Local server reachable at \(snapshot.localAddress)."
            )
        case let .offline(snapshot):
            let address = snapshot?.localAddress ?? "http://127.0.0.1:8765"
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .offline,
                value: "Offline",
                detail: "Local server is not running at \(address)."
            )
        case let .changing(action, step, _, _):
            let label: String
            switch (action, step) {
            case (.starting, .runningCommand):
                label = "Starting"
            case (.starting, .waitingForHealth):
                label = "Waiting"
            case (.stopping, .runningCommand):
                label = "Stopping"
            case (.stopping, .waitingForHealth):
                label = "Confirming"
            case (.restarting, .runningCommand):
                label = "Restarting"
            case (.restarting, .waitingForHealth):
                label = "Waiting"
            }
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .checking,
                value: label,
                detail: action.tooltip(for: step)
            )
        case let .failed(error, _, _):
            return CompanionHealthCheck(
                kind: .server,
                title: "Server",
                symbolName: "server.rack",
                state: .attention,
                value: "Error",
                detail: error.summary
            )
        }
    }

    private static func networkHealthCheck(for snapshot: ServerSnapshot?) -> CompanionHealthCheck {
        guard let snapshot else {
            return CompanionHealthCheck(
                kind: .network,
                title: "Network",
                symbolName: "network",
                state: .checking,
                value: "Checking",
                detail: "Checking Tailscale Funnel status."
            )
        }
        switch snapshot.tailscale {
        case let .connected(address):
            return CompanionHealthCheck(
                kind: .network,
                title: "Network",
                symbolName: "network",
                state: .ok,
                value: "Connected",
                detail: "Tailscale Funnel active at \(address)."
            )
        case let .offline(reason):
            return CompanionHealthCheck(
                kind: .network,
                title: "Network",
                symbolName: "network",
                state: .offline,
                value: "Offline",
                detail: reason
            )
        }
    }

    private static func resolvedModules(for snapshot: ServerSnapshot) -> [ServerModuleStatus] {
        if !snapshot.modules.isEmpty {
            return snapshot.modules
        }
        switch snapshot.narration {
        case .ready:
            return [
                ServerModuleStatus(
                    id: "narration",
                    name: "Narration",
                    available: true,
                    required: false
                ),
            ]
        case let .unavailable(_, _, reason):
            return [
                ServerModuleStatus(
                    id: "narration",
                    name: "Narration",
                    available: false,
                    required: false,
                    reason: reason
                ),
            ]
        case let .unknown(issue):
            return [
                ServerModuleStatus(
                    id: "narration",
                    name: "Narration",
                    available: false,
                    required: false,
                    reason: issue.summary
                ),
            ]
        }
    }

    private static func modulesHealthCheck(for snapshot: ServerSnapshot?) -> CompanionHealthCheck {
        guard let snapshot else {
            return CompanionHealthCheck(
                kind: .modules,
                title: "Modules",
                symbolName: "shippingbox",
                state: .checking,
                value: "Checking",
                detail: "Checking server modules."
            )
        }
        guard snapshot.isLocalHealthy else {
            return CompanionHealthCheck(
                kind: .modules,
                title: "Modules",
                symbolName: "shippingbox",
                state: .offline,
                value: "Offline",
                detail: "Start the server to check installed modules."
            )
        }
        let modules = resolvedModules(for: snapshot)
        let missingRequired = modules.filter { $0.required && !$0.available }
        let readyCount = modules.filter(\.available).count
        let detail = modules.map { module in
            if module.available {
                return "\(module.name): Ready"
            }
            let suffix = module.required ? "Missing" : "Optional"
            return "\(module.name): \(suffix)"
        }.joined(separator: ", ")

        if !missingRequired.isEmpty {
            let names = missingRequired.map(\.name).joined(separator: ", ")
            return CompanionHealthCheck(
                kind: .modules,
                title: "Modules",
                symbolName: "shippingbox",
                state: .attention,
                value: missingRequired.count == 1 ? "\(names) missing" : "\(missingRequired.count) missing",
                detail: detail
            )
        }

        if readyCount == modules.count {
            return CompanionHealthCheck(
                kind: .modules,
                title: "Modules",
                symbolName: "shippingbox",
                state: .ok,
                value: "All ready",
                detail: detail
            )
        }

        return CompanionHealthCheck(
            kind: .modules,
            title: "Modules",
            symbolName: "shippingbox",
            state: .ok,
            value: "\(readyCount)/\(modules.count) ready",
            detail: detail
        )
    }

    public static func preferredAddress(for state: ServerState) -> String? {
        state.serverPhase.snapshot?.preferredAddress
    }

    public static func canStartServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .offline:
            return true
        case .failed:
            return true
        case .idle:
            return true
        case .running:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canStopServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .running:
            return true
        case .failed:
            return true
        case .idle:
            return false
        case .offline:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canRestartServer(in state: ServerState) -> Bool {
        switch state.serverPhase {
        case .running:
            return true
        case .failed:
            return true
        case .idle:
            return false
        case .offline:
            return false
        case .refreshing:
            return false
        case .changing:
            return false
        }
    }

    public static func canSubmitWebsite(in state: ServerState) -> Bool {
        if case .submitting = state.websiteSubmitPhase {
            return false
        }
        return !state.websiteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func canImportFile(in state: ServerState) -> Bool {
        if case .importing = state.fileImportPhase {
            return false
        }
        return true
    }

    public static func parsedFolders(from collectionDraft: String) -> [String] {
        let trimmed = collectionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return []
        }
        return [trimmed]
    }
}
