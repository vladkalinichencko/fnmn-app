import SwiftUI

public enum REEDCatalogKind: String, CaseIterable, Sendable {
    case surfaces
    case controls
    case rowsJobs = "rows-jobs"
    case tiles
    case reader
    case widgets
}

public struct REEDCatalogStory: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let width: CGFloat
    public let kind: REEDCatalogKind

    public init(
        kind: REEDCatalogKind,
        title: String,
        width: CGFloat = 390
    ) {
        self.id = kind.rawValue
        self.title = title
        self.width = width
        self.kind = kind
    }

    @MainActor @ViewBuilder
    public var bodyView: some View {
        switch kind {
        case .surfaces:
            REEDCatalog.surfacesSheet
        case .controls:
            REEDCatalog.controlsSheet
        case .rowsJobs:
            REEDCatalog.rowsSheet
        case .tiles:
            REEDCatalog.tileSheet
        case .reader:
            REEDCatalog.readerSheet
        case .widgets:
            REEDCatalog.widgetsSheet
        }
    }
}

@MainActor
public enum REEDCatalog {
    public static func stories() -> [REEDCatalogStory] {
        [
            REEDCatalogStory(kind: .surfaces, title: "Tokens and Surfaces"),
            REEDCatalogStory(kind: .controls, title: "Controls and Notices", width: REEDMetrics.popoverWidth),
            REEDCatalogStory(kind: .rowsJobs, title: "Rows and Jobs", width: REEDMetrics.popoverWidth),
            REEDCatalogStory(kind: .tiles, title: "Tile and Progress"),
            REEDCatalogStory(kind: .reader, title: "Reader Bar"),
            REEDCatalogStory(kind: .widgets, title: "Widgets", width: REEDMetrics.popoverWidth),
        ]
    }

    static var surfacesSheet: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            REEDSection("Surfaces") {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Text("Glass Plate")
                        .font(REEDTypography.rowTitle)
                    Text("Primary card and reader block container")
                        .font(.subheadline)
                        .foregroundStyle(REEDColor.metaText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(REEDMetrics.cardPadding)
                .reedSurface(.plate())

                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("Find in Text")
                        .font(.subheadline)
                    Spacer()
                    Text("2 of 9")
                        .font(REEDTypography.timestamp)
                        .foregroundStyle(.secondary)
                }
                .reedSurface(.floatingCapsule)
            }
        }
        .padding(REEDSpacing.gutter)
        .reedCanvasBackground()
    }

    static var controlsSheet: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            REEDGlassGroup {
                REEDIconButton("Start", systemImage: "play.fill", size: .compact, variant: .glassProminent) {}
                REEDIconButton("Stop", systemImage: "stop.fill", size: .compact, variant: .glass) {}
                REEDIconButton("Restart", systemImage: "arrow.trianglehead.2.clockwise", size: .compact, variant: .glass, isDisabled: true) {}
                REEDGlassSpinner()
            }

            HStack(spacing: REEDSpacing.sm) {
                Button("Open in REED") {}
                    .reedSystemButton(prominent: true)
                Button("Copy Link") {}
                    .reedSystemButton()
            }

            REEDNoticeBanner(message: "Pairing link copied", tone: .info, onDismiss: {})
            REEDNoticeBanner(message: "Server is offline", tone: .error, actionTitle: "Retry", onAction: {})
        }
        .padding(REEDSpacing.gutter)
        .reedCanvasBackground()
    }

    static var rowsSheet: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            REEDJobRow(
                title: "arxiv.org/abs/2501.00001",
                symbolName: "arrow.down.circle.fill",
                statusText: "3/8",
                tone: .active,
                progress: .determinate(done: 3, total: 8),
                isExpanded: true,
                onToggleExpand: {}
            ) {
                HStack(spacing: REEDSpacing.sm) {
                    Button("Cancel", role: .destructive) {}
                        .reedSystemButton()
                        .controlSize(.small)
                    Button("Open Log") {}
                        .reedSystemButton()
                        .controlSize(.small)
                }
            }
            REEDJobRow(title: "Deep Learning Theory", symbolName: "checkmark.circle", statusText: "Done", tone: .neutral)
            REEDJobRow(title: "example.com/blocked", symbolName: "exclamationmark.circle.fill", statusText: "Failed", tone: .failed)
        }
        .padding(REEDSpacing.gutter)
        .reedCanvasBackground()
    }

    static var tileSheet: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            HStack(alignment: .center, spacing: REEDSpacing.gap) {
                REEDTile(progress: 0.62) {
                    ZStack(alignment: .topLeading) {
                        REEDColor.plateTint
                        Text("The dominant sequence transduction models are based on complex recurrent or convolutional neural networks. Attention mechanisms connect different positions cleanly without sequential recurrence.")
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                            .padding(REEDMetrics.cardPadding)
                    }
                } caption: {
                    VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                        Text("arXiv")
                            .font(REEDTypography.meta)
                            .foregroundStyle(REEDColor.metaText)
                        Text("Attention Is All You Need")
                            .font(REEDTypography.cardTitle)
                    }
                }
                .frame(maxWidth: .infinity)

                REEDCollectionStack {
                    VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                        Text("Why Momentum Really Works")
                            .font(.headline.weight(.black))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                        Text("We begin with gradient descent on a convex quadratic and trace how momentum damps oscillations.")
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                    }
                    .padding(REEDMetrics.cardPadding)
                    .padding(.top, REEDSpacing.md)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .overlay {
                    REEDCollectionCaption(title: "ML Theory", count: 387)
                }
                .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                REEDStatusLine(text: "Fetching page", isSpinning: true, tone: .active, lineLimit: 1)
                REEDStatusLine(text: "Timed out", symbolName: "exclamationmark.triangle", tone: .failed, lineLimit: 2)
            }

            HStack(spacing: REEDSpacing.md) {
                REEDProgressLine(progress: 0.45)
                REEDProgressRing(fraction: 0.72)
                    .frame(width: 28, height: 28)
                    .tint(REEDColor.accent)
            }

            REEDMatchWell(cornerRadius: REEDRadius.caption, aspectRatio: nil) {
                Text("...attention mechanisms connect encoder and decoder...")
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(REEDSpacing.gutter)
        .reedCanvasBackground()
    }

    static var readerSheet: some View {
        VStack(spacing: REEDSpacing.sm) {
            REEDProgressLine(progress: 0.38)
            HStack(spacing: REEDSpacing.md) {
                Text("1.2x")
                    .font(REEDTypography.timestamp)
                Spacer()
                REEDIconButton("Back", systemImage: "gobackward.15", size: .regular, variant: .plain) {}
                REEDIconButton("Pause", systemImage: "pause.fill", size: .prominent, variant: .solidAccent) {}
                REEDIconButton("Forward", systemImage: "goforward.15", size: .regular, variant: .plain) {}
                Spacer()
                REEDIconButton("Close", systemImage: "xmark", size: .control, variant: .plain) {}
            }
        }
        .reedSurface(.floatingBar())
        .reedCanvasBackground()
    }

    static var widgetsSheet: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            VStack(alignment: .leading, spacing: REEDMetrics.widgetGap) {
                REEDWidgetSectionHeader(title: "Continue")
                Text("Scaling Laws for Neural Language Models")
                    .font(REEDTypography.widgetTitle)
                Text("OpenAI")
                    .font(REEDTypography.widgetMeta)
                    .foregroundStyle(REEDColor.metaText)
                REEDProgressLine(progress: 0.55)
            }
            .padding(REEDSpacing.md)
            .reedSurface(.subtle())

            REEDWidgetEmptyState(title: "Everything read", systemImage: "checkmark.circle")
                .frame(height: 80)
                .padding(REEDSpacing.md)
                .reedSurface(.subtle())
        }
        .padding(REEDSpacing.gutter)
        .reedCanvasBackground()
    }
}

#Preview("Surfaces") {
    REEDCatalog.surfacesSheet.frame(width: 390)
}

#Preview("Controls") {
    REEDCatalog.controlsSheet.frame(width: REEDMetrics.popoverWidth)
}

#Preview("Rows and Jobs") {
    REEDCatalog.rowsSheet.frame(width: REEDMetrics.popoverWidth)
}

#Preview("Tile and Progress") {
    REEDCatalog.tileSheet.frame(width: 390)
}

#Preview("Reader Bar") {
    REEDCatalog.readerSheet.frame(width: 390)
}

#Preview("Widgets") {
    REEDCatalog.widgetsSheet.frame(width: REEDMetrics.popoverWidth)
}
