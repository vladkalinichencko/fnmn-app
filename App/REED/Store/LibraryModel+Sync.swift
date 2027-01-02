import CorePrimitives
import Foundation
import REEDCore

extension LibraryModel {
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

    func runSync(onStep: @escaping @MainActor (ImportStep) -> Void) async -> SyncState {
        await lastWrite?.value
        SyncLog.library.log("Sync started for \(self.deviceID, privacy: .public); private library: \(self.storageURL.path, privacy: .public)")
        logLocalState()

        var latestOutcome = librarySyncReduce(.idle, .begin)
        var scannedPackages: [LibraryFile.ScannedPackageEntry]?
        while case let .syncing(activeStep, _) = latestOutcome {
            do {
                let pendingCount = try await runSyncStep(
                    activeStep,
                    scannedPackages: &scannedPackages,
                    onStep: onStep
                )
                latestOutcome = librarySyncReduce(latestOutcome, .stageSucceeded(pending: pendingCount))
            } catch {
                latestOutcome = librarySyncReduce(
                    latestOutcome,
                    .failed("\(activeStep.label): \(error.localizedDescription)")
                )
            }
        }
        setTransferActive(false)
        await readOriginals()

        setPendingFileCount(0)
        switch latestOutcome {
        case let .finished(count) where count > 0:
            setPendingFileCount(count)
            startFolderObservation()
            SyncLog.library.log("Sync finished with \(count, privacy: .public) files still in iCloud")
        case .finished:
            SyncLog.library.log("Sync finished")
        default:
            break
        }

        logLocalState()
        searchRunner.scheduleReindex { [weak self] in
            await self?.reindexSearch()
        }
        return latestOutcome
    }

    private func runSyncStep(
        _ step: SyncStep,
        scannedPackages: inout [LibraryFile.ScannedPackageEntry]?,
        onStep: @escaping @MainActor (ImportStep) -> Void
    ) async throws -> Int {
        switch step {
        case .flush:
            await saveProgress()
            return 0
        case .articleStates:
            return try await syncArticleStates(scannedPackages: &scannedPackages)
        case .catalog:
            return try await syncCatalog()
        case .items:
            return try await syncItemFolders(scannedPackages: scannedPackages, onStep: onStep)
        }
    }

    private func syncArticleStates(
        scannedPackages: inout [LibraryFile.ScannedPackageEntry]?
    ) async throws -> Int {
        guard let result = try await sync.readArticleStates(
            cloudFolder: cloudFolder,
            snapshot: snapshot,
            progress: progress
        ) else {
            return 0
        }
        scannedPackages = result.packages
        if result.hasTransfer {
            setTransferActive(true)
        }
        var progressChanged = false
        try await write(saving: true) { snapshot in
            var updated = snapshot
            self.mergeSyncedProgress { liveProgress in
                let applied = PerArticleStateMigration.apply(
                    states: result.states,
                    collections: result.collections,
                    to: snapshot,
                    progress: liveProgress
                )
                updated = applied.snapshot
                if applied.progress != liveProgress {
                    progressChanged = true
                }
                return applied.progress
            }
            return updated
        }
        if progressChanged {
            try await file.saveProgress(progress)
        }
        return result.waiting
    }

    private func syncCatalog() async throws -> Int {
        do {
            try await write(saving: true) { snapshot in
                try await self.importer.refreshCatalog(in: self.cloudFolder, into: snapshot) ?? snapshot
            }
            return 0
        } catch let cloudError as CloudFolderError {
            guard case .notDownloaded = cloudError else {
                throw cloudError
            }
            return 1
        }
    }

    private func syncItemFolders(
        scannedPackages: [LibraryFile.ScannedPackageEntry]?,
        onStep: @escaping @MainActor (ImportStep) -> Void,
        checkpointEvery: Int = 10
    ) async throws -> Int {
        let scan = try await importer.scanChangedItems(
            in: cloudFolder,
            snapshot: snapshot,
            scannedPackages: scannedPackages
        )
        var batch: [PreparedDelivery] = []
        var failureMessages: [String] = []
        for (index, packageURL) in scan.changed.enumerated() {
            if Task.isCancelled {
                break
            }
            onStep(.reading(index, of: scan.changed.count))
            do {
                batch.append(try await importer.prepareItemFolder(packageURL))
                if batch.count >= checkpointEvery {
                    let readyBatch = batch
                    try await write(saving: true) { snapshot in
                        try await self.importer.applyPreparedBatch(readyBatch, into: snapshot)
                    }
                    batch = []
                }
            } catch {
                failureMessages.append("\(packageURL.deletingLastPathComponent().lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !batch.isEmpty {
            let remainingBatch = batch
            try await write(saving: true) { snapshot in
                try await self.importer.applyPreparedBatch(remainingBatch, into: snapshot)
            }
        }
        if !scan.missingItemIDs.isEmpty {
            let missingIDs = scan.missingItemIDs
            try await write(saving: true) { snapshot in
                var updated = snapshot
                updated.articles.removeAll { entry in
                    entry.delivery != nil && missingIDs.contains(entry.material.id)
                }
                return updated
            }
        }
        guard failureMessages.isEmpty else {
            throw DeliverySyncError.failed(failureMessages.joined(separator: "; "))
        }
        return scan.pending.count
    }

    func handleObservedFolderChange() {
        folderChangeTask.schedule(after: .milliseconds(300)) { [weak self] in
            await self?.syncWithOtherDevices()
        }
    }

    func startFolderObservation() {
        guard folderObservation == nil else {
            return
        }
        folderObservation = importer.observeFolderChanges { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleObservedFolderChange()
            }
        }
    }

    func logLocalState() {
        let readMaterialCount = progress.readings.values.filter { readingState in
            readingState.isRead == true
        }.count
        SyncLog.library.log("Local catalog: \(self.snapshot.articles.count, privacy: .public) materials (\(readMaterialCount, privacy: .public) read), \(self.snapshot.albums, privacy: .public), deletions: \(self.snapshot.deletedAt, privacy: .public)")
    }

    @discardableResult
    func store(archive: URL) async throws -> String {
        var itemID: String?
        try await write(saving: false) { snapshot in
            let result = try await self.importer.store(archive: archive, into: snapshot)
            itemID = result.itemID
            return result.snapshot
        }
        guard let itemID else {
            throw CancellationError()
        }
        ImageFiles.invalidate(url: coverFile(itemID))
        await awaitSearchWarm()
        return itemID
    }

    @discardableResult
    func storePlaceholder(for source: Original) async throws -> String {
        let prepared = try await importer.preparePlaceholder(for: source)
        var itemID = prepared.package.material.id
        try await write(saving: false) { snapshot in
            let result = try await self.importer.storePlaceholder(
                prepared.package,
                original: prepared.original,
                into: snapshot
            )
            itemID = result.itemID
            return result.snapshot
        }
        if case .file = source {
            await readOriginals()
        }
        return itemID
    }

    func linkLibraryFolder(_ folder: URL, onStep: @escaping @MainActor (ImportStep) -> Void) async throws {
        folderObservation?.cancel()
        folderObservation = nil
        try await importer.adopt(folder)
        setCloudFolder(folder)
        try await moveLibraryIntoCloudIfNeeded()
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
        await originalsRunner.downloadPreview(
            original,
            onReady: { [weak self] readyURL in
                self?.setPreviewedOriginal(readyURL)
            },
            onFailure: { [weak self] title, message in
                self?.reportFailure(title: title, message: message)
            }
        )
    }

    func readOriginals() async {
        guard let originalFilesByStem = await originalsRunner.scanOriginals(in: cloudFolder) else {
            return
        }
        setOriginals(originalFilesByStem)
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
        return try await originalsRunner.openArticle(materialEntry)
    }

    func recordReadingMode(_ event: ReadingModeEvent) async {
        try? await file.appendReadingMode(event, device: deviceID)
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

    func reindexSearch() async {
        await searchRunner.reindex(
            articles: snapshot.articles,
            hasCloudFolder: cloudFolder != nil,
            queries: { [weak self] in
                self?.queries ?? LibraryModel.emptyQueries
            },
            onIncomplete: { [weak self] incomplete in
                self?.setSearchIncomplete(incomplete)
            },
            onRevision: { [weak self] in
                self?.bumpSearchRevision()
            }
        )
    }

    func scheduleSearchWarm() {
        searchRunner.scheduleWarm(
            queries: { [weak self] in
                self?.queries ?? LibraryModel.emptyQueries
            },
            onIncomplete: { [weak self] incomplete in
                self?.setSearchIncomplete(incomplete)
            },
            onRevision: { [weak self] in
                self?.bumpSearchRevision()
            }
        )
    }

    func awaitSearchWarm() async {
        await searchRunner.awaitWarm(
            queries: { [weak self] in
                self?.queries ?? LibraryModel.emptyQueries
            },
            onIncomplete: { [weak self] incomplete in
                self?.setSearchIncomplete(incomplete)
            },
            onRevision: { [weak self] in
                self?.bumpSearchRevision()
            }
        )
    }

    func search(_ query: String, yield: @MainActor @escaping ([SearchHit]) -> Void = { _ in }) async -> [SearchHit] {
        await searchRunner.search(
            query,
            snapshot: snapshot,
            queries: { [weak self] in
                self?.queries ?? LibraryModel.emptyQueries
            },
            onIncomplete: { [weak self] incomplete in
                self?.setSearchIncomplete(incomplete)
            },
            onRevision: { [weak self] in
                self?.bumpSearchRevision()
            },
            yield: yield
        )
    }

    func finishCloudRelinkInBackground() {
        Task { @MainActor in
            do {
                try await moveLibraryIntoCloudIfNeeded()
                try await file.migrateLegacyStateIfNeeded(snapshot: snapshot, progress: progress)
            } catch {
                reportFailure(title: "Couldn’t move the library to iCloud", message: error.localizedDescription)
            }
        }
    }

    private func moveLibraryIntoCloudIfNeeded() async throws {
        try await write(saving: false) { snapshot in
            try await self.importer.moveIntoCloudIfNeeded(snapshot) ?? snapshot
        }
    }
}
