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

    var phase: LibraryPhase {
        switch loadState {
        case .idle, .loading:
            .loading
        case let .failed(message):
            .failed(message)
        case .ready:
            cloudFolder == nil ? .needsFolder : .ready
        }
    }

    private(set) var cloudFolder: URL?
    private(set) var originals: [String: URL] = [:]
    private(set) var previewedOriginal: URL?
    private(set) var failure: Failure?
    let storageURL: URL
    private let file: LibraryFile
    private let importer: LibraryImporter
    private let journal: JournalSync
    private let sync: LibrarySync
    private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var places: [ProgressChange] = []
    @ObservationIgnored private var progressWrite: Task<Void, Never>?
    @ObservationIgnored private var progressUnsaved = false
    @ObservationIgnored private var reindex: Task<Void, Never>?
    @ObservationIgnored private var previewGeneration = 0

    init(
        storageURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "REED"),
        cacheURL: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "REED")
    ) {
        self.storageURL = storageURL
        let libraryFile = LibraryFile(url: storageURL, cache: cacheURL)
        self.file = libraryFile
        importer = LibraryImporter(file: libraryFile)
        journal = JournalSync(file: libraryFile)
        sync = LibrarySync(journal: journal, importer: importer, file: libraryFile)
    }

    var deviceID: String {
        journal.device
    }

    func reportFailure(title: String, message: String) {
        failure = Failure(title: title, message: message)
    }

    func dismissFailure() {
        failure = nil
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
            await syncWithOtherDevices()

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
        do {
            try await performWrite(saving: true, annotationsOnly: change.isAnnotationOnly) { currentSnapshot in
                try currentSnapshot.applying(change)
            }
            journal.record(.library(change))
            scheduleSave()
            if let deletedTarget {
                await removeDeleted(deletedTarget)
            }
        } catch {
            reportFailure(title: "Couldn’t save the change", message: error.localizedDescription)
        }
    }

    func apply(_ change: ProgressChange) {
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
        progressUnsaved = false

        do {
            try await file.saveProgress(progress)
            try await journal.flush()
        } catch {
            progressUnsaved = true
            reportFailure(title: "Couldn’t save the change", message: error.localizedDescription)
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

    func syncWithOtherDevices() async {
        guard syncState != .syncing else {
            return
        }

        syncState = .syncing
        SyncLog.library.log("Sync started for \(self.deviceID, privacy: .public); private library: \(self.storageURL.path, privacy: .public)")
        logLocalState()
        journal.logState()

        let syncHost = LibrarySync.Host(
            cloudFolder: cloudFolder,
            write: self.write,
            progress: { self.progress },
            setProgress: { updatedProgress in
                self.progress = updatedProgress
            },
            saveProgress: {
                await self.saveProgress()
            }
        )
        let syncOutcome = await sync.run(host: syncHost)
        await readOriginals()

        switch syncOutcome {
        case let .finished(pendingFileCount) where pendingFileCount > 0:
            syncState = .waiting(pendingFileCount)
            SyncLog.library.log("Sync finished with \(pendingFileCount, privacy: .public) files still in iCloud")
        case .finished:
            syncState = .idle
            SyncLog.library.log("Sync finished")
        case let .failed(errorMessage):
            syncState = .idle
            reportFailure(title: "Sync failed", message: errorMessage)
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
            guard materialEntry.material.kind != .video,
                  await !file.hasSearchBody(materialEntry.material.id) else {
                continue
            }
            _ = try? await article(materialEntry.material.id)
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
        try await importer.adopt(folder)
        cloudFolder = folder
        try await importer.moveIntoCloudIfNeeded(snapshot, write: self.write)
        try await importer.readFolder(folder, onStep: onStep, write: self.write)
        await readOriginals()
        await syncWithOtherDevices()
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
