import AppKit
import REEDServerCore
import SwiftUI
import UniformTypeIdentifiers

struct ServerMenuView: View {
    let coordinator: ServerCoordinator

    @State private var isDropTargeted = false

    private var state: ServerState {
        coordinator.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.md) {
            headerSection
            noticeBanner
            serverControlSection
            statusReadoutSection
            importSection
            jobsSection
            Divider()
            utilitiesSection
        }
        .padding(ServerTheme.Spacing.md)
        .frame(width: ServerTheme.Metrics.popoverWidth)
        .tint(ServerTheme.accent)
        .onAppear {
            coordinator.refresh()
        }
    }

    private var headerSection: some View {
        HStack(spacing: ServerTheme.Spacing.sm) {
            Circle()
                .fill(statusDotColor)
                .frame(
                    width: ServerTheme.Metrics.statusDotSize,
                    height: ServerTheme.Metrics.statusDotSize
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("REED Server")
                    .font(.headline)
                Text(ServerSelectors.statusTitle(for: state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if case .refreshing = state.serverPhase {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    coordinator.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh Server Status")
            }
        }
    }

    @ViewBuilder
    private var noticeBanner: some View {
        switch state.noticePhase {
        case .none:
            EmptyView()
        case let .info(_, message):
            HStack(spacing: ServerTheme.Spacing.sm) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(ServerTheme.accent)
                Text(message)
                    .font(.caption)
                Spacer()
                Button {
                    coordinator.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
            .padding(ServerTheme.Spacing.sm)
            .background(
                RoundedRectangle(cornerRadius: ServerTheme.Radius.sm)
                    .fill(ServerTheme.surfaceBackground)
            )
        case let .failed(error, retryAction):
            DiagnosticBanner(
                severity: .error,
                summary: error.summary,
                retryTitle: retryAction.buttonTitle,
                onRetry: {
                    coordinator.retryUtilityAction(retryAction)
                },
                onCopy: {
                    coordinator.copyDiagnostic(error.developerReport)
                }
            )
        }
    }

    private var serverControlSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            HStack(spacing: ServerTheme.Spacing.sm) {
                if ServerSelectors.canStopServer(in: state) {
                    Button("Stop") {
                        coordinator.stopServer()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Start Server") {
                        coordinator.startServer()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ServerSelectors.canStartServer(in: state))
                }

                Button("Restart") {
                    coordinator.restartServer()
                }
                .buttonStyle(.bordered)
                .disabled(!ServerSelectors.canRestartServer(in: state))
            }
            .controlSize(.small)

            if case let .changing(action, _, _) = state.serverPhase {
                HStack(spacing: ServerTheme.Spacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                    Text(action.progressLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if case let .failed(error, retryAction, _) = state.serverPhase {
                DiagnosticBanner(
                    severity: .error,
                    summary: error.summary,
                    retryTitle: retryAction.buttonTitle,
                    onRetry: {
                        coordinator.retryServerAction(retryAction)
                    },
                    onCopy: {
                        coordinator.copyDiagnostic(error.developerReport)
                    }
                )
            }
        }
    }

    private var statusReadoutSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            StatusRow(
                label: "Local",
                value: localStatusText,
                isHealthy: state.serverPhase.snapshot?.isLocalHealthy == true
            )

            StatusRow(
                label: "Tailscale",
                value: tailscaleStatusText,
                isHealthy: isTailscaleConnected
            )

            narrationStatusRow

            HStack(spacing: ServerTheme.Spacing.sm) {
                Button {
                    coordinator.copyServerAddress()
                } label: {
                    Label("Copy Server Address", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(ServerSelectors.preferredAddress(for: state) == nil)

                Button {
                    coordinator.copyToken()
                } label: {
                    Label("Copy Token", systemImage: "key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(ServerTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.md)
                .fill(ServerTheme.surfaceBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.md)
                .stroke(ServerTheme.border, lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private var narrationStatusRow: some View {
        if let snapshot = state.serverPhase.snapshot {
            switch snapshot.narration {
            case let .ready(model, backend):
                let shortModel = model.split(separator: "/").last.map(String.init) ?? model
                StatusRow(
                    label: "Narration",
                    value: "\(backend) · \(shortModel)",
                    isHealthy: true
                )
            case let .unavailable(_, backend, reason):
                VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                    StatusRow(
                        label: "Narration",
                        value: "\(backend) unavailable",
                        isHealthy: false
                    )
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case let .unknown(error):
                VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                    StatusRow(
                        label: "Narration",
                        value: error.summary,
                        isHealthy: false
                    )
                    Button("Copy Error") {
                        coordinator.copyDiagnostic(error.developerReport)
                    }
                    .buttonStyle(.link)
                    .font(.caption2)
                }
            }
        } else {
            StatusRow(
                label: "Narration",
                value: "Not checked",
                isHealthy: false
            )
        }
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            Text("Add Website or File")
                .font(.subheadline)
                .fontWeight(.semibold)

            HStack(spacing: ServerTheme.Spacing.xs) {
                TextField(
                    "https://example.com/article",
                    text: websiteBinding
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    coordinator.submitWebsite()
                }

                Button {
                    coordinator.submitWebsite()
                } label: {
                    if case .submitting = state.websiteSubmitPhase {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Add")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ServerSelectors.canSubmitWebsite(in: state))
            }

            TextField(
                "Collection folder (optional)",
                text: collectionBinding
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)

            if case let .failed(error, _, _) = state.websiteSubmitPhase {
                DiagnosticBanner(
                    severity: .error,
                    summary: error.summary,
                    retryTitle: "Retry Add",
                    onRetry: {
                        coordinator.retryWebsiteSubmit()
                    },
                    onCopy: {
                        coordinator.copyDiagnostic(error.developerReport)
                    }
                )
            }

            fileDropZone

            if case let .failed(error, _) = state.fileImportPhase {
                DiagnosticBanner(
                    severity: .error,
                    summary: error.summary,
                    retryTitle: "Retry Import",
                    onRetry: {
                        coordinator.retryFileImport()
                    },
                    onCopy: {
                        coordinator.copyDiagnostic(error.developerReport)
                    }
                )
            }
        }
    }

    private var fileDropZone: some View {
        HStack(spacing: ServerTheme.Spacing.sm) {
            if case let .importing(_, fileName) = state.fileImportPhase {
                ProgressView()
                    .controlSize(.small)
                Text("Uploading \(fileName)...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                Image(systemName: "doc.badge.plus")
                    .foregroundStyle(isDropTargeted ? ServerTheme.accent : .secondary)
                Text("Drop PDF, EPUB, Markdown, HTML, or TXT")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Import File / PDF...") {
                    presentFilePicker()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!ServerSelectors.canImportFile(in: state))
            }
        }
        .padding(ServerTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.md)
                .fill(
                    isDropTargeted
                        ? ServerTheme.accent.opacity(0.08)
                        : ServerTheme.surfaceBackground
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.md)
                .strokeBorder(
                    isDropTargeted ? ServerTheme.accent : ServerTheme.border,
                    style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [4, 3])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
    }

    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.sm) {
            HStack {
                Text("Active & Recent Jobs")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Spacer()
                let activeCount = ServerSelectors.activeJobs(in: state).count
                if activeCount > 0 {
                    Text("\(activeCount) active")
                        .font(.caption)
                        .foregroundStyle(ServerTheme.accent)
                }
            }

            if state.jobs.isEmpty {
                Text("No recent imports yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(ServerTheme.Spacing.sm)
                    .background(
                        RoundedRectangle(cornerRadius: ServerTheme.Radius.md)
                            .fill(ServerTheme.surfaceBackground)
                    )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                        ForEach(state.jobs) { job in
                            JobRowView(
                                job: job,
                                onRetry: {
                                    coordinator.retryJob(id: job.id)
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
            HStack(spacing: ServerTheme.Spacing.sm) {
                Button {
                    coordinator.openCloudFolder()
                } label: {
                    Label("Open REED iCloud Folder", systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
            }

            HStack(spacing: ServerTheme.Spacing.sm) {
                Button {
                    coordinator.openServerLogs()
                } label: {
                    Label("Open Server Logs", systemImage: "doc.text.magnifyingglass")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
            }

            Divider()
                .padding(.vertical, ServerTheme.Spacing.xs)

            Button {
                coordinator.stopAllTasks()
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit REED Server Menu", systemImage: "power")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
        }
        .font(.callout)
    }

    private var websiteBinding: Binding<String> {
        Binding(
            get: {
                coordinator.state.websiteDraft
            },
            set: { newValue in
                coordinator.updateWebsiteDraft(newValue)
            }
        )
    }

    private var collectionBinding: Binding<String> {
        Binding(
            get: {
                coordinator.state.collectionDraft
            },
            set: { newValue in
                coordinator.updateCollectionDraft(newValue)
            }
        )
    }

    private var statusDotColor: Color {
        switch state.serverPhase {
        case .running:
            return .green
        case .refreshing:
            return .orange
        case .changing:
            return .orange
        case .offline:
            return .secondary
        case .failed:
            return ServerTheme.accent
        case .idle:
            return .secondary
        }
    }

    private var localStatusText: String {
        guard let snapshot = state.serverPhase.snapshot else {
            return "127.0.0.1:8765 · Not checked"
        }
        let stateWord = snapshot.isLocalHealthy ? "Healthy" : "Offline"
        return "127.0.0.1:8765 · \(stateWord)"
    }

    private var isTailscaleConnected: Bool {
        guard let snapshot = state.serverPhase.snapshot else {
            return false
        }
        if case .connected = snapshot.tailscale {
            return true
        }
        return false
    }

    private var tailscaleStatusText: String {
        guard let snapshot = state.serverPhase.snapshot else {
            return "Not checked"
        }
        switch snapshot.tailscale {
        case let .connected(address):
            return address
        case let .offline(reason):
            return reason
        }
    }

    private func presentFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = supportedContentTypes()
        panel.prompt = "Import"

        NSApplication.shared.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK {
            if let fileURL = panel.url {
                coordinator.importFile(at: fileURL)
            }
        }
    }

    private func supportedContentTypes() -> [UTType] {
        var types: [UTType] = [
            .pdf,
            .html,
            .plainText,
        ]
        if let epub = UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        if let markdown = UTType(filenameExtension: "md") {
            types.append(markdown)
        }
        return types
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let resolvedURL: URL?
            if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolvedURL = url
            } else {
                resolvedURL = nil
            }
            guard let fileURL = resolvedURL else {
                return
            }
            Task { @MainActor in
                coordinator.importFile(at: fileURL)
            }
        }
        return true
    }
}

private struct StatusRow: View {
    let label: String
    let value: String
    let isHealthy: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ServerTheme.Spacing.sm) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)

            Image(systemName: isHealthy ? "checkmark.circle.fill" : "minus.circle")
                .font(.caption2)
                .foregroundStyle(isHealthy ? .green : .secondary)

            Text(value)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
    }
}

private struct JobRowView: View {
    let job: ServerJob
    let onRetry: () -> Void
    let onCopyError: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
            HStack(spacing: ServerTheme.Spacing.sm) {
                phaseIcon
                Text(job.title)
                    .font(.caption)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                phaseBadge
            }

            phaseDetailView
        }
        .padding(ServerTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.sm)
                .fill(ServerTheme.surfaceBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.sm)
                .stroke(ServerTheme.border, lineWidth: 0.5)
        )
        .contextMenu {
            if case .failed = job.phase, job.source.canRetry {
                Button("Retry", systemImage: "arrow.clockwise") {
                    onRetry()
                }
            }
            if let report = diagnosticReport {
                Button("Copy Error Details", systemImage: "doc.on.doc") {
                    onCopyError(report)
                }
            }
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

    @ViewBuilder
    private var phaseIcon: some View {
        switch job.phase {
        case .queued:
            Image(systemName: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .retrying:
            ProgressView()
                .controlSize(.mini)
        case let .succeeded(warnings):
            Image(systemName: warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(warnings.isEmpty ? .green : .orange)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(ServerTheme.accent)
        }
    }

    private var phaseBadge: some View {
        Text(phaseBadgeTitle)
            .font(.caption2)
            .foregroundStyle(phaseBadgeColor)
    }

    private var phaseBadgeTitle: String {
        switch job.phase {
        case .queued:
            return "Queued"
        case let .running(stage, done, total):
            if let done, let total, total > 0 {
                return "\(done)/\(total)"
            }
            return formattedStage(stage)
        case .retrying:
            return "Retrying..."
        case let .succeeded(warnings):
            return warnings.isEmpty ? "Done" : "Warning"
        case .failed:
            return "Failed"
        }
    }

    private var phaseBadgeColor: Color {
        switch job.phase {
        case .queued:
            return .secondary
        case .running:
            return .secondary
        case .retrying:
            return .secondary
        case let .succeeded(warnings):
            return warnings.isEmpty ? .green : .orange
        case .failed:
            return ServerTheme.accent
        }
    }

    @ViewBuilder
    private var phaseDetailView: some View {
        switch job.phase {
        case .queued:
            Text("Waiting for worker")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case let .running(stage, done, total):
            VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
                Text(formattedStage(stage))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let done, let total, total > 0 {
                    ProgressView(value: Double(min(done, total)), total: Double(total))
                        .controlSize(.small)
                }
            }
        case .retrying:
            Text("Resubmitting import...")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case let .succeeded(warnings):
            if let firstWarning = warnings.first {
                Text(firstWarning.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case let .failed(error, _):
            HStack(spacing: ServerTheme.Spacing.sm) {
                Text(error.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if job.source.canRetry {
                    Button("Retry") {
                        onRetry()
                    }
                    .buttonStyle(.link)
                    .font(.caption2.weight(.semibold))
                }
            }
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
        return trimmed
    }
}

private struct DiagnosticBanner: View {
    enum Severity {
        case warning
        case error
    }

    let severity: Severity
    let summary: String
    let retryTitle: String?
    let onRetry: (() -> Void)?
    let onCopy: () -> Void

    private var tintColor: Color {
        switch severity {
        case .warning:
            return .orange
        case .error:
            return ServerTheme.accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ServerTheme.Spacing.xs) {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: ServerTheme.Spacing.sm) {
                if let retryTitle, let onRetry {
                    Button(retryTitle) {
                        onRetry()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }

                Button("Copy Error") {
                    onCopy()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(ServerTheme.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.sm)
                .fill(tintColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ServerTheme.Radius.sm)
                .stroke(tintColor.opacity(0.3), lineWidth: 0.75)
        )
    }
}
