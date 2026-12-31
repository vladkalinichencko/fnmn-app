import REEDCore
import SwiftUI
import REEDDesignSystem

enum CollectionMembership: Equatable {
    case none
    case partial
    case all

    static func state(
        of itemIDs: [String],
        in collectionName: String,
        albumsOf: (String) -> [String]
    ) -> CollectionMembership {
        guard !itemIDs.isEmpty else {
            return .none
        }
        let matchingCount = itemIDs.filter { itemID in
            albumsOf(itemID).contains(collectionName)
        }.count
        if matchingCount == 0 {
            return .none
        }
        if matchingCount == itemIDs.count {
            return .all
        }
        return .partial
    }
}

struct AlbumTile: View {
    let album: AlbumSummary
    var membership: CollectionMembership?
    var pick: (() -> Void)?
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        Button(action: open) {
            label
        }
        .buttonStyle(.plain)
        .modifier(AlbumTileBehavior(album: album))
        .modifier(AlbumZoomSource(route: pick == nil ? route : nil))
    }

    private var route: Route {
        album.route
    }

    private func open() {
        if let pick {
            pick()
            return
        }
        navigation.open(route)
    }

    private var label: some View {
        AlbumFan(front: album.front)
            .overlay {
                REEDCollectionCaption(title: album.name, count: album.count)
            }
            .overlay(alignment: .topTrailing) {
                if let membership {
                    CollectionMembershipBadge(state: membership, showsBacking: true)
                }
            }
            .contentShape(.rect)
    }
}

private struct CollectionMembershipBadge: View {
    let state: CollectionMembership
    var showsBacking = false

    var body: some View {
        switch state {
        case .all:
            REEDCornerBadge(
                systemImage: "checkmark.circle.fill",
                foregroundStyle: REEDColor.accent,
                showsBacking: showsBacking
            )
        case .partial:
            REEDCornerBadge(
                systemImage: "minus.circle.fill",
                foregroundStyle: REEDColor.accent,
                showsBacking: showsBacking
            )
        case .none:
            EmptyView()
        }
    }
}

extension AlbumSummary {
    var route: Route {
        switch grouping {
        case .albums:
            .album(name)
        case .authors, .types, .months:
            .group(grouping, key)
        }
    }
}

struct AlbumList: View {
    let albums: [AlbumSummary]
    var membership: ((AlbumSummary) -> CollectionMembership)?
    var pick: ((AlbumSummary) -> Void)?

    var body: some View {
        CardList(items: albums) { album in
            AlbumRow(
                album: album,
                membership: membership?(album),
                pick: pick
            )
        }
    }
}

private struct AlbumRow: View {
    let album: AlbumSummary
    var membership: CollectionMembership?
    var pick: ((AlbumSummary) -> Void)?
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                AlbumRowStack(front: album.front)
                VStack(alignment: .leading, spacing: 3) {
                    Text(album.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("^[\(album.count) item](inflect: true)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                }
                Spacer(minLength: 4)
                if let membership {
                    CollectionMembershipBadge(state: membership)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .modifier(AlbumTileBehavior(album: album))
        .modifier(AlbumZoomSource(route: pick == nil ? album.route : nil))
    }

    private func open() {
        if let pick {
            pick(album)
            return
        }
        navigation.open(album.route)
    }
}

private struct AlbumFan: View {
    let front: [LibraryItem]

    var body: some View {
        REEDCollectionStack(showsBackingSheets: !front.isEmpty) {
            if let firstItem = front.first {
                if let itemCover = firstItem.cover {
                    CoverImage(cover: itemCover, cornerRadius: REEDRadius.tile, showsVignette: true) {
                        titleFace(firstItem)
                    }
                } else {
                    titleFace(firstItem)
                }
            } else {
                Image(systemName: "rectangle.stack")
                    .font(.largeTitle)
                    .foregroundStyle(REEDColor.metaText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func titleFace(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            itemTitle(item.title)
                .font(.headline.weight(.black))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            if let excerpt = item.excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(REEDMetrics.cardPadding)
        .padding(.top, REEDSpacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AlbumRowStack: View {
    let front: [LibraryItem]

    private static let cardWidth: CGFloat = ListThumbMetrics.width
    private static let cardHeight: CGFloat = ListThumbMetrics.height
    private static let cornerRadius: CGFloat = ListThumbMetrics.cornerRadius

    var body: some View {
        ZStack(alignment: .leading) {
            if let firstItem = front.first {
                blankCard(depth: 2)
                    .rotationEffect(.degrees(5))
                    .offset(x: 20, y: -1)
                blankCard(depth: 1)
                    .rotationEffect(.degrees(-3))
                    .offset(x: 12, y: 1)
                rowCard(firstItem)
                    .offset(x: 4)
            } else {
                blankCard(depth: 0)
                    .overlay {
                        Image(systemName: "rectangle.stack")
                            .font(.callout)
                            .foregroundStyle(REEDColor.metaText)
                    }
                    .rotationEffect(.degrees(-4))
                    .offset(x: 4)
            }
        }
        .frame(width: 64, height: Self.cardHeight + 6, alignment: .leading)
    }

    private func blankCard(depth: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return shape
            .fill(REEDColor.stackCardTint(depth: depth))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .frame(width: Self.cardWidth, height: Self.cardHeight)
    }

    private func rowCard(_ item: LibraryItem) -> some View {
        REEDCardThumbnail(width: ListThumbMetrics.width) {
            if let itemCover = item.cover {
                CoverImage(
                    cover: itemCover,
                    cornerRadius: 0,
                    size: ListThumbMetrics.size,
                    showsVignette: false
                ) {
                    frontTitleFace(item)
                }
            } else {
                frontTitleFace(item)
            }
        }
    }

    private func frontTitleFace(_ item: LibraryItem) -> some View {
        Text(item.title)
            .font(.system(size: 6, weight: .black))
            .foregroundStyle(.primary)
            .lineLimit(5)
            .multilineTextAlignment(.leading)
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(REEDColor.stackCardTint(depth: 0))
    }
}

private struct AlbumZoomSource: ViewModifier {
    let route: Route?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let route {
            content.zoomSource(of: route)
        } else {
            content
        }
    }
}

private struct AlbumTileBehavior: ViewModifier {
    let album: AlbumSummary
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryDialogs.self) private var dialogs

    @ViewBuilder
    func body(content: Content) -> some View {
        if album.grouping == .albums {
            content
                .dropDestination(for: String.self) { droppedItemIDs, _ in
                    Task {
                        await library.apply(.addToCollection(album.name, itemIDs: droppedItemIDs))
                    }
                    return !droppedItemIDs.isEmpty
                }
                .sensoryFeedback(.success, trigger: album.count) { previousCount, updatedCount in
                    updatedCount > previousCount
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") {
                        dialogs.send(.renameAlbum(album.name))
                    }
                    Button("Delete Collection", systemImage: "trash", role: .destructive) {
                        dialogs.sendAfterMenu(.confirmAlbumDelete(album.name))
                    }
                    .tint(REEDColor.destructive)
                }
        } else {
            content
        }
    }
}

struct GroupScreen: View {
    let grouping: LibraryGrouping
    let key: String
    @Environment(LibraryModel.self) private var library
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let groupItems = library.queries.items(in: grouping, key: key)
        let matchingItems = library.queries.search(
            debouncedQuery,
            in: groupItems
        )
        let homepages = Set(groupItems.compactMap(\.source?.homepage))

        Group {
            ArrangedItems(items: matchingItems, scope: "group:\(grouping.rawValue):\(key)")
        }
        .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .leadingNavigationTitle(library.queries.groupName(grouping, key: key))
        .task {
            library.apply(.openGroup(id: AlbumSummary.id(grouping, key)))
        }
        .toolbar {
            if grouping == .authors, homepages.count == 1, let homepage = homepages.first {
                Link(destination: homepage) {
                    Label("Open Site", systemImage: "arrow.up.right")
                        .foregroundStyle(.primary)
                }
                .tint(nil)
            }
        }
    }
}

struct AlbumScreen: View {
    let name: String
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryDialogs.self) private var dialogs
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let matchingItems = library.queries.search(
            debouncedQuery,
            in: library.queries.items(inAlbum: name)
        )

        Group {
            if library.queries.albumSummaries.contains(where: { $0.name == name }) {
                ArrangedItems(items: matchingItems, album: name, scope: "album:\(name)")
                    .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
            } else {
                REEDStateMessage("This collection is gone", systemImage: "rectangle.stack.badge.minus")
            }
        }
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .leadingNavigationTitle(name)
        .task {
            library.apply(.openGroup(id: AlbumSummary.id(.albums, name)))
        }
        .toolbar {
            Menu {
                Button("Rename", systemImage: "pencil") {
                    dialogs.send(.renameAlbum(name))
                }
                Button("Delete Collection", systemImage: "trash", role: .destructive) {
                    dialogs.sendAfterMenu(.confirmAlbumDelete(name))
                }
                .tint(REEDColor.destructive)
            } label: {
                Label("More", systemImage: "ellipsis")
                    .foregroundStyle(.primary)
            }
        }
    }
}

struct AlbumPicker: View {
    let itemIDs: [String]
    @Environment(LibraryModel.self) private var library
    @Environment(LibraryDialogs.self) private var dialogs
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let allAlbums = library.queries.albumSummaries

        NavigationStack {
            Group {
                if layout == .grid {
                    ReusableCardGrid(
                        sections: [
                            GridSectionModel(
                                id: "picker",
                                title: nil,
                                cards: allAlbums.map { albumSummary in
                                    GridCard(
                                        id: albumSummary.id,
                                        kind: .collection(albumSummary, membership: membership(of: albumSummary))
                                    )
                                }
                            )
                        ],
                        library: library,
                        onSelect: { card in
                            if case let .collection(albumSummary, _) = card.kind {
                                toggle(albumSummary)
                            }
                        },
                        verticalPadding: REEDSpacing.gap,
                        usesCanvasBackground: false
                    )
                    .ignoresSafeArea()
                } else {
                    ScrollView {
                        AlbumList(
                            albums: allAlbums,
                            membership: membership(of:),
                            pick: toggle
                        )
                        .reedPageColumn(layout.pageWidth)
                        .padding(.vertical, REEDSpacing.gap)
                    }
                    .reedCanvasBackground()
                }
            }
            .navigationTitle("Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dialogs.send(.dismiss)
                    } label: {
                        Label("Done", systemImage: "xmark")
                            .foregroundStyle(.primary)
                    }
                    .tint(nil)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dialogs.send(.nameAlbum(adding: itemIDs))
                    } label: {
                        Label("New Collection", systemImage: "plus")
                            .foregroundStyle(.primary)
                    }
                    .tint(nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func membership(of album: AlbumSummary) -> CollectionMembership {
        CollectionMembership.state(
            of: itemIDs,
            in: album.name
        ) { itemID in
            library.snapshot.albums(of: itemID)
        }
    }

    private func toggle(_ album: AlbumSummary) {
        let currentState = membership(of: album)
        dialogs.send(.dismiss)
        Task {
            if currentState == .all {
                for itemID in itemIDs {
                    await library.apply(.removeFromCollection(album.name, itemID: itemID))
                }
            } else {
                await library.apply(.addToCollection(album.name, itemIDs: itemIDs))
            }
        }
    }
}

struct SourceScreen: View {
    let id: String
    @Environment(LibraryModel.self) private var library
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let sourceItems = library.queries.items(fromSource: id)
        let matchingItems = library.queries.search(debouncedQuery, in: sourceItems)

        Group {
            ArrangedItems(items: matchingItems, scope: "source:\(id)")
        }
        .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .leadingNavigationTitle(sourceItems.first?.source?.name ?? "")
        .task {
            let groupKey = TextFold.folded(sourceItems.first?.source?.name ?? id)
            library.apply(.openGroup(id: AlbumSummary.id(.authors, groupKey)))
        }
        .toolbar {
            if let sourceHomepage = sourceItems.lazy.compactMap(\.source?.homepage).first {
                Link(destination: sourceHomepage) {
                    Label("Open Site", systemImage: "arrow.up.right")
                        .foregroundStyle(.primary)
                }
                .tint(nil)
            }
        }
    }
}

struct LinkSheet: View {
    @State var text: String
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(ImportJobs.self) private var imports
    @FocusState private var isFieldFocused: Bool

    init(initial: String) {
        let initialValue = initial.isEmpty
            ? (UIPasteboard.general.url?.absoluteString ?? "")
            : initial
        _text = State(initialValue: initialValue)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("https://", text: $text)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isFieldFocused)
                    .onSubmit(add)
            }
            .navigationTitle("Add Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") {
                        dialogs.send(.dismiss)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", systemImage: "checkmark", action: add)
                        .disabled(validatedLink == nil)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            isFieldFocused = true
        }
    }

    private var validatedLink: URL? {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(string: trimmedText).flatMap { candidateURL in
            CaptureRoute.source(for: candidateURL) != nil ? candidateURL : nil
        }
    }

    private func add() {
        guard let validatedLink else {
            return
        }
        imports.send(.submit(.link(validatedLink), id: UUID()))
        dialogs.send(.dismiss)
    }
}
