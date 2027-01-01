import REEDCore
import REEDDesignSystem
import SwiftUI

extension ImportJob {
    var primaryAction: (title: String, symbol: String)? {
        switch phase {
        case let .failed(issue, _, _):
            if issue.retryAction == .captions || input.retryKind == .captions {
                return ("Retry Captions", "captions.bubble")
            }
            return ("Try Again", "arrow.clockwise")
        case .stopped:
            return ("Resume", "arrow.clockwise")
        case .duplicate:
            return ("Open Existing", "arrow.up.right")
        case .preparing:
            return nil
        }
    }

    @MainActor
    func performPrimaryAction(imports: ImportJobs, navigation: WindowNavigation) {
        if let duplicateItemID {
            navigation.open(.item(duplicateItemID))
            imports.send(.dismiss(id))
        } else {
            imports.send(.retry(id))
        }
    }
}

struct PreparingTile: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    private var actionButtonRadius: CGFloat {
        REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding)
    }

    var body: some View {
        TileCard(progress: job.fraction) {
            VStack(alignment: .leading, spacing: 8) {
                itemTitle(job.title)
                    .font(.title3.weight(.black))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                JobStatus(phase: job.phase)
                if let action = job.primaryAction {
                    Button {
                        job.performPrimaryAction(imports: imports, navigation: navigation)
                    } label: {
                        Text(action.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(REEDColor.onAccent)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background {
                                RoundedRectangle(cornerRadius: actionButtonRadius, style: .continuous)
                                    .fill(REEDColor.accent)
                            }
                            .glassEffect(
                                .regular.tint(REEDColor.accent).interactive(),
                                in: .rect(cornerRadius: actionButtonRadius, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
        .contextMenu {
            JobActions(job: job)
        }
    }
}

struct JobStatus: View {
    let phase: ImportJob.Phase
    @Environment(LibraryModel.self) private var library

    var body: some View {
        statusContent
            .animation(REEDMotion.snappy, value: phase)
    }

    @ViewBuilder
    private var statusContent: some View {
        switch phase {
        case let .preparing(importStep, _, _):
            REEDStatusLine(
                text: importStep.text,
                symbolName: importStep.symbol,
                isSpinning: importStep.fraction == nil,
                tone: .active,
                lineLimit: 1
            )
        case let .failed(issue, _, _):
            REEDStatusLine(
                text: issue.summary,
                symbolName: "exclamationmark.triangle",
                tone: .failed,
                lineLimit: 3
            )
        case .stopped:
            REEDStatusLine(
                text: "Stopped waiting",
                symbolName: "pause.circle",
                lineLimit: 1
            )
        case let .duplicate(itemID):
            REEDStatusLine(
                text: "Already in \(library.snapshot.location(of: itemID, isRead: library.progress.status(of: itemID).isRead))",
                symbolName: "checkmark.circle",
                lineLimit: 2
            )
        }
    }
}

struct JobActions: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        if let action = job.primaryAction {
            Button(action.title, systemImage: action.symbol) {
                job.performPrimaryAction(imports: imports, navigation: navigation)
            }
        }
        if job.isPreparing {
            Button("Stop Waiting", systemImage: "stop.circle") {
                imports.send(.stopWaiting(job.id))
            }
        }
        if job.serverJobID != nil {
            Button("Cancel on Companion", systemImage: "xmark.circle", role: .destructive) {
                imports.send(.cancelOnServer(job.id))
            }
            .tint(REEDColor.destructive)
        }
        if !job.isPreparing {
            Button("Dismiss", systemImage: "xmark") {
                imports.send(.dismiss(job.id))
            }
        }
    }
}

extension ImportJob {
    var symbol: String {
        switch phase {
        case let .preparing(importStep, _, _):
            importStep.symbol
        case .failed:
            "exclamationmark.triangle"
        case .stopped:
            "pause.circle"
        case .duplicate:
            "checkmark.circle"
        }
    }
}
