import AppKit
import CoreImage.CIFilterBuiltins
import struct REEDCore.ServerJobStageDisplay
import REEDDesignSystem
import REEDServerCore
import SwiftUI

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var showsPairingPopover = false
    @State private var showsModules = false
    @State private var jobsContentHeight: CGFloat = 0

    private static let maxVisibleRows = 10
    private static let estimatedRowHeight: CGFloat = 56
    private static let maxJobsHeight: CGFloat = CGFloat(maxVisibleRows) * estimatedRowHeight

    init(coordinator: ServerCoordinator) {
        self.coordinator = coordinator
    }

    private var state: ServerState {
        coordinator.state
    }

    private var visibleJobs: [ServerJob] {
        ServerSelectors.visibleJobs(in: state)
    }

    private var visibleFailedJobs: [ServerJob] {
        ServerSelectors.visibleFailedJobs(in: state)
    }

    private var isHeaderBusy: Bool {
        switch state.serverPhase {
        case .refreshing, .changing:
            return true
        case .idle, .running, .offline, .failed:
            return false
        }
    }

    private var pairingTaskID: String {
        let address = state.serverPhase.snapshot?.preferredAddress ?? ""
        return "\(showsPairingPopover)-\(address)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            headerSection
            checksSection
            connectionSection
            noticeSection

            if !visibleJobs.isEmpty {
                jobsSection
            }

            footerSection
        }
        .padding(REEDSpacing.gap)
        .frame(width: REEDMetrics.popoverWidth)
        .tint(REEDColor.accent)
        .onAppear {
            coordinator.setPopoverOpen(true)
        }
        .onDisappear {
            coordinator.setPopoverOpen(false)
        }
        .task(id: pairingTaskID) {
            if showsPairingPopover {
                coordinator.loadPairingLink()
            }
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            HStack(alignment: .center, spacing: REEDSpacing.sm) {
                VStack(alignment: .leading, spacing: REEDSpacing.xxs) {
                    Text("REED Companion")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(ServerSelectors.statusTitle(for: state))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }

                Spacer(minLength: REEDSpacing.sm)

                REEDGlassGroup(spacing: REEDMetrics.listRowSpacing) {
                    if isHeaderBusy {
                        REEDGlassSpinner()
                    }

                    ForEach(ServerSelectors.headerActions(for: state)) { action in
                        REEDIconButton(
                            action.title,
                            systemImage: action.symbolName,
                            size: .compact,
                            variant: action.isProminent ? .glassProminent : .glass,
                            isDisabled: action.isDisabled
                        ) {
                            performHeaderAction(action.kind)
                        }
                    }
                }
            }

            if let reason = ServerSelectors.statusReason(for: state) {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(REEDColor.metaText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
    }

    private func performHeaderAction(_ kind: ServerHeaderActionKind) {
        switch kind {
        case .refresh:
            coordinator.refresh()
        case .start:
            coordinator.startServer()
        case .stop:
            coordinator.stopServer()
        case .restart:
            coordinator.restartServer()
        case .stopAndQuit:
            coordinator.quitAndStopServer {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private var checksSection: some View {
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

    private var connectionSection: some View {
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

    @ViewBuilder
    private var noticeSection: some View {
        switch state.noticePhase {
        case .none:
            EmptyView()
        case let .info(_, message):
            REEDNoticeBanner(
                message: message,
                tone: .info,
                onDismiss: {
                    coordinator.dismissNotice()
                }
            )
        case let .failed(error, _):
            REEDNoticeBanner(
                message: error.summary,
                tone: .error,
                onDismiss: {
                    coordinator.dismissNotice()
                }
            )
        }
    }

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if !visibleFailedJobs.isEmpty {
                HStack(spacing: REEDSpacing.sm) {
                    Text("Queue")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)

                    Spacer(minLength: REEDSpacing.xs)

                    Button("Clear Failed") {
                        coordinator.clearFailedJobs()
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(REEDColor.metaText)
                    .help("Remove failed items from the queue")
                }
                .padding(.horizontal, REEDSpacing.sm)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    ForEach(visibleJobs) { job in
                        CompanionJobRow(
                            job: job,
                            onRetry: {
                                coordinator.retryJob(id: job.id)
                            },
                            onCancel: {
                                coordinator.cancelJob(id: job.id)
                            }
                        )
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    jobsContentHeight = newHeight
                }
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(jobsContentHeight <= Self.maxJobsHeight)
            .frame(height: resolvedJobsHeight)
        }
    }

    private var resolvedJobsHeight: CGFloat {
        if jobsContentHeight > 0 {
            return min(jobsContentHeight, Self.maxJobsHeight)
        }
        let estimated = CGFloat(min(visibleJobs.count, Self.maxVisibleRows)) * Self.estimatedRowHeight
        return min(max(estimated, Self.estimatedRowHeight), Self.maxJobsHeight)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: {
                state.launchAtLogin.isEnabled
            },
            set: { enabled in
                coordinator.setLaunchAtLogin(enabled: enabled)
            }
        )
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            HStack(spacing: REEDSpacing.sm) {
                REEDGlassGroup(spacing: REEDMetrics.listRowSpacing) {
                    REEDIconButton("Pair Device", systemImage: "qrcode", size: .compact, variant: .glass) {
                        showsPairingPopover.toggle()
                    }
                    .popover(isPresented: $showsPairingPopover, arrowEdge: .bottom) {
                        pairingPopoverContent
                    }

                    REEDCopyIconButton(
                        "Copy Diagnostic",
                        systemImage: "doc.text.magnifyingglass",
                        size: .compact,
                        variant: .glass
                    ) {
                        coordinator.copyCompanionDiagnostic()
                    }
                }

                Spacer(minLength: REEDSpacing.sm)

                Toggle("Launch at login", isOn: launchAtLoginBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                    .foregroundStyle(REEDColor.metaText)
                    .disabled(!state.launchAtLogin.isAvailable)
                    .help(launchAtLoginHelp)
            }

            if case .requiresApproval = state.launchAtLogin {
                Text("Approve REED Companion in System Settings > Login Items.")
                    .font(.caption2)
                    .foregroundStyle(REEDColor.metaText)
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
    }

    private var launchAtLoginHelp: String {
        switch state.launchAtLogin {
        case let .unavailable(reason):
            return reason
        case .requiresApproval:
            return "Approve REED Companion in System Settings > General > Login Items."
        case .unknown, .disabled, .enabled:
            return "Start REED Companion automatically when you sign in."
        }
    }

    @ViewBuilder
    private var pairingPopoverContent: some View {
        if let link = coordinator.pairingLink, let qrImage = Self.makeQRCode(from: link) {
            Image(nsImage: qrImage)
                .interpolation(.none)
                .resizable()
                .frame(width: 164, height: 164)
                .padding(REEDSpacing.md)
                .background {
                    RoundedRectangle(cornerRadius: REEDRadius.qr)
                        .fill(Color.white)
                }
                .padding(REEDSpacing.sm)
        } else {
            ProgressView()
                .padding(REEDSpacing.section)
        }
    }

    private func formattedHost(_ address: String) -> String {
        URL(string: address)?.host() ?? address
    }

    private static func makeQRCode(from text: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else {
            return nil
        }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: 164, height: 164)
        )
    }
}

private struct LabeledControlRow<Value: View, Trailing: View>: View {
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

private struct CompanionJobRow: View {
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
