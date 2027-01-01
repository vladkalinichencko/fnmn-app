import Foundation

public struct TimedSegment: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let index: Int
    public let startSeconds: Double
    public let endSeconds: Double?

    public init(
        id: String,
        index: Int,
        startSeconds: Double,
        endSeconds: Double? = nil
    ) {
        self.id = id
        self.index = index
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

public enum TimelineFollowMode: Equatable, Sendable {
    case synced
    case browsing(pinnedID: String?)
    case pinned(index: Int)
}

public enum TimelineSync {
    public static func activeIndex<C: RandomAccessCollection>(
        in segments: C,
        at seconds: Double,
        tolerance: Double = 0,
        startSeconds: (C.Element) -> Double
    ) -> Int where C.Index == Int {
        guard !segments.isEmpty else {
            return 0
        }
        var low = segments.startIndex
        var high = segments.endIndex
        let target = seconds + tolerance
        while low < high {
            let mid = (low + high) / 2
            if startSeconds(segments[mid]) <= target {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return max(low - 1, segments.startIndex)
    }

    public static func activeIndex(
        in segments: [TimedSegment],
        at seconds: Double,
        tolerance: Double = 0
    ) -> Int {
        activeIndex(in: segments, at: seconds, tolerance: tolerance) { $0.startSeconds }
    }
}
