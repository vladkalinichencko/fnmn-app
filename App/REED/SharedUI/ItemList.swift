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
    enum Presentation {
        case inline
        case segmented
    }

    @Binding var selection: ItemLayout
    var presentation: Presentation = .inline

    var body: some View {
        switch presentation {
        case .inline:
            picker
                .pickerStyle(.inline)
                .labelsHidden()
        case .segmented:
            picker
                .pickerStyle(.segmented)
        }
    }

    private var picker: some View {
        Picker("Layout", selection: $selection) {
            ForEach(ItemLayout.allCases, id: \.self) { layoutOption in
                Text(layoutOption.title).tag(layoutOption)
            }
        }
    }
}

enum ListThumbMetrics {
    static let width: CGFloat = 40
    static let size = REEDCollectionStack<EmptyView>.cardSize(forWidth: width)
    static let height: CGFloat = size.height
    static let cornerRadius: CGFloat = REEDRadius.scaledTile(forWidth: width)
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
    var showsEmptyProgress = false

    var body: some View {
        CardList(items: items) { libraryItem in
            ItemRow(
                item: libraryItem,
                album: album,
                query: query,
                dimmed: dimmed,
                showsEmptyProgress: showsEmptyProgress
            )
        }
    }
}

struct ItemCollection: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        if layout == .grid {
            ItemGrid(
                items: items,
                album: album,
                query: query,
                dimmed: dimmed,
                showsEmptyProgress: showsEmptyProgress
            )
        } else {
            ItemList(
                items: items,
                album: album,
                query: query,
                dimmed: dimmed,
                showsEmptyProgress: showsEmptyProgress
            )
        }
    }
}

struct ItemRow: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false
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
                    let displayedProgress = activeImportJob?.fraction ?? progress
                    if showsEmptyProgress || (displayedProgress ?? 0) > 0 {
                        REEDProgressLine(progress: displayedProgress)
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
                REEDCardThumbnail(width: ListThumbMetrics.width) {
                    CoverImage(
                        cover: itemCover,
                        cornerRadius: 0,
                        size: ListThumbMetrics.size,
                        showsVignette: false
                    ) {
                        Color.clear
                    }
                    .saturation(dimmed ? 0.4 : 1)
                    .opacity(dimmed ? 0.78 : 1)
                }
            } else {
                Color.clear
            }
        }
        .frame(width: ListThumbMetrics.width, height: ListThumbMetrics.height)
    }

    private func meta(_ job: ImportJob?) -> some View {
        HStack(spacing: 6) {
            if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            } else if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            }
            Spacer(minLength: 4)
            if job == nil, let badgeSymbol = item.kind.badge {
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
            VStack(alignment: .leading, spacing: 4) {
                itemTitle(job.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                JobStatus(phase: job.phase)
                if let importFraction = job.fraction, importFraction > 0 {
                    REEDProgressLine(progress: importFraction)
                        .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
                        .padding(.top, REEDSpacing.xxs)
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
    let exactSpans = ReadingSearch.spans(of: query, in: text)
    let matchedSpans = exactSpans.isEmpty ? ReadingSearch.fuzzySpans(query: query, in: text) : exactSpans
    return Text(AttributedString.highlighted(text, spans: matchedSpans, breakDomains: breakDomains))
}

func itemTitle(_ title: String, matching query: String = "") -> some View {
    itemText(title, matching: query, breakDomains: true)
        .accessibilityLabel(title)
}

struct ViewOptionsGroupSection<Grouping: Hashable & CaseIterable>: View
where Grouping.AllCases: RandomAccessCollection {
    let selection: Binding<Grouping>
    let title: (Grouping) -> String

    var body: some View {
        Section("Group By") {
            Picker("Group By", selection: selection) {
                ForEach(Grouping.allCases, id: \.self) { groupingOption in
                    Text(title(groupingOption)).tag(groupingOption)
                }
            }
            .pickerStyle(.inline)
        }
    }
}

struct ViewOptionsMenu<GroupSection: View, Sort: Hashable & CaseIterable>: View
where Sort.AllCases: RandomAccessCollection {
    enum Placement {
        case inline
        case toolbar
    }

    let title: String
    let placement: Placement
    let sort: Binding<Sort>
    let sortTitle: (Sort) -> String
    let groupSection: GroupSection

    init(
        title: String = "View Options",
        placement: Placement = .inline,
        sort: Binding<Sort>,
        sortTitle: @escaping (Sort) -> String
    ) where GroupSection == EmptyView {
        self.title = title
        self.placement = placement
        self.sort = sort
        self.sortTitle = sortTitle
        self.groupSection = EmptyView()
    }

    init<Grouping: Hashable & CaseIterable>(
        title: String = "View Options",
        placement: Placement = .inline,
        grouping: Binding<Grouping>,
        groupingTitle: @escaping (Grouping) -> String,
        sort: Binding<Sort>,
        sortTitle: @escaping (Sort) -> String
    ) where GroupSection == ViewOptionsGroupSection<Grouping>, Grouping.AllCases: RandomAccessCollection {
        self.title = title
        self.placement = placement
        self.sort = sort
        self.sortTitle = sortTitle
        self.groupSection = ViewOptionsGroupSection(selection: grouping, title: groupingTitle)
    }

    var body: some View {
        let menu = Menu {
            groupSection
            Section("Sort By") {
                Picker("Sort By", selection: sort) {
                    ForEach(Sort.allCases, id: \.self) { sortOption in
                        Text(sortTitle(sortOption)).tag(sortOption)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            switch placement {
            case .inline:
                Image(systemName: "eye")
                    .font(REEDIconButtonSize.control.iconFont)
                    .foregroundStyle(.primary)
                    .frame(
                        width: REEDIconButtonSize.control.points,
                        height: REEDIconButtonSize.control.points
                    )
            case .toolbar:
                Label(title, systemImage: "eye")
                    .foregroundStyle(.primary)
            }
        }
        .accessibilityLabel(title)

        switch placement {
        case .inline:
            menu
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
        case .toolbar:
            menu
        }
    }
}
