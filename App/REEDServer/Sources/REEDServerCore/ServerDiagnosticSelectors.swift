import Foundation

extension ServerSelectors {
    public static func healthChecks(for state: ServerState) -> [CompanionHealthCheck] {
        HealthCheckKind.allCases.map { kind in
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
}
