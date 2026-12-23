import REEDCore
import REEDDesignSystem
import SwiftUI

enum ItemLayout: String, CaseIterable {
    case grid
    case list

    var title: String {
        switch self {
        case .grid:
            "Grid"
        case .list:
            "List"
        }
    }
    var pageWidth: REEDPageWidth {
        switch self {
        case .grid:
            .grid
        case .list:
            .list
        }
    }
}

struct LayoutPicker: View {
    @Binding var selection: ItemLayout

    var body: some View {
        Picker("Layout", selection: $selection) {
            ForEach(ItemLayout.allCases, id: \.self) { layoutOption in
                Text(layoutOption.title).tag(layoutOption)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

enum ListThumbMetrics {
    static let width: CGFloat = 40
    static let height: CGFloat = width / REEDMetrics.cardAspect
    static let cornerRadius: CGFloat = REEDRadius.tile * (width / 170)
    static let size = CGSize(width: width, height: height)
}

struct CardList<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        REEDCardList(items: items, content: content)
            .frame(maxWidth: REEDMetrics.listMaxWidth, alignment: .leading)
    }
}

struct ItemList: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false

    var body: some View {
        CardList(items: items) { libraryItem in
            ItemRow(item: libraryItem, album: album, query: query, dimmed: dimmed)
        }
    }
}

struct ItemRow: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.itemSelection) private var selection

    private var progress: Double? {
        library.progress.readings[item.id]?.progress
    }

    private var job: ImportJob? {
        imports.job(of: item.id)
    }

    var body: some View {
        let activeImportJob = job

        Button(action: tap) {
            REEDRow(alignment: .top, spacing: REEDSpacing.md, horizontalPadding: REEDSpacing.md, verticalPadding: 10) {
                thumb
            } content: {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    itemTitle(item.title, matching: query)
                        .font(.headline)
                        .foregroundStyle(dimmed ? REEDColor.metaText : .primary)
                        .lineLimit(2)
                    meta(activeImportJob)
                    if let activeImportJob {
                        JobStatus(phase: activeImportJob.phase)
                    }
                    if let itemExcerpt = item.excerpt {
                        itemText(itemExcerpt, matching: query)
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                            .lineLimit(2)
                    }
                    if let displayedProgress = activeImportJob?.fraction ?? progress, displayedProgress > 0 {
                        REEDProgressLine(
                            progress: displayedProgress,
                            color: activeImportJob == nil ? REEDColor.accent : .secondary
                        )
                        .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
                        .padding(.top, REEDSpacing.xxs)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                SelectionMark(itemID: item.id)
            }
        }
        .buttonStyle(.plain)
        .zoomSource(of: item.id)
        .draggable(item.id)
        .contextMenu {
            ItemActions(items: [item], album: album)
        }
    }

    private var thumb: some View {
        Group {
            if let itemCover = item.cover {
                CoverImage(
                    cover: itemCover,
                    cornerRadius: ListThumbMetrics.cornerRadius,
                    size: ListThumbMetrics.size,
                    showsVignette: false
                ) {
                    Color.clear
                }
                .saturation(dimmed ? 0.4 : 1)
                .opacity(dimmed ? 0.78 : 1)
            } else {
                Color.clear
            }
        }
        .frame(width: ListThumbMetrics.width, height: ListThumbMetrics.height)
    }

    private func meta(_ job: ImportJob?) -> some View {
        HStack(spacing: 6) {
            if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            } else if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let badgeSymbol = job?.symbol ?? item.kind.badge {
                Image(systemName: badgeSymbol)
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(REEDColor.metaText)
    }

    private func open() {
        ItemOpener(library: library, imports: imports, navigation: navigation, openURL: openURL).open(item)
    }

    private func tap() {
        if let selection, selection.isSelecting {
            selection.toggle(item.id)
        } else {
            open()
        }
    }
}

struct PreparingRow: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: job.symbol)
                .font(.title3)
                .foregroundStyle(REEDColor.metaText)
                .frame(width: 48, height: 48)
                .background(.quaternary, in: .rect(cornerRadius: WidgetLayout.coverRadius))
            VStack(alignment: .leading, spacing: 4) {
                itemTitle(job.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                JobStatus(phase: job.phase)
                if let importFraction = job.fraction, importFraction > 0 {
                    ProgressLine(progress: importFraction, color: .secondary)
                        .frame(maxWidth: ProgressLine.rowMaxWidth, alignment: .leading)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = job.primaryAction {
                Button {
                    job.performPrimaryAction(imports: imports, navigation: navigation)
                } label: {
                    Text(action.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(REEDColor.onAccent)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background {
                            Capsule()
                                .fill(REEDColor.accent)
                        }
                        .glassEffect(.regular.tint(REEDColor.accent).interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .contextMenu {
            JobActions(job: job)
        }
    }
}

func itemText(_ text: String, matching query: String, breakDomains: Bool = false) -> Text {
    guard !query.isEmpty else {
        return Text(breakDomains ? DisplayTitle.breakable(text) : text)
    }
    let matchedSpans = ReadingSearch.spans(of: query, in: text)
    return Text(AttributedString.highlighted(text, spans: matchedSpans, breakDomains: breakDomains))
}

func itemTitle(_ title: String, matching query: String = "") -> some View {
    itemText(title, matching: query, breakDomains: true)
        .accessibilityLabel(title)
}
