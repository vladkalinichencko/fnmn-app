import REEDCore
import REEDDesignSystem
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
            .background(REEDColor.canvas)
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
        let standaloneSources = library.queries.standaloneSources
        let collectionGroups = library.queries.groups(
            by: grouping,
            sortedBy: sort,
            progress: library.progress
        )

        return VStack(alignment: .leading, spacing: REEDSpacing.section) {
            InProgressSection()

            if !continueItems.isEmpty {
                LibrarySection("Continue") {
                    if layout == .grid {
                        ItemGrid(items: continueItems, showsEmptyProgress: true)
                    } else {
                        ItemList(items: continueItems, showsEmptyProgress: true)
                    }
                }
            }

            UnsortedSection()

            LibrarySection("Collections") {
                CollectionOptions(grouping: $grouping, sort: $sort)
            } content: {
                if layout == .grid {
                    REEDCardColumns(items: collectionGroups, idealWidth: REEDMetrics.cardIdealWidth) { collectionGroup in
                        AlbumTile(album: collectionGroup)
                    }
                } else {
                    AlbumList(albums: collectionGroups)
                }
            }

            if !standaloneSources.isEmpty {
                LibrarySection("Other Saved Sources") {
                    SourceGrid(sources: standaloneSources)
                }
            }
        }
        .reedPageColumn(layout.pageWidth)
        .padding(.bottom, REEDSpacing.section)
    }

    private func librarySearchGroups(_ hits: [SearchHit]) -> [(title: String, hits: [SearchHit])] {
        library.queries.searchSections(
            for: hits,
            by: grouping,
            sortedBy: sort,
            progress: library.progress
        )
    }
}

enum InProgressFilter {
    static func visibleJobs(from jobs: [ImportJob]) -> [ImportJob] {
        jobs.filter { job in
            job.duplicateItemID != nil || !(job.readsLibraryFolder && job.isPreparing)
        }
    }
}

private struct InProgressSection: View {
    @Environment(ImportJobs.self) private var imports
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let activeJobs = InProgressFilter.visibleJobs(from: imports.jobs)

        if !activeJobs.isEmpty {
            LibrarySection("In Progress") {
                if layout == .grid {
                    REEDCardColumns(items: activeJobs, idealWidth: REEDMetrics.cardIdealWidth) { importJob in
                        PreparingTile(job: importJob)
                    }
                } else {
                    CardList(items: activeJobs) { importJob in
                        PreparingRow(job: importJob)
                    }
                }
            }
        }
    }
}

private struct SourceGrid: View {
    let sources: [StandaloneSource]
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL

    var body: some View {
        REEDCardColumns(
            items: sources,
            idealWidth: 420,
            spacing: REEDSpacing.section,
            rowSpacing: REEDSpacing.sm
        ) { source in
            Button {
                if let hubItem = source.hubItem {
                    ItemOpener(library: library, imports: imports, navigation: navigation, openURL: openURL).open(hubItem)
                } else if let url = source.url {
                    openURL(url)
                }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: REEDSpacing.xs) {
                    Text(source.name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(REEDColor.metaText.opacity(0.6))
                    Spacer(minLength: 0)
                }
                .font(REEDTypography.cardTitle)
                .padding(.vertical, REEDSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let hubItem = source.hubItem {
                    ItemActions(items: [hubItem])
                } else if let url = source.url {
                    Link(destination: url) {
                        Label("Open Site", systemImage: "arrow.up.right")
                    }
                    Button("Copy Link", systemImage: "doc.on.doc") {
                        UIPasteboard.general.url = url
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        Task {
                            await library.apply(.delete(itemID: source.id))
                        }
                    }
                    .tint(REEDColor.destructive)
                }
            }
        }
    }
}

private struct UnsortedSection: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let visibleUnsortedItems = library.queries.unsortedItems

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
        REEDSection(title, accessory: {
            accessory
        }) {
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
            "Sources"
        case .types:
            "Types"
        case .months:
            "Month Added"
        }
    }
}

extension GroupSort {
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
