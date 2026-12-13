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
                SearchResults(
                    query: searchQuery,
                    groups: self.librarySearchGroups
                )
            }
            .screenSearch($query)
            .itemSelection()
            .navigationTitle("Library")
            .appRefresh(title: "Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SettingsToolbarButton {
                        dialogs.send(.openSettings)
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
            InProgressSection()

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
                CollectionOptions(grouping: $grouping, sort: $sort)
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

    private func librarySearchGroups(_ hits: [SearchHit]) -> [(title: String, hits: [SearchHit])] {
        let activeGroups = library.queries.groups(
            by: grouping,
            sortedBy: sort,
            progress: library.progress
        )
        return SearchResultGrouping.groupByCollections(
            hits: hits,
            groups: activeGroups.map { group in
                (key: group.key, name: group.name)
            },
            grouping: grouping,
            item: { itemID in
                library.queries.item(itemID)
            },
            albumsOf: { itemID in
                library.snapshot.albums(of: itemID)
            }
        )
    }
}

enum InProgressFilter {
    static func visibleJobs(from jobs: [ImportJob]) -> [ImportJob] {
        jobs.filter { job in
            !(job.readsLibraryFolder && job.isPreparing)
        }
    }

    static func unsortedExcludingActive(
        unsorted: [LibraryItem],
        jobs: [ImportJob]
    ) -> [LibraryItem] {
        let activeItemIDs = Set(visibleJobs(from: jobs).compactMap(\.itemID))
        guard !activeItemIDs.isEmpty else {
            return unsorted
        }
        return unsorted.filter { item in
            !activeItemIDs.contains(item.id)
        }
    }
}

private struct InProgressSection: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let activeJobs = InProgressFilter.visibleJobs(from: imports.jobs)
        let activeWarnings = imports.recentWarnings

        if !activeJobs.isEmpty || !activeWarnings.isEmpty {
            LibrarySection("In Progress") {
                VStack(alignment: .leading, spacing: Tokens.gap) {
                    if !activeWarnings.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(activeWarnings) { warning in
                                WarningBanner(warning: warning)
                            }
                        }
                    }

                    if !activeJobs.isEmpty {
                        if layout == .grid {
                            CardColumns(items: activeJobs, idealWidth: 170) { importJob in
                                PreparingTile(
                                    job: importJob,
                                    item: importJob.itemID.flatMap { itemID in
                                        library.queries.item(itemID)
                                    }
                                )
                            }
                        } else {
                            CardList(items: activeJobs) { importJob in
                                PreparingRow(
                                    job: importJob,
                                    item: importJob.itemID.flatMap { itemID in
                                        library.queries.item(itemID)
                                    }
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct UnsortedSection: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let visibleUnsortedItems = InProgressFilter.unsortedExcludingActive(
            unsorted: library.queries.unsortedItems,
            jobs: imports.jobs
        )

        if !visibleUnsortedItems.isEmpty {
            LibrarySection("Unsorted") {
                if layout == .grid {
                    ItemGrid(items: visibleUnsortedItems)
                } else {
                    ItemList(items: visibleUnsortedItems)
                }
            }
        }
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

    var body: some View {
        Menu {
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
