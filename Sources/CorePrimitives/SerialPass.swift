import Foundation
import Observation

@MainActor @Observable
public final class SerialPass {
    private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: (@MainActor () async -> Void)?

    public init() {
    }

    public var isRunning: Bool {
        task != nil
    }

    public func run(_ operation: @escaping @MainActor () async -> Void) async {
        if let task {
            pending = operation
            await task.value
            return
        }
        let running = Task {
            await operation()
            while let next = pending {
                pending = nil
                await next()
            }
            self.task = nil
        }
        self.task = running
        await running.value
    }
}
