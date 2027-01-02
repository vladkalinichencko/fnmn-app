import Foundation
import Observation

@MainActor
protocol AppSyncDriving: AnyObject {
    var isCheckingImports: Bool {
        get
    }
    func requestSync()
    @discardableResult
    func sync() async -> Task<Void, Never>
}

@MainActor @Observable
final class AppSyncPort {
    private weak var driver: (any AppSyncDriving)?

    init(driver: (any AppSyncDriving)? = nil) {
        self.driver = driver
    }

    var isCheckingImports: Bool {
        driver?.isCheckingImports ?? false
    }

    func requestSync() {
        driver?.requestSync()
    }

    @discardableResult
    func sync() async -> Task<Void, Never> {
        guard let driver else {
            return Task {
            }
        }
        return await driver.sync()
    }
}
