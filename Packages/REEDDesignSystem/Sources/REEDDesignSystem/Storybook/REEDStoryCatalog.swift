import SwiftUI

public enum REEDStoryCatalog {
    public static var allStories: [REEDStory] {
        [
            tokensStory,
            surfacesStory,
            controlsStory,
            layoutStory,
            navigationStory,
            noticeBannerStory,
            jobRowsStory,
            tileAndProgressStory,
            readerChromeStory,
            widgetsStory,
        ]
    }

    public static var tokensStory: REEDStory {
        REEDStory(
            id: "tokens-palette",
            title: "Colors, Spacing, and Radii",
            category: .tokens,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                Text("Tokens")
                    .font(REEDTypography.sectionTitle)

                HStack(spacing: REEDSpacing.sm) {
                    tokenSwatch(name: "Accent", color: REEDColor.accent)
                    tokenSwatch(name: "Meta", color: REEDColor.metaText)
                    tokenSwatch(name: "Plate", color: REEDColor.plateTint)
                }

                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Text("Section Title")
                        .font(REEDTypography.sectionTitle)
                    Text("Card Title")
                        .font(REEDTypography.cardTitle)
                    Text("Row Title")
                        .font(REEDTypography.rowTitle)
                    Text("Meta Subtitle")
                        .font(REEDTypography.meta)
                        .foregroundStyle(REEDColor.metaText)
                    Text("WIDGET HEADER")
                        .font(REEDTypography.widgetHeader)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var surfacesStory: REEDStory {
        REEDStory(
            id: "surfaces-plates",
            title: "Plate, Subtle Card, and Floating Bars",
            category: .surfaces,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Text("Glass Plate Surface")
                        .font(REEDTypography.rowTitle)
                    Text("Primary card and reader block container")
                        .font(.subheadline)
                        .foregroundStyle(REEDColor.metaText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(REEDMetrics.cardPadding)
                .reedPlate(cornerRadius: REEDRadius.plate)

                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Text("Subtle Card")
                        .font(REEDTypography.rowTitle)
                    Text("Quiet secondary grouping surface")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(REEDSpacing.md)
                .reedSubtleCard()

                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("Floating Capsule Bar")
                        .font(.subheadline)
                    Spacer()
                    Text("2 of 9")
                        .font(REEDTypography.timestamp)
                        .foregroundStyle(.secondary)
                }
                .reedFloatingCapsule()
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var controlsStory: REEDStory {
        REEDStory(
            id: "controls-buttons",
            title: "Glass Controls and Disclosers",
            category: .controls,
            width: .popover
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                REEDGlassGroup {
                    REEDIconButton("Start", systemImage: "play.fill", prominent: true) {}
                    REEDIconButton("Stop", systemImage: "stop.fill") {}
                    REEDIconButton("Restart", systemImage: "arrow.trianglehead.2.clockwise", isDisabled: true) {}
                    REEDGlassSpinner()
                }

                HStack(spacing: REEDSpacing.sm) {
                    Button("Open in REED") {}
                        .reedSystemButton(prominent: true)
                    Button("Copy Link") {}
                        .reedSystemButton()
                }

                HStack(spacing: REEDSpacing.sm) {
                    REEDIconRowLabel("Pair Device", systemImage: "qrcode")
                    Spacer()
                    REEDDisclosureChevron(open: false)
                    REEDDisclosureChevron(open: true)
                }
                .padding(.horizontal, REEDSpacing.sm)
                .padding(.vertical, REEDSpacing.sm)
                .reedSubtleCard(cornerRadius: REEDRadius.row)
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var layoutStory: REEDStory {
        REEDStory(
            id: "layout-sections",
            title: "Section and Card List",
            category: .layout,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.section) {
                REEDSection("Continue", onTitleTap: {}) {
                    REEDCardList(items: sampleRows) { row in
                        HStack {
                            REEDIconRowLabel(row.title, systemImage: row.symbol)
                            Spacer()
                            Text(row.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, REEDSpacing.md)
                        .padding(.vertical, REEDSpacing.sm)
                        .reedSubtleCard(cornerRadius: REEDRadius.row)
                    }
                }
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var navigationStory: REEDStory {
        REEDStory(
            id: "navigation-toolbar",
            title: "Navigation Header and Toolbar Chrome",
            category: .navigation,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                HStack {
                    Text("Library")
                        .font(REEDTypography.sectionTitle)
                    Spacer()
                    REEDToolbarButton("Settings", systemImage: "gearshape") {}
                }
                REEDEmptyState(
                    "Nothing Here Yet",
                    systemImage: "books.vertical",
                    description: "Add an article or drop a PDF to start reading."
                )
                .frame(height: 180)
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var noticeBannerStory: REEDStory {
        REEDStory(
            id: "components-notices",
            title: "Notice Banners",
            category: .components,
            width: .popover
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                REEDNoticeBanner(
                    message: "Pairing link copied to clipboard",
                    tone: .info,
                    onDismiss: {}
                )

                REEDNoticeBanner(
                    message: "Server is offline",
                    tone: .error,
                    actionTitle: "Retry",
                    onAction: {}
                )
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var jobRowsStory: REEDStory {
        REEDStory(
            id: "components-jobs",
            title: "Job Rows",
            category: .components,
            width: .popover
        ) {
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
                    VStack(alignment: .leading, spacing: REEDSpacing.sm) {
                        Text("OCR 3 of 8")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: REEDSpacing.sm) {
                            Button("Cancel", role: .destructive) {}
                                .reedSystemButton()
                                .controlSize(.small)
                            Button("Open Log") {}
                                .reedSystemButton()
                                .controlSize(.small)
                        }
                    }
                }

                REEDJobRow(
                    title: "Deep Learning Theory",
                    symbolName: "checkmark.circle",
                    statusText: "Done",
                    tone: .neutral
                )

                REEDJobRow(
                    title: "example.com/blocked",
                    symbolName: "exclamationmark.circle.fill",
                    statusText: "Failed",
                    tone: .failed
                )
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var tileAndProgressStory: REEDStory {
        REEDStory(
            id: "components-tiles",
            title: "Tile Card and Progress",
            category: .components,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                REEDTileCard(progress: 0.62) {
                    VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                        HStack {
                            Text("arXiv")
                            Spacer()
                            Image(systemName: "doc.text")
                        }
                        .font(REEDTypography.meta)
                        .foregroundStyle(REEDColor.metaText)

                        Text("Attention Is All You Need")
                            .font(REEDTypography.cardTitle)
                            .foregroundStyle(.primary)

                        Text("The dominant sequence transduction models are based on complex recurrent or convolutional neural networks.")
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                            .lineLimit(3)
                    }
                }

                HStack(spacing: REEDSpacing.md) {
                    REEDProgressLine(progress: 0.45)
                    REEDProgressRing(fraction: 0.72)
                        .frame(width: 28, height: 28)
                        .tint(REEDColor.accent)
                }
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var readerChromeStory: REEDStory {
        REEDStory(
            id: "reader-chrome",
            title: "Reader Header and Floating Narration Bar",
            category: .reader,
            width: .compact
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                REEDMaterialHeader(
                    title: "The Principles of Deep Learning Theory",
                    sourceName: "arXiv"
                )

                VStack(spacing: REEDSpacing.sm) {
                    REEDProgressLine(progress: 0.38)
                    HStack {
                        Text("1:42")
                        Spacer()
                        Text("-2:50")
                    }
                    .font(REEDTypography.timestamp)
                    .foregroundStyle(.secondary)
                    HStack(spacing: REEDSpacing.md) {
                        Text("1.2x")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                        Spacer()
                        Image(systemName: "gobackward.15")
                        Image(systemName: "pause.fill")
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(REEDColor.accent, in: .circle)
                        Image(systemName: "goforward.15")
                        Spacer()
                        Image(systemName: "xmark")
                            .foregroundStyle(.secondary)
                    }
                }
                .reedFloatingBar()
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    public static var widgetsStory: REEDStory {
        REEDStory(
            id: "widgets-primitives",
            title: "Widget Section, Progress, and Empty State",
            category: .widgets,
            width: .popover
        ) {
            VStack(alignment: .leading, spacing: REEDSpacing.md) {
                VStack(alignment: .leading, spacing: REEDMetrics.widgetGap) {
                    REEDWidgetSectionHeader(title: "Continue")
                    Text("Scaling Laws for Neural Language Models")
                        .font(.callout.weight(.semibold))
                    HStack(spacing: REEDMetrics.listRowSpacing) {
                        Text("arXiv")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        REEDProgressLine(progress: 0.55)
                            .frame(width: 64)
                    }
                }
                .padding(REEDSpacing.md)
                .reedSubtleCard()

                REEDWidgetEmptyState(
                    title: "Everything read",
                    systemImage: "checkmark.circle"
                )
                .frame(height: 84)
                .padding(REEDSpacing.md)
                .reedSubtleCard()
            }
            .padding(REEDSpacing.gutter)
            .background(REEDColor.canvas)
        }
    }

    private struct SampleRow: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let detail: String
    }

    private static let sampleRows: [SampleRow] = [
        SampleRow(id: "1", title: "Attention Is All You Need", symbol: "doc.text", detail: "62%"),
        SampleRow(id: "2", title: "Swift Concurrency Notes", symbol: "book.closed", detail: "18%"),
    ]

    @MainActor
    private static func tokenSwatch(name: String, color: Color) -> some View {
        VStack(spacing: REEDSpacing.xs) {
            RoundedRectangle(cornerRadius: REEDRadius.control)
                .fill(color)
                .frame(height: 36)
                .overlay {
                    RoundedRectangle(cornerRadius: REEDRadius.control)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                }
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
