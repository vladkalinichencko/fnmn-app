import Foundation
import Observation

@MainActor @Observable
final class AppSyncPort {
    private let checkRunning: @MainActor () -> Bool
    private let requestSyncHandler: @MainActor () -> Void
    private let syncHandler: @MainActor () async -> Task<Void, Never>

    init(
        isCheckingImports: @escaping @MainActor () -> Bool = { false },
        requestSync: @escaping @MainActor () -> Void = {},
        sync: @escaping @MainActor () async -> Task<Void, Never> = { Task {} }
    ) {
        self.checkRunning = isCheckingImports
        self.requestSyncHandler = requestSync
        self.syncHandler = sync
    }

    var isCheckingImports: Bool {
        checkRunning()
    }

    func requestSync() {
        requestSyncHandler()
    }

    @discardableResult
    func sync() async -> Task<Void, Never> {
        await syncHandler()
    }
}
