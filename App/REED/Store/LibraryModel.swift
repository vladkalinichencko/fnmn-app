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
    let file: LibraryFile
    let importer: LibraryImporter
    let journal: JournalSync
    let sync: LibrarySync
    let searchRunner: LibrarySearchRunner
    let originalsRunner: LibraryOriginalsRunner
    var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var places: [ProgressChange] = []
    @ObservationIgnored private let progressWrite = LatestTask()
    @ObservationIgnored private var progressUnsaved = false
    @ObservationIgnored private var pendingProgressRevision = 0
    @ObservationIgnored private var dirtyProgressChanges: [String: [(ProgressChange, Date)]] = [:]
    @ObservationIgnored let coverPreloadTask = LatestTask()
    let folderSync = SerialPass()
    @ObservationIgnored var folderObservation: StorageObservation?
    @ObservationIgnored let folderChangeTask = LatestTask()

    init(
        storageURL: URL = LibraryFile.defaultStorageURL,
        cacheURL: URL = LibraryFile.defaultCacheURL,
        storagePort: (any LibraryStoragePort)? = nil
    ) {
        self.storageURL = storageURL
        let libraryFile = LibraryFile(url: storageURL, cache: cacheURL)
        self.file = libraryFile
        let libraryImporter = LibraryImporter(
            file: libraryFile,
            storagePort: storagePort ?? LibraryStorageFactory.defaultPort()
        )
        importer = libraryImporter
        journal = JournalSync(file: libraryFile)
        sync = LibrarySync(importer: libraryImporter, file: libraryFile)
        searchRunner = LibrarySearchRunner(file: libraryFile)
        originalsRunner = LibraryOriginalsRunner(file: libraryFile, importer: libraryImporter)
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

    func setTransferActive(_ active: Bool) {
        hasActiveTransfer = active
    }

    func setPendingFileCount(_ count: Int) {
        pendingFileCount = count
    }

    func setCloudFolder(_ folder: URL?) {
        cloudFolder = folder
    }

    func setPreviewedOriginal(_ url: URL?) {
        previewedOriginal = url
    }

    func setOriginals(_ updated: [String: URL]) {
        originals = updated
    }

    func mergeSyncedProgress(_ transform: (ReadingProgress) -> ReadingProgress) {
        foldPlaces()
        var merged = transform(progress)
        for changes in dirtyProgressChanges.values {
            for (change, date) in changes {
                merged = merged.applying(change, at: date)
            }
        }
        if merged != progress {
            let readChanged = merged.readIDs != progress.readIDs
            progress = merged
            progressRevision += 1
            if readChanged {
                refreshQueries()
            }
        }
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

    static let emptyQueries = LibraryQueries(LibrarySnapshot())

    func setSearchIncomplete(_ incomplete: Bool) {
        searchIncomplete = incomplete
    }

    func bumpSearchRevision() {
        searchRevision += 1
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

    private(set) var searchRevision = 0
    private(set) var searchIncomplete = false

    static var defaultDisplayScale: CGFloat {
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

    func write(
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
