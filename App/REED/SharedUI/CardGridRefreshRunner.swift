import CorePrimitives
import Foundation

@MainActor
final class CardGridRefreshRunner {
    private let refreshTask = LatestTask()

    func begin(
        action: @escaping @MainActor () async -> Void,
        finish: @escaping @MainActor () -> Void
    ) {
        refreshTask.replace {
            await action()
            finish()
        }
    }
}
