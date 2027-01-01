import Foundation

public enum PerArticleStateMigration {
    public struct Result: Equatable, Sendable {
        public let migratedItemCount: Int
        public let migratedCollectionCount: Int

        public init(migratedItemCount: Int, migratedCollectionCount: Int) {
            self.migratedItemCount = migratedItemCount
            self.migratedCollectionCount = migratedCollectionCount
        }
    }

    public static func state(
        for itemID: String,
        from snapshot: LibrarySnapshot,
        progress: ReadingProgress,
        at timestamp: Date = .now
    ) -> PerArticleState {
        let reading = progress.readings[itemID]
        let annotations = snapshot.annotations.filter { annotation in
            annotation.materialID == itemID
        }
        let collections = snapshot.placements[itemID]
        let customTitle = snapshot.titles[itemID]
        let position = progress.positions[itemID]
        let readThrough = progress.readThrough[itemID]
        let folded = progress.folded[itemID] ?? []
        let readingLine = progress.lines[itemID]

        return PerArticleState(
            itemID: itemID,
            position: position,
            positionUpdatedAt: position != nil ? timestamp : nil,
            progress: reading?.progress,
            lastOpened: reading?.openedAt,
            lastOpenedUpdatedAt: reading?.openedAt,
            readThrough: readThrough,
            readThroughUpdatedAt: readThrough != nil ? timestamp : nil,
            isRead: reading?.isRead ?? false,
            isReadUpdatedAt: (reading?.isRead == true) ? timestamp : nil,
            folded: folded,
            foldedUpdatedAt: !folded.isEmpty ? timestamp : nil,
            readingLine: readingLine,
            readingLineUpdatedAt: readingLine != nil ? timestamp : nil,
            annotations: annotations,
            deletedAnnotationTimestamps: [:],
            collections: collections,
            collectionsUpdatedAt: collections != nil ? timestamp : nil,
            customTitle: customTitle,
            customTitleUpdatedAt: customTitle != nil ? timestamp : nil,
            addedAt: snapshot.addedAt[itemID],
            deletedAt: snapshot.deletedAt[itemID]
        )
    }

    public static func migrate(
        snapshot: LibrarySnapshot,
        progress: ReadingProgress,
        into cloudRoot: URL,
        at timestamp: Date = .now
    ) throws -> Result {
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        var itemIDs = Set(snapshot.articles.map(\.material.id))
        itemIDs.formUnion(snapshot.placements.keys)
        itemIDs.formUnion(snapshot.titles.keys)
        itemIDs.formUnion(snapshot.annotations.map(\.materialID))
        itemIDs.formUnion(snapshot.deletedAt.keys)
        itemIDs.formUnion(progress.readings.keys)
        itemIDs.formUnion(progress.positions.keys)

        for itemID in itemIDs.sorted() {
            let itemState = state(for: itemID, from: snapshot, progress: progress, at: timestamp)
            try store.writeState(itemState)
        }

        var collectionsIndex = try store.readCollections()
        for albumName in snapshot.albums {
            collectionsIndex.upsert(albumName, at: timestamp)
        }
        if !collectionsIndex.entries.isEmpty {
            try store.writeCollections(collectionsIndex)
        }

        return Result(
            migratedItemCount: itemIDs.count,
            migratedCollectionCount: snapshot.albums.count
        )
    }

    @discardableResult
    public static func backfillDeletedTombstones(
        from snapshot: LibrarySnapshot,
        into cloudRoot: URL
    ) throws -> Int {
        guard !snapshot.deletedAt.isEmpty else {
            return 0
        }
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        var writtenCount = 0
        for (itemID, deletedDate) in snapshot.deletedAt.sorted(by: { $0.key < $1.key }) {
            let existing = try store.readState(for: itemID)
            if let existingDeleted = existing?.deletedAt, existingDeleted >= deletedDate {
                continue
            }
            var nextState = existing ?? PerArticleState(itemID: itemID)
            nextState.deletedAt = deletedDate
            try store.writeState(nextState)
            writtenCount += 1
        }
        return writtenCount
    }

    public static func apply(
        states: [String: PerArticleState],
        collections: CollectionsIndex,
        to snapshot: LibrarySnapshot,
        progress: ReadingProgress
    ) -> (snapshot: LibrarySnapshot, progress: ReadingProgress) {
        var nextSnapshot = snapshot
        var nextProgress = progress

        let activeCollections = collections.activeNames
        let hasAuthoritativeCollections = !collections.entries.isEmpty
        let activeCollectionSet = Set(activeCollections)
        let deletedCollectionNames = Set(
            collections.entries.values
                .filter { !$0.isActive }
                .map(\.name)
        )
        if hasAuthoritativeCollections {
            nextSnapshot.albums = activeCollections
        } else {
            for name in activeCollections where !nextSnapshot.albums.contains(name) {
                nextSnapshot.albums.append(name)
            }
            if !deletedCollectionNames.isEmpty {
                nextSnapshot.albums.removeAll { deletedCollectionNames.contains($0) }
            }
        }

        var articleIndexByID: [String: Int] = [:]
        articleIndexByID.reserveCapacity(nextSnapshot.articles.count)
        for (index, entry) in nextSnapshot.articles.enumerated() {
            articleIndexByID[entry.material.id] = index
        }
        var replacedAnnotationsByID: [String: [Annotation]] = [:]

        for (itemID, itemState) in states {
            if let deletion = itemState.deletedAt {
                let delivery = articleIndexByID[itemID].flatMap { nextSnapshot.articles[$0].deliveredAt }
                let imported = delivery ?? nextSnapshot.addedAt[itemID] ?? .distantPast
                if imported <= deletion && (nextSnapshot.deletedAt[itemID] ?? .distantPast) < deletion {
                    nextSnapshot.delete(itemID, at: deletion)
                    nextProgress = nextProgress.applying(.forget(itemID: itemID))
                    articleIndexByID.removeAll(keepingCapacity: true)
                    for (index, entry) in nextSnapshot.articles.enumerated() {
                        articleIndexByID[entry.material.id] = index
                    }
                }
                if (itemState.addedAt ?? .distantPast) <= deletion {
                    continue
                }
            }
            if let deletion = nextSnapshot.deletedAt[itemID], (itemState.addedAt ?? .distantPast) <= deletion {
                continue
            }

            if let itemCollections = itemState.collections {
                let filtered = hasAuthoritativeCollections
                    ? itemCollections.filter { activeCollectionSet.contains($0) }
                    : itemCollections.filter { !deletedCollectionNames.contains($0) }
                nextSnapshot.placements[itemID] = filtered
                if !hasAuthoritativeCollections {
                    for name in filtered where !nextSnapshot.albums.contains(name) {
                        nextSnapshot.albums.append(name)
                    }
                }
            }

            if itemState.customTitle != nil || itemState.customTitleUpdatedAt != nil {
                let title = itemState.customTitle.flatMap { $0.isEmpty ? nil : $0 }
                nextSnapshot.titles[itemID] = title
                if let index = articleIndexByID[itemID] {
                    let entry = nextSnapshot.articles[index]
                    if let effectiveTitle = title ?? entry.originalTitle, effectiveTitle != entry.material.title {
                        nextSnapshot.articles[index] = entry.renamed(to: effectiveTitle)
                    }
                }
            }

            if let addedAt = itemState.addedAt, nextSnapshot.addedAt[itemID] == nil {
                nextSnapshot.addedAt[itemID] = addedAt
            }

            replacedAnnotationsByID[itemID] = itemState.annotations

            if itemState.resetAt != nil {
                nextProgress = nextProgress.applying(.reset(itemID: itemID))
            }
            let localReading = nextProgress.readings[itemID]
            let localOpenedTime = localReading?.openedAt ?? .distantPast
            let remoteOpenedTime = itemState.lastOpenedUpdatedAt ?? itemState.lastOpened ?? .distantPast
            let remotePositionTime = itemState.positionUpdatedAt ?? remoteOpenedTime
            let localHasNewerSession = itemState.resetAt == nil
                && localReading?.openedAt != nil
                && localOpenedTime > max(remoteOpenedTime, remotePositionTime)

            if !localHasNewerSession {
                if itemState.position != nil || itemState.positionUpdatedAt != nil {
                    nextProgress.positions[itemID] = itemState.position
                }
                if itemState.readThrough != nil || itemState.readThroughUpdatedAt != nil {
                    nextProgress.readThrough[itemID] = itemState.readThrough
                }
                if itemState.readingLine != nil || itemState.readingLineUpdatedAt != nil {
                    nextProgress.lines[itemID] = itemState.readingLine
                }
            }
            if !itemState.folded.isEmpty || itemState.foldedUpdatedAt != nil {
                nextProgress.folded[itemID] = itemState.folded.isEmpty ? nil : itemState.folded
            }

            var reading = localReading ?? MaterialReading()
            if !localHasNewerSession, itemState.lastOpened != nil || itemState.lastOpenedUpdatedAt != nil {
                reading.openedAt = itemState.lastOpened
            }
            if itemState.isRead || itemState.isReadUpdatedAt != nil {
                reading.isRead = itemState.isRead
            }
            if !localHasNewerSession, itemState.progress != nil || itemState.positionUpdatedAt != nil {
                reading.progress = itemState.progress
            }
            nextProgress.readings[itemID] = reading == MaterialReading() ? nil : reading
        }

        if hasAuthoritativeCollections {
            for (itemID, names) in nextSnapshot.placements {
                let filtered = names.filter { activeCollectionSet.contains($0) }
                if filtered.count != names.count {
                    nextSnapshot.placements[itemID] = filtered
                }
            }
        }

        if !replacedAnnotationsByID.isEmpty {
            var updatedAnnotations = nextSnapshot.annotations.filter { replacedAnnotationsByID[$0.materialID] == nil }
            for itemID in states.keys.sorted() {
                if let itemAnnotations = replacedAnnotationsByID[itemID], !itemAnnotations.isEmpty {
                    updatedAnnotations.append(contentsOf: itemAnnotations)
                }
            }
            nextSnapshot.annotations = updatedAnnotations
        }

        return (nextSnapshot, nextProgress)
    }
}
