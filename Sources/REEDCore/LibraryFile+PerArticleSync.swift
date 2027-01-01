import FolderSync
import Foundation

extension LibraryFile {
    func stateStore() -> PerArticleStateStore? {
        cloudFolder.map(PerArticleStateStore.init(cloudRoot:))
    }

    public func migrateLegacyStateIfNeeded(snapshot: LibrarySnapshot, progress: ReadingProgress) throws {
        guard let store = stateStore() else {
            return
        }
        if (!snapshot.articles.isEmpty || !snapshot.albums.isEmpty || !snapshot.annotations.isEmpty || !snapshot.deletedAt.isEmpty),
           try store.allStateFiles().isEmpty {
            _ = try PerArticleStateMigration.migrate(snapshot: snapshot, progress: progress, into: store.cloudRoot)
            return
        }
        _ = try PerArticleStateMigration.backfillDeletedTombstones(from: snapshot, into: store.cloudRoot)
    }

    public func backfillNewerLocalProgress(
        from progress: ReadingProgress,
        states: [String: PerArticleState],
        snapshot: LibrarySnapshot
    ) throws -> Int {
        guard let store = stateStore() else {
            return 0
        }
        var updatedCount = 0
        for (itemID, reading) in progress.readings where snapshot.deletedAt[itemID] == nil {
            guard let localOpened = reading.openedAt else {
                continue
            }
            let remote = states[itemID]
            guard remote?.resetAt == nil else {
                continue
            }
            let remoteOpened = remote?.lastOpenedUpdatedAt ?? remote?.lastOpened ?? .distantPast
            let remotePosition = remote?.positionUpdatedAt ?? .distantPast
            guard localOpened > max(remoteOpened, remotePosition) else {
                continue
            }
            let position = progress.positions[itemID]
            let readingLine = progress.lines[itemID]
            let readThrough = progress.readThrough[itemID]
            guard position != nil || reading.progress != nil || readingLine != nil || readThrough != nil else {
                continue
            }
            var state = PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
            state.lastOpened = localOpened
            state.lastOpenedUpdatedAt = localOpened
            if let position {
                state.position = position
                state.progress = reading.progress
                state.positionUpdatedAt = localOpened
            } else if let progressValue = reading.progress {
                state.progress = progressValue
                state.positionUpdatedAt = localOpened
            }
            if let readThrough {
                state.readThrough = readThrough
                state.readThroughUpdatedAt = localOpened
            }
            if let readingLine {
                state.readingLine = readingLine
                state.readingLineUpdatedAt = localOpened
            }
            if reading.isRead {
                state.isRead = true
                state.isReadUpdatedAt = localOpened
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
            updatedCount += 1
        }
        return updatedCount
    }

    public func persistProgress(
        _ progress: ReadingProgress,
        changes: [String: [(ProgressChange, Date)]],
        snapshot: LibrarySnapshot
    ) throws {
        try saveProgress(progress)
        guard let store = stateStore() else {
            return
        }
        for (itemID, itemChanges) in changes where snapshot.deletedAt[itemID] == nil {
            var state = PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
            for (change, date) in itemChanges {
                applyProgressChange(change, at: date, to: &state)
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        }
    }

    private func applyProgressChange(_ change: ProgressChange, at date: Date, to state: inout PerArticleState) {
        switch change {
        case .open:
            state.lastOpened = date
            state.lastOpenedUpdatedAt = date
        case let .setRead(isRead, _):
            state.isRead = isRead
            state.isReadUpdatedAt = date
        case let .savePosition(position, _, progressValue):
            state.position = position
            state.progress = progressValue
            state.positionUpdatedAt = date
        case let .readThrough(piece, _):
            state.readThrough = piece
            state.readThroughUpdatedAt = date
        case let .line(readingLine, _):
            state.readingLine = readingLine
            state.readingLineUpdatedAt = date
        case let .fold(headings, _):
            state.folded = headings
            state.foldedUpdatedAt = date
        case .reset:
            state.position = nil
            state.progress = nil
            state.readThrough = nil
            state.readingLine = nil
            state.lastOpened = nil
            state.isRead = false
            state.resetAt = date
        case .openGroup, .forget, .restart:
            break
        }
    }

    public func persistChange(
        _ change: LibraryChange,
        previous: LibrarySnapshot,
        snapshot: LibrarySnapshot,
        at date: Date
    ) throws {
        guard let store = stateStore() else {
            return
        }

        func delta(_ itemID: String) -> PerArticleState {
            PerArticleState(itemID: itemID, addedAt: snapshot.addedAt[itemID])
        }

        func persistAnnotations(_ itemID: String) throws {
            var state = delta(itemID)
            state.annotations = snapshot.annotations.filter { $0.materialID == itemID }
            let present = Set(state.annotations.map(\.id))
            for old in previous.annotations where old.materialID == itemID && !present.contains(old.id) {
                state.deletedAnnotationTimestamps[old.id] = date
            }
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        }

        switch change {
        case let .mark(_, target), let .unmark(_, target), let .note(_, target):
            try persistAnnotations(target.materialID)
        case let .removeAnnotation(annotationID):
            if let removed = previous.annotations.first(where: { $0.id == annotationID }) {
                try persistAnnotations(removed.materialID)
            }
        case let .renameMaterial(itemID, _):
            var state = delta(itemID)
            state.customTitle = snapshot.titles[itemID]
            state.customTitleUpdatedAt = date
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(state)
        case let .delete(itemID):
            invalidateStateCache(at: store.stateFileURL(for: itemID))
            try store.writeState(PerArticleState(itemID: itemID, deletedAt: date))
        case .createCollection, .renameCollection, .deleteCollection, .addToCollection, .removeFromCollection:
            if previous.albums != snapshot.albums {
                var index = CollectionsIndex()
                for name in previous.albums where !snapshot.albums.contains(name) {
                    index.delete(name, at: date)
                }
                for name in snapshot.albums where !previous.albums.contains(name) {
                    index.upsert(name, at: date)
                }
                invalidateCollectionsCache()
                try store.writeCollections(index)
            }
            for (itemID, names) in snapshot.placements where previous.placements[itemID] != names {
                var state = delta(itemID)
                state.collections = names
                state.collectionsUpdatedAt = date
                invalidateStateCache(at: store.stateFileURL(for: itemID))
                try store.writeState(state)
            }
        }
    }

    private func invalidateStateCache(at url: URL) {
        cachedArticleStates[url] = nil
        stateCacheVersion += 1
    }

    private func invalidateCollectionsCache() {
        cachedCollections = nil
        stateCacheVersion += 1
    }

    public func scanItemsFolder() async throws -> ItemsFolderScan {
        guard let cloudRoot = cloudFolder else {
            return ItemsFolderScan(states: [:], collections: CollectionsIndex(), waiting: 0, packages: [])
        }
        let cachedStates = cachedArticleStates
        let cachedIndex = cachedCollections
        let startVersion = stateCacheVersion
        let scanned = try await Task.detached(priority: .utility) {
            try await Self.scanPerArticleStates(
                cloudRoot: cloudRoot,
                cachedStates: cachedStates,
                cachedCollections: cachedIndex
            )
        }.value
        if stateCacheVersion == startVersion {
            cachedArticleStates = scanned.updatedStates
            cachedCollections = scanned.updatedCollections
        }
        return ItemsFolderScan(
            states: scanned.states,
            collections: scanned.collections,
            waiting: scanned.waiting,
            packages: scanned.packages
        )
    }

    public func readPerArticleStatesAndCollections() async throws -> (
        states: [String: PerArticleState],
        collections: CollectionsIndex,
        waiting: Int
    ) {
        let scanned = try await scanItemsFolder()
        return (scanned.states, scanned.collections, scanned.waiting)
    }

    private nonisolated static func scanPerArticleStates(
        cloudRoot: URL,
        cachedStates: [URL: CachedArticleState],
        cachedCollections: CachedCollections?
    ) async throws -> ScannedArticleStates {
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        let resourceKeys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .fileSizeKey,
            .ubiquitousItemHasUnresolvedConflictsKey
        ]
        var waitingCount = 0
        var statesByID: [String: PerArticleState] = [:]
        var updatedStates: [URL: CachedArticleState] = [:]
        var packages: [ScannedPackageEntry] = []
        let itemsPath = store.itemsDirectory.path
        let folderNames = (try? FileManager.default.contentsOfDirectory(atPath: itemsPath)) ?? []
        let conflictKeys: Set<URLResourceKey> = [.ubiquitousItemHasUnresolvedConflictsKey]
        let stateDecoder = JSONDecoder()
        let uncachedConflictURLs = await CloudConflictQuery.unresolvedConflictURLs(in: cloudRoot)

        for folderName in folderNames {
            let folderURL = store.itemsDirectory.appending(path: folderName, directoryHint: .isDirectory)
            let packageURL = folderURL.appending(path: PerArticleStateStore.packageFileName)
            switch PosixStatScanner.inspectFile(
                at: packageURL,
                placeholderName: ".\(PerArticleStateStore.packageFileName).icloud",
                in: folderURL
            ) {
            case .missing:
                break
            case .pendingCloud:
                packages.append(ScannedPackageEntry(folderName: folderName, url: packageURL, modified: nil, isPending: true))
            case let .local(modified, _):
                packages.append(ScannedPackageEntry(folderName: folderName, url: packageURL, modified: modified, isPending: false))
            }

            let stateURL = folderURL.appending(path: "state.json")
            let stateStatus = PosixStatScanner.inspectFile(
                at: stateURL,
                placeholderName: ".state.json.icloud",
                in: folderURL
            )
            let modified: Date
            let size: Int
            switch stateStatus {
            case .missing:
                continue
            case .pendingCloud:
                try? await CloudFolder.requestDownload(stateURL)
                waitingCount += 1
                continue
            case let .local(fileModified, fileSize):
                modified = fileModified
                size = fileSize
            }

            let loadedState: PerArticleState?
            let hasCommonDuplicate = PerArticleStateStore.hasCommonDuplicateSibling(for: stateURL)

            if !hasCommonDuplicate,
               let cached = cachedStates[stateURL],
               cached.modified == modified,
               cached.size == size {
                loadedState = cached.state
                updatedStates[stateURL] = cached
            } else {
                let hasConflicts: Bool
                if hasCommonDuplicate || !PerArticleStateStore.duplicateConflictURLs(for: stateURL).isEmpty {
                    hasConflicts = true
                } else if let uncachedConflictURLs {
                    hasConflicts = uncachedConflictURLs.contains(stateURL.standardizedFileURL)
                } else {
                    hasConflicts = (try? stateURL.resourceValues(forKeys: conflictKeys))?.ubiquitousItemHasUnresolvedConflicts == true
                }
                if hasConflicts {
                    loadedState = try store.readState(at: stateURL)
                } else {
                    loadedState = try store.readStateFast(at: stateURL, decoder: stateDecoder)
                    if let loadedState {
                        updatedStates[stateURL] = CachedArticleState(modified: modified, size: size, state: loadedState)
                    }
                }
            }
            if let loadedState {
                if let existing = statesByID[loadedState.itemID] {
                    statesByID[loadedState.itemID] = PerArticleState.merged(existing, with: loadedState)
                } else {
                    statesByID[loadedState.itemID] = loadedState
                }
            }
        }

        var collections = CollectionsIndex()
        var updatedCollections = cachedCollections
        let collectionsURL = store.collectionsFileURL
        if CloudFolder.contains(collectionsURL) {
            if CloudFolder.isLocal(collectionsURL) {
                let values = try? collectionsURL.resourceValues(forKeys: resourceKeys)
                let hasCommonDuplicate = PerArticleStateStore.hasCommonDuplicateSibling(for: collectionsURL)
                let hasConflicts = hasCommonDuplicate
                    || values?.ubiquitousItemHasUnresolvedConflicts == true
                    || !PerArticleStateStore.duplicateConflictURLs(for: collectionsURL).isEmpty
                let modified = values?.contentModificationDate
                let size = values?.fileSize
                if !hasConflicts,
                   let modified,
                   let size,
                   let cachedCollections,
                   cachedCollections.modified == modified,
                   cachedCollections.size == size {
                    collections = cachedCollections.index
                } else {
                    collections = try store.readCollections()
                    if !hasConflicts, let modified, let size {
                        updatedCollections = CachedCollections(modified: modified, size: size, index: collections)
                    } else {
                        updatedCollections = nil
                    }
                }
            } else {
                try? await CloudFolder.requestDownload(collectionsURL)
                waitingCount += 1
            }
        } else {
            updatedCollections = nil
        }

        return ScannedArticleStates(
            states: statesByID,
            updatedStates: updatedStates,
            collections: collections,
            updatedCollections: updatedCollections,
            waiting: waitingCount,
            packages: packages
        )
    }

    public func runPassiveJournalAudit(
        states: [String: PerArticleState]
    ) async -> [JournalContradiction] {
        guard let journalDirectory = journalFolder(),
              let journalFiles = try? await CloudFolder.files(in: journalDirectory, withExtension: "jsonl") else {
            return []
        }
        var recentEvents: [JournalEvent] = []
        let files = journalFiles.filter { !$0.lastPathComponent.hasSuffix(".reading.jsonl") && CloudFolder.isLocal($0) }
        let existing = Set(files)
        auditEvents = auditEvents.filter { existing.contains($0.key) }
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate,
                  let size = values.fileSize else {
                continue
            }
            if let cached = auditEvents[file], cached.modified == modified, cached.size == size {
                recentEvents.append(contentsOf: cached.events)
            } else if let events = try? readJournal(file) {
                let reduced = compacted(events)
                auditEvents[file] = (modified, size, reduced)
                recentEvents.append(contentsOf: reduced)
            }
        }
        let contradictions = JournalAudit.detectContradictions(events: recentEvents, states: states)
        try? JournalAudit.writeLog(contradictions, to: root.appending(path: "contradictions.log"))
        return contradictions
    }
}
