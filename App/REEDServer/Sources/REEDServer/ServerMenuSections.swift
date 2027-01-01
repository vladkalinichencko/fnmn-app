import struct REEDCore.ServerJobStageDisplay
import REEDDesignSystem
import REEDServerCore
import SwiftUI

struct ServerChecksSection: View {
    let state: ServerState
    @Binding var showsModules: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            ForEach(ServerSelectors.healthChecks(for: state)) { check in
                if check.kind == .modules {
                    modulesRow(for: check)
                } else {
                    REEDStatusRow(
                        title: check.title,
                        value: check.value,
                        symbolName: check.symbolName,
                        tone: tone(for: check.state),
                        isSpinning: isChecking(check.state)
                    )
                    .help(check.detail)
                }
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
    }

    @ViewBuilder
    private func modulesRow(for check: CompanionHealthCheck) -> some View {
        let modules = ServerSelectors.moduleStatuses(for: state)
        if modules.isEmpty {
            REEDStatusRow(
                title: check.title,
                value: check.value,
                symbolName: check.symbolName,
                tone: tone(for: check.state),
                isSpinning: isChecking(check.state)
            )
            .help(check.detail)
        } else {
            Button {
                withAnimation(REEDMotion.snappy) {
                    showsModules.toggle()
                }
            } label: {
                REEDStatusRow(
                    title: check.title,
                    value: check.value,
                    symbolName: check.symbolName,
                    tone: tone(for: check.state),
                    isSpinning: isChecking(check.state),
                    trailingSymbolName: showsModules ? "chevron.up" : "chevron.down"
                )
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(check.detail)

            if showsModules {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    ForEach(modules) { module in
                        REEDStatusRow(
                            title: module.name,
                            value: moduleValue(for: module),
                            symbolName: moduleSymbol(for: module),
                            tone: moduleTone(for: module)
                        )
                        .help(moduleHelp(for: module))
                    }
                }
                .padding(.leading, REEDMetrics.iconColumnWidth + REEDSpacing.sm)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func tone(for state: HealthCheckState) -> REEDStatusTone {
        switch state {
        case .ok:
            return .ok
        case .attention:
            return .attention
        case .offline, .checking:
            return .muted
        }
    }

    private func isChecking(_ state: HealthCheckState) -> Bool {
        if case .checking = state {
            return true
        }
        return false
    }

    private func moduleTone(for module: ServerModuleStatus) -> REEDStatusTone {
        if module.available {
            return .ok
        }
        return module.required ? .attention : .muted
    }

    private func moduleValue(for module: ServerModuleStatus) -> String {
        if module.available {
            return "Ready"
        }
        return module.required ? "Missing" : "Optional"
    }

    private func moduleSymbol(for module: ServerModuleStatus) -> String {
        switch module.id {
        case "articles":
            return "doc.text"
        case "pdf":
            return "doc.richtext"
        case "video":
            return "play.rectangle"
        case "narration":
            return "waveform"
        default:
            return "cube"
        }
    }

    private func moduleHelp(for module: ServerModuleStatus) -> String {
        if module.available {
            return "\(module.name) module is installed and ready."
        }
        return module.reason ?? "\(module.name) module is not installed."
    }
}

struct ServerConnectionSection: View {
    let coordinator: ServerCoordinator

    private var state: ServerState {
        coordinator.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if let snapshot = state.serverPhase.snapshot {
                addressRow(for: snapshot)
            }

            tokenRow

            if state.credentialPhase.isConfirmingRotation {
                rotationConfirmationCard
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
    }

    private func addressRow(for snapshot: ServerSnapshot) -> some View {
        let addressPresentation = addressSummary(for: snapshot)
        return LabeledControlRow(label: "Address") {
            Text(addressPresentation.text)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(addressPresentation.help)
        } trailing: {
            REEDCopyIconButton("Copy server address") {
                coordinator.copyServerAddress()
            }
        }
    }

    private var tokenRow: some View {
        let isBusy = state.credentialPhase.isBusy
        let isConfirming = state.credentialPhase.isConfirmingRotation

        return LabeledControlRow(label: "Token") {
            Button {
                coordinator.toggleTokenVisibility()
            } label: {
                tokenValueView
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isBusy || isConfirming)
            .contextMenu {
                Button("Rotate Access Token", systemImage: "arrow.counterclockwise", role: .destructive) {
                    coordinator.requestTokenRotation()
                }
                .disabled(isBusy || isConfirming)
            }
        } trailing: {
            REEDCopyIconButton("Copy access token", isDisabled: isBusy) {
                coordinator.copyToken()
            }
        }
    }

    @ViewBuilder
    private var tokenValueView: some View {
        switch state.credentialPhase {
        case .masked, .confirmingRotation(.masked):
            Text("••••••••••••")
                .font(.body)
                .foregroundStyle(.primary)
                .help("Click to show or hide access token. Right-click to rotate.")
                .accessibilityLabel("Access token hidden")
        case .loadingReveal:
            Text("Loading...")
                .font(.body)
                .foregroundStyle(REEDColor.metaText)
                .accessibilityLabel("Loading access token")
        case let .revealed(token), let .confirmingRotation(.revealed(token)):
            Text(token)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Click to hide access token. Right-click to rotate.")
                .accessibilityLabel("Access token revealed")
        case .rotating:
            Text("Rotating...")
                .font(.body)
                .foregroundStyle(REEDColor.metaText)
                .accessibilityLabel("Rotating access token")
        }
    }

    private var rotationConfirmationCard: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            VStack(alignment: .leading, spacing: REEDSpacing.xxs) {
                Text("Rotate access token?")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Connected devices will lose access until you pair them again or enter the new token. The running server will restart.")
                    .font(.caption)
                    .foregroundStyle(REEDColor.metaText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: REEDSpacing.sm) {
                Spacer(minLength: 0)
                Button("Cancel") {
                    coordinator.cancelTokenRotation()
                }
                .controlSize(.small)

                Button("Rotate Token", role: .destructive) {
                    coordinator.confirmTokenRotation()
                }
                .reedSystemButton(prominent: true)
                .tint(REEDColor.destructive)
                .controlSize(.small)
            }
        }
        .padding(REEDSpacing.sm)
        .reedSurface(.subtle(cornerRadius: REEDRadius.row))
    }

    private func addressSummary(for snapshot: ServerSnapshot) -> (text: String, help: String, isConnected: Bool) {
        switch snapshot.tailscale {
        case let .connected(address):
            return (
                text: formattedHost(address),
                help: "Public Tailscale Funnel address: \(address)",
                isConnected: true
            )
        case let .offline(reason):
            if snapshot.isLocalHealthy {
                return (
                    text: "Local only",
                    help: "\(reason) Local address: \(snapshot.localAddress)",
                    isConnected: false
                )
            }
            return (
                text: "Offline",
                help: reason,
                isConnected: false
            )
        }
    }

    private func formattedHost(_ address: String) -> String {
        URL(string: address)?.host() ?? address
    }
}

struct LabeledControlRow<Value: View, Trailing: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: REEDSpacing.sm) {
            Text(label)
                .font(.body)
                .foregroundStyle(REEDColor.metaText)
                .frame(width: 64, alignment: .leading)
            value()
            Spacer(minLength: REEDSpacing.xs)
            trailing()
        }
    }
}

struct CompanionJobRow: View {
    let job: ServerJob
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: REEDSpacing.sm) {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Text(displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                statusLine

                if let progressFraction {
                    REEDProgressLine(progress: progressFraction)
                        .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: REEDSpacing.xxs) {
                if isFailed, job.source.canRetry {
                    REEDIconButton("Retry", systemImage: "arrow.clockwise", size: .compact, variant: .plain, action: onRetry)
                }
                REEDIconButton(
                    isFailed ? "Remove" : "Cancel",
                    systemImage: "xmark",
                    size: .compact,
                    variant: .plain,
                    action: onCancel
                )
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
        .padding(.vertical, REEDSpacing.sm)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch job.phase {
        case .queued:
            let stageDisplay = ServerJobStageDisplay.describe(isQueued: true, stage: nil, done: nil, total: nil)
            REEDStatusLine(
                text: stageDisplay.text,
                symbolName: stageDisplay.symbol,
                isSpinning: false,
                tone: .active,
                lineLimit: 1
            )
        case let .running(stage, done, total):
            let stageDisplay = ServerJobStageDisplay.describe(
                isQueued: false,
                stage: stage,
                done: done,
                total: total
            )
            REEDStatusLine(
                text: stageDisplay.text,
                symbolName: stageDisplay.symbol,
                isSpinning: stageDisplay.fraction == nil,
                tone: .active,
                lineLimit: 1
            )
        case .retrying:
            REEDStatusLine(
                text: "Checking server progress",
                symbolName: "arrow.clockwise",
                isSpinning: true,
                tone: .active,
                lineLimit: 1
            )
        case let .failed(error, _):
            REEDStatusLine(
                text: formattedFailureSummary(error.summary),
                symbolName: "exclamationmark.triangle",
                tone: .failed,
                lineLimit: 2
            )
        case .succeeded:
            REEDStatusLine(
                text: "Done",
                symbolName: "checkmark.circle",
                tone: .neutral,
                lineLimit: 1
            )
        }
    }

    private var progressFraction: Double? {
        guard case let .running(stage, done, total) = job.phase else {
            return nil
        }
        return ServerJobStageDisplay.describe(isQueued: false, stage: stage, done: done, total: total).fraction
    }

    private var isFailed: Bool {
        if case .failed = job.phase {
            return true
        }
        return false
    }

    private var displayTitle: String {
        let raw = job.title
        if raw.hasPrefix("https://") {
            let stripped = String(raw.dropFirst("https://".count))
            return stripped.hasPrefix("www.") ? String(stripped.dropFirst(4)) : stripped
        }
        if raw.hasPrefix("http://") {
            let stripped = String(raw.dropFirst("http://".count))
            return stripped.hasPrefix("www.") ? String(stripped.dropFirst(4)) : stripped
        }
        return raw
    }

    private func formattedFailureSummary(_ summary: String) -> String {
        let lowered = summary.lowercased()
        if lowered.contains("connect to server") || lowered.contains("server is offline") {
            return "Could not prepare this item"
        }
        return summary
    }
}
