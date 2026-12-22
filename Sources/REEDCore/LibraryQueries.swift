import Foundation

public struct LibraryQueries: Sendable {
    public let allItems: [LibraryItem]
    public let items: [LibraryItem]
    public let archivedItems: [LibraryItem]
    public let unsortedItems: [LibraryItem]
    public let hubItems: [LibraryItem]
    public let sources: [SourceSummary]
    public let standaloneSources: [StandaloneSource]
    public let albumSummaries: [AlbumSummary]
    public private(set) var annotationGroups: [AnnotationGroup]
    public private(set) var annotatedIDs: Set<String>
    public let archivedIDs: Set<String>
    public let storedJobIDs: Set<String>
    private var snapshot: LibrarySnapshot
    private let byID: [String: LibraryItem]
    private let entryIndices: [String: Int]
    private let bySource: [String: [LibraryItem]]
    private var annotationsByMaterial: [String: [Int: [Annotation]]]

    public init(_ snapshot: LibrarySnapshot) {
        let collectedItems = Self.collect(snapshot)
        let itemsByID = Dictionary(collectedItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        self.snapshot = snapshot
        allItems = collectedItems
        let archivedIndexByID = Dictionary(
            snapshot.archived.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { _, last in last }
        )
        items = collectedItems.filter { archivedIndexByID[$0.id] == nil }
        archivedItems = collectedItems
            .filter { archivedIndexByID[$0.id] != nil }
            .sorted { (archivedIndexByID[$0.id] ?? -1) > (archivedIndexByID[$1.id] ?? -1) }

        hubItems = items.filter { $0.kind == .hub }
        unsortedItems = items.filter { $0.kind != .hub && snapshot.albums(of: $0.id).isEmpty }
        albumSummaries = Self.albumSummaries(items: items, snapshot: snapshot)
        annotationGroups = Self.annotationGroups(snapshot: snapshot, itemsByID: itemsByID)
        annotatedIDs = Set(snapshot.annotations.map(\.materialID))
        archivedIDs = Set(archivedItems.map(\.id))
        byID = itemsByID
        entryIndices = Dictionary(
            snapshot.articles.enumerated().map { ($0.element.material.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        storedJobIDs = Set(snapshot.articles.compactMap(\.serverJobID))
        let sourcesByID = items.reduce(into: [String: [LibraryItem]]()) { grouped, item in
            if let source = item.source {
                grouped[source.id, default: []].append(item)
            }
        }
        bySource = sourcesByID
        sources = sourcesByID.values.compactMap { groupItems -> SourceSummary? in
            guard let source = groupItems.first?.source else {
                return nil
            }
            return SourceSummary(source: source, count: groupItems.count)
        }
        .sorted { left, right in
            if left.count != right.count {
                return left.count > right.count
            }
            let nameOrder = left.name.localizedStandardCompare(right.name)
            return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
        }
        standaloneSources = Self.collectStandaloneSources(
            items: items,
            hubItems: hubItems,
            catalog: snapshot.browserCatalog,
            deletedIDs: Set(snapshot.deletedAt.keys)
        )
        annotationsByMaterial = Self.indexAnnotations(snapshot.annotations)
    }

    public func updatingAnnotations(from snapshot: LibrarySnapshot) -> LibraryQueries {
        var updated = self
        updated.snapshot.annotations = snapshot.annotations
        updated.annotationGroups = Self.annotationGroups(snapshot: snapshot, itemsByID: byID)
        updated.annotatedIDs = Set(snapshot.annotations.map(\.materialID))
        updated.annotationsByMaterial = Self.indexAnnotations(snapshot.annotations)
        return updated
    }

    public func item(_ id: String) -> LibraryItem? {
        byID[id]
    }

    public func entry(_ id: String) -> ArticleEntry? {
        entryIndices[id].map { snapshot.articles[$0] }
    }

    public func annotations(for materialID: String) -> [Int: [Annotation]] {
        annotationsByMaterial[materialID] ?? [:]
    }

    private static func indexAnnotations(_ annotations: [Annotation]) -> [String: [Int: [Annotation]]] {
        var indexed: [String: [Int: [Annotation]]] = [:]

        for annotation in annotations {
            indexed[annotation.materialID, default: [:]][annotation.piece, default: []].append(annotation)
        }

        return indexed
    }

    public func archivedItems(_ progress: ReadingProgress) -> [LibraryItem] {
        archivedItems.sorted { leftItem, rightItem in
            let leftOpenedAt = progress.readings[leftItem.id]?.openedAt ?? .distantPast
            let rightOpenedAt = progress.readings[rightItem.id]?.openedAt ?? .distantPast
            return leftOpenedAt > rightOpenedAt
        }
    }

    public func continueItems(_ progress: ReadingProgress) -> [LibraryItem] {
        let openedItems = items.compactMap { item -> (LibraryItem, Date)? in
            guard progress.status(of: item.id).isStarted,
                  let openedAt = progress.readings[item.id]?.openedAt else {
                return nil
            }
            return (item, openedAt)
        }
        return openedItems.sorted { $0.1 > $1.1 }.map(\.0)
    }

    private static func albumSummaries(items: [LibraryItem], snapshot: LibrarySnapshot) -> [AlbumSummary] {
        var itemsByAlbum: [String: [LibraryItem]] = [:]
        for item in items {
            for albumName in snapshot.albums(of: item.id) {
                itemsByAlbum[albumName, default: []].append(item)
            }
        }
        return snapshot.albums.map { albumName in
            let albumItems = itemsByAlbum[albumName] ?? []
            return AlbumSummary(
                grouping: .albums,
                key: albumName,
                name: albumName,
                count: albumItems.count,
                front: Array(albumItems.prefix(3))
            )
        }
    }

    public func groups(
        by grouping: LibraryGrouping,
        sortedBy sort: GroupSort,
        progress: ReadingProgress = ReadingProgress()
    ) -> [AlbumSummary] {
        var summaries: [AlbumSummary]
        if grouping == .albums {
            summaries = albumSummaries
        } else {
            let sourceItems = grouping == .authors ? allItems : items
            summaries = OrderedGroups.of(sourceItems, by: { Self.group(of: $0, by: grouping) }).map { group in
                AlbumSummary(
                    grouping: grouping,
                    key: group.key,
                    name: group.name,
                    count: group.items.count,
                    front: Array(group.items.prefix(3))
                )
            }
        }

        func compareByName(_ left: AlbumSummary, _ right: AlbumSummary) -> Bool {
            left.name.localizedStandardCompare(right.name) == .orderedAscending
        }

        switch sort {
        case .standard:
            if grouping == .months {
                summaries.sort { $0.key > $1.key }
            } else if grouping != .albums {
                summaries.sort(by: compareByName)
            }
        case .name:
            if grouping == .months {
                summaries.sort { $0.key > $1.key }
            } else {
                summaries.sort(by: compareByName)
            }
        case .size:
            summaries.sort { $0.count != $1.count ? $0.count > $1.count : compareByName($0, $1) }
        case .recent:
            let newestAddedDate = { (summary: AlbumSummary) in summary.front.first?.addedAt ?? .distantPast }
            summaries.sort {
                newestAddedDate($0) != newestAddedDate($1) ? newestAddedDate($0) > newestAddedDate($1) : compareByName($0, $1)
            }
        case .opened:
            var openedDatesByGroup = progress.groupsOpened
            let sourceItems = grouping == .authors ? allItems : items
            for item in sourceItems {
                guard let openedAt = progress.readings[item.id]?.openedAt else {
                    continue
                }
                for groupKey in groupKeys(of: item.id, by: grouping) {
                    let groupID = AlbumSummary.id(grouping, groupKey)
                    openedDatesByGroup[groupID] = max(openedDatesByGroup[groupID] ?? .distantPast, openedAt)
                }
            }
            let lastOpenedDate = { (summary: AlbumSummary) in openedDatesByGroup[summary.id] ?? .distantPast }
            summaries.sort {
                lastOpenedDate($0) != lastOpenedDate($1) ? lastOpenedDate($0) > lastOpenedDate($1) : compareByName($0, $1)
            }
        }
        return summaries
    }

    private func groupKeys(of itemID: String, by grouping: LibraryGrouping) -> [String] {
        if grouping == .albums {
            return snapshot.albums(of: itemID)
        }
        guard let item = byID[itemID], let group = Self.group(of: item, by: grouping) else {
            return []
        }
        return [group.key]
    }

    public func searchSections(
        for hits: [SearchHit],
        by grouping: LibraryGrouping,
        sortedBy sort: GroupSort,
        progress: ReadingProgress
    ) -> [(title: String, hits: [SearchHit])] {
        let collections = groups(by: grouping, sortedBy: sort, progress: progress)
        let keys = Set(collections.map(\.key))
        var matches: [String: [SearchHit]] = [:]
        var unmatched: [SearchHit] = []

        for hit in hits {
            let memberships = groupKeys(of: hit.itemID, by: grouping).filter(keys.contains)
            if memberships.isEmpty {
                unmatched.append(hit)
            }
            for key in memberships {
                matches[key, default: []].append(hit)
            }
        }

        var sections: [(title: String, hits: [SearchHit])] = []
        for collection in collections {
            if let hits = matches[collection.key] {
                sections.append((collection.name, hits))
            }
        }
        if !unmatched.isEmpty {
            sections.append((grouping == .albums ? "Unsorted" : "Other", unmatched))
        }
        return sections
    }

    public func items(in grouping: LibraryGrouping, key: String) -> [LibraryItem] {
        if grouping == .albums {
            return items(inAlbum: key)
        }
        let sourceItems = grouping == .authors ? allItems : items
        return sourceItems.filter { Self.group(of: $0, by: grouping)?.key == key }
    }

    public func groupName(_ grouping: LibraryGrouping, key: String) -> String {
        groups(by: grouping, sortedBy: .standard).first { $0.key == key }?.name ?? key
    }

    public func items(inAlbum name: String) -> [LibraryItem] {
        items.filter { snapshot.albums(of: $0.id).contains(name) }
    }

    public func items(fromSource id: String) -> [LibraryItem] {
        bySource[id] ?? []
    }

    public func items(matching query: String) -> [LibraryItem] {
        search(query, in: items)
    }

    public func search(_ query: String, in candidates: [LibraryItem]) -> [LibraryItem] {
        guard query.contains(where: { !$0.isWhitespace }) else {
            return candidates
        }
        let foldedQuery = TextFold.folded(query)

        func matchesQuery(_ candidateText: String) -> Bool {
            TextFold.folded(candidateText).contains(foldedQuery)
        }

        let matchingArticleIDs = Set(snapshot.articles.filter { $0.searchText.contains(foldedQuery) }.map(\.material.id))
        let matchingAlbumNames = Set(snapshot.albums.filter(matchesQuery))
        var sourceMatchesByName: [String: Bool] = [:]

        return candidates.filter { item in
            if matchingArticleIDs.contains(item.id) {
                return true
            }
            if snapshot.albums(of: item.id).contains(where: matchingAlbumNames.contains) {
                return true
            }
            guard let sourceName = item.source?.name else {
                return false
            }
            if let cachedResult = sourceMatchesByName[sourceName] {
                return cachedResult
            }
            let matchesSource = matchesQuery(sourceName)
            sourceMatchesByName[sourceName] = matchesSource
            return matchesSource
        }
    }

    private static func annotationGroups(
        snapshot: LibrarySnapshot,
        itemsByID: [String: LibraryItem]
    ) -> [AnnotationGroup] {
        let annotationsByItem = Dictionary(grouping: snapshot.annotations, by: \.materialID)
        let groupedAnnotations = annotationsByItem.compactMap { itemID, itemAnnotations -> AnnotationGroup? in
            guard let item = itemsByID[itemID] else {
                return nil
            }
            let sortedAnnotations = itemAnnotations.sorted {
                ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
            }
            return AnnotationGroup(item: item, annotations: sortedAnnotations)
        }
        return groupedAnnotations.sorted {
            ($0.annotations.first?.updatedAt ?? .distantPast) > ($1.annotations.first?.updatedAt ?? .distantPast)
        }
    }

    public func annotationGroups(matching query: String) -> [AnnotationGroup] {
        let allGroups = annotationGroups
        guard query.contains(where: { !$0.isWhitespace }) else {
            return allGroups
        }

        let foldedQuery = TextFold.folded(query)
        let matchingItemIDs = Set(search(query, in: allItems).map(\.id))

        return allGroups.compactMap { group in
            if matchingItemIDs.contains(group.id) {
                return group
            }
            let matchingAnnotations = group.annotations.filter {
                TextFold.folded($0.text).contains(foldedQuery) || TextFold.folded($0.note).contains(foldedQuery)
            }
            return matchingAnnotations.isEmpty ? nil : AnnotationGroup(item: group.item, annotations: matchingAnnotations)
        }
    }

    public static func arrange(
        _ items: [LibraryItem],
        sortedBy sort: ItemSort,
        groupedBy grouping: ItemGrouping,
        opened: [String: Date] = [:]
    ) -> [ItemSection] {
        func sortItems(_ candidateItems: [LibraryItem]) -> [LibraryItem] {
            candidateItems.sorted { leftItem, rightItem in
                switch sort {
                case .opened where opened[leftItem.id] != opened[rightItem.id]:
                    return (opened[leftItem.id] ?? .distantPast) > (opened[rightItem.id] ?? .distantPast)
                case .newest where leftItem.addedAt != rightItem.addedAt,
                     .opened where leftItem.addedAt != rightItem.addedAt:
                    return (leftItem.addedAt ?? .distantPast) > (rightItem.addedAt ?? .distantPast)
                case .oldest where leftItem.addedAt != rightItem.addedAt:
                    return (leftItem.addedAt ?? .distantPast) < (rightItem.addedAt ?? .distantPast)
                default:
                    let titleComparison = leftItem.title.localizedStandardCompare(rightItem.title)
                    return titleComparison == .orderedSame ? leftItem.id < rightItem.id : titleComparison == .orderedAscending
                }
            }
        }

        guard let libraryGrouping = grouping.grouping else {
            return [ItemSection(id: "all", title: nil, items: sortItems(items))]
        }
        let groups = OrderedGroups.of(items, by: { group(of: $0, by: libraryGrouping) ?? ("", "Other") })
        let orderedGroups = if libraryGrouping == .months {
            groups.sorted { $0.key > $1.key }
        } else {
            groups.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return orderedGroups.map { ItemSection(id: $0.key, title: $0.name, items: sortItems($0.items)) }
    }

    private static func group(of item: LibraryItem, by grouping: LibraryGrouping) -> (key: String, name: String)? {
        switch grouping {
        case .albums:
            return nil
        case .authors:
            guard let name = item.byline ?? item.source?.name else {
                return nil
            }
            return (TextFold.folded(name), name)
        case .types:
            switch item.kind {
            case .article:
                return ("article", "Articles")
            case .video:
                return ("video", "Videos")
            case .book:
                return ("book", "Books")
            case .link:
                return ("link", "Links")
            case .hub:
                return ("hub", "Sources")
            }
        case .months:
            guard let date = item.addedAt else {
                return ("0000", "Earlier")
            }
            let dateComponents = Calendar.current.dateComponents([.year, .month], from: date)
            let yearMonthKey = String(format: "%04d-%02d", dateComponents.year ?? 0, dateComponents.month ?? 0)
            return (yearMonthKey, date.formatted(.dateTime.month(.wide).year()))
        }
    }

    private static func collectStandaloneSources(
        items: [LibraryItem],
        hubItems: [LibraryItem],
        catalog: BrowserCatalog?,
        deletedIDs: Set<String>
    ) -> [StandaloneSource] {
        var coveredSourceIDs = Set<String>()
        var coveredURLKeys = Set<String>()
        var coveredNames = Set<String>()

        for item in items where item.kind != .hub {
            if let source = item.source {
                coveredSourceIDs.insert(source.id)
                coveredNames.insert(TextFold.folded(source.name))
                if let homepage = source.homepage {
                    coveredURLKeys.insert(SourceIndex.key(homepage))
                }
            }
            if let originalURL = item.originalURL {
                coveredURLKeys.insert(SourceIndex.key(originalURL))
            }
        }

        var result: [StandaloneSource] = []
        var seenURLKeys = Set<String>()

        for hubItem in hubItems {
            let urlKey = hubItem.originalURL.map(SourceIndex.key)
            let isCovered = hubItem.source.map { coveredSourceIDs.contains($0.id) } == true
                || urlKey.map(coveredURLKeys.contains) == true
                || coveredNames.contains(TextFold.folded(hubItem.title))
            if isCovered {
                continue
            }
            if let urlKey {
                seenURLKeys.insert(urlKey)
            }
            result.append(
                StandaloneSource(
                    id: hubItem.id,
                    name: hubItem.title,
                    url: hubItem.originalURL,
                    hubItem: hubItem
                )
            )
        }

        for catalogSource in catalog?.sources ?? [] where catalogSource.materials.isEmpty {
            if deletedIDs.contains(catalogSource.url) {
                continue
            }
            guard let sourceURL = URL(string: catalogSource.url) else {
                continue
            }
            let urlKey = SourceIndex.key(sourceURL)
            let foldedName = TextFold.folded(catalogSource.name)
            if coveredURLKeys.contains(urlKey)
                || coveredSourceIDs.contains(catalogSource.url)
                || coveredNames.contains(foldedName)
                || seenURLKeys.contains(urlKey) {
                continue
            }
            seenURLKeys.insert(urlKey)
            result.append(
                StandaloneSource(
                    id: catalogSource.url,
                    name: catalogSource.name,
                    url: sourceURL
                )
            )
        }

        return result.sorted { left, right in
            let nameOrder = left.name.localizedStandardCompare(right.name)
            return nameOrder == .orderedSame ? left.id < right.id : nameOrder == .orderedAscending
        }
    }

    private static func collect(_ snapshot: LibrarySnapshot) -> [LibraryItem] {
        var sourceIndex = SourceIndex(
            catalog: snapshot.browserCatalog,
            declared: snapshot.articles.compactMap(\.material.source)
        )
        return snapshot.articles.map { article in
            let material = article.material
            let trimmedByline = material.byline?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LibraryItem(
                id: material.id,
                kind: LibraryItem.Kind(material.kind),
                title: material.title,
                byline: trimmedByline?.isEmpty == false ? trimmedByline : nil,
                source: material.declaredSource ?? material.sourceURL.map { sourceIndex.source(for: $0) } ?? material.authors,
                originalURL: material.sourceURL,
                addedAt: article.deliveredAt ?? snapshot.addedAt[material.id],
                excerpt: article.excerpt,
                cover: article.cover,
                textDigest: article.textDigest
            )
        }
        .sorted { leftItem, rightItem in
            let (leftAddedAt, rightAddedAt) = (leftItem.addedAt ?? .distantPast, rightItem.addedAt ?? .distantPast)
            if leftAddedAt != rightAddedAt {
                return leftAddedAt > rightAddedAt
            }
            let titleComparison = leftItem.title.localizedStandardCompare(rightItem.title)
            return titleComparison == .orderedSame ? leftItem.id < rightItem.id : titleComparison == .orderedAscending
        }
    }
}
