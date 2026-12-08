import REEDCore
import SwiftUI

struct LibraryScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @Environment(LibraryDialogs.self) private var dialogs
    @AppStorage("collectionGrouping") private var grouping = LibraryGrouping.albums
    @AppStorage("collectionSort") private var sort = GroupSort.standard
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var query = ""

    var body: some View {
        @Bindable var navigation = navigation
        RouteStack(path: $navigation.library) {
            ScrollView {
                sections
            }
            .background(Tokens.canvas)
            .searchResults(query: $query) { searchQuery in
                SearchResults(query: searchQuery)
            }
            .screenSearch($query)
            .itemSelection()
            .navigationTitle("Library")
            .appRefresh(title: "Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dialogs.send(.openSettings(.library))
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                            .foregroundStyle(.primary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Link", systemImage: "link") {
                            dialogs.send(.addLink(""))
                        }
                        Button("File", systemImage: "doc") {
                            dialogs.send(.pickFile)
                        }
                        Button("New Collection", systemImage: "rectangle.stack.badge.plus") {
                            dialogs.send(.nameAlbum(adding: nil))
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                            .foregroundStyle(.primary)
                    }
                }
            }
        } destination: { route in
            RouteScreen(route: route)
        }
    }

    private var sections: some View {
        let continueItems = library.queries.continueItems(library.progress)
        let hubItems = library.queries.hubItems
        let collectionGroups = library.queries.groups(
            by: grouping,
            sortedBy: sort,
            progress: library.progress
        )

        return VStack(alignment: .leading, spacing: Tokens.sectionGap) {
            if !continueItems.isEmpty {
                LibrarySection("Continue") {
                    if layout == .grid {
                        ItemGrid(items: continueItems)
                    } else {
                        ItemList(items: continueItems)
                    }
                }
            }

            UnsortedSection()

            if !hubItems.isEmpty {
                LibrarySection("Sources") {
                    if layout == .grid {
                        ItemGrid(items: hubItems)
                    } else {
                        ItemList(items: hubItems)
                    }
                }
            }

            LibrarySection("Collections") {
                CollectionOptions(grouping: $grouping, sort: $sort, layout: $layout)
            } content: {
                if layout == .grid {
                    CardColumns(items: collectionGroups, idealWidth: 170) { collectionGroup in
                        AlbumTile(album: collectionGroup)
                    }
                } else {
                    AlbumList(albums: collectionGroups)
                }
            }
        }
        .padding(.horizontal, Tokens.gutter)
        .padding(.bottom, Tokens.sectionGap)
    }
}

private struct UnsortedSection: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let pendingImports = imports.jobs.filter { job in
            job.itemID == nil && !(job.readsLibraryFolder && job.isPreparing)
        }
        let unsortedItems = library.queries.unsortedItems
        let unsortedEntries = UnsortedEntry.all(preparing: pendingImports, unsorted: unsortedItems)

        if !unsortedEntries.isEmpty {
            LibrarySection("Unsorted") {
                if layout == .grid {
                    CardColumns(items: unsortedEntries, idealWidth: 170) { entry in
                        switch entry {
                        case let .job(importJob):
                            PreparingTile(job: importJob)
                        case let .item(materialItem):
                            ItemTile(item: materialItem)
                        }
                    }
                } else {
                    CardList(items: unsortedEntries) { entry in
                        switch entry {
                        case let .job(importJob):
                            PreparingRow(job: importJob)
                        case let .item(materialItem):
                            ItemRow(item: materialItem)
                        }
                    }
                }
            }
        }
    }
}

private enum UnsortedEntry: Identifiable {
    case job(ImportJob)
    case item(LibraryItem)

    var id: String {
        switch self {
        case let .job(importJob):
            "job-\(importJob.id)"
        case let .item(materialItem):
            "item-\(materialItem.id)"
        }
    }

    static func all(preparing: [ImportJob], unsorted: [LibraryItem]) -> [UnsortedEntry] {
        preparing.map(UnsortedEntry.job) + unsorted.map(UnsortedEntry.item)
    }
}

struct LibrarySection<Content: View, Accessory: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.gap) {
            HStack {
                Text(title)
                    .font(Tokens.sectionTitle)
                Spacer(minLength: 4)
                accessory
            }
            content
        }
    }
}

extension LibrarySection where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(
            title,
            accessory: {
                EmptyView()
            },
            content: content
        )
    }
}

private struct CollectionOptions: View {
    @Binding var grouping: LibraryGrouping
    @Binding var sort: GroupSort
    @Binding var layout: ItemLayout

    var body: some View {
        Menu {
            Section("Layout") {
                LayoutPicker(selection: $layout)
            }
            Section("Group By") {
                Picker("Group By", selection: $grouping) {
                    ForEach(LibraryGrouping.allCases, id: \.self) { groupingOption in
                        Text(groupingOption.title).tag(groupingOption)
                    }
                }
                .pickerStyle(.inline)
            }
            Section("Sort By") {
                Picker("Sort By", selection: $sort) {
                    ForEach(GroupSort.allCases, id: \.self) { sortOption in
                        Text(sortOption.title).tag(sortOption)
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Image(systemName: "eye")
                .font(.title3)
                .foregroundStyle(.primary)
                .frame(width: 31, height: 31)
        }
        .accessibilityLabel("View Options")
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
    }
}

private extension LibraryGrouping {
    var title: String {
        switch self {
        case .albums:
            "My Collections"
        case .publishers:
            "Publishers"
        case .authors:
            "Authors"
        case .types:
            "Types"
        case .months:
            "Month Added"
        }
    }
}

private extension GroupSort {
    var title: String {
        switch self {
        case .standard:
            "Default"
        case .name:
            "Name"
        case .size:
            "Most Items"
        case .recent:
            "Recently Added"
        case .opened:
            "Recently Opened"
        }
    }
}
