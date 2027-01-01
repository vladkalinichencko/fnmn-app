import Foundation

@MainActor
public final class DebouncedTask {
    private var scheduled: Task<Void, Never>?

    public init() {
    }

    public var isPending: Bool {
        scheduled != nil
    }

    @discardableResult
    public func schedule(
        after delay: Duration,
        operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previous = scheduled
        previous?.cancel()
        let next = Task { [weak self] in
            await previous?.value
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else {
                return
            }
            await operation()
            self?.clearIfCurrent()
        }
        scheduled = next
        return next
    }

    public func cancel() {
        scheduled?.cancel()
        scheduled = nil
    }

    private func clearIfCurrent() {
        if scheduled?.isCancelled != true {
            scheduled = nil
        }
    }
}
