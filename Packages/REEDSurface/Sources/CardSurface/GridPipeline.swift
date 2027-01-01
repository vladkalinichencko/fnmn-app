import CorePrimitives
import Foundation
import REEDDesignSystem
import SwiftUI

public struct GridLayoutPolicy: Equatable, Hashable, Sendable {
    public let idealCardWidth: CGFloat
    public let cardAspect: CGFloat
    public let spacing: CGFloat
    public let pageWidth: REEDPageWidth

    public init(
        idealCardWidth: CGFloat = REEDMetrics.cardIdealWidth,
        cardAspect: CGFloat = REEDMetrics.cardAspect,
        spacing: CGFloat = REEDSpacing.gap,
        pageWidth: REEDPageWidth = .grid
    ) {
        self.idealCardWidth = idealCardWidth
        self.cardAspect = cardAspect
        self.spacing = spacing
        self.pageWidth = pageWidth
    }

    public static let standard = GridLayoutPolicy()

    public func geometry(forContainerWidth containerWidth: CGFloat) -> GridGeometry {
        let leading = pageWidth.leadingInset(for: containerWidth)
        let trailing = pageWidth.trailingInset(for: containerWidth)
        let innerWidth = max(containerWidth - leading - trailing, 1)
        let columns = Self.columnCount(forInnerWidth: innerWidth, idealWidth: idealCardWidth, spacing: spacing)
        let cardWidth = Self.cardWidth(forInnerWidth: innerWidth, columns: columns, spacing: spacing)
        let cardHeight = cardAspect > 0 ? cardWidth / cardAspect : cardWidth
        return GridGeometry(
            columns: columns,
            cardWidth: cardWidth,
            cardHeight: cardHeight,
            spacing: spacing,
            leadingInset: leading,
            trailingInset: trailing
        )
    }

    private static func columnCount(forInnerWidth width: CGFloat, idealWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0, idealWidth > 0 else {
            return 1
        }
        return max(1, Int((width + spacing) / (idealWidth + spacing)))
    }

    private static func cardWidth(forInnerWidth width: CGFloat, columns: Int, spacing: CGFloat) -> CGFloat {
        guard width > 0, columns > 0 else {
            return 0
        }
        return max((width - spacing * CGFloat(columns - 1)) / CGFloat(columns), 0)
    }
}

public struct GridGeometry: Equatable, Sendable {
    public let columns: Int
    public let cardWidth: CGFloat
    public let cardHeight: CGFloat
    public let spacing: CGFloat
    public let leadingInset: CGFloat
    public let trailingInset: CGFloat

    public init(
        columns: Int,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        spacing: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat
    ) {
        self.columns = columns
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.spacing = spacing
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
    }
}

public struct GridPrefetchPolicy: Equatable, Sendable {
    public let aheadCount: Int
    public let behindCount: Int
    public let maxBatchSize: Int
    public let priority: TaskPriority

    public init(
        aheadCount: Int = 8,
        behindCount: Int = 2,
        maxBatchSize: Int = 24,
        priority: TaskPriority = .utility
    ) {
        self.aheadCount = max(aheadCount, 0)
        self.behindCount = max(behindCount, 0)
        self.maxBatchSize = max(maxBatchSize, 1)
        self.priority = priority
    }

    public static let standard = GridPrefetchPolicy()
}

public enum GridPrefetchPlanner {
    public static func plan(
        requested: [Int],
        totalCount: Int,
        policy: GridPrefetchPolicy = .standard
    ) -> [Int] {
        guard totalCount > 0, !requested.isEmpty else {
            return []
        }
        let clamped = requested.filter { $0 >= 0 && $0 < totalCount }
        guard let minIndex = clamped.min(), let maxIndex = clamped.max() else {
            return []
        }
        let lowerBound = max(0, minIndex - policy.behindCount)
        let upperBound = min(totalCount - 1, maxIndex + policy.aheadCount)
        var ordered: [Int] = []
        var seen: Set<Int> = []

        for index in clamped {
            if seen.insert(index).inserted {
                ordered.append(index)
            }
        }
        if maxIndex + 1 <= upperBound {
            for index in (maxIndex + 1)...upperBound {
                if seen.insert(index).inserted {
                    ordered.append(index)
                }
            }
        }
        if lowerBound < minIndex {
            for index in stride(from: minIndex - 1, through: lowerBound, by: -1) {
                if seen.insert(index).inserted {
                    ordered.append(index)
                }
            }
        }
        if ordered.count > policy.maxBatchSize {
            return Array(ordered.prefix(policy.maxBatchSize))
        }
        return ordered
    }
}

@MainActor
public final class GridPrefetchDriver<Item: Sendable> {
    public let policy: GridPrefetchPolicy
    private let task = LatestTask()

    public init(policy: GridPrefetchPolicy = .standard) {
        self.policy = policy
    }

    public func schedule(
        items: [Item],
        operation: @escaping @MainActor ([Item]) async -> Void
    ) {
        let bounded = items.count > policy.maxBatchSize
            ? Array(items.prefix(policy.maxBatchSize))
            : items
        guard !bounded.isEmpty else {
            return
        }
        task.replace(priority: policy.priority) {
            await operation(bounded)
        }
    }

    public func cancel() {
        task.cancel()
    }
}
