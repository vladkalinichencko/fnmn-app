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
            ScrollView { sections }
                .background(Tokens.canvas)
                .searchResults(query: $query) { SearchResults(query: $0) }
                .screenSearch($query)
                .itemSelection()
            .navigationTitle("Library")
            .appRefresh(title: "Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") {
                        dialogs.send(.openSettings(.library))
                    }
                    .tint(.primary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Add", systemImage: "plus") {
                        Button("Link", systemImage: "link") { dialogs.send(.addLink("")) }
                        Button("File", systemImage: "doc") { dialogs.send(.pickFile) }
                        Button("New Collection", systemImage: "rectangle.stack.badge.plus") { dialogs.send(.nameAlbum(adding: nil)) }
                    }
                    .tint(.primary)
                }
            }
        } destination: { route in
            RouteScreen(route: route)
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: Tokens.sectionGap) {
            let continued = library.queries.continueItems(library.progress)
            if !continued.isEmpty {
                LibrarySection("Continue") {
                    if layout == .grid {
                        ItemGrid(items: continued)
                    } else {
                        ItemList(items: continued)
                    }
                }
            }
            UnsortedSection()
            let hubs = library.queries.hubItems
            if !hubs.isEmpty {
                LibrarySection("Sources") {
                    if layout == .grid {
                        ItemGrid(items: hubs)
                    } else {
                        ItemList(items: hubs)
                    }
                }
            }
            LibrarySection("Collections") {
                CollectionOptions(grouping: $grouping, sort: $sort, layout: $layout)
            } content: {
                let albums = library.queries.groups(by: grouping, sortedBy: sort, progress: library.progress)
                if layout == .grid {
                    CardColumns(items: albums, idealWidth: 170) { album in
                        AlbumTile(album: album)
                    }
                } else {
                    AlbumList(albums: albums)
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
        let preparing = imports.jobs.filter { $0.itemID == nil && !($0.readsLibraryFolder && $0.isPreparing) }
        let unsorted = library.queries.unsortedItems
        let entries = UnsortedEntry.all(preparing: preparing, unsorted: unsorted)
        if !entries.isEmpty {
            LibrarySection("Unsorted") {
                if layout == .grid {
                    CardColumns(items: entries, idealWidth: 170) { entry in
                        switch entry {
                        case let .job(job): PreparingTile(job: job)
                        case let .item(item): ItemTile(item: item)
                        }
                    }
                } else {
                    CardList(items: entries) { entry in
                        switch entry {
                        case let .job(job): PreparingRow(job: job)
                        case let .item(item): ItemRow(item: item)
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
        case let .job(job): "job-\(job.id)"
        case let .item(item): "item-\(item.id)"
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
                Text(title).font(Tokens.sectionTitle)
                Spacer(minLength: 4)
                accessory
            }
            content
        }
    }
}

extension LibrarySection where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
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
                    ForEach(LibraryGrouping.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Section("Sort By") {
                Picker("Sort By", selection: $sort) {
                    ForEach(GroupSort.allCases, id: \.self) { Text($0.title).tag($0) }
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
        case .albums: "My Collections"
        case .publishers: "Publishers"
        case .authors: "Authors"
        case .types: "Types"
        case .months: "Month Added"
        }
    }
}

private extension GroupSort {
    var title: String {
        switch self {
        case .standard: "Default"
        case .name: "Name"
        case .size: "Most Items"
        case .recent: "Recently Added"
        case .opened: "Recently Opened"
        }
    }
}
