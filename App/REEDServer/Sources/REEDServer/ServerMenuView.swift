import AppKit
import CoreImage.CIFilterBuiltins
import struct REEDCore.ServerJobStageDisplay
import REEDDesignSystem
import REEDServerCore
import SwiftUI

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var showsPairingPopover = false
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

    private var pairingTaskID: String {
        let address = state.serverPhase.snapshot?.preferredAddress ?? ""
        return "\(showsPairingPopover)-\(address)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            headerSection
            funnelSection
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
                if case .failed = state.serverPhase {
                    REEDIconButton(
                        "Restart Server",
                        systemImage: "arrow.trianglehead.2.clockwise",
                        size: .compact,
                        variant: .glassProminent
                    ) {
                        coordinator.restartServer()
                    }
                } else {
                    if case .refreshing = state.serverPhase {
                        REEDGlassSpinner()
                    } else {
                        REEDIconButton("Refresh Status", systemImage: "arrow.clockwise", size: .compact, variant: .glass) {
                            coordinator.refresh()
                        }
                    }

                    REEDIconButton(
                        "Restart Server",
                        systemImage: "arrow.trianglehead.2.clockwise",
                        size: .compact,
                        variant: .glass,
                        isDisabled: !ServerSelectors.canRestartServer(in: state) && !ServerSelectors.canStartServer(in: state)
                    ) {
                        if ServerSelectors.canRestartServer(in: state) {
                            coordinator.restartServer()
                        } else {
                            coordinator.startServer()
                        }
                    }
                }

                REEDIconButton("Stop Server and Quit", systemImage: "power", size: .compact, variant: .glass) {
                    coordinator.quitAndStopServer {
                        NSApplication.shared.terminate(nil)
                    }
                }
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
    }

    @ViewBuilder
    private var funnelSection: some View {
        if let snapshot = state.serverPhase.snapshot {
            let isFunnelHealthy: Bool = {
                if case .connected = snapshot.tailscale {
                    return true
                }
                return false
            }()

            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                HStack(spacing: REEDSpacing.sm) {
                    Text("Address")
                        .font(.subheadline)
                        .foregroundStyle(REEDColor.metaText)
                        .frame(width: 56, alignment: .leading)
                    Text(isFunnelHealthy ? formattedHost(snapshot.preferredAddress) : "Funnel offline")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(isFunnelHealthy ? "Server address: \(snapshot.preferredAddress)" : "Tailscale Funnel is offline")
                    Spacer(minLength: REEDSpacing.xs)
                    if !isFunnelHealthy {
                        REEDIconButton(
                            "Restart Funnel and Server",
                            systemImage: "arrow.trianglehead.2.clockwise",
                            size: .compact,
                            variant: .plain
                        ) {
                            coordinator.restartServer()
                        }
                    }
                    CopyIconButton(help: "Copy server address", systemImage: "doc.on.doc") {
                        coordinator.copyServerAddress()
                    }
                }

                HStack(spacing: REEDSpacing.sm) {
                    Text("Token")
                        .font(.subheadline)
                        .foregroundStyle(REEDColor.metaText)
                        .frame(width: 56, alignment: .leading)
                    Text("••••••••••••")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                        .help("Access token for manual device setup")
                    Spacer(minLength: REEDSpacing.xs)
                    CopyIconButton(help: "Copy access token", systemImage: "doc.on.doc") {
                        coordinator.copyToken()
                    }
                }
            }
            .padding(.horizontal, REEDSpacing.sm)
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

    private var resolvedJobsHeight: CGFloat {
        if jobsContentHeight > 0 {
            return min(jobsContentHeight, Self.maxJobsHeight)
        }
        let estimated = CGFloat(min(visibleJobs.count, Self.maxVisibleRows)) * Self.estimatedRowHeight
        return min(max(estimated, Self.estimatedRowHeight), Self.maxJobsHeight)
    }

    private var footerSection: some View {
        HStack(spacing: REEDSpacing.sm) {
            REEDIconButton("Pair Device", systemImage: "qrcode", size: .compact, variant: .glass) {
                showsPairingPopover.toggle()
            }
            .popover(isPresented: $showsPairingPopover, arrowEdge: .bottom) {
                pairingPopoverContent
            }

            Spacer(minLength: REEDSpacing.sm)
        }
        .padding(.horizontal, REEDSpacing.sm)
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

private struct CopyIconButton: View {
    let help: String
    let systemImage: String
    let action: () -> Void

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            action()
            withAnimation(REEDMotion.snappy) {
                didCopy = true
            }
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else {
                    return
                }
                withAnimation(REEDMotion.snappy) {
                    didCopy = false
                }
            }
        } label: {
            Image(systemName: didCopy ? "checkmark" : systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: REEDMetrics.headerButtonSize, height: REEDMetrics.headerButtonSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(help)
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
