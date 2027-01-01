import CorePrimitives
import Foundation
import REEDCore

@MainActor
final class LibrarySearchRunner {
    private let file: LibraryFile
    private var searchIndex: SearchIndex?
    private var searchWarmTask: Task<Void, Never>?
    private var searchWarmPending = false
    private let reindexTask = LatestTask()

    init(file: LibraryFile) {
        self.file = file
    }

    func scheduleWarm(
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void
    ) {
        if searchWarmTask != nil {
            searchWarmPending = true
            return
        }
        searchWarmTask = Task(priority: .utility) { [weak self] in
            repeat {
                guard let self else {
                    return
                }
                self.searchWarmPending = false
                await self.warmPass(
                    queries: queries,
                    onIncomplete: onIncomplete,
                    onRevision: onRevision
                )
            } while self?.searchWarmPending == true
            self?.searchWarmTask = nil
        }
    }

    func awaitWarm(
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void
    ) async {
        scheduleWarm(queries: queries, onIncomplete: onIncomplete, onRevision: onRevision)
        while let activeTask = searchWarmTask {
            await activeTask.value
        }
    }

    func scheduleReindex(_ operation: @escaping @MainActor () async -> Void) {
        reindexTask.replace(operation: operation)
    }

    func reindex(
        articles: [ArticleEntry],
        hasCloudFolder: Bool,
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void
    ) async {
        guard hasCloudFolder else {
            return
        }

        var indexed = false
        for materialEntry in articles {
            guard !Task.isCancelled else {
                if indexed {
                    await warmPass(
                        queries: queries,
                        onIncomplete: onIncomplete,
                        onRevision: onRevision
                    )
                }
                return
            }
            guard materialEntry.material.kind.hasSearchableBody,
                  await !file.hasSearchBody(materialEntry.material.id) else {
                continue
            }
            if let packageURL = await file.packageFileURL(of: materialEntry),
               LibraryFile.fileExists(at: packageURL),
               !CloudFolder.isLocal(packageURL) {
                continue
            }
            if (try? await file.indexSearchBody(of: materialEntry)) != nil {
                indexed = true
            }
        }
        if indexed {
            await awaitWarm(queries: queries, onIncomplete: onIncomplete, onRevision: onRevision)
        }
    }

    func search(
        _ query: String,
        snapshot: LibrarySnapshot,
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void,
        yield: @MainActor @escaping ([SearchHit]) -> Void
    ) async -> [SearchHit] {
        guard query.contains(where: { !$0.isWhitespace }) else {
            return []
        }

        let validItemIDs = Set(snapshot.articles.map(\.material.id))
        let manifest = await file.searchManifestSignature()
        if searchIndex == nil,
           let opened = await SearchIndex.openExisting(
               storageURL: file.searchIndexURL,
               expectedManifestSignature: manifest
           ) {
            searchIndex = opened.index
            onIncomplete(opened.incomplete)
            if !opened.isUpToDate {
                scheduleWarm(queries: queries, onIncomplete: onIncomplete, onRevision: onRevision)
            }
        } else if let existing = searchIndex,
                  let manifest,
                  !existing.isCurrent(forManifest: manifest) {
            await awaitWarm(queries: queries, onIncomplete: onIncomplete, onRevision: onRevision)
        }

        guard let searchIndex else {
            return await streamColdSearch(
                query: query,
                snapshot: snapshot,
                validItemIDs: validItemIDs,
                queries: queries,
                onIncomplete: onIncomplete,
                onRevision: onRevision,
                yield: yield
            )
        }

        let found = await searchIndex.hits(
            query: query,
            articles: snapshot.articles,
            annotations: snapshot.annotations,
            addedAt: snapshot.addedAt
        ) { incoming in
            let filtered = incoming.filter { validItemIDs.contains($0.itemID) }
            if !filtered.isEmpty {
                yield(filtered)
            }
        }
        return found.filter { validItemIDs.contains($0.itemID) }
    }

    private func warmPass(
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void
    ) async {
        let manifest = await file.searchManifestSignature()
        if let existing = searchIndex, let manifest, existing.isCurrent(forManifest: manifest) {
            return
        }
        if searchIndex == nil,
           let opened = await SearchIndex.openExisting(
               storageURL: file.searchIndexURL,
               expectedManifestSignature: manifest
           ) {
            searchIndex = opened.index
            onIncomplete(opened.incomplete)
            if opened.isUpToDate {
                return
            }
        }
        let queriesSnapshot = queries()
        let loaded = await file.searchBodies(in: queriesSnapshot)
        let rebuilt = await SearchIndex.load(
            bodies: loaded.bodies,
            plainText: SearchIndex.fastPlainText,
            storageURL: file.searchIndexURL,
            manifestSignature: manifest,
            incomplete: loaded.incomplete
        )
        let hadIndex = searchIndex != nil
        searchIndex = rebuilt
        onIncomplete(loaded.incomplete)
        if hadIndex {
            onRevision()
        }
    }

    private func streamColdSearch(
        query: String,
        snapshot: LibrarySnapshot,
        validItemIDs: Set<String>,
        queries: @escaping @MainActor () -> LibraryQueries,
        onIncomplete: @escaping @MainActor (Bool) -> Void,
        onRevision: @escaping @MainActor () -> Void,
        yield: @MainActor @escaping ([SearchHit]) -> Void
    ) async -> [SearchHit] {
        scheduleWarm(queries: queries, onIncomplete: onIncomplete, onRevision: onRevision)
        let emptyIndex = await SearchIndex.load(bodies: [:], plainText: SearchIndex.fastPlainText)
        let inMemoryHits = await emptyIndex.hits(
            query: query,
            articles: snapshot.articles,
            annotations: snapshot.annotations,
            addedAt: snapshot.addedAt,
            yield: yield
        )
        var collected = inMemoryHits
        let listing = await file.searchBodyURLs()
        var hadUnreadable = listing.incomplete
        for url in listing.urls {
            guard !Task.isCancelled else {
                return []
            }
            guard let body = await file.loadSearchBody(at: url) else {
                hadUnreadable = true
                continue
            }
            guard validItemIDs.contains(body.materialID) else {
                continue
            }
            let bodyMatches = SearchIndex.bodyHits(
                in: body,
                query: query,
                plainText: SearchIndex.fastPlainText
            )
            if !bodyMatches.isEmpty {
                collected += bodyMatches
                yield(bodyMatches)
            }
        }
        onIncomplete(hadUnreadable)
        let sourceOrder = Dictionary(uniqueKeysWithValues: SearchSource.allCases.enumerated().map { ($1, $0) })
        return collected.sorted { left, right in
            let leftOrder = sourceOrder[left.source] ?? 0
            let rightOrder = sourceOrder[right.source] ?? 0
            if leftOrder != rightOrder {
                return leftOrder < rightOrder
            }
            let leftDate = snapshot.addedAt[left.itemID] ?? .distantPast
            let rightDate = snapshot.addedAt[right.itemID] ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            if left.piece != right.piece {
                return (left.piece ?? 0) < (right.piece ?? 0)
            }
            return (left.seconds ?? 0) < (right.seconds ?? 0)
        }
    }
}
