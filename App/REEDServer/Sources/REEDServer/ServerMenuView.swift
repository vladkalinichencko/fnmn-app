import AppKit
import CoreImage.CIFilterBuiltins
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
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.md) {
            headerSection
            noticeSection

            if !visibleJobs.isEmpty {
                sectionDivider
                jobsSection
            }

            sectionDivider
            footerSection
        }
        .padding(ServerTheme.Spacing.outer)
        .frame(width: ServerTheme.Metrics.popoverWidth)
        .tint(ServerTheme.accent)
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
        HStack(alignment: .center, spacing: ServerTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("REED Server")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(ServerSelectors.statusTitle(for: state))
                    .font(.subheadline)
                    .foregroundStyle(statusColor)
            }

            Spacer(minLength: ServerTheme.Spacing.sm)

            ServerGlassGroup(spacing: 6) {
                if ServerSelectors.canStopServer(in: state) {
                    ServerHeaderIconButton(
                        systemImage: "stop.fill",
                        helpText: "Stop Server"
                    ) {
                        coordinator.stopServer()
                    }
                } else {
                    ServerHeaderIconButton(
                        systemImage: "play.fill",
                        helpText: "Start Server",
                        prominent: true,
                        isDisabled: !ServerSelectors.canStartServer(in: state)
                    ) {
                        coordinator.startServer()
                    }
                }

                ServerHeaderIconButton(
                    systemImage: "arrow.trianglehead.2.clockwise",
                    helpText: "Restart Server",
                    isDisabled: !ServerSelectors.canRestartServer(in: state)
                ) {
                    coordinator.restartServer()
                }

                if case .refreshing = state.serverPhase {
                    ServerHeaderSpinner()
                } else {
                    ServerHeaderIconButton(
                        systemImage: "arrow.clockwise",
                        helpText: "Refresh Status"
                    ) {
                        coordinator.refresh()
                    }
                }
            }
        }
        .padding(.horizontal, ServerTheme.Spacing.sm)
    }

    @ViewBuilder
    private var noticeSection: some View {
        switch state.noticePhase {
        case .none:
            EmptyView()
        case let .info(_, message):
            HStack(spacing: ServerTheme.Spacing.sm) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: ServerTheme.Spacing.xs)
                Button {
                    coordinator.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(.horizontal, ServerTheme.Spacing.md)
            .padding(.vertical, ServerTheme.Spacing.sm)
            .serverSubtleCard(cornerRadius: ServerTheme.Radius.row)
        case let .failed(error, retryAction):
            HStack(spacing: ServerTheme.Spacing.sm) {
                Text(error.summary)
                    .font(.subheadline)
                    .foregroundStyle(ServerTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: ServerTheme.Spacing.xs)
                Button(retryAction.buttonTitle) {
                    coordinator.retryUtilityAction(retryAction)
                }
                .serverSystemButton()
                .controlSize(.small)
            }
            .padding(.horizontal, ServerTheme.Spacing.md)
            .padding(.vertical, ServerTheme.Spacing.sm)
            .serverSubtleCard(cornerRadius: ServerTheme.Radius.row)
            .contextMenu {
                Button("Copy Error Details", systemImage: "doc.on.doc") {
                    coordinator.copyDiagnostic(error.developerReport)
                }
            }
        }
    }

    private var jobsSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                ForEach(visibleJobs) { job in
                    JobRowView(
                        job: job,
                        isExpanded: expandedJobID == job.id,
                        onToggleExpand: {
                            withAnimation(.snappy(duration: 0.2)) {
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
        .scrollDisabled(jobsContentHeight <= ServerTheme.Metrics.jobsMaxHeight)
        .frame(height: resolvedJobsHeight)
    }

    private var resolvedJobsHeight: CGFloat {
        if jobsContentHeight > 0 {
            return min(jobsContentHeight, ServerTheme.Metrics.jobsMaxHeight)
        }
        let estimated = CGFloat(visibleJobs.count) * 42
        return min(max(estimated, 42), ServerTheme.Metrics.jobsMaxHeight)
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
            if showsNarrationInstall {
                HStack(spacing: ServerTheme.Spacing.sm) {
                    rowLabel("Audio Narration", systemImage: "waveform")
                    Spacer(minLength: ServerTheme.Spacing.sm)
                    if coordinator.isInstallingNarration {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("Install") {
                            coordinator.installNarration()
                        }
                        .serverSystemButton(prominent: true)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, ServerTheme.Spacing.sm)
                .padding(.vertical, 5)
            }

            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    showsPairing.toggle()
                }
            } label: {
                HStack(spacing: ServerTheme.Spacing.sm) {
                    rowLabel("Pair Device", systemImage: "qrcode")
                    Spacer(minLength: ServerTheme.Spacing.sm)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsPairing ? 90 : 0))
                }
                .padding(.horizontal, ServerTheme.Spacing.sm)
                .padding(.vertical, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .serverHoverRow()

            if showsPairing {
                pairingContent
                    .padding(.vertical, ServerTheme.Spacing.xs)
            }

            sectionDivider
                .padding(.vertical, ServerTheme.Spacing.xs)

            HStack(spacing: ServerTheme.Spacing.sm) {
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
                    rowLabel("More", systemImage: "ellipsis.circle")
                        .padding(.horizontal, ServerTheme.Spacing.sm)
                        .padding(.vertical, 6)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .tint(.secondary)
                .menuIndicator(.hidden)
                .fixedSize()
                .serverHoverRow()

                Spacer(minLength: ServerTheme.Spacing.sm)

                Button("Quit") {
                    coordinator.stopAllTasks()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.horizontal, ServerTheme.Spacing.sm)
                .padding(.vertical, 6)
                .contentShape(.rect)
                .serverHoverRow()
            }
        }
    }

    private var sectionDivider: some View {
        Divider()
            .opacity(0.5)
            .padding(.horizontal, ServerTheme.Spacing.sm)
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
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.md) {
            if let link = coordinator.pairingLink {
                HStack(alignment: .center, spacing: ServerTheme.Spacing.md) {
                    if let qrImage = Self.makeQRCode(from: link) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(
                                width: ServerTheme.Metrics.qrSize,
                                height: ServerTheme.Metrics.qrSize
                            )
                            .padding(6)
                            .background {
                                RoundedRectangle(
                                    cornerRadius: ServerTheme.Radius.qr,
                                    style: .continuous
                                )
                                .fill(Color.white)
                            }
                    }

                    VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
                        Button {
                            if let url = URL(string: link) {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Text("Open in REED")
                                .frame(maxWidth: .infinity)
                        }
                        .serverSystemButton(prominent: true)

                        Button {
                            coordinator.copyPairingLink()
                        } label: {
                            Text("Copy Link")
                                .frame(maxWidth: .infinity)
                        }
                        .serverSystemButton()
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
                .serverSystemButton()
            }
        }
        .padding(ServerTheme.Spacing.md)
        .serverSubtleCard(cornerRadius: ServerTheme.Radius.card)
    }

    private func openTailscaleSetup() {
        let appURL = URL(fileURLWithPath: "/Applications/Tailscale.app")
        if FileManager.default.fileExists(atPath: appURL.path) {
            NSWorkspace.shared.open(appURL)
        } else if let downloadURL = URL(string: "https://tailscale.com/download/mac") {
            NSWorkspace.shared.open(downloadURL)
        }
    }

    private func rowLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: ServerTheme.Spacing.sm) {
            Image(systemName: systemImage)
                .font(.body)
                .frame(width: ServerTheme.Metrics.iconColumnWidth, alignment: .center)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
        }
    }

    private var statusColor: Color {
        switch state.serverPhase {
        case .failed:
            return ServerTheme.accent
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
                width: ServerTheme.Metrics.qrSize,
                height: ServerTheme.Metrics.qrSize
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

    private var contentLeadingInset: CGFloat {
        ServerTheme.Metrics.iconColumnWidth + ServerTheme.Spacing.sm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onToggleExpand) {
                HStack(alignment: .center, spacing: ServerTheme.Spacing.sm) {
                    Image(systemName: phaseSymbolName)
                        .font(.body)
                        .foregroundStyle(phaseSymbolColor)
                        .frame(
                            width: ServerTheme.Metrics.iconColumnWidth,
                            alignment: .center
                        )

                    Text(displayTitle)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: ServerTheme.Spacing.sm)

                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(statusTextColor)
                        .monospacedDigit()
                        .fixedSize()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if case let .running(_, done, total) = job.phase {
                if let done, let total, total > 0 {
                    ProgressView(
                        value: Double(min(done, total)),
                        total: Double(total)
                    )
                    .progressViewStyle(.linear)
                    .tint(ServerTheme.accent)
                    .padding(.leading, contentLeadingInset)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(ServerTheme.accent)
                        .padding(.leading, contentLeadingInset)
                }
            }

            if isExpanded {
                expandedControls
                    .padding(.leading, contentLeadingInset)
            }
        }
        .padding(.horizontal, ServerTheme.Spacing.sm)
        .padding(.vertical, 8)
        .background {
            if isExpanded {
                RoundedRectangle(
                    cornerRadius: ServerTheme.Radius.row,
                    style: .continuous
                )
                .fill(.primary.opacity(0.05))
            }
        }
        .serverHoverRow()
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
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            Text(detailLine)
                .font(.subheadline)
                .foregroundStyle(isFailed ? ServerTheme.accent : .secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: ServerTheme.Spacing.sm) {
                if isActive {
                    Button("Cancel", role: .destructive) {
                        onCancel()
                    }
                    .serverSystemButton()
                    .controlSize(.small)
                } else if isFailed, job.source.canRetry {
                    Button("Retry") {
                        onRetry()
                    }
                    .serverSystemButton(prominent: true)
                    .controlSize(.small)
                }

                Button("Open Log") {
                    onOpenLogs()
                }
                .serverSystemButton()
                .controlSize(.small)

                Spacer(minLength: 0)
            }
        }
        .padding(.top, 2)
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

    private var phaseSymbolColor: Color {
        switch job.phase {
        case .running, .retrying, .failed:
            return ServerTheme.accent
        case .queued, .succeeded:
            return .secondary
        }
    }

    private var statusTextColor: Color {
        switch job.phase {
        case .running, .retrying, .failed:
            return ServerTheme.accent
        case .queued, .succeeded:
            return .secondary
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
