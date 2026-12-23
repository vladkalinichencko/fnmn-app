import AppKit
import CoreImage.CIFilterBuiltins
import struct REEDCore.ServerJobStageDisplay
import REEDDesignSystem
import REEDServerCore
import SwiftUI

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var showsFunnelDetails = false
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
                sectionDivider
                jobsSection
            }

            sectionDivider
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
                    .font(.subheadline)
                    .foregroundStyle(statusColor)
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
            let displayHost = formattedHost(snapshot.preferredAddress)

            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Button {
                    withAnimation(REEDMotion.snappy) {
                        showsFunnelDetails.toggle()
                    }
                } label: {
                    HStack(spacing: REEDSpacing.xs) {
                        Circle()
                            .fill(isFunnelHealthy ? Color.primary.opacity(0.65) : REEDColor.accent)
                            .frame(width: 6, height: 6)
                        Text(isFunnelHealthy ? displayHost : "Funnel offline")
                            .font(.subheadline)
                            .foregroundStyle(isFunnelHealthy ? .secondary : REEDColor.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: REEDSpacing.xs)
                        REEDDisclosureChevron(open: showsFunnelDetails, width: 14)
                    }
                    .padding(.horizontal, REEDSpacing.sm)
                    .padding(.vertical, REEDSpacing.xs)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .reedHoverRow()
                .help("Show Funnel and hostname details")

                if showsFunnelDetails {
                    HStack(spacing: REEDSpacing.xs) {
                        Text(snapshot.preferredAddress)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: REEDSpacing.xs)
                        REEDIconButton("Copy Address", systemImage: "doc.on.doc", size: .compact, variant: .plain) {
                            coordinator.copyServerAddress()
                        }
                        if !isFunnelHealthy {
                            REEDIconButton(
                                "Restart Funnel and Server",
                                systemImage: "arrow.trianglehead.2.clockwise",
                                size: .compact,
                                variant: .glassProminent
                            ) {
                                coordinator.restartServer()
                            }
                        }
                    }
                    .padding(.horizontal, REEDSpacing.sm)
                    .padding(.vertical, REEDSpacing.xs)
                    .reedSurface(.subtle(cornerRadius: REEDRadius.row))
                }
            }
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
            Button {
                showsPairingPopover.toggle()
            } label: {
                Label("Pair Device", systemImage: "qrcode")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, REEDSpacing.sm)
                    .padding(.vertical, REEDMetrics.listRowSpacing)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .reedHoverRow()
            .help("Show pairing QR code")
            .popover(isPresented: $showsPairingPopover, arrowEdge: .bottom) {
                pairingPopoverContent
            }

            Spacer(minLength: REEDSpacing.sm)
        }
    }

    private var pairingPopoverContent: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            Text("Pair Device")
                .font(.headline)

            if let link = coordinator.pairingLink, let qrImage = Self.makeQRCode(from: link) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 148, height: 148)
                    .padding(REEDSpacing.sm)
                    .background {
                        RoundedRectangle(cornerRadius: REEDRadius.qr)
                            .fill(Color.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                HStack(spacing: REEDSpacing.sm) {
                    Button {
                        if let url = URL(string: link) {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Text("Open in REED")
                            .frame(maxWidth: .infinity)
                    }
                    .reedSystemButton(prominent: true)
                    .help("Open pairing link in REED on this Mac")

                    REEDIconButton("Copy Setup Link", systemImage: "doc.on.doc", size: .control, variant: .glass) {
                        coordinator.copyPairingLink()
                    }
                }
            } else {
                Text("Start the server to generate a pairing code.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(REEDSpacing.gap)
        .frame(width: 240)
    }

    private var sectionDivider: some View {
        Divider()
            .opacity(0.5)
            .padding(.horizontal, REEDSpacing.sm)
    }

    private func formattedHost(_ address: String) -> String {
        URL(string: address)?.host() ?? address
    }

    private var statusColor: Color {
        switch state.serverPhase {
        case .failed:
            return REEDColor.accent
        case .running, .refreshing, .changing, .offline, .idle:
            return .secondary
        }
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
            size: NSSize(width: 148, height: 148)
        )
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
                    REEDProgressLine(
                        progress: progressFraction,
                        color: .secondary
                    )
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
        .reedHoverRow()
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
