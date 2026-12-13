import AppKit
import CoreImage.CIFilterBuiltins
import REEDServerCore
import SwiftUI

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var expandedJobID: String?
    @State private var showsPairing = false

    private var state: ServerState {
        coordinator.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.md) {
            headerSection
            noticeSection
            Divider()
            jobsSection
            Divider()
            utilitiesSection
        }
        .padding(ServerTheme.Spacing.lg)
        .frame(width: ServerTheme.Metrics.popoverWidth)
        .tint(ServerTheme.accent)
        .onAppear {
            coordinator.refresh()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: ServerTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("REED Server")
                    .font(.headline)
                Text(ServerSelectors.statusTitle(for: state))
                    .font(.subheadline)
                    .foregroundStyle(statusColor)
            }

            Spacer()

            HStack(spacing: 6) {
                if ServerSelectors.canStopServer(in: state) {
                    Button {
                        coordinator.stopServer()
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Stop Server")
                } else {
                    Button {
                        coordinator.startServer()
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!ServerSelectors.canStartServer(in: state))
                    .help("Start Server")
                }

                Button {
                    coordinator.restartServer()
                } label: {
                    Image(systemName: "arrow.trianglehead.2.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!ServerSelectors.canRestartServer(in: state))
                .help("Restart Server")

                if case .refreshing = state.serverPhase {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        coordinator.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Refresh Status")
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
            HStack(spacing: ServerTheme.Spacing.sm) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    coordinator.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
            }
        case let .failed(error, retryAction):
            HStack(spacing: ServerTheme.Spacing.sm) {
                Text(error.summary)
                    .font(.subheadline)
                    .foregroundStyle(ServerTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(retryAction.buttonTitle) {
                    coordinator.retryUtilityAction(retryAction)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .contextMenu {
                Button("Copy Error Details", systemImage: "doc.on.doc") {
                    coordinator.copyDiagnostic(error.developerReport)
                }
            }
        }
    }

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            if state.jobs.isEmpty {
                Text("No active or recent jobs")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, ServerTheme.Spacing.xs)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
                        ForEach(state.jobs) { job in
                            JobRowView(
                                job: job,
                                isExpanded: expandedJobID == job.id,
                                onToggleExpand: {
                                    expandedJobID = expandedJobID == job.id ? nil : job.id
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
                }
                .frame(maxHeight: ServerTheme.Metrics.jobsMaxHeight)
            }
        }
    }

    private var utilitiesSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
            if showsNarrationInstall {
                HStack(spacing: ServerTheme.Spacing.sm) {
                    menuRowLabel("Audio Narration", systemImage: "waveform")
                    Spacer()
                    if coordinator.isInstallingNarration {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button("Install") {
                            coordinator.installNarration()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }

            DisclosureGroup(isExpanded: $showsPairing) {
                pairingContent
                    .padding(.top, ServerTheme.Spacing.sm)
            } label: {
                menuRowLabel("Pair Device", systemImage: "qrcode")
            }
            .onChange(of: showsPairing) { _, isOpen in
                if isOpen {
                    coordinator.loadPairingLink()
                }
            }

            menuActionRow("Open Library Folder", systemImage: "folder") {
                coordinator.openCloudFolder()
            }

            menuActionRow("Open Logs", systemImage: "doc.text") {
                coordinator.openServerLogs()
            }

            Divider()
                .padding(.vertical, ServerTheme.Spacing.xs)

            menuActionRow("Quit REED Server", systemImage: "power") {
                coordinator.stopAllTasks()
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private var showsNarrationInstall: Bool {
        guard let snapshot = state.serverPhase.snapshot else {
            return false
        }
        if case .unavailable = snapshot.narration {
            return true
        }
        return false
    }

    @ViewBuilder
    private var pairingContent: some View {
        if let link = coordinator.pairingLink {
            HStack(alignment: .center, spacing: ServerTheme.Spacing.md) {
                if let qrImage = Self.makeQRCode(from: link) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: ServerTheme.Metrics.qrSize, height: ServerTheme.Metrics.qrSize)
                        .clipShape(.rect(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                    Button("Open in REED") {
                        if let url = URL(string: link) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Copy Setup Link") {
                        coordinator.copyPairingLink()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Copy Token") {
                        coordinator.copyToken()
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
            }
        } else {
            Text("Start the server to pair a device")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func menuRowLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: ServerTheme.Spacing.sm) {
            Image(systemName: systemImage)
                .frame(width: ServerTheme.Metrics.iconColumnWidth, alignment: .center)
                .foregroundStyle(.secondary)
            Text(title)
                .foregroundStyle(.primary)
        }
    }

    private func menuActionRow(
        _ title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            menuRowLabel(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
        return NSImage(cgImage: cgImage, size: NSSize(width: 96, height: 96))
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
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
            Button(action: onToggleExpand) {
                HStack(alignment: .firstTextBaseline, spacing: ServerTheme.Spacing.sm) {
                    Text(job.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(isFailed ? ServerTheme.accent : .secondary)
                        .monospacedDigit()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if case let .running(_, done, total) = job.phase,
               let done,
               let total,
               total > 0 {
                ProgressView(value: Double(min(done, total)), total: Double(total))
                    .progressViewStyle(.linear)
            }

            if isExpanded {
                expandedControls
            }
        }
        .padding(.vertical, 2)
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
        HStack(spacing: ServerTheme.Spacing.sm) {
            Text(detailLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if isActive {
                Button("Cancel", role: .destructive) {
                    onCancel()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if isFailed, job.source.canRetry {
                Button("Retry") {
                    onRetry()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
            Button("Logs") {
                onOpenLogs()
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(.top, 2)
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
            return "Resubmitting"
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
        return trimmed.isEmpty ? "Running" : trimmed
    }
}
