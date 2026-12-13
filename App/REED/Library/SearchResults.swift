import REEDCore
import SwiftUI

struct SearchGridEntry: Identifiable, Equatable {
    let id: String
    let itemID: String
    let primaryHit: SearchHit
    let matchCount: Int
}

enum SearchResultGrouping {
    static func groupByCollections(
        hits: [SearchHit],
        groups: [(key: String, name: String)],
        grouping: LibraryGrouping,
        item: (String) -> LibraryItem?,
        albumsOf: (String) -> [String]
    ) -> [(title: String, hits: [SearchHit])] {
        var hitsByGroupKey: [String: [SearchHit]] = [:]
        var unmatchedHits: [SearchHit] = []
        let validGroupKeys = Set(groups.map(\.key))

        for hit in hits {
            let candidateKeys = groupKeys(
                for: hit.itemID,
                grouping: grouping,
                item: item,
                albumsOf: albumsOf
            )
            let matchedKeys = candidateKeys.filter { key in
                validGroupKeys.contains(key)
            }
            if matchedKeys.isEmpty {
                unmatchedHits.append(hit)
            } else {
                for key in matchedKeys {
                    hitsByGroupKey[key, default: []].append(hit)
                }
            }
        }

        var sections: [(title: String, hits: [SearchHit])] = []
        for group in groups {
            if let groupHits = hitsByGroupKey[group.key], !groupHits.isEmpty {
                sections.append((title: group.name, hits: groupHits))
            }
        }
        if !unmatchedHits.isEmpty {
            let fallbackTitle = grouping == .albums ? "Unsorted" : "Other"
            sections.append((title: fallbackTitle, hits: unmatchedHits))
        }
        return sections
    }

    static func gridEntries(for hits: [SearchHit], sectionPrefix: String) -> [SearchGridEntry] {
        var orderedItemIDs: [String] = []
        var bestHitByItemID: [String: SearchHit] = [:]
        var countByItemID: [String: Int] = [:]

        for hit in hits {
            if bestHitByItemID[hit.itemID] == nil {
                orderedItemIDs.append(hit.itemID)
                bestHitByItemID[hit.itemID] = hit
            } else if let existing = bestHitByItemID[hit.itemID],
                      existing.source == .material,
                      hit.source != .material {
                bestHitByItemID[hit.itemID] = hit
            }
            countByItemID[hit.itemID, default: 0] += 1
        }

        return orderedItemIDs.compactMap { itemID in
            guard let primaryHit = bestHitByItemID[itemID] else {
                return nil
            }
            return SearchGridEntry(
                id: "\(sectionPrefix)#\(itemID)",
                itemID: itemID,
                primaryHit: primaryHit,
                matchCount: countByItemID[itemID] ?? 1
            )
        }
    }

    private static func groupKeys(
        for itemID: String,
        grouping: LibraryGrouping,
        item: (String) -> LibraryItem?,
        albumsOf: (String) -> [String]
    ) -> [String] {
        switch grouping {
        case .albums:
            return albumsOf(itemID)
        case .authors:
            guard let resolvedItem = item(itemID),
                  let authorName = resolvedItem.byline ?? resolvedItem.source?.name else {
                return []
            }
            return [TextFold.folded(authorName)]
        case .types:
            guard let resolvedItem = item(itemID) else {
                return []
            }
            switch resolvedItem.kind {
            case .article:
                return ["article"]
            case .video:
                return ["video"]
            case .book:
                return ["book"]
            case .link:
                return ["link"]
            case .hub:
                return ["hub"]
            }
        case .months:
            guard let resolvedItem = item(itemID) else {
                return []
            }
            guard let addedDate = resolvedItem.addedAt else {
                return ["0000"]
            }
            let components = Calendar.current.dateComponents([.year, .month], from: addedDate)
            let yearMonthKey = String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
            return [yearMonthKey]
        }
    }
}

struct SearchResults: View {
    let query: String
    var include: (@MainActor (SearchHit) -> Bool)?
    var groups: @MainActor ([SearchHit]) -> [(title: String, hits: [SearchHit])] = SearchHit.groupedBySource
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var state = SearchScreenState.idle

    var body: some View {
        let filteredHits = state.all.filter { searchHit in
            include?(searchHit) ?? true
        }
        let groupedSections = groups(filteredHits)

        SearchResultsList(
            query: query,
            searching: state.isSearching,
            empty: groupedSections.allSatisfy(\.hits.isEmpty)
        ) {
            ForEach(Array(groupedSections.enumerated()), id: \.offset) { sectionIndex, resultSection in
                VStack(alignment: .leading, spacing: Tokens.gap) {
                    Text(resultSection.title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.primary)

                    if layout == .grid {
                        let gridEntries = SearchResultGrouping.gridEntries(
                            for: resultSection.hits,
                            sectionPrefix: "\(sectionIndex):\(resultSection.title)"
                        )
                        CardColumns(items: gridEntries, idealWidth: 170) { entry in
                            searchGridCard(entry)
                        }
                    } else {
                        LazyVStack(spacing: Tokens.listRowSpacing) {
                            ForEach(Array(resultSection.hits.enumerated()), id: \.offset) { _, searchHit in
                                Button {
                                    navigation.open(searchHit.route)
                                } label: {
                                    ResultRow(
                                        title: library.queries.item(searchHit.itemID)?.title ?? searchHit.itemID,
                                        subtitle: searchHit.source == .material ? nil : searchHit.source.title,
                                        collections: library.snapshot.albums(of: searchHit.itemID),
                                        excerpt: searchHit.text,
                                        spans: [searchHit.span].compactMap(\.self),
                                        seconds: searchHit.seconds
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .itemSelection()
        .task(id: query) {
            await search()
        }
    }

    @ViewBuilder
    private func searchGridCard(_ entry: SearchGridEntry) -> some View {
        let hit = entry.primaryHit
        let collections = library.snapshot.albums(of: entry.itemID)
        let collectionLabel = collections.isEmpty ? nil : collections.joined(separator: " · ")

        if let resolvedItem = library.queries.item(entry.itemID) {
            ItemTile(
                item: resolvedItem,
                query: query,
                collectionLabel: collectionLabel,
                matchedExcerpt: hit.text,
                matchedSpans: [hit.span].compactMap(\.self)
            ) {
                navigation.open(hit.route)
            }
        } else {
            Button {
                navigation.open(hit.route)
            } label: {
                ResultRow(
                    title: entry.itemID,
                    subtitle: hit.source == .material ? nil : hit.source.title,
                    collections: collections,
                    excerpt: hit.text,
                    spans: [hit.span].compactMap(\.self),
                    seconds: hit.seconds
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func search() async {
        let activeQuery = query
        guard activeQuery.contains(where: { !$0.isWhitespace }) else {
            state = .idle
            return
        }

        state = .searching(activeQuery, [])
        let searchHits = await library.search(activeQuery) { incomingHits in
            guard !Task.isCancelled else {
                return
            }
            state.absorb(incomingHits, needle: activeQuery)
        }

        guard !Task.isCancelled else {
            return
        }
        state = .ready(searchHits)
    }
}

extension SearchHit {
    var route: Route {
        switch source {
        case .transcript:
            .item(itemID, seconds: seconds)
        case .material, .text, .annotation:
            .item(itemID, piece: piece)
        }
    }
}

enum SearchScreenState: Equatable {
    case idle
    case searching(String, [SearchHit])
    case ready([SearchHit])

    var all: [SearchHit] {
        switch self {
        case .idle:
            []
        case let .searching(_, searchHits), let .ready(searchHits):
            searchHits
        }
    }

    var isSearching: Bool {
        if case .searching = self {
            return true
        }
        return false
    }

    mutating func absorb(_ newHits: [SearchHit], needle: String) {
        guard case let .searching(activeQuery, accumulatedHits) = self,
              activeQuery == needle else {
            return
        }
        self = .searching(activeQuery, accumulatedHits + newHits)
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
                        .foregroundStyle(Tokens.metaText)
                } else if let subtitle {
                    Text(subtitle)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Tokens.metaText)
                        .lineLimit(1)
                }
            }
            if !collections.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(collections, id: \.self) { collectionName in
                            Label(collectionName, systemImage: "rectangle.stack")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Tokens.metaText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.06), in: .capsule)
                        }
                    }
                }
            }
            if let excerpt, !excerpt.isEmpty {
                Text(AttributedString.highlighted(excerpt, spans: spans))
                    .font(.callout)
                    .foregroundStyle(Tokens.metaText)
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
