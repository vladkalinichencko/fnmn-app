import Foundation

public actor SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    private var active: [Key: Task<Value, Error>] = [:]

    public init() {
    }

    public func run(
        key: Key,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        if let existing = active[key] {
            return try await existing.value
        }
        let task = Task {
            try await operation()
        }
        active[key] = task
        defer {
            if active[key] == task {
                active.removeValue(forKey: key)
            }
        }
        return try await task.value
    }

    public func cancel(key: Key) {
        active.removeValue(forKey: key)?.cancel()
    }

    public func cancelAll() {
        let running = active.values
        active.removeAll()
        for task in running {
            task.cancel()
        }
    }
}
