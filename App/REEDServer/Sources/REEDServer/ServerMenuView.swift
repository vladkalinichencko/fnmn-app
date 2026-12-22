import AppKit
import CoreImage.CIFilterBuiltins
import REEDDesignSystem
import REEDServerCore
import SwiftUI

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var expandedJobID: String?
    @State private var showsPairing: Bool
    @State private var jobsContentHeight: CGFloat = 0

    init(
        coordinator: ServerCoordinator,
        initialExpandedJobID: String? = nil,
        initialShowsPairing: Bool = false
    ) {
        self.coordinator = coordinator
        self._expandedJobID = State(initialValue: initialExpandedJobID)
        self._showsPairing = State(initialValue: initialShowsPairing)
    }

    private var state: ServerState {
        coordinator.state
    }

    private var visibleJobs: [ServerJob] {
        ServerSelectors.visibleJobs(in: state)
    }

    private var pairingTaskID: String {
        let address = state.serverPhase.snapshot?.preferredAddress ?? ""
        return "\(showsPairing)-\(address)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            headerSection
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
            if showsPairing {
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
                if ServerSelectors.canStopServer(in: state) {
                    REEDIconButton("Stop Server", systemImage: "stop.fill", size: .compact, variant: .glass) {
                        coordinator.stopServer()
                    }
                } else {
                    REEDIconButton(
                        "Start Server",
                        systemImage: "play.fill",
                        size: .compact,
                        variant: .glassProminent,
                        isDisabled: !ServerSelectors.canStartServer(in: state)
                    ) {
                        coordinator.startServer()
                    }
                }

                REEDIconButton(
                    "Restart Server",
                    systemImage: "arrow.trianglehead.2.clockwise",
                    size: .compact,
                    variant: .glass,
                    isDisabled: !ServerSelectors.canRestartServer(in: state)
                ) {
                    coordinator.restartServer()
                }

                if case .refreshing = state.serverPhase {
                    REEDGlassSpinner()
                } else {
                    REEDIconButton("Refresh Status", systemImage: "arrow.clockwise", size: .compact, variant: .glass) {
                        coordinator.refresh()
                    }
                }
            }
        }
        .padding(.horizontal, REEDSpacing.sm)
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
        case let .failed(error, retryAction):
            REEDNoticeBanner(
                message: error.summary,
                tone: .error,
                actionTitle: retryAction.buttonTitle,
                onAction: {
                    coordinator.retryUtilityAction(retryAction)
                }
            )
            .contextMenu {
                Button("Copy Error Details", systemImage: "doc.on.doc") {
                    coordinator.copyDiagnostic(error.developerReport)
                }
            }
        }
    }

    private var jobsSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                ForEach(visibleJobs) { job in
                    JobRowView(
                        job: job,
                        isExpanded: expandedJobID == job.id,
                        onToggleExpand: {
                            withAnimation(REEDMotion.snappy) {
                                expandedJobID = expandedJobID == job.id ? nil : job.id
                            }
                        },
                        onRetry: {
                            coordinator.retryJob(id: job.id)
                        },
                        onCancel: {
                            coordinator.cancelJob(id: job.id)
                        },
                        onOpenLogs: {
                            coordinator.openServerLogs()
                        },
                        onCopyError: { report in
                            coordinator.copyDiagnostic(report)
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
        .scrollDisabled(jobsContentHeight <= REEDMetrics.jobsMaxHeight)
        .frame(height: resolvedJobsHeight)
    }

    private var resolvedJobsHeight: CGFloat {
        if jobsContentHeight > 0 {
            return min(jobsContentHeight, REEDMetrics.jobsMaxHeight)
        }
        let estimated = CGFloat(visibleJobs.count) * 42
        return min(max(estimated, 42), REEDMetrics.jobsMaxHeight)
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if showsNarrationInstall {
                REEDRow(
                    alignment: .center,
                    spacing: REEDSpacing.sm,
                    horizontalPadding: REEDSpacing.sm,
                    verticalPadding: 5
                ) {
                    Image(systemName: "waveform")
                        .font(.body)
                        .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)
                        .foregroundStyle(.secondary)
                } content: {
                    Text("Audio Narration")
                        .font(.body)
                        .foregroundStyle(.primary)
                } trailing: {
                    if coordinator.isInstallingNarration {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("Install") {
                            coordinator.installNarration()
                        }
                        .reedSystemButton(prominent: true)
                        .controlSize(.small)
                    }
                }
            }

            Button {
                withAnimation(REEDMotion.snappy) {
                    showsPairing.toggle()
                }
            } label: {
                REEDRow(
                    alignment: .center,
                    spacing: REEDSpacing.sm,
                    horizontalPadding: REEDSpacing.sm,
                    verticalPadding: 7
                ) {
                    Image(systemName: "qrcode")
                        .font(.body)
                        .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)
                        .foregroundStyle(.secondary)
                } content: {
                    Text("Pair Device")
                        .font(.body)
                        .foregroundStyle(.primary)
                } trailing: {
                    REEDDisclosureChevron(open: showsPairing)
                }
            }
            .buttonStyle(.plain)
            .reedHoverRow()

            if showsPairing {
                pairingContent
                    .padding(.vertical, REEDSpacing.xs)
            }

            sectionDivider
                .padding(.vertical, REEDSpacing.xs)

            HStack(spacing: REEDSpacing.sm) {
                Menu {
                    Button("Open Library Folder", systemImage: "folder") {
                        coordinator.openCloudFolder()
                    }
                    Button("Open Logs", systemImage: "doc.text") {
                        coordinator.openServerLogs()
                    }
                    Button("Copy Token", systemImage: "key") {
                        coordinator.copyToken()
                    }
                    Divider()
                    Button("Restart Server", systemImage: "arrow.trianglehead.2.clockwise") {
                        coordinator.restartServer()
                    }
                    .disabled(!ServerSelectors.canRestartServer(in: state))
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                        .font(.body)
                        .foregroundStyle(.primary)
                        .padding(.horizontal, REEDSpacing.sm)
                        .padding(.vertical, REEDMetrics.listRowSpacing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .tint(.secondary)
                .menuIndicator(.hidden)
                .fixedSize()
                .reedHoverRow()

                Spacer(minLength: REEDSpacing.sm)

                Button("Quit") {
                    coordinator.stopAllTasks()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.horizontal, REEDSpacing.sm)
                .padding(.vertical, REEDMetrics.listRowSpacing)
                .contentShape(.rect)
                .reedHoverRow()
            }
        }
    }

    private var sectionDivider: some View {
        Divider()
            .opacity(0.5)
            .padding(.horizontal, REEDSpacing.sm)
    }

    private var showsNarrationInstall: Bool {
        guard case let .running(snapshot) = state.serverPhase else {
            return false
        }
        if case .unavailable = snapshot.narration {
            return true
        }
        return false
    }

    private var needsTailscaleSetup: Bool {
        guard let snapshot = state.serverPhase.snapshot else {
            return false
        }
        if case .offline = snapshot.tailscale {
            return true
        }
        return false
    }

    @ViewBuilder
    private var pairingContent: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            if let link = coordinator.pairingLink {
                HStack(alignment: .center, spacing: REEDSpacing.md) {
                    if let qrImage = Self.makeQRCode(from: link) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(
                                width: REEDMetrics.qrSize,
                                height: REEDMetrics.qrSize
                            )
                            .padding(REEDMetrics.listRowSpacing)
                            .background {
                                RoundedRectangle(cornerRadius: REEDRadius.qr)
                                    .fill(Color.white)
                            }
                    }

                    VStack(alignment: .leading, spacing: REEDSpacing.sm) {
                        Button {
                            if let url = URL(string: link) {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Text("Open in REED")
                                .frame(maxWidth: .infinity)
                        }
                        .reedSystemButton(prominent: true)

                        Button {
                            coordinator.copyPairingLink()
                        } label: {
                            Text("Copy Link")
                                .frame(maxWidth: .infinity)
                        }
                        .reedSystemButton()
                    }
                }
            } else {
                Text("Start the server to pair")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if needsTailscaleSetup {
                Button {
                    openTailscaleSetup()
                } label: {
                    Text("Set Up Tailscale")
                        .frame(maxWidth: .infinity)
                }
                .reedSystemButton()
            }
        }
        .padding(REEDSpacing.md)
        .reedSurface(.subtle(cornerRadius: REEDRadius.serverCard))
    }

    private func openTailscaleSetup() {
        let appURL = URL(fileURLWithPath: "/Applications/Tailscale.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.open(appURL)
        } else if let downloadURL = URL(string: "https://tailscale.com/download/mac") {
            NSWorkspace.shared.open(downloadURL)
        }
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
            size: NSSize(
                width: REEDMetrics.qrSize,
                height: REEDMetrics.qrSize
            )
        )
    }
}

private struct JobRowView: View {
    let job: ServerJob
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onRetry: () -> Void
    let onCancel: () -> Void
    let onOpenLogs: () -> Void
    let onCopyError: (String) -> Void

    var body: some View {
        REEDJobRow(
            title: displayTitle,
            symbolName: phaseSymbolName,
            statusText: statusText,
            tone: tone,
            progress: rowProgress,
            isExpanded: isExpanded,
            onToggleExpand: onToggleExpand
        ) {
            expandedControls
        }
        .contextMenu {
            if isActive {
                Button("Cancel", systemImage: "xmark.circle", role: .destructive) {
                    onCancel()
                }
            }
            if isFailed, job.source.canRetry {
                Button("Retry", systemImage: "arrow.clockwise") {
                    onRetry()
                }
            }
            if let report = diagnosticReport {
                Button("Copy Error Details", systemImage: "doc.on.doc") {
                    onCopyError(report)
                }
            }
            Button("Open Logs", systemImage: "doc.text") {
                onOpenLogs()
            }
        }
    }

    private var expandedControls: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            Text(detailLine)
                .font(.subheadline)
                .foregroundStyle(isFailed ? REEDColor.accent : .secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: REEDSpacing.sm) {
                if isActive {
                    Button("Cancel", role: .destructive) {
                        onCancel()
                    }
                    .reedSystemButton()
                    .controlSize(.small)
                } else if isFailed, job.source.canRetry {
                    Button("Retry") {
                        onRetry()
                    }
                    .reedSystemButton(prominent: true)
                    .controlSize(.small)
                }

                Button("Open Log") {
                    onOpenLogs()
                }
                .reedSystemButton()
                .controlSize(.small)

                Spacer(minLength: 0)
            }
        }
        .padding(.top, REEDSpacing.xxs)
    }

    private var rowProgress: REEDJobProgress {
        if case let .running(_, done, total) = job.phase {
            if let done, let total, total > 0 {
                return .determinate(done: done, total: total)
            }
            return .indeterminate
        }
        return .none
    }

    private var tone: REEDJobTone {
        switch job.phase {
        case .running, .retrying:
            return .active
        case .failed:
            return .failed
        case .queued, .succeeded:
            return .neutral
        }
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

    private var phaseSymbolName: String {
        switch job.phase {
        case .running:
            return "arrow.down.circle.fill"
        case .retrying:
            return "arrow.clockwise.circle.fill"
        case .queued:
            return "clock"
        case .succeeded:
            return "checkmark.circle"
        case .failed:
            return "exclamationmark.circle.fill"
        }
    }

    private var isActive: Bool {
        switch job.phase {
        case .queued, .running, .retrying:
            return true
        case .succeeded, .failed:
            return false
        }
    }

    private var isFailed: Bool {
        if case .failed = job.phase {
            return true
        }
        return false
    }

    private var statusText: String {
        switch job.phase {
        case .queued:
            return "Queued"
        case let .running(stage, done, total):
            if let done, let total, total > 0 {
                return "\(done)/\(total)"
            }
            return formattedStage(stage)
        case .retrying:
            return "Retrying"
        case .succeeded:
            return "Done"
        case .failed:
            return "Failed"
        }
    }

    private var detailLine: String {
        switch job.phase {
        case .queued:
            return "Waiting in queue"
        case let .running(stage, done, total):
            if let done, let total, total > 0 {
                return "\(formattedStage(stage)) \(done) of \(total)"
            }
            return formattedStage(stage)
        case .retrying:
            return "Resubmitting job"
        case let .succeeded(warnings):
            return warnings.first?.summary ?? "Delivered to library"
        case let .failed(error, _):
            return error.summary
        }
    }

    private var diagnosticReport: String? {
        switch job.phase {
        case let .succeeded(warnings):
            return warnings.first?.developerReport
        case let .failed(error, _):
            return error.developerReport
        case .queued, .running, .retrying:
            return nil
        }
    }

    private func formattedStage(_ stage: String?) -> String {
        guard let stage else {
            return "Running"
        }
        let trimmed = stage.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Running"
        }
        switch trimmed.lowercased() {
        case "ocr":
            return "OCR"
        case "assembly":
            return "Assembling"
        case "fetchingpage":
            return "Fetching page"
        case "downloading":
            return "Downloading"
        default:
            return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
        }
    }
}
