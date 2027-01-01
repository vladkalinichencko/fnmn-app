import Foundation

public struct EpochFence: Equatable, Hashable, Sendable {
    public private(set) var current: Int

    public init(initial: Int = 0) {
        self.current = initial
    }

    @discardableResult
    public mutating func next() -> Int {
        current += 1
        return current
    }

    public mutating func invalidate() {
        current += 1
    }

    public mutating func adopt(_ token: Int) {
        current = token
    }

    public func accepts(_ reported: Int?) -> Bool {
        reported == current
    }
}
