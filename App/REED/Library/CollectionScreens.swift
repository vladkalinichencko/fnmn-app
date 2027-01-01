import CardSurface
import REEDCore
import REEDDesignSystem
import SwiftUI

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
    @AppStorage(ItemLayout.storageKey) private var layout = ItemLayout.grid

    var body: some View {
        let allAlbums = library.queries.albumSummaries

        NavigationStack {
            Group {
                if layout == .grid {
                    CardGrid(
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
                            pickerItemIDs: itemIDs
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
        if currentState == .all {
            library.send(.applyBatch(itemIDs.map { .removeFromCollection(album.name, itemID: $0) }))
        } else {
            library.send(.apply(.addToCollection(album.name, itemIDs: itemIDs)))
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
            ? ClipboardAdapter.copiedURLString()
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
