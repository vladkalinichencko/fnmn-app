import REEDCore
import SwiftUI

struct ArrangedItems: View {
    let items: [LibraryItem]
    var album: String?
    @Environment(LibraryModel.self) private var library
    @AppStorage private var sort: ItemSort
    @AppStorage private var grouping: ItemGrouping
    @AppStorage private var layout: ItemLayout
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
        _layout = AppStorage(wrappedValue: .grid, "itemLayout.\(scope)")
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

        VStack(alignment: .leading, spacing: Tokens.sectionGap) {
            ForEach(arrangedSections) { section in
                VStack(alignment: .leading, spacing: Tokens.gap) {
                    if let sectionTitle = section.title {
                        Text(sectionTitle)
                            .font(.title2.weight(.black))
                    }
                    if layout == .grid {
                        ItemGrid(items: section.items, album: album)
                    } else {
                        ItemList(items: section.items, album: album)
                    }
                }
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
                Menu("View Options", systemImage: "eye") {
                    Section("Layout") {
                        LayoutPicker(selection: $layout)
                    }
                    Section("Sort By") {
                        Picker("Sort By", selection: $sort) {
                            ForEach(ItemSort.allCases, id: \.self) { sortOption in
                                Text(sortOption.title).tag(sortOption)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                    Section("Group By") {
                        Picker("Group By", selection: $grouping) {
                            ForEach(ItemGrouping.allCases, id: \.self) { groupingOption in
                                Text(groupingOption.title).tag(groupingOption)
                            }
                        }
                        .pickerStyle(.inline)
                    }
                }
            }
        }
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
        case .publishers:
            "Publisher"
        case .authors:
            "Author"
        case .types:
            "Type"
        case .months:
            "Month Added"
        }
    }
}
