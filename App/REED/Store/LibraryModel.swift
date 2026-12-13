import REEDCore
import Foundation
import Observation
import os

enum Signposts {
    static let library = OSSignposter(subsystem: "local.reed.reader", category: .pointsOfInterest)
}

enum Original: Equatable {
    case web(URL)
    case file(URL)
}

enum LibraryPhase: Equatable {
    case loading
    case needsFolder
    case ready
    case failed(String)
}

enum LibrarySyncState: Equatable {
    case idle
    case syncing
    case waiting(Int)
}

@MainActor @Observable
final class LibraryModel {
    private(set) var snapshot = LibrarySnapshot()
    private(set) var progress = ReadingProgress()
    private(set) var queries = LibraryQueries(LibrarySnapshot())
    private(set) var loadState = LoadState.idle
    private(set) var syncState = LibrarySyncState.idle

    var requiresUserFolderSelection: Bool {
        importer.requiresUserFolderSelection
    }

    var phase: LibraryPhase {
        switch loadState {
        case .idle, .loading:
            .loading
        case let .failed(message):
            .failed(message)
        case .ready:
            if cloudFolder != nil {
                .ready
            } else if requiresUserFolderSelection {
                .needsFolder
            } else {
                .failed("The REED iCloud Drive folder is unavailable on this device.")
            }
        }
    }

    private(set) var cloudFolder: URL?
    private(set) var originals: [String: URL] = [:]
    private(set) var previewedOriginal: URL?
    private(set) var failure: Failure?
    private(set) var lastIssue: UserFacingIssue?
    let storageURL: URL
    private let file: LibraryFile
    private let importer: LibraryImporter
    private let journal: JournalSync
    private let sync: LibrarySync
    private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var places: [ProgressChange] = []
    @ObservationIgnored private var progressWrite: Task<Void, Never>?
    @ObservationIgnored private var progressUnsaved = false
    @ObservationIgnored private var progressRevision = 0
    @ObservationIgnored private var dirtyProgressChanges: [String: [(ProgressChange, Date)]] = [:]
    @ObservationIgnored private var reindex: Task<Void, Never>?
    @ObservationIgnored private var previewGeneration = 0
    @ObservationIgnored private var pendingSyncFolderURL: URL?
    @ObservationIgnored private var folderObservation: StorageObservation?
    @ObservationIgnored private var folderChangeTask: Task<Void, Never>?

    init(
        storageURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "REED"),
        cacheURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "REED"),
        storagePort: (any LibraryStoragePort)? = nil
    ) {
        self.storageURL = storageURL
        let libraryFile = LibraryFile(url: storageURL, cache: cacheURL)
        self.file = libraryFile
        importer = LibraryImporter(
            file: libraryFile,
            storagePort: storagePort ?? LibraryStorageFactory.defaultPort()
        )
        journal = JournalSync(file: libraryFile)
        sync = LibrarySync(journal: journal, importer: importer, file: libraryFile)
    }

    var deviceID: String {
        journal.device
    }

    func reportFailure(title: String, message: String, issue: UserFacingIssue? = nil) {
        failure = Failure(title: title, message: message)
        lastIssue = issue ?? UserFacingIssue.from(code: nil, message: message, detail: message)
    }

    func dismissFailure() {
        failure = nil
        lastIssue = nil
    }

    func closePreview() {
        previewedOriginal = nil
    }

    func load() async {
        switch loadState {
        case .loading, .ready:
            return
        case .idle, .failed:
            break
        }

        loadState = .loading
        let loadInterval = Signposts.library.beginInterval("Load library")
        defer {
            Signposts.library.endInterval("Load library", loadInterval)
        }

        do {
            (snapshot, progress) = try await file.load()
            refreshQueries()
            try await journal.load()
            await relinkCloudFolder()
            loadState = .ready
            if cloudFolder != nil {
                startFolderObservation()
                await syncWithOtherDevices()
            }

            let corruptPackageNames = await file.corruptPackageNames
            if !corruptPackageNames.isEmpty {
                reportFailure(
                    title: "Library partially unreadable",
                    message: "Couldn’t read \(corruptPackageNames.joined(separator: ", ")). The rest of the library is open."
                )
            }
        } catch {
            loadState = .failed(error.localizedDescription)
        }
    }

    func apply(_ change: LibraryChange) async {
        let deletedTarget = deletedMaterial(in: change)
        let changeDate = Date.now
        do {
            try await performWrite(saving: true, annotationsOnly: change.isAnnotationOnly) { currentSnapshot in
                try currentSnapshot.applying(change, at: changeDate)
            }
            try await persistPerArticleState(for: change, at: changeDate)
            journal.record(.library(change))
            scheduleSave()
            if let deletedTarget {
                await removeDeleted(deletedTarget)
            }
        } catch {
            let issue = UserFacingIssue.from(error: error, retryAction: .sync)
            reportFailure(title: "Couldn’t save the change", message: issue.summary, issue: issue)
        }
    }

    func apply(_ change: ProgressChange) {
        progressRevision += 1
        let changeDate = Date.now
        if let itemID = affectedItemID(of: change) {
            dirtyProgressChanges[itemID, default: []].append((change, changeDate))
        }
        switch change {
        case .savePosition, .open, .openGroup:
            places.append(change)
        default:
            foldPlaces()
            let updatedProgress = progress.applying(change)
            if updatedProgress != progress {
                progress = updatedProgress
            }
        }

        switch change {
        case .setRead, .readThrough, .line, .fold, .reset:
            journal.record(.progress(change))
        case .savePosition, .open, .openGroup, .restart, .forget:
            break
        }

        scheduleSave()
    }

    func saveProgress() async {
        progressWrite?.cancel()
        guard progressUnsaved else {
            return
        }

        foldPlaces()
        let savedRevision = progressRevision
        let progressSnapshot = progress
        let changesToPersist = dirtyProgressChanges
        dirtyProgressChanges = [:]

        do {
            try await file.saveProgress(progressSnapshot)
            if let folder = cloudFolder {
                let store = PerArticleStateStore(cloudRoot: folder)
                for (itemID, itemChanges) in changesToPersist {
                    var state = (try? store.readState(for: itemID))
                        ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progressSnapshot, at: .now)
                    for (change, changeDate) in itemChanges {
                        applyProgressChange(change, at: changeDate, to: &state)
                    }
                    try await file.writePerArticleState(state)
                }
            }
            try await journal.flush()
            if progressRevision == savedRevision {
                progressUnsaved = false
            }
        } catch {
            for (itemID, itemChanges) in changesToPersist {
                dirtyProgressChanges[itemID, default: []].insert(contentsOf: itemChanges, at: 0)
            }
            progressUnsaved = true
            let issue = UserFacingIssue.from(error: error, retryAction: .sync)
            reportFailure(title: "Couldn’t save the change", message: issue.summary, issue: issue)
        }
    }

    private func foldPlaces() {
        var latestPositionsByItemID: [String: ProgressChange] = [:]
        for pendingChange in places {
            if case let .savePosition(_, itemID, _) = pendingChange {
                latestPositionsByItemID[itemID] = pendingChange
            } else {
                journal.record(.progress(pendingChange))
            }
        }

        let updatedProgress = places.reduce(progress) { accumulatedProgress, pendingChange in
            accumulatedProgress.applying(pendingChange)
        }
        places = []
        if updatedProgress != progress {
            progress = updatedProgress
        }

        for positionChange in latestPositionsByItemID.values {
            journal.record(.progress(positionChange))
        }
    }

    func syncWithOtherDevices(for requestedFolder: URL? = nil) async {
        let targetFolder = requestedFolder ?? cloudFolder
        if syncState == .syncing {
            pendingSyncFolderURL = targetFolder
            return
        }

        syncState = .syncing
        var activeFolder = targetFolder
        var latestOutcome = SyncState.idle

        while true {
            pendingSyncFolderURL = nil
            SyncLog.library.log("Sync started for \(self.deviceID, privacy: .public); private library: \(self.storageURL.path, privacy: .public)")
            logLocalState()
            journal.logState()

            let syncHost = LibrarySync.Host(
                cloudFolder: activeFolder,
                write: self.write,
                mergeProgress: { [weak self] transform in
                    guard let self else {
                        return
                    }
                    self.foldPlaces()
                    let merged = transform(self.progress)
                    if merged != self.progress {
                        self.progress = merged
                    }
                },
                saveProgress: { [weak self] in
                    await self?.saveProgress()
                },
                currentSnapshotAndProgress: { [weak self] in
                    guard let self else {
                        return (LibrarySnapshot(), ReadingProgress())
                    }
                    return (self.snapshot, self.progress)
                }
            )
            latestOutcome = await sync.run(host: syncHost)
            await readOriginals()

            if let queuedFolder = pendingSyncFolderURL {
                activeFolder = queuedFolder
                continue
            }
            break
        }

        switch latestOutcome {
        case let .finished(pendingFileCount) where pendingFileCount > 0:
            syncState = .waiting(pendingFileCount)
            startFolderObservation()
            SyncLog.library.log("Sync finished with \(pendingFileCount, privacy: .public) files still in iCloud")
        case .finished:
            syncState = .idle
            SyncLog.library.log("Sync finished")
        case let .failed(errorMessage):
            syncState = .idle
            let issue = UserFacingIssue.from(code: nil, message: errorMessage, detail: errorMessage, retryAction: .sync)
            reportFailure(title: "Sync failed", message: issue.summary, issue: issue)
            SyncLog.library.error("Sync failure: \(errorMessage, privacy: .public)")
        default:
            syncState = .idle
        }

        logLocalState()
        reindex?.cancel()
        reindex = Task {
            await reindexSearch()
        }
    }

    func retryWaitingDownloads() async {
        await syncWithOtherDevices()
    }

    func handleObservedFolderChange() {
        folderChangeTask?.cancel()
        folderChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else {
                return
            }
            await self.syncWithOtherDevices()
        }
    }

    private func startFolderObservation() {
        guard folderObservation == nil else {
            return
        }
        folderObservation = importer.observeFolderChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleObservedFolderChange()
            }
        }
    }

    private func logLocalState() {
        let readMaterialCount = progress.readings.values.filter { readingState in
            readingState.isRead == true
        }.count
        SyncLog.library.log("Local catalog: \(self.snapshot.articles.count, privacy: .public) materials (\(readMaterialCount, privacy: .public) read), \(self.snapshot.albums, privacy: .public), deletions: \(self.snapshot.deletedAt, privacy: .public)")
    }

    func reindexSearch() async {
        guard cloudFolder != nil else {
            return
        }

        for materialEntry in snapshot.articles {
            guard !Task.isCancelled else {
                return
            }
            guard materialEntry.material.kind.hasSearchableBody,
                  await !file.hasSearchBody(materialEntry.material.id) else {
                continue
            }
            if let archiveURL = await file.deliveryURL(of: materialEntry),
               !CloudFolder.isLocal(archiveURL) {
                continue
            }
            try? await file.indexSearchBody(of: materialEntry)
        }

        guard !Task.isCancelled else {
            return
        }
        searchIndex = nil
    }

    private func scheduleSave() {
        progressUnsaved = true
        progressWrite?.cancel()
        progressWrite = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else {
                return
            }
            await saveProgress()
        }
    }

    func position(of itemID: String) -> ReadingPosition? {
        for case let .savePosition(position, savedItemID, _) in places.reversed() where savedItemID == itemID {
            return position
        }
        return progress.positions[itemID]
    }

    private func refreshQueries() {
        queries = LibraryQueries(snapshot)
    }

    func store(archive: URL) async throws {
        try await importer.store(archive: archive, write: self.write)
    }

    func storeLink(_ url: URL) async throws {
        try await importer.storeLink(url, write: self.write)
    }

    func storeFile(_ picked: URL) async throws -> String {
        let materialID = try await importer.storeFile(picked, write: self.write)
        try await storeOriginal(picked, of: materialID)
        return materialID
    }

    func linkLibraryFolder(_ folder: URL, onStep: @escaping @MainActor (ImportStep) -> Void) async throws {
        folderObservation?.cancel()
        folderObservation = nil
        try await importer.adopt(folder)
        cloudFolder = folder
        try await importer.moveIntoCloudIfNeeded(snapshot, write: self.write)
        try await migrateLegacyStateIfNeeded(in: folder)
        try await importer.readFolder(folder, onStep: onStep, write: self.write)
        await readOriginals()
        startFolderObservation()
        await syncWithOtherDevices(for: folder)
    }

    func original(of itemID: String, page: URL?) -> Original? {
        if let page {
            return .web(page)
        }
        return originalFile(itemID).map(Original.file)
    }

    func originalFile(_ itemID: String) -> URL? {
        entry(itemID)?.originalStem.flatMap { originalStem in
            originals[originalStem]
        }
    }

    func storeOriginal(_ download: URL, of itemID: String) async throws {
        guard let materialEntry = entry(itemID) else {
            throw LibraryError.cloudFolderMissing
        }
        try await file.storeOriginal(download, of: materialEntry)
        await readOriginals()
    }

    func removeOriginal(of itemID: String) async {
        guard let originalURL = originalFile(itemID) else {
            return
        }
        do {
            try await file.removeOriginal(originalURL)
        } catch {
            reportFailure(title: "Couldn’t remove the download", message: error.localizedDescription)
        }
        await readOriginals()
    }

    func preview(_ original: URL) async {
        previewGeneration += 1
        let requestGeneration = previewGeneration
        do {
            try await CloudFolder.download(original, timeout: .seconds(300))
            guard requestGeneration == previewGeneration else {
                return
            }
            previewedOriginal = original
        } catch CloudFolderError.notDownloaded(_, _) {
            guard requestGeneration == previewGeneration else {
                return
            }
            reportFailure(
                title: "Couldn’t download",
                message: CloudFolderError.notDownloaded(count: 1, name: original.lastPathComponent).localizedDescription
            )
        } catch {
            guard requestGeneration == previewGeneration else {
                return
            }
            reportFailure(title: "Couldn’t download", message: error.localizedDescription)
        }
    }

    private func readOriginals() async {
        guard let originalsFolderURL = cloudFolder?.appending(path: "originals") else {
            return
        }
        guard let originalFilesByStem = try? await importer.originalFiles(in: originalsFolderURL) else {
            return
        }
        originals = originalFilesByStem
    }

    func coverFile(_ materialID: String) -> URL {
        LibraryFile.coverFile(root: storageURL, materialID: materialID)
    }

    func articleFolder(_ materialID: String) -> URL? {
        entry(materialID).map(file.cachedFolder(of:))
    }

    func article(_ materialID: String) async throws -> ImportPackage {
        guard let materialEntry = entry(materialID) else {
            throw LibraryError.cloudFolderMissing
        }

        if await !file.isUnpacked(materialEntry) {
            guard let archiveURL = await file.deliveryURL(of: materialEntry) else {
                throw LibraryError.cloudFolderMissing
            }
            do {
                try await CloudFolder.download(archiveURL, timeout: .seconds(120))
            } catch CloudFolderError.notDownloaded(_, _) {
                throw CloudFolderError.notDownloaded(count: 1, name: materialEntry.material.title)
            }
        }

        return try await file.openCloudArticle(materialEntry)
    }

    @ObservationIgnored private var searchIndex: SearchIndex?

    func search(_ query: String, yield: @MainActor @escaping ([SearchHit]) -> Void = { _ in }) async -> [SearchHit] {
        guard query.contains(where: { !$0.isWhitespace }) else {
            return []
        }

        if searchIndex == nil {
            searchIndex = await SearchIndex.load(
                bodies: (try? await file.searchBodies()) ?? [:],
                plainText: { markdownText in
                    MarkedMarkdown.plainText(markdownText, baseURL: nil)
                }
            )
        }

        guard let searchIndex else {
            return []
        }

        return await searchIndex.hits(
            query: query,
            articles: snapshot.articles,
            annotations: snapshot.annotations,
            addedAt: snapshot.addedAt,
            yield: yield
        )
    }

    func recordReadingMode(_ event: ReadingModeEvent) async {
        try? await file.appendReadingMode(event, device: journal.device)
    }

    private func migrateLegacyStateIfNeeded(in folder: URL) async throws {
        guard !snapshot.articles.isEmpty || !snapshot.albums.isEmpty || !snapshot.annotations.isEmpty else {
            return
        }
        let store = PerArticleStateStore(cloudRoot: folder)
        let existingFiles = (try? store.allStateFiles()) ?? []
        if existingFiles.isEmpty {
            _ = try PerArticleStateMigration.migrate(snapshot: snapshot, progress: progress, into: folder)
        }
    }

    private func persistPerArticleState(for change: LibraryChange, at date: Date) async throws {
        guard let folder = cloudFolder else {
            return
        }
        let store = PerArticleStateStore(cloudRoot: folder)

        switch change {
        case let .setArchived(isArchived, itemID):
            var state = (try? store.readState(for: itemID))
                ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progress, at: date)
            state.archivedAt = isArchived ? date : nil
            state.archivedAtUpdatedAt = date
            try await file.writePerArticleState(state)

        case let .createCollection(name):
            var index = (try? store.readCollections()) ?? CollectionsIndex()
            index.upsert(name, at: date)
            try await file.writeCollectionsIndex(index)

        case let .renameCollection(oldName, newName):
            var index = (try? store.readCollections()) ?? CollectionsIndex()
            index.rename(oldName, to: newName, at: date)
            try await file.writeCollectionsIndex(index)
            for (itemID, collections) in snapshot.placements where collections.contains(newName) {
                var state = (try? store.readState(for: itemID))
                    ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progress, at: date)
                state.collections = collections
                state.collectionsUpdatedAt = date
                try await file.writePerArticleState(state)
            }

        case let .deleteCollection(name):
            var index = (try? store.readCollections()) ?? CollectionsIndex()
            index.delete(name, at: date)
            try await file.writeCollectionsIndex(index)

        case let .addToCollection(name, itemIDs):
            var index = (try? store.readCollections()) ?? CollectionsIndex()
            index.upsert(name, at: date)
            try await file.writeCollectionsIndex(index)
            for itemID in itemIDs {
                var state = (try? store.readState(for: itemID))
                    ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progress, at: date)
                state.collections = snapshot.placements[itemID] ?? [name]
                state.collectionsUpdatedAt = date
                try await file.writePerArticleState(state)
            }

        case let .removeFromCollection(_, itemID):
            var state = (try? store.readState(for: itemID))
                ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progress, at: date)
            state.collections = snapshot.placements[itemID] ?? []
            state.collectionsUpdatedAt = date
            try await file.writePerArticleState(state)

        case let .mark(_, target), let .unmark(_, target), let .note(_, target):
            var state = (try? store.readState(for: target.materialID))
                ?? PerArticleStateMigration.state(for: target.materialID, from: snapshot, progress: progress, at: date)
            state.annotations = snapshot.annotations.filter { $0.materialID == target.materialID }
            try await file.writePerArticleState(state)

        case let .removeAnnotation(annotationID):
            let affectedStates = (try? store.readAllStates()) ?? [:]
            for (_, var state) in affectedStates where state.annotations.contains(where: { $0.id == annotationID }) {
                state.annotations.removeAll { $0.id == annotationID }
                state.deletedAnnotationTimestamps[annotationID] = date
                try await file.writePerArticleState(state)
            }

        case let .renameMaterial(itemID, title):
            var state = (try? store.readState(for: itemID))
                ?? PerArticleStateMigration.state(for: itemID, from: snapshot, progress: progress, at: date)
            state.customTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            state.customTitleUpdatedAt = date
            try await file.writePerArticleState(state)

        case let .delete(itemID):
            await file.removePerArticleState(for: itemID)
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
        case .restart:
            state.position = nil
            state.progress = nil
            state.readThrough = nil
            state.readingLine = nil
            state.folded = []
            state.positionUpdatedAt = date
            state.readThroughUpdatedAt = date
            state.readingLineUpdatedAt = date
            state.foldedUpdatedAt = date
        case .openGroup, .forget:
            break
        }
    }

    private func affectedItemID(of change: ProgressChange) -> String? {
        switch change {
        case let .open(itemID),
             let .setRead(_, itemID),
             let .savePosition(_, itemID, _),
             let .readThrough(_, itemID),
             let .line(_, itemID),
             let .fold(_, itemID),
             let .reset(itemID),
             let .restart(itemID),
             let .forget(itemID):
            return itemID
        case .openGroup:
            return nil
        }
    }

    private func deletedMaterial(in change: LibraryChange) -> (entry: ArticleEntry, original: URL?)? {
        guard case let .delete(itemID) = change,
              let materialEntry = entry(itemID) else {
            return nil
        }
        return (materialEntry, originalFile(itemID))
    }

    private func removeDeleted(_ deletedTarget: (entry: ArticleEntry, original: URL?)) async {
        try? await file.removeDelivery(of: deletedTarget.entry)
        await file.removeSearchBody(deletedTarget.entry.material.id)
        if let originalURL = deletedTarget.original {
            try? await file.removeOriginal(originalURL)
        }
        await readOriginals()
    }

    private func entry(_ materialID: String) -> ArticleEntry? {
        snapshot.articles.first { materialEntry in
            materialEntry.material.id == materialID
        }
    }

    private func relinkCloudFolder() async {
        guard let cloudFolderURL = await importer.relinkedFolder() else {
            return
        }
        cloudFolder = cloudFolderURL
        do {
            try await importer.moveIntoCloudIfNeeded(snapshot, write: self.write)
            try await migrateLegacyStateIfNeeded(in: cloudFolderURL)
        } catch {
            reportFailure(title: "Couldn’t move the library to iCloud", message: error.localizedDescription)
        }
    }

    private func write(
        saving: Bool,
        _ next: @escaping @MainActor (LibrarySnapshot) async throws -> LibrarySnapshot
    ) async throws {
        try await performWrite(saving: saving, annotationsOnly: false, next)
    }

    private func performWrite(
        saving: Bool,
        annotationsOnly: Bool,
        _ next: @escaping @MainActor (LibrarySnapshot) async throws -> LibrarySnapshot
    ) async throws {
        let previousWriteTask = lastWrite
        let writeTask = Task { @MainActor in
            await previousWriteTask?.value
            let currentSnapshot = snapshot
            let updatedSnapshot = try await next(currentSnapshot)
            guard updatedSnapshot != currentSnapshot else {
                return
            }
            if saving {
                try await file.save(updatedSnapshot, previous: currentSnapshot)
            }
            snapshot = updatedSnapshot
            if annotationsOnly {
                queries = queries.updatingAnnotations(from: updatedSnapshot)
            } else {
                refreshQueries()
            }
            for progressChange in updatedSnapshot.progressChanges(since: currentSnapshot) {
                apply(progressChange)
            }
        }

        lastWrite = Task {
            _ = try? await writeTask.value
        }
        try await writeTask.value
    }
}
