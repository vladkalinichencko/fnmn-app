import REEDCore
import SwiftUI
import REEDDesignSystem

struct SearchGridEntry: Identifiable, Equatable {
    let id: String
    let itemID: String
    let primaryHit: SearchHit
    let matchCount: Int

    static func grouped(_ hits: [SearchHit], sectionPrefix: String) -> [SearchGridEntry] {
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
}

struct SearchResults: View {
    let query: String
    var include: (@MainActor (SearchHit) -> Bool)?
    var groups: @MainActor ([SearchHit]) -> [(title: String, hits: [SearchHit])] = SearchHit.groupedBySource
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @AppStorage("collectionSort") private var sort = GroupSort.standard
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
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

    private struct PreparedMatchWell: Identifiable {
        let id: String
        let route: Route
        let seconds: Double?
        let attributedText: AttributedString
    }

    private struct SearchArticleGroup: Identifiable {
        let id: String
        let itemID: String
        let firstHit: SearchHit?
        let totalHits: Int
        let highlightedTitle: AttributedString?
        let wells: [PreparedMatchWell]
    }

    private struct SearchCollectionGroup: Identifiable {
        let id: String
        let name: String
        let articles: [SearchArticleGroup]

        @MainActor
        static func matchSpans(of query: String, in text: String) -> [TextSpan] {
            let wholeWordSpans = ReadingSearch.spans(of: query, in: text, wholeWords: true)
            if !wholeWordSpans.isEmpty {
                return wholeWordSpans
            }
            let substringSpans = ReadingSearch.spans(of: query, in: text)
            if !substringSpans.isEmpty {
                return substringSpans
            }
            return ReadingSearch.fuzzySpans(query: query, in: text)
        }

        @MainActor
        private static func makeWell(
            hit: SearchHit,
            id: String,
            query: String
        ) -> PreparedMatchWell? {
            guard !hit.text.isEmpty else {
                return nil
            }
            if hit.source == .material {
                let materialSpans = hit.span.map { [$0] } ?? matchSpans(of: query, in: hit.text)
                guard !materialSpans.isEmpty else {
                    return nil
                }
                return PreparedMatchWell(
                    id: id,
                    route: hit.route,
                    seconds: hit.seconds,
                    attributedText: highlightedMatch(hit.text, spans: materialSpans)
                )
            }
            let spans = hit.span.map { [$0] } ?? matchSpans(of: query, in: hit.text)
            return PreparedMatchWell(
                id: id,
                route: hit.route,
                seconds: hit.seconds,
                attributedText: highlightedMatch(hit.text, spans: spans)
            )
        }

        @MainActor
        static func makeArticleGroup(
            itemID: String,
            articleHits: [SearchHit],
            collectionName: String,
            query: String,
            titleOf: (String) -> String
        ) -> SearchArticleGroup {
            let title = titleOf(itemID)
            let titleSpans = matchSpans(of: query, in: title)
            let groupID = "\(collectionName)#\(itemID)"
            let wells = articleHits.enumerated().compactMap { offset, hit in
                makeWell(hit: hit, id: "\(groupID)#\(offset)", query: query)
            }
            return SearchArticleGroup(
                id: groupID,
                itemID: itemID,
                firstHit: articleHits.first,
                totalHits: articleHits.count,
                highlightedTitle: titleSpans.isEmpty ? nil : highlightedMatch(title, spans: titleSpans),
                wells: wells
            )
        }

        @MainActor
        static func appending(
            _ incomingHits: [SearchHit],
            to existingGroups: [SearchCollectionGroup],
            query: String,
            titleOf: (String) -> String,
            collectionsOf: (String) -> [String]
        ) -> [SearchCollectionGroup] {
            var groups = existingGroups
            var groupIndexByName = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($1.name, $0) })
            var incomingByCollectionAndArticle: [String: [String: [SearchHit]]] = [:]
            var collectionOrder: [String] = []
            var articleOrderByCollection: [String: [String]] = [:]

            for hit in incomingHits {
                for collectionName in collectionsOf(hit.itemID) {
                    if incomingByCollectionAndArticle[collectionName] == nil {
                        collectionOrder.append(collectionName)
                        articleOrderByCollection[collectionName] = []
                        incomingByCollectionAndArticle[collectionName] = [:]
                    }
                    if incomingByCollectionAndArticle[collectionName]?[hit.itemID] == nil {
                        articleOrderByCollection[collectionName]?.append(hit.itemID)
                        incomingByCollectionAndArticle[collectionName]?[hit.itemID] = []
                    }
                    incomingByCollectionAndArticle[collectionName]?[hit.itemID]?.append(hit)
                }
            }

            for collectionName in collectionOrder {
                let articleIDs = articleOrderByCollection[collectionName] ?? []
                let existingIndex = groupIndexByName[collectionName]
                var articles = existingIndex.map { groups[$0].articles } ?? []
                var articleIndexByID = Dictionary(uniqueKeysWithValues: articles.enumerated().map { ($1.itemID, $0) })

                for itemID in articleIDs {
                    let batchHits = incomingByCollectionAndArticle[collectionName]?[itemID] ?? []
                    guard !batchHits.isEmpty else {
                        continue
                    }
                    if let currentArticleIndex = articleIndexByID[itemID] {
                        let current = articles[currentArticleIndex]
                        let groupID = current.id
                        let startOffset = current.totalHits
                        let newWells = batchHits.enumerated().compactMap { offset, hit in
                            makeWell(hit: hit, id: "\(groupID)#\(startOffset + offset)", query: query)
                        }
                        articles[currentArticleIndex] = SearchArticleGroup(
                            id: current.id,
                            itemID: current.itemID,
                            firstHit: current.firstHit ?? batchHits.first,
                            totalHits: current.totalHits + batchHits.count,
                            highlightedTitle: current.highlightedTitle,
                            wells: current.wells + newWells
                        )
                    } else {
                        let created = makeArticleGroup(
                            itemID: itemID,
                            articleHits: batchHits,
                            collectionName: collectionName,
                            query: query,
                            titleOf: titleOf
                        )
                        articleIndexByID[itemID] = articles.count
                        articles.append(created)
                    }
                }

                if let existingIndex {
                    groups[existingIndex] = SearchCollectionGroup(
                        id: collectionName,
                        name: collectionName,
                        articles: articles
                    )
                } else {
                    groupIndexByName[collectionName] = groups.count
                    groups.append(
                        SearchCollectionGroup(
                            id: collectionName,
                            name: collectionName,
                            articles: articles
                        )
                    )
                }
            }

            return groups
        }

        @MainActor
        static func grouped(
            _ hits: [SearchHit],
            query: String,
            sort: GroupSort = .standard,
            titleOf: (String) -> String,
            collectionsOf: (String) -> [String],
            addedAtOf: (String) -> Date? = { _ in nil },
            openedAtOf: (String) -> Date? = { _ in nil }
        ) -> [SearchCollectionGroup] {
            var collectionOrder: [String] = []
            var articleOrderByCollection: [String: [String]] = [:]
            var hitsByCollectionAndArticle: [String: [String: [SearchHit]]] = [:]

            for hit in hits {
                for collectionName in collectionsOf(hit.itemID) {
                    if hitsByCollectionAndArticle[collectionName] == nil {
                        collectionOrder.append(collectionName)
                        articleOrderByCollection[collectionName] = []
                        hitsByCollectionAndArticle[collectionName] = [:]
                    }
                    if hitsByCollectionAndArticle[collectionName]?[hit.itemID] == nil {
                        articleOrderByCollection[collectionName]?.append(hit.itemID)
                        hitsByCollectionAndArticle[collectionName]?[hit.itemID] = []
                    }
                    hitsByCollectionAndArticle[collectionName]?[hit.itemID]?.append(hit)
                }
            }

            let groups = collectionOrder.map { collectionName in
                let articleIDs = articleOrderByCollection[collectionName] ?? []
                let articles = articleIDs.map { itemID in
                    makeArticleGroup(
                        itemID: itemID,
                        articleHits: hitsByCollectionAndArticle[collectionName]?[itemID] ?? [],
                        collectionName: collectionName,
                        query: query,
                        titleOf: titleOf
                    )
                }
                let orderedArticles = sortedArticles(
                    articles,
                    by: sort,
                    titleOf: titleOf,
                    addedAtOf: addedAtOf,
                    openedAtOf: openedAtOf
                )
                return SearchCollectionGroup(
                    id: collectionName,
                    name: collectionName,
                    articles: orderedArticles
                )
            }

            return sortedGroups(
                groups,
                by: sort,
                addedAtOf: addedAtOf,
                openedAtOf: openedAtOf
            )
        }

        private static func sortedArticles(
            _ articles: [SearchArticleGroup],
            by sort: GroupSort,
            titleOf: (String) -> String,
            addedAtOf: (String) -> Date?,
            openedAtOf: (String) -> Date?
        ) -> [SearchArticleGroup] {
            switch sort {
            case .standard:
                return articles
            case .name:
                return articles.sorted {
                    titleOf($0.itemID).localizedStandardCompare(titleOf($1.itemID)) == .orderedAscending
                }
            case .size:
                return articles.sorted {
                    if $0.totalHits != $1.totalHits {
                        return $0.totalHits > $1.totalHits
                    }
                    return titleOf($0.itemID).localizedStandardCompare(titleOf($1.itemID)) == .orderedAscending
                }
            case .recent:
                return articles.sorted {
                    let left = addedAtOf($0.itemID) ?? .distantPast
                    let right = addedAtOf($1.itemID) ?? .distantPast
                    if left != right {
                        return left > right
                    }
                    return titleOf($0.itemID).localizedStandardCompare(titleOf($1.itemID)) == .orderedAscending
                }
            case .opened:
                return articles.sorted {
                    let left = openedAtOf($0.itemID) ?? .distantPast
                    let right = openedAtOf($1.itemID) ?? .distantPast
                    if left != right {
                        return left > right
                    }
                    return titleOf($0.itemID).localizedStandardCompare(titleOf($1.itemID)) == .orderedAscending
                }
            }
        }

        private static func sortedGroups(
            _ groups: [SearchCollectionGroup],
            by sort: GroupSort,
            addedAtOf: (String) -> Date?,
            openedAtOf: (String) -> Date?
        ) -> [SearchCollectionGroup] {
            switch sort {
            case .standard:
                return groups
            case .name:
                return groups.sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            case .size:
                return groups.sorted {
                    let leftTotal = $0.articles.reduce(0) { $0 + $1.totalHits }
                    let rightTotal = $1.articles.reduce(0) { $0 + $1.totalHits }
                    if leftTotal != rightTotal {
                        return leftTotal > rightTotal
                    }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            case .recent:
                return groups.sorted {
                    let left = $0.articles.compactMap { addedAtOf($0.itemID) }.max() ?? .distantPast
                    let right = $1.articles.compactMap { addedAtOf($0.itemID) }.max() ?? .distantPast
                    if left != right {
                        return left > right
                    }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            case .opened:
                return groups.sorted {
                    let left = $0.articles.compactMap { openedAtOf($0.itemID) }.max() ?? .distantPast
                    let right = $1.articles.compactMap { openedAtOf($0.itemID) }.max() ?? .distantPast
                    if left != right {
                        return left > right
                    }
                    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
            }
        }
    }

    private static func highlightedMatch(_ text: String, spans: [TextSpan]) -> AttributedString {
        var result = AttributedString.highlighted(text, spans: spans)
        for span in spans {
            guard let matchedRange = span.range(in: text) else {
                continue
            }
            let startOffset = text.distance(from: text.startIndex, to: matchedRange.lowerBound)
            let endOffset = text.distance(from: text.startIndex, to: matchedRange.upperBound)
            let startIndex = result.characters.index(result.startIndex, offsetBy: startOffset)
            let endIndex = result.characters.index(result.startIndex, offsetBy: endOffset)
            result[startIndex..<endIndex].foregroundColor = .primary
            result[startIndex..<endIndex].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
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

extension SearchHit {
    var route: Route {
        Route(itemID: itemID, piece: piece, seconds: seconds)
    }
}

enum SearchScreenState: Equatable {
    case idle
    case searching(String, [SearchHit])
    case ready(String, [SearchHit])

    var all: [SearchHit] {
        switch self {
        case .idle:
            []
        case let .searching(_, searchHits), let .ready(_, searchHits):
            searchHits
        }
    }

    var isSearching: Bool {
        if case .searching = self {
            return true
        }
        return false
    }

    func isSearching(for query: String) -> Bool {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        switch self {
        case .idle, .searching:
            return true
        case let .ready(completedQuery, _):
            return completedQuery != query
        }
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
