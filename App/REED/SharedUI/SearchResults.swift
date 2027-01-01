import CardSurface
import REEDCore
import SwiftUI
import REEDDesignSystem

struct SearchResults: View {
    let query: String
    var include: (@MainActor (SearchHit) -> Bool)?
    var groups: @MainActor ([SearchHit]) -> [(title: String, hits: [SearchHit])] = SearchHit.groupedBySource
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @AppStorage(GroupSort.storageKey) private var sort = GroupSort.standard
    @AppStorage(ItemLayout.storageKey) private var layout = ItemLayout.grid
    @State private var state = SearchScreenState.idle
    @State private var collectionGroups: [SearchCollectionGroup] = []
    @State private var expandedArticleIDs: Set<String> = []
    @State private var contentWidth: CGFloat = 0

    private var initialWellsPerRow: Int {
        max(
            REEDCardColumns<PreparedMatchWell, EmptyView>.columns(
                forWidth: contentWidth,
                idealWidth: REEDMetrics.cardIdealWidth,
                spacing: REEDSpacing.gap
            ),
            1
        )
    }

    private var summaryText: String? {
        guard case let .ready(completedQuery, allHits) = state,
              completedQuery == query else {
            return nil
        }
        let articleIDs = Set(collectionGroups.flatMap { group in
            group.articles.map(\.itemID)
        })
        let totalMatches = allHits.count
        guard !articleIDs.isEmpty else {
            return nil
        }
        let articleLabel = articleIDs.count == 1 ? "1 item" : "\(articleIDs.count) items"
        let matchLabel = totalMatches == 1 ? "1 match" : "\(totalMatches) matches"
        return "\(articleLabel) → \(matchLabel)"
    }

    var body: some View {
        SearchResultsList(
            query: query,
            searching: state.isSearching(for: query),
            empty: collectionGroups.isEmpty,
            summary: summaryText,
            incomplete: library.searchIncomplete
        ) {
            searchSortMenu
        } content: {
            LazyVStack(alignment: .leading, spacing: REEDSpacing.section) {
                ForEach(collectionGroups) { collectionGroup in
                    VStack(alignment: .leading, spacing: REEDSpacing.gap) {
                        Text(collectionGroup.name)
                            .font(REEDTypography.sectionTitle)
                            .foregroundStyle(.primary)

                        LazyVStack(alignment: .leading, spacing: REEDSpacing.gap) {
                            ForEach(collectionGroup.articles) { articleGroup in
                                articleSection(articleGroup)
                                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                            }
                        }
                    }
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { measuredWidth in
                contentWidth = measuredWidth
            }
        }
        .task(id: "\(library.searchRevision):\(query)") {
            await search()
        }
        .onChange(of: sort) {
            guard case let .ready(completedQuery, _) = state,
                  completedQuery == query else {
                return
            }
            withAnimation(REEDMotion.snappy) {
                rebuildGroups()
            }
        }
    }

    private var searchSortMenu: some View {
        ViewOptionsMenu(
            title: "Sort Search Results",
            sort: $sort,
            sortTitle: \.title
        )
    }

    @ViewBuilder
    private func articleSection(_ articleGroup: SearchArticleGroup) -> some View {
        let isExpanded = expandedArticleIDs.contains(articleGroup.id)
        let visibleWells = isExpanded
            ? articleGroup.wells
            : Array(articleGroup.wells.prefix(initialWellsPerRow))
        let hasMore = articleGroup.wells.count > visibleWells.count

        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            if visibleWells.isEmpty {
                if let item = library.queries.item(articleGroup.itemID) {
                    ItemCollection(items: [item], query: query)
                }
            } else {
                articleHeader(articleGroup)
                if layout == .grid {
                    REEDCardColumns(items: visibleWells, idealWidth: REEDMetrics.cardIdealWidth) { well in
                        matchWellButton(well)
                    }
                } else {
                    CardList(items: visibleWells) { well in
                        matchWellRow(well)
                    }
                }
                if hasMore {
                    Button {
                        expandedArticleIDs.insert(articleGroup.id)
                    } label: {
                        Text("Show all \(articleGroup.wells.count) matches")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(REEDColor.metaText)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func articleHeader(_ articleGroup: SearchArticleGroup) -> some View {
        let item = library.queries.item(articleGroup.itemID)
        let title = item?.title ?? articleGroup.itemID

        return Button {
            if let firstHit = articleGroup.firstHit {
                navigation.open(firstHit.route)
            } else {
                navigation.open(.item(articleGroup.itemID))
            }
        } label: {
            REEDCountTitle(
                articleGroup.highlightedTitle ?? AttributedString(title),
                count: articleGroup.totalHits
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let item {
                ItemActions(items: [item])
            }
        }
    }

    private func matchWellButton(_ well: PreparedMatchWell) -> some View {
        Button {
            navigation.open(well.route)
        } label: {
            REEDMatchWell {
                matchWellContent(well, fillHeight: true)
            }
        }
        .buttonStyle(.plain)
    }

    private func matchWellRow(_ well: PreparedMatchWell) -> some View {
        Button {
            navigation.open(well.route)
        } label: {
            matchWellContent(well, fillHeight: false)
                .padding(.horizontal, REEDSpacing.md)
                .padding(.vertical, 10)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func matchWellContent(_ well: PreparedMatchWell, fillHeight: Bool) -> some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if let seconds = well.seconds {
                Text(ResultRow.time(seconds))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(REEDColor.metaText)
            }
            Text(well.attributedText)
                .font(.callout)
                .foregroundStyle(REEDColor.metaText)
                .multilineTextAlignment(.leading)
                .lineLimit(fillHeight ? nil : 3)
                .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        }
    }

    private func rebuildGroups() {
        let filteredHits = state.all.filter { searchHit in
            include?(searchHit) ?? true
        }
        collectionGroups = SearchCollectionGroup.grouped(
            filteredHits,
            query: query,
            sort: sort,
            titleOf: { itemID in
                library.queries.item(itemID)?.title ?? itemID
            },
            collectionsOf: { itemID in
                let albums = library.snapshot.albums(of: itemID)
                return albums.isEmpty ? ["Unsorted"] : albums
            },
            addedAtOf: { itemID in
                library.snapshot.addedAt[itemID]
            },
            openedAtOf: { itemID in
                library.progress.readings[itemID]?.openedAt
            }
        )
    }

    private func search() async {
        expandedArticleIDs = []
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state = .idle
            collectionGroups = []
            return
        }
        let activeQuery = query
        state = .searching(activeQuery, [])
        try? await Task.sleep(for: .milliseconds(160))
        guard !Task.isCancelled else {
            return
        }
        collectionGroups = []
        let searchHits = await library.search(activeQuery) { incomingHits in
            guard !Task.isCancelled else {
                return
            }
            let filteredHits = incomingHits.filter { searchHit in
                include?(searchHit) ?? true
            }
            state.absorb(incomingHits, needle: activeQuery)
            guard !filteredHits.isEmpty else {
                return
            }
            collectionGroups = SearchCollectionGroup.appending(
                filteredHits,
                to: collectionGroups,
                query: activeQuery,
                titleOf: { itemID in
                    library.queries.item(itemID)?.title ?? itemID
                },
                collectionsOf: { itemID in
                    let albums = library.snapshot.albums(of: itemID)
                    return albums.isEmpty ? ["Unsorted"] : albums
                }
            )
        }

        guard !Task.isCancelled else {
            return
        }
        state = .ready(activeQuery, searchHits)
        if sort != .standard {
            rebuildGroups()
        } else if collectionGroups.isEmpty && !searchHits.isEmpty {
            rebuildGroups()
        }
    }
}

struct ResultRow: View {
    let title: String
    var subtitle: String?
    var collections: [String] = []
    var excerpt: String?
    var spans: [TextSpan] = []
    var seconds: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                if let seconds {
                    Text(Self.time(seconds))
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(REEDColor.metaText)
                } else if let subtitle {
                    Text(subtitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                        .lineLimit(1)
                }
            }
            if !collections.isEmpty {
                Label(collections.joined(separator: " · "), systemImage: "rectangle.stack")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(REEDColor.metaText)
                    .lineLimit(1)
            }
            if let excerpt, !excerpt.isEmpty {
                Text(AttributedString.highlighted(excerpt, spans: spans))
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    static func time(_ seconds: Double) -> String {
        let totalSeconds = Int(seconds.rounded())
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}
