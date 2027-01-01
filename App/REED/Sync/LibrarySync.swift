import CorePrimitives
import REEDCore
import Foundation

enum SyncStep: Equatable {
    case flush
    case articleStates
    case catalog
    case items

    var label: String {
        switch self {
        case .flush:
            "saving changes"
        case .articleStates:
            "reading article state"
        case .catalog:
            "reading the catalog"
        case .items:
            "reading items"
        }
    }
}

enum SyncState: Equatable, FeatureReducer {
    case idle
    case syncing(step: SyncStep, pending: Int)
    case finished(pending: Int)
    case failed(String)

    static func reduce(_ state: inout SyncState, action event: SyncEvent) {
        switch (state, event) {
        case (.idle, .begin), (.finished, .begin), (.failed, .begin):
            state = .syncing(step: .flush, pending: 0)
        case let (.syncing(step, pending), .stageSucceeded(foundPendingCount)):
            switch step {
            case .flush:
                state = .syncing(step: .articleStates, pending: pending + foundPendingCount)
            case .articleStates:
                state = .syncing(step: .catalog, pending: pending + foundPendingCount)
            case .catalog:
                state = .syncing(step: .items, pending: pending + foundPendingCount)
            case .items:
                state = .finished(pending: pending + foundPendingCount)
            }
        case let (.syncing(_, _), .failed(errorMessage)):
            state = .failed(errorMessage)
        default:
            break
        }
    }
}

enum SyncEvent: Equatable {
    case begin
    case stageSucceeded(pending: Int)
    case failed(String)
}

func librarySyncReduce(_ state: SyncState, _ event: SyncEvent) -> SyncState {
    var next = state
    SyncState.reduce(&next, action: event)
    return next
}

@MainActor
final class LibrarySync {
    struct Host {
        let cloudFolder: URL?
        let write: LibraryImporter.Write
        let mergeProgress: (@MainActor (ReadingProgress) -> ReadingProgress) -> Void
        let saveProgress: () async -> Void
        let currentSnapshotAndProgress: () -> (LibrarySnapshot, ReadingProgress)
        let setTransferActive: @MainActor (Bool) -> Void
        let onStep: @MainActor (ImportStep) -> Void
    }

    private let importer: LibraryImporter
    private let file: LibraryFile
    private var scannedPackages: [LibraryFile.ScannedPackageEntry]?

    init(importer: LibraryImporter, file: LibraryFile) {
        self.importer = importer
        self.file = file
    }

    func run(host: Host) async -> SyncState {
        scannedPackages = nil
        var currentState = librarySyncReduce(.idle, .begin)
        while case let .syncing(activeStep, _) = currentState {
            do {
                let pendingCount = try await perform(activeStep, host: host)
                currentState = librarySyncReduce(currentState, .stageSucceeded(pending: pendingCount))
            } catch {
                currentState = librarySyncReduce(
                    currentState,
                    .failed("\(activeStep.label): \(error.localizedDescription)")
                )
            }
        }
        return currentState
    }

    private func perform(_ step: SyncStep, host: Host) async throws -> Int {
        switch step {
        case .flush:
            await host.saveProgress()
            return 0
        case .articleStates:
            return try await readArticleStates(host: host)
        case .catalog:
            return try await readCatalog(host: host)
        case .items:
            return try await readItems(host: host)
        }
    }

    private func readArticleStates(host: Host) async throws -> Int {
        guard host.cloudFolder != nil else {
            return 0
        }

        let loaded = try await file.scanItemsFolder()
        scannedPackages = loaded.packages
        let (currentSnapshot, currentProgress) = host.currentSnapshotAndProgress()
        let uploadedCount = try await file.backfillNewerLocalProgress(
            from: currentProgress,
            states: loaded.states,
            snapshot: currentSnapshot
        )
        if uploadedCount > 0 || loaded.waiting > 0 {
            host.setTransferActive(true)
        }
        let effectiveStates = uploadedCount > 0
            ? try await file.readPerArticleStatesAndCollections().states
            : loaded.states
        var progressChanged = false
        try await host.write(true) { snapshot in
            var updated = snapshot
            host.mergeProgress { liveProgress in
                let applied = PerArticleStateMigration.apply(
                    states: effectiveStates,
                    collections: loaded.collections,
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
            let (_, latestProgress) = host.currentSnapshotAndProgress()
            try await file.saveProgress(latestProgress)
        }
        return loaded.waiting
    }

    private func readCatalog(host: Host) async throws -> Int {
        do {
            _ = try await importer.refreshCatalog(in: host.cloudFolder, write: host.write)
            return 0
        } catch let cloudError as CloudFolderError {
            guard case .notDownloaded = cloudError else {
                throw cloudError
            }
            return 1
        }
    }

    private func readItems(host: Host) async throws -> Int {
        let pendingURLs = try await importer.readChangedItemFolders(
            in: host.cloudFolder,
            scannedPackages: scannedPackages,
            onStep: host.onStep,
            currentSnapshot: {
                host.currentSnapshotAndProgress().0
            },
            write: host.write
        )
        return pendingURLs.count
    }
}
