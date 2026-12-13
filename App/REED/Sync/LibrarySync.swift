import REEDCore
import Foundation

enum SyncStep: Equatable {
    case flush
    case articleStates
    case catalog
    case deliveries

    var label: String {
        switch self {
        case .flush:
            "saving changes"
        case .articleStates:
            "reading article state"
        case .catalog:
            "reading the catalog"
        case .deliveries:
            "reading deliveries"
        }
    }
}

enum SyncState: Equatable {
    case idle
    case syncing(step: SyncStep, pending: Int)
    case finished(pending: Int)
    case failed(String)
}

enum SyncEvent: Equatable {
    case begin
    case stageSucceeded(pending: Int)
    case failed(String)
}

func librarySyncReduce(_ state: SyncState, _ event: SyncEvent) -> SyncState {
    switch (state, event) {
    case (.idle, .begin), (.finished, .begin), (.failed, .begin):
        .syncing(step: .flush, pending: 0)
    case let (.syncing(step, pending), .stageSucceeded(foundPendingCount)):
        switch step {
        case .flush:
            .syncing(step: .articleStates, pending: pending + foundPendingCount)
        case .articleStates:
            .syncing(step: .catalog, pending: pending + foundPendingCount)
        case .catalog:
            .syncing(step: .deliveries, pending: pending + foundPendingCount)
        case .deliveries:
            .finished(pending: pending + foundPendingCount)
        }
    case let (.syncing(_, _), .failed(errorMessage)):
        .failed(errorMessage)
    default:
        state
    }
}

@MainActor
final class LibrarySync {
    struct Host {
        let cloudFolder: URL?
        let write: LibraryImporter.Write
        let mergeProgress: (@MainActor (ReadingProgress) -> ReadingProgress) -> Void
        let saveProgress: () async -> Void
        let currentSnapshotAndProgress: () -> (LibrarySnapshot, ReadingProgress)
    }

    private let journal: JournalSync
    private let importer: LibraryImporter
    private let file: LibraryFile

    init(journal: JournalSync, importer: LibraryImporter, file: LibraryFile) {
        self.journal = journal
        self.importer = importer
        self.file = file
    }

    func run(host: Host) async -> SyncState {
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
            try await journal.flush()
            return 0
        case .articleStates:
            return try await readArticleStates(host: host)
        case .catalog:
            return try await readCatalog(host: host)
        case .deliveries:
            return try await readDeliveries(host: host)
        }
    }

    private func readArticleStates(host: Host) async throws -> Int {
        guard host.cloudFolder != nil else {
            return 0
        }

        let loaded = try await file.readPerArticleStatesAndCollections()
        if !loaded.states.isEmpty || !loaded.collections.entries.isEmpty {
            try await host.write(true) { snapshot in
                var updatedProgressSnapshot: ReadingProgress?
                host.mergeProgress { liveProgress in
                    let applied = PerArticleStateMigration.apply(
                        states: loaded.states,
                        collections: loaded.collections,
                        to: snapshot,
                        progress: liveProgress
                    )
                    updatedProgressSnapshot = applied.progress
                    return applied.progress
                }
                let (_, currentProgress) = host.currentSnapshotAndProgress()
                let applied = PerArticleStateMigration.apply(
                    states: loaded.states,
                    collections: loaded.collections,
                    to: snapshot,
                    progress: updatedProgressSnapshot ?? currentProgress
                )
                return applied.snapshot
            }
            let (_, latestProgress) = host.currentSnapshotAndProgress()
            try await file.saveProgress(latestProgress)
        }

        let (snapshotAfterStates, progressAfterStates) = host.currentSnapshotAndProgress()
        _ = try? await file.refreshLocalCatalogCache(snapshot: snapshotAfterStates, progress: progressAfterStates)
        _ = await file.runPassiveJournalAudit(states: loaded.states)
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

    private func readDeliveries(host: Host) async throws -> Int {
        let pendingArchiveURLs = try await importer.readChangedDeliveries(in: host.cloudFolder, write: host.write)
        let (latestSnapshot, latestProgress) = host.currentSnapshotAndProgress()
        _ = try? await file.refreshLocalCatalogCache(snapshot: latestSnapshot, progress: latestProgress)
        return pendingArchiveURLs.count
    }
}
