import Foundation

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
                headerAction(.start, isProminent: true),
                headerAction(.refresh),
                headerAction(.stopAndQuit),
            ]
        case let .refreshing(_, previous):
            if previous?.isLocalHealthy == true {
                return runningHeaderActions()
            }
            return [
                headerAction(.start, isProminent: true),
                headerAction(
                    .refresh,
                    title: "Checking Status",
                    tooltip: "Checking local server and network status...",
                    isBusy: true
                ),
                headerAction(.stopAndQuit),
            ]
        case .running:
            return runningHeaderActions()
        case let .changing(action, step, _, _):
            let activeKind: ServerHeaderActionKind
            let slots: [ServerHeaderActionKind]
            let waitTooltip: String
            switch action {
            case .starting:
                activeKind = .start
                slots = [.start, .refresh, .stopAndQuit]
                waitTooltip = "Wait for the server to finish starting."
            case .restarting:
                activeKind = .restart
                slots = [.restart, .stop, .stopAndQuit]
                waitTooltip = "Wait for the restart to finish."
            case .stopping:
                activeKind = .stop
                slots = [.restart, .stop, .stopAndQuit]
                waitTooltip = "Wait for shutdown to finish."
            }
            let stopsOnQuit = action != .starting
            return slots.map { kind in
                if kind == activeKind {
                    return headerAction(
                        kind,
                        title: action.progressLabel(for: step),
                        tooltip: action.tooltip(for: step),
                        isProminent: true,
                        isBusy: true,
                        stopsOnQuit: stopsOnQuit
                    )
                }
                return headerAction(
                    kind,
                    tooltip: waitTooltip,
                    isDisabled: true,
                    stopsOnQuit: stopsOnQuit
                )
            }
        case let .failed(error, retryAction, previous):
            let wasHealthy = previous?.isLocalHealthy == true
            let retryTooltip = "Last attempt failed: \(error.summary) Click to retry."
            switch retryAction {
            case .startServer:
                return [
                    headerAction(.start, tooltip: retryTooltip, isProminent: true),
                    headerAction(.refresh),
                    headerAction(.stopAndQuit),
                ]
            case .stopServer:
                return [
                    headerAction(.stop, tooltip: retryTooltip, isProminent: true),
                    headerAction(.refresh),
                    headerAction(.stopAndQuit, stopsOnQuit: true),
                ]
            case .restartServer:
                return [
                    headerAction(.restart, tooltip: retryTooltip, isProminent: true),
                    headerAction(.stop),
                    headerAction(.stopAndQuit, stopsOnQuit: true),
                ]
            case .refresh:
                if wasHealthy {
                    return [
                        headerAction(.refresh, title: "Retry Status Check", tooltip: retryTooltip, isProminent: true),
                        headerAction(.stop),
                        headerAction(.stopAndQuit, stopsOnQuit: true),
                    ]
                }
                return [
                    headerAction(.start, isProminent: true),
                    headerAction(.refresh, title: "Retry Status Check", tooltip: retryTooltip),
                    headerAction(.stopAndQuit),
                ]
            }
        }
    }

    private static func runningHeaderActions() -> [ServerHeaderAction] {
        [
            headerAction(.restart),
            headerAction(.stop),
            headerAction(.stopAndQuit, stopsOnQuit: true),
        ]
    }

    private static func headerAction(
        _ kind: ServerHeaderActionKind,
        title: String? = nil,
        tooltip: String? = nil,
        isProminent: Bool = false,
        isBusy: Bool = false,
        isDisabled: Bool = false,
        stopsOnQuit: Bool = false
    ) -> ServerHeaderAction {
        let base: (title: String, tooltip: String, symbol: String) = switch kind {
        case .start:
            ("Start Server", "Start the local server and Tailscale Funnel.", "play.fill")
        case .stop:
            ("Stop Server", "Stop the local server and Tailscale Funnel.", "stop.fill")
        case .restart:
            ("Restart Server", "Restart the local server service.", "arrow.trianglehead.2.clockwise")
        case .refresh:
            ("Refresh Status", "Check local server and network status.", "arrow.clockwise")
        case .stopAndQuit:
            stopsOnQuit
                ? ("Stop Server and Quit", "Stop the server and quit REED Companion.", "power")
                : ("Quit REED Companion", "Quit REED Companion.", "power")
        }
        return ServerHeaderAction(
            kind: kind,
            title: title ?? base.title,
            tooltip: tooltip ?? base.tooltip,
            symbolName: base.symbol,
            isProminent: isProminent,
            isBusy: isBusy,
            isDisabled: isDisabled
        )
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
