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

    private var pairingTaskID: String {
        let address = state.serverPhase.snapshot?.preferredAddress ?? ""
        return "\(showsPairingPopover)-\(address)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            headerSection
            ServerChecksSection(state: state, showsModules: $showsModules)
            ServerConnectionSection(coordinator: coordinator)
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
                    ForEach(ServerSelectors.headerActions(for: state)) { action in
                        REEDIconButton(
                            action.title,
                            systemImage: action.symbolName,
                            size: .compact,
                            variant: action.isProminent ? .glassProminent : .glass,
                            isDisabled: action.isDisabled,
                            isBusy: action.isBusy,
                            tooltip: action.tooltip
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

            if state.launchAtLogin.isAvailable {
                Toggle("Launch at login", isOn: launchAtLoginBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
                    .foregroundStyle(REEDColor.metaText)
                    .help(launchAtLoginHelp)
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
