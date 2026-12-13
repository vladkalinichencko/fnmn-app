import REEDCore
import SwiftUI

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
        VStack(alignment: .leading, spacing: 4) {
            AlbumFan(front: album.front)
                .aspectRatio(Tokens.tileAspect, contentMode: .fit)
                .overlay {
                    if membership == .all {
                        RoundedRectangle(cornerRadius: Tokens.tileRadius, style: .continuous)
                            .stroke(Tokens.accent, lineWidth: 2.5)
                            .padding(4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let membership {
                        CollectionMembershipBadge(state: membership)
                            .padding(8)
                    }
                }
            HStack(alignment: .firstTextBaseline) {
                Text(album.name)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(album.count, format: .number)
                    .foregroundStyle(Tokens.metaText)
            }
            .font(.title3.weight(.black))
            .padding(.horizontal, 4)
        }
        .contentShape(.rect)
    }
}

private struct CollectionMembershipBadge: View {
    let state: CollectionMembership

    var body: some View {
        let symbolName: String
        let tintColor: Color
        switch state {
        case .all:
            symbolName = "checkmark.circle.fill"
            tintColor = Tokens.accent
        case .partial:
            symbolName = "minus.circle.fill"
            tintColor = Tokens.accent
        case .none:
            symbolName = "circle"
            tintColor = Tokens.metaText
        }

        return Image(systemName: symbolName)
            .font(.title3.weight(.semibold))
            .foregroundStyle(tintColor)
            .padding(6)
            .background(.ultraThinMaterial, in: .circle)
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
                        .foregroundStyle(Tokens.metaText)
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
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if front.isEmpty {
                    Image(systemName: "rectangle.stack")
                        .font(.largeTitle)
                        .foregroundStyle(Tokens.metaText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .plate(cornerRadius: Tokens.tileRadius)
                } else {
                    ZStack {
                        ForEach(Array(front.prefix(3).enumerated().reversed()), id: \.element.id) { cardIndex, materialItem in
                            card(materialItem, place: place(cardIndex))
                        }
                    }
                    .padding(2)
                }
            }
    }

    private struct Place {
        let degrees: Double
        let scale: CGFloat
        let offset: CGSize
    }

    private func place(_ index: Int) -> Place {
        Place(
            degrees: front.count == 1 ? -3 : Self.angles[index],
            scale: 0.80,
            offset: CGSize(width: Self.shifts[index], height: index == 0 ? 3 : -3)
        )
    }

    private func card(_ item: LibraryItem, place: Place) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: Tokens.tileRadius, style: .continuous)

        return Group {
            if let itemCover = item.cover {
                CoverImage(cover: itemCover, cornerRadius: Tokens.tileRadius) {
                    titleFace(item)
                }
            } else {
                titleFace(item)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardShape.fill(Tokens.plateTint))
        .clipShape(cardShape)
        .overlay {
            cardShape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(
            color: .black.opacity(Tokens.cardShadowOpacity),
            radius: Tokens.cardShadowRadius,
            y: 1
        )
        .scaleEffect(place.scale)
        .rotationEffect(.degrees(place.degrees))
        .offset(place.offset)
    }

    private func titleFace(_ item: LibraryItem) -> some View {
        Text(item.title)
            .font(.headline.weight(.black))
            .foregroundStyle(.primary)
            .lineLimit(5)
            .multilineTextAlignment(.leading)
            .padding(Tokens.tilePadding)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Tokens.plateTint)
    }

    private static let angles: [Double] = [-4, 0, 5]
    private static let shifts: [CGFloat] = [-6, 0, 6]
}

private struct AlbumRowStack: View {
    let front: [LibraryItem]

    private static let cardWidth: CGFloat = 32
    private static let cardHeight: CGFloat = 44
    private static let cornerRadius: CGFloat = min(cardWidth, cardHeight) * 0.18
    private static let angles: [Double] = [-4, 1, 5]
    private static let horizontalStep: CGFloat = 14
    private static let verticalShifts: [CGFloat] = [-1, 0, 1]

    var body: some View {
        ZStack(alignment: .leading) {
            if front.isEmpty {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .fill(Tokens.plateTint)
                    .overlay {
                        Image(systemName: "rectangle.stack")
                            .font(.callout)
                            .foregroundStyle(Tokens.metaText)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .stroke(.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .frame(width: Self.cardWidth, height: Self.cardHeight)
                    .rotationEffect(.degrees(-4))
                    .offset(x: 5)
            } else {
                let visibleCards = Array(front.prefix(3))
                ForEach(Array(visibleCards.enumerated().reversed()), id: \.element.id) { cardIndex, materialItem in
                    rowCard(materialItem)
                        .rotationEffect(.degrees(Self.angles[cardIndex]))
                        .offset(
                            x: 5 + CGFloat(cardIndex) * Self.horizontalStep,
                            y: Self.verticalShifts[cardIndex]
                        )
                }
            }
        }
        .frame(width: 72, height: 54, alignment: .leading)
    }

    private func rowCard(_ item: LibraryItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        return Group {
            if let itemCover = item.cover {
                CoverImage(cover: itemCover, cornerRadius: Self.cornerRadius) {
                    rowTitleFace(item)
                }
            } else {
                rowTitleFace(item)
            }
        }
        .frame(width: Self.cardWidth, height: Self.cardHeight)
        .clipShape(shape)
        .overlay {
            shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(
            color: .black.opacity(Tokens.cardShadowOpacity),
            radius: Tokens.cardShadowRadius,
            y: 1
        )
    }

    private func rowTitleFace(_ item: LibraryItem) -> some View {
        Text(item.title)
            .font(.system(size: 7.5, weight: .bold))
            .foregroundStyle(.primary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Tokens.plateTint)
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
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let groupItems = library.queries.items(in: grouping, key: key)
        let matchingItems = library.queries.search(
            debouncedQuery,
            in: groupItems
        )
        let homepages = Set(groupItems.compactMap(\.source?.homepage))

        ScrollView {
            ArrangedItems(items: matchingItems, scope: "group:\(grouping.rawValue):\(key)")
                .padding(.horizontal, Tokens.gutter)
        }
        .background(Tokens.canvas)
        .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle(library.queries.groupName(grouping, key: key))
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
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let matchingItems = library.queries.search(
            debouncedQuery,
            in: library.queries.items(inAlbum: name)
        )

        Group {
            if library.queries.albumSummaries.contains(where: { $0.name == name }) {
                ScrollView {
                    ArrangedItems(items: matchingItems, album: name, scope: "album:\(name)")
                        .padding(.horizontal, Tokens.gutter)
                }
                .background(Tokens.canvas)
                .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
            } else {
                ContentUnavailableView("This collection is gone", systemImage: "rectangle.stack.badge.minus")
            }
        }
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle(name)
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
            ScrollView {
                Group {
                    if layout == .grid {
                        CardColumns(items: allAlbums, idealWidth: 170) { albumSummary in
                            AlbumTile(
                                album: albumSummary,
                                membership: membership(of: albumSummary)
                            ) {
                                toggle(albumSummary)
                            }
                        }
                    } else {
                        AlbumList(
                            albums: allAlbums,
                            membership: membership(of:),
                            pick: toggle
                        )
                    }
                }
                .padding(.horizontal, Tokens.gutter)
                .padding(.vertical, Tokens.gap)
            }
            .background(Tokens.canvas)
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
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let sourceItems = library.queries.items(fromSource: id)
        let matchingItems = library.queries.search(debouncedQuery, in: sourceItems)

        ScrollView {
            ArrangedItems(items: matchingItems, scope: "source:\(id)")
                .padding(.horizontal, Tokens.gutter)
        }
        .background(Tokens.canvas)
        .noResults(for: debouncedQuery, when: matchingItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle(sourceItems.first?.source?.name ?? "")
        .task {
            let groupKey = TextFold.folded(sourceItems.first?.source?.name ?? id)
            library.apply(.openGroup(id: AlbumSummary.id(.authors, groupKey)))
        }
        .toolbar {
            if let sourceHomepage = sourceItems.lazy.compactMap(\.source?.homepage).first {
                Link(destination: sourceHomepage) {
                    Label("Open Site", systemImage: "arrow.up.right")
                }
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
