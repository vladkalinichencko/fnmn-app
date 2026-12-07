import REEDCore
import Foundation

enum SyncStep: Equatable {
    case flush
    case journals
    case catalog
    case deliveries

    var label: String {
        switch self {
        case .flush:
            "saving changes"
        case .journals:
            "reading journals"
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
            .syncing(step: .journals, pending: pending + foundPendingCount)
        case .journals:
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
        let progress: () -> ReadingProgress
        let setProgress: (ReadingProgress) -> Void
        let saveProgress: () async -> Void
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
            try await journal.flush()
            return 0
        case .journals:
            return try await readJournals(host: host)
        case .catalog:
            return try await readCatalog(host: host)
        case .deliveries:
            return try await readDeliveries(host: host)
        }
    }

    private func readJournals(host: Host) async throws -> Int {
        guard let journalFolderURL = await journal.folderToRead() else {
            return 0
        }

        do {
            try await CloudFolder.download(journalFolderURL, timeout: .seconds(60))
        } catch CloudFolderError.notDownloaded {
            return 1
        }

        await host.saveProgress()
        let pendingBatch = try await journal.pendingRead()
        var mergedResult: (catalog: LibrarySnapshot, progress: ReadingProgress, sync: JournalKnowledge)?

        if !pendingBatch.events.isEmpty {
            try await host.write(true) { snapshot in
                let mergeOutcome = self.journal.merging(pendingBatch.events, into: snapshot, host.progress())
                mergedResult = mergeOutcome
                return mergeOutcome.catalog
            }
            if let mergedResult {
                host.setProgress(mergedResult.progress)
                try await file.saveProgress(mergedResult.progress)
                journal.commit(mergedResult.sync, applied: pendingBatch.applied)
                try await journal.save()
            }
        } else {
            journal.commit(applied: pendingBatch.applied)
        }

        let allUnreadBatch = try await file.unreadJournalEvents(except: "", sync: JournalKnowledge())
        try await host.write(true) { snapshot in
            self.journal.replayingAnnotations(allUnreadBatch.events, into: snapshot)
        }

        return Set(pendingBatch.waiting + allUnreadBatch.waiting).count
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
        return pendingArchiveURLs.count
    }
}
