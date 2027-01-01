import Foundation

@MainActor
public final class LatestTask {
    private nonisolated(unsafe) var task: Task<Void, Never>?
    private var fence = EpochFence()

    public init() {
    }

    public var isRunning: Bool {
        task != nil
    }

    public func replace(
        priority: TaskPriority? = nil,
        operation: @escaping @MainActor () async -> Void
    ) {
        task?.cancel()
        let token = fence.next()
        task = Task(priority: priority) { @MainActor [weak self] in
            await operation()
            if let self, self.fence.accepts(token) {
                self.task = nil
            }
        }
    }

    public func schedule(
        after delay: Duration,
        priority: TaskPriority? = nil,
        operation: @escaping @MainActor () async -> Void
    ) {
        replace(priority: priority) {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else {
                return
            }
            await operation()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}
