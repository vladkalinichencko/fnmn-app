import CorePrimitives
import REEDCore
import Foundation
import Observation
import os

enum Signposts {
    static let library = OSSignposter(subsystem: "local.reed.reader", category: .pointsOfInterest)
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

enum LibraryCommand {
    case apply(LibraryChange)
    case applyBatch([LibraryChange])
    case load
    case saveProgress
    case preview(URL)
    case removeOriginal(String)
    case recordReadingMode(ReadingModeEvent)
}

@MainActor @Observable
final class LibraryModel {
    private(set) var snapshot = LibrarySnapshot()
    private(set) var snapshotRevision = 0
    private(set) var progress = ReadingProgress()
    private(set) var progressRevision = 0
    private(set) var queries = LibraryQueries(LibrarySnapshot())
    private(set) var loadState = LoadState.idle
    private var pendingFileCount = 0
    private(set) var hasActiveTransfer = false

    var syncState: LibrarySyncState {
        if folderSync.isRunning {
            return .syncing
        }
        return pendingFileCount > 0 ? .waiting(pendingFileCount) : .idle
    }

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
    @ObservationIgnored private let progressWrite = LatestTask()
    @ObservationIgnored private var progressUnsaved = false
    @ObservationIgnored private var pendingProgressRevision = 0
    @ObservationIgnored private var dirtyProgressChanges: [String: [(ProgressChange, Date)]] = [:]
    @ObservationIgnored private let reindex = LatestTask()
    @ObservationIgnored private let coverPreloadTask = LatestTask()
    @ObservationIgnored private var previewFence = EpochFence()
    private let folderSync = SerialPass()
    @ObservationIgnored private var folderObservation: StorageObservation?
    @ObservationIgnored private let folderChangeTask = LatestTask()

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
        sync = LibrarySync(importer: importer, file: libraryFile)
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

    func send(_ command: LibraryCommand) {
        switch command {
        case let .apply(change):
            Task {
                await apply(change)
            }
        case let .applyBatch(changes):
            Task {
                for change in changes {
                    await apply(change)
                }
            }
        case .load:
            Task {
                await load()
            }
        case .saveProgress:
            Task {
                await saveProgress()
            }
        case let .preview(original):
            Task {
                await preview(original)
            }
        case let .removeOriginal(itemID):
            Task {
                await removeOriginal(of: itemID)
            }
        case let .recordReadingMode(event):
            Task {
                await recordReadingMode(event)
            }
        }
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
            snapshotRevision += 1
            progressRevision += 1
            refreshQueries()
            cloudFolder = await importer.relinkedFolder()
            loadState = .ready
            scheduleSearchWarm()
            scheduleCoverPreload()
            if cloudFolder != nil {
                finishCloudRelinkInBackground()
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
        let previousSnapshot = snapshot
        let updatedSnapshot: LibrarySnapshot
        do {
            updatedSnapshot = try previousSnapshot.applying(change, at: changeDate)
        } catch {
            let issue = UserFacingIssue.from(error: error, retryAction: .sync)
            reportFailure(title: "Couldn’t save the change", message: issue.summary, issue: issue)
            return
        }
        guard updatedSnapshot != previousSnapshot else {
            return
        }

        applySnapshotUpdate(
            updatedSnapshot,
            previous: previousSnapshot,
            annotationsOnly: change.isAnnotationOnly
        )
        let appliedRevision = snapshotRevision
        scheduleSave()

        let previousWriteTask = lastWrite
        let writeTask = Task { @MainActor in
            await previousWriteTask?.value
            try await self.file.persistChange(
                change,
                previous: previousSnapshot,
                snapshot: updatedSnapshot,
                at: changeDate
            )
            try await self.file.save(updatedSnapshot, previous: previousSnapshot)
        }
        lastWrite = Task {
            _ = try? await writeTask.value
        }

        do {
            try await writeTask.value
            if let deletedTarget {
                await removeDeleted(deletedTarget)
            }
        } catch {
            if snapshotRevision == appliedRevision {
                applySnapshotUpdate(
                    previousSnapshot,
                    previous: updatedSnapshot,
                    annotationsOnly: change.isAnnotationOnly
                )
            }
            let issue = UserFacingIssue.from(error: error, retryAction: .sync)
            reportFailure(title: "Couldn’t save the change", message: issue.summary, issue: issue)
        }
    }

    func apply(_ change: ProgressChange) {
        pendingProgressRevision += 1
        let changeDate = Date.now
        if let itemID = affectedItemID(of: change) {
            dirtyProgressChanges[itemID, default: []].append((change, changeDate))
        }
        switch change {
        case .savePosition, .open, .openGroup:
            places.append(change)
        default:
            foldPlaces()
            let previousReadIDs = progress.readIDs
            let updatedProgress = progress.applying(change)
            if updatedProgress != progress {
                progress = updatedProgress
                progressRevision += 1
                if updatedProgress.readIDs != previousReadIDs {
                    refreshQueries()
                }
            }
        }

        scheduleSave()
    }

    func saveProgress() async {
        progressWrite.cancel()
        guard progressUnsaved else {
            return
        }

        foldPlaces()
        let savedRevision = pendingProgressRevision
        let progressSnapshot = progress
        let changesToPersist = dirtyProgressChanges
        dirtyProgressChanges = [:]

        do {
            hasActiveTransfer = true
            defer {
                hasActiveTransfer = false
            }
            try await file.persistProgress(progressSnapshot, changes: changesToPersist, snapshot: snapshot)
            if pendingProgressRevision == savedRevision {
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
        let updatedProgress = places.reduce(progress) { accumulatedProgress, pendingChange in
            accumulatedProgress.applying(pendingChange)
        }
        places = []
        if updatedProgress != progress {
            progress = updatedProgress
            progressRevision += 1
        }
    }

    func syncWithOtherDevices() async {
        await folderSync.run {
            let outcome = await self.runSync(onStep: { _ in })
            if case let .failed(errorMessage) = outcome {
                let issue = UserFacingIssue.from(
                    code: nil,
                    message: errorMessage,
                    detail: errorMessage,
                    retryAction: .sync
                )
                self.reportFailure(title: "Sync failed", message: issue.summary, issue: issue)
                SyncLog.library.error("Sync failure: \(errorMessage, privacy: .public)")
            }
        }
    }

    private func runSync(onStep: @escaping @MainActor (ImportStep) -> Void) async -> SyncState {
        await lastWrite?.value
        SyncLog.library.log("Sync started for \(self.deviceID, privacy: .public); private library: \(self.storageURL.path, privacy: .public)")
        logLocalState()
        journal.logState()

        let syncHost = LibrarySync.Host(
            cloudFolder: cloudFolder,
            write: self.write,
            mergeProgress: { [weak self] transform in
                guard let self else {
                    return
                }
                self.foldPlaces()
                var merged = transform(self.progress)
                for changes in self.dirtyProgressChanges.values {
                    for (change, date) in changes {
                        merged = merged.applying(change, at: date)
                    }
                }
                if merged != self.progress {
                    let readChanged = merged.readIDs != self.progress.readIDs
                    self.progress = merged
                    self.progressRevision += 1
                    if readChanged {
                        self.refreshQueries()
                    }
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
            },
            setTransferActive: { [weak self] active in
                self?.hasActiveTransfer = active
            },
            onStep: onStep
        )
        let latestOutcome = await sync.run(host: syncHost)
        hasActiveTransfer = false
        await readOriginals()

        pendingFileCount = 0
        switch latestOutcome {
        case let .finished(count) where count > 0:
            pendingFileCount = count
            startFolderObservation()
            SyncLog.library.log("Sync finished with \(count, privacy: .public) files still in iCloud")
        case .finished:
            SyncLog.library.log("Sync finished")
        default:
            break
        }

        logLocalState()
        reindex.replace { [weak self] in
            await self?.reindexSearch()
        }
        return latestOutcome
    }

    func handleObservedFolderChange() {
        folderChangeTask.schedule(after: .milliseconds(300)) { [weak self] in
            await self?.syncWithOtherDevices()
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

        var indexed = false
        for materialEntry in snapshot.articles {
            guard !Task.isCancelled else {
                if indexed {
                    await warmSearchIndexPass()
                }
                return
            }
            guard materialEntry.material.kind.hasSearchableBody,
                  await !file.hasSearchBody(materialEntry.material.id) else {
                continue
            }
            if let packageURL = await file.packageFileURL(of: materialEntry),
               FileManager.default.fileExists(atPath: packageURL.path),
               !CloudFolder.isLocal(packageURL) {
                continue
            }
            if (try? await file.indexSearchBody(of: materialEntry)) != nil {
                indexed = true
            }
        }
        if indexed {
            await awaitSearchWarm()
        }
    }

    private func scheduleSave() {
        progressUnsaved = true
        progressWrite.schedule(after: .seconds(2)) { [weak self] in
            await self?.saveProgress()
        }
    }

    func opening(
        _ itemID: String,
        at target: ReadingPosition?,
        textCount: Int?,
        showsLine: Bool
    ) -> (resume: ReadingPosition?, destination: ReadingPosition?) {
        let saved = position(of: itemID)
        let resume: ReadingPosition?
        if let textCount {
            let line = showsLine ? progress.lines[itemID]?.piece : nil
            let piece = line ?? progress.openingPiece(of: itemID, place: saved?.pieceIndex, count: textCount)
            resume = piece.map(ReadingPosition.piece)
        } else {
            resume = saved
        }
        return (resume, target ?? resume)
    }

    func position(of itemID: String) -> ReadingPosition? {
        for case let .savePosition(position, savedItemID, _) in places.reversed() where savedItemID == itemID {
            return position
        }
        return progress.positions[itemID]
    }

    private func refreshQueries() {
        queries = LibraryQueries(snapshot, readIDs: progress.readIDs)
    }

    @discardableResult
    func store(archive: URL) async throws -> String {
        let itemID = try await importer.store(archive: archive, write: self.write)
        ImageFiles.invalidate(url: coverFile(itemID))
        await awaitSearchWarm()
        return itemID
    }

    @discardableResult
    func storePlaceholder(for source: Original) async throws -> String {
        let itemID = try await importer.storePlaceholder(for: source, write: self.write)
        if case .file = source {
            await readOriginals()
        }
        return itemID
    }

    func linkLibraryFolder(_ folder: URL, onStep: @escaping @MainActor (ImportStep) -> Void) async throws {
        folderObservation?.cancel()
        folderObservation = nil
        try await importer.adopt(folder)
        cloudFolder = folder
        try await importer.moveIntoCloudIfNeeded(snapshot, write: self.write)
        try await file.migrateLegacyStateIfNeeded(snapshot: snapshot, progress: progress)
        onStep(.readingLibraryFolder)
        var outcome: SyncState = .idle
        await folderSync.run {
            outcome = await self.runSync(onStep: onStep)
        }
        if case let .failed(errorMessage) = outcome {
            throw DeliverySyncError.failed(errorMessage)
        }
        startFolderObservation()
    }

    func original(of itemID: String, page: URL?) -> Original? {
        if let page {
            return .web(page)
        }
        return originalFile(itemID).map(Original.file)
    }

    func originalFile(_ itemID: String) -> URL? {
        queries.entry(itemID)?.originalStem.flatMap { originalStem in
            originals[originalStem]
        }
    }

    func storeOriginal(_ download: URL, of itemID: String) async throws {
        guard let materialEntry = queries.entry(itemID) else {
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
        let requestToken = previewFence.next()
        do {
            try await CloudFolder.download(original, timeout: .seconds(300))
            guard previewFence.accepts(requestToken) else {
                return
            }
            previewedOriginal = original
        } catch CloudFolderError.notDownloaded(_, _) {
            guard previewFence.accepts(requestToken) else {
                return
            }
            reportFailure(
                title: "Couldn’t download",
                message: CloudFolderError.notDownloaded(count: 1, name: original.lastPathComponent).localizedDescription
            )
        } catch {
            guard previewFence.accepts(requestToken) else {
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
        queries.entry(materialID).map { file.itemFolder(of: $0, in: cloudFolder) }
    }

    func article(_ materialID: String) async throws -> ImportPackage {
        guard let materialEntry = queries.entry(materialID) else {
            throw LibraryError.cloudFolderMissing
        }

        if let packageURL = await file.packageFileURL(of: materialEntry),
           CloudFolder.contains(packageURL) {
            if !CloudFolder.isLocal(packageURL) {
                do {
                    try await CloudFolder.download(packageURL, timeout: .seconds(120))
                } catch CloudFolderError.notDownloaded(_, _) {
                    throw CloudFolderError.notDownloaded(count: 1, name: materialEntry.material.title)
                }
            }
            return try await file.openCloudArticle(materialEntry)
        }

        if await file.isUnpacked(materialEntry) {
            return try await file.openCloudArticle(materialEntry)
        }

        throw CloudFolderError.notDownloaded(count: 1, name: materialEntry.material.title)
    }

    private(set) var searchRevision = 0
    private var searchIndex: SearchIndex?
    private(set) var searchIncomplete = false
    @ObservationIgnored private var searchWarmTask: Task<Void, Never>?
    @ObservationIgnored private var searchWarmPending = false

    func scheduleSearchWarm() {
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
                await self.warmSearchIndexPass()
            } while self?.searchWarmPending == true
            self?.searchWarmTask = nil
        }
    }

    private func awaitSearchWarm() async {
        scheduleSearchWarm()
        while let activeTask = searchWarmTask {
            await activeTask.value
        }
    }

    private func warmSearchIndexPass() async {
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
            searchIncomplete = opened.incomplete
            if opened.isUpToDate {
                return
            }
        }
        let queriesSnapshot = queries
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
        searchIncomplete = loaded.incomplete
        if hadIndex {
            searchRevision += 1
        }
    }

    func search(_ query: String, yield: @MainActor @escaping ([SearchHit]) -> Void = { _ in }) async -> [SearchHit] {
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
            searchIncomplete = opened.incomplete
            if !opened.isUpToDate {
                scheduleSearchWarm()
            }
        } else if let existing = searchIndex,
                  let manifest,
                  !existing.isCurrent(forManifest: manifest) {
            await awaitSearchWarm()
        }

        guard let searchIndex else {
            return await streamColdSearch(query: query, validItemIDs: validItemIDs, yield: yield)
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

    private func streamColdSearch(
        query: String,
        validItemIDs: Set<String>,
        yield: @MainActor @escaping ([SearchHit]) -> Void
    ) async -> [SearchHit] {
        scheduleSearchWarm()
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
        searchIncomplete = hadUnreadable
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

    func recordReadingMode(_ event: ReadingModeEvent) async {
        try? await file.appendReadingMode(event, device: journal.device)
    }

    func scheduleCoverPreload(displayScale: CGFloat = LibraryModel.defaultDisplayScale) {
        let coverURLs = queries.allItems.compactMap { item -> URL? in
            guard let itemCover = item.cover else {
                return nil
            }
            switch itemCover {
            case let .articleFile(materialID, _), let .stored(materialID):
                return coverFile(materialID)
            case .remote:
                return nil
            }
        }
        guard !coverURLs.isEmpty else {
            return
        }
        coverPreloadTask.replace(priority: .utility) {
            await ImageFiles.preloadCovers(urls: coverURLs, displayScale: displayScale)
        }
    }

    private static var defaultDisplayScale: CGFloat {
        #if targetEnvironment(macCatalyst)
        2.0
        #else
        3.0
        #endif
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
              let materialEntry = queries.entry(itemID) else {
            return nil
        }
        return (materialEntry, originalFile(itemID))
    }

    private func removeDeleted(_ deletedTarget: (entry: ArticleEntry, original: URL?)) async {
        try? await file.removeDelivery(of: deletedTarget.entry)
        await file.removeSearchBody(deletedTarget.entry.material.id)
        scheduleSearchWarm()
        if let originalURL = deletedTarget.original {
            try? await file.removeOriginal(originalURL)
        }
        await readOriginals()
    }

    private func finishCloudRelinkInBackground() {
        Task { @MainActor in
            do {
                try await importer.moveIntoCloudIfNeeded(snapshot, write: self.write)
                try await file.migrateLegacyStateIfNeeded(snapshot: snapshot, progress: progress)
            } catch {
                reportFailure(title: "Couldn’t move the library to iCloud", message: error.localizedDescription)
            }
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
            let startRevision = snapshotRevision
            let updatedSnapshot = try await next(currentSnapshot)
            guard updatedSnapshot != currentSnapshot else {
                return
            }
            if saving {
                try await file.save(updatedSnapshot, previous: currentSnapshot)
            }
            guard snapshotRevision == startRevision else {
                return
            }
            applySnapshotUpdate(
                updatedSnapshot,
                previous: currentSnapshot,
                annotationsOnly: annotationsOnly
            )
        }

        lastWrite = Task {
            _ = try? await writeTask.value
        }
        try await writeTask.value
    }

    private func applySnapshotUpdate(
        _ updatedSnapshot: LibrarySnapshot,
        previous currentSnapshot: LibrarySnapshot,
        annotationsOnly: Bool
    ) {
        snapshot = updatedSnapshot
        snapshotRevision += 1
        let searchContentChanged = updatedSnapshot.articles != currentSnapshot.articles
            || updatedSnapshot.articleRevisions != currentSnapshot.articleRevisions
        let searchMetadataChanged = searchContentChanged
            || updatedSnapshot.albums != currentSnapshot.albums
            || updatedSnapshot.annotations != currentSnapshot.annotations
        if searchContentChanged {
            scheduleSearchWarm()
            let previousRevisions = currentSnapshot.articleRevisions
            let changedCoverURLs = updatedSnapshot.articles.compactMap { entry -> URL? in
                guard entry.cover != nil else {
                    return nil
                }
                let itemID = entry.material.id
                let previousRevision = previousRevisions[itemID]
                let updatedRevision = updatedSnapshot.articleRevisions[itemID]
                if previousRevision != updatedRevision {
                    let url = coverFile(itemID)
                    ImageFiles.invalidate(url: url)
                    return url
                }
                return nil
            }
            if !changedCoverURLs.isEmpty {
                let scale = Self.defaultDisplayScale
                Task(priority: .utility) {
                    await ImageFiles.preloadCovers(urls: changedCoverURLs, displayScale: scale)
                }
            }
        }
        if searchMetadataChanged {
            searchRevision += 1
        }
        if annotationsOnly {
            queries = queries.updatingAnnotations(from: updatedSnapshot)
        } else {
            refreshQueries()
        }
        for progressChange in updatedSnapshot.progressChanges(since: currentSnapshot) {
            apply(progressChange)
        }
    }
}
