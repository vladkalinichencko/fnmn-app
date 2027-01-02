import CorePrimitives
import Foundation
import REEDCore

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

struct ArticleStatesSyncResult {
    let states: [String: PerArticleState]
    let collections: CollectionsIndex
    let packages: [LibraryFile.ScannedPackageEntry]
    let waiting: Int
    let hasTransfer: Bool
}

@MainActor
final class LibrarySync {
    private let file: LibraryFile

    init(file: LibraryFile) {
        self.file = file
    }

    func readArticleStates(
        cloudFolder: URL?,
        snapshot: LibrarySnapshot,
        progress: ReadingProgress
    ) async throws -> ArticleStatesSyncResult? {
        guard cloudFolder != nil else {
            return nil
        }

        let loaded = try await file.scanItemsFolder()
        let uploadedCount = try await file.backfillNewerLocalProgress(
            from: progress,
            states: loaded.states,
            snapshot: snapshot
        )
        let effectiveStates = uploadedCount > 0
            ? try await file.readPerArticleStatesAndCollections().states
            : loaded.states
        return ArticleStatesSyncResult(
            states: effectiveStates,
            collections: loaded.collections,
            packages: loaded.packages,
            waiting: loaded.waiting,
            hasTransfer: uploadedCount > 0 || loaded.waiting > 0
        )
    }
}
