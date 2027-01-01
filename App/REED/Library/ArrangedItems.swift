import CardSurface
import REEDCore
import SwiftUI
import REEDDesignSystem

struct ArrangedItems: View {
    let items: [LibraryItem]
    var album: String?
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @AppStorage(ItemLayout.storageKey) private var layout = ItemLayout.grid
    @AppStorage private var sort: ItemSort
    @AppStorage private var grouping: ItemGrouping
    @State private var arrangedSections: [ItemSection] = []

    private struct ArrangeKey: Equatable {
        let items: [LibraryItem]
        let sort: ItemSort
        let grouping: ItemGrouping
        let opened: [String: Date]
    }

    init(items: [LibraryItem], album: String? = nil, scope: String) {
        self.items = items
        self.album = album
        _sort = AppStorage(wrappedValue: .newest, "itemSort.\(scope)")
        _grouping = AppStorage(wrappedValue: .none, "itemGrouping.\(scope)")
    }

    private var arrangeKey: ArrangeKey {
        ArrangeKey(
            items: items,
            sort: sort,
            grouping: grouping,
            opened: sort == .opened ? library.progress.readings.compactMapValues(\.openedAt) : [:]
        )
    }

    var body: some View {
        let currentKey = arrangeKey

        Group {
            if layout == .grid {
                ArrangedCardGrid(arrangedSections: arrangedSections, album: album)
                    .ignoresSafeArea()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: REEDSpacing.section) {
                        ForEach(arrangedSections) { section in
                            VStack(alignment: .leading, spacing: REEDSpacing.gap) {
                                if let sectionTitle = section.title {
                                    Text(sectionTitle)
                                        .font(REEDTypography.sectionTitle)
                                }
                                ItemCollection(items: section.items, album: album)
                            }
                        }
                    }
                    .reedPageColumn(layout.pageWidth)
                }
                .reedCanvasBackground()
            }
        }
        .onChange(of: currentKey, initial: true) { _, updatedKey in
            arrangedSections = LibraryQueries.arrange(
                updatedKey.items,
                sortedBy: updatedKey.sort,
                groupedBy: updatedKey.grouping,
                opened: updatedKey.opened
            )
        }
        .itemSelection(album: album)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ViewOptionsMenu(
                    placement: .toolbar,
                    grouping: $grouping,
                    groupingTitle: \.title,
                    sort: $sort,
                    sortTitle: \.title
                )
            }
        }
    }
}

private struct ArrangedCardGrid: View {
    let arrangedSections: [ItemSection]
    let album: String?
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.itemSelection) private var selection

    var body: some View {
        let isSelecting = selection?.isSelecting ?? false
        CardGrid(
            sections: arrangedSections.enumerated().map { index, section in
                GridSectionModel(
                    id: section.title ?? "section-\(index)",
                    title: section.title,
                    cards: section.items.map { item in
                        GridCard(
                            id: item.id,
                            kind: .item(
                                item,
                                album: album,
                                dimmed: false,
                                progress: imports.job(of: item.id)?.fraction ?? library.progress.readings[item.id]?.progress,
                                showsEmptyProgress: false,
                                isSelecting: isSelecting,
                                isSelected: selection?.contains(item.id) ?? false
                            )
                        )
                    }
                )
            },
            library: library,
            onSelect: { card in
                if case let .item(item, _, _, _, _, _, _) = card.kind {
                    if let selection, selection.isSelecting {
                        selection.toggle(item.id)
                        return
                    }
                    ItemOpener(library: library, imports: imports, navigation: navigation, openURL: openURL).open(item)
                }
            },
            onContextMenu: { card in
                CardContextMenus.menu(
                    for: card,
                    library: library,
                    imports: imports,
                    dialogs: dialogs,
                    selection: selection
                )
            }
        )
    }
}

private extension ItemSort {
    var title: String {
        switch self {
        case .newest:
            "Newest First"
        case .oldest:
            "Oldest First"
        case .title:
            "Title"
        case .opened:
            "Recently Opened"
        }
    }
}

private extension ItemGrouping {
    var title: String {
        switch self {
        case .none:
            "None"
        case .authors:
            "Author"
        case .types:
            "Type"
        case .months:
            "Month Added"
        }
    }
}
