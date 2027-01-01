import Foundation
import REEDCore
import SwiftUI

enum SpeedPlayback: Equatable {
    case loading
    case paused
    case playing
    case ended
}

enum SpeedBubblePhysics {
    static let morphSpring = Animation.spring(response: 0.18, dampingFraction: 0.68)
    static let edgeCoefficient: CGFloat = 0.24
    static let edgeLimit: CGFloat = 42
    static let maxStretch: CGFloat = 0.12
    static let horizontalMargin: CGFloat = 52
    static let topMargin: CGFloat = 44
    static let verticalOffset: CGFloat = 52

    static func rubberBand(
        value: CGFloat,
        minBound: CGFloat,
        maxBound: CGFloat,
        coefficient: CGFloat = edgeCoefficient,
        limit: CGFloat = edgeLimit
    ) -> CGFloat {
        guard limit > 0, coefficient > 0 else {
            return min(max(value, minBound), maxBound)
        }
        if value < minBound {
            let overshoot = minBound - value
            let resisted = (1 - (1 / ((overshoot * coefficient / limit) + 1))) * limit
            return minBound - resisted
        }
        if value > maxBound {
            let overshoot = value - maxBound
            let resisted = (1 - (1 / ((overshoot * coefficient / limit) + 1))) * limit
            return maxBound + resisted
        }
        return value
    }

    static func velocityStretch(velocityX: CGFloat, maxStretch: CGFloat = maxStretch) -> CGFloat {
        CGFloat(tanh(Double(abs(velocityX)) / 900)) * maxStretch
    }

    static func anchorPoint(
        for location: CGPoint,
        in stageSize: CGSize
    ) -> CGPoint {
        let minX = min(horizontalMargin, stageSize.width / 2)
        let maxX = max(stageSize.width - horizontalMargin, minX)
        let clampedX = rubberBand(
            value: location.x,
            minBound: minX,
            maxBound: maxX
        )
        let targetY = location.y - verticalOffset
        let minY = min(topMargin, max(stageSize.height, topMargin))
        let maxY = max(stageSize.height - 16, minY)
        let clampedY = rubberBand(
            value: targetY,
            minBound: minY,
            maxBound: maxY,
            coefficient: 0.28,
            limit: 34
        )
        return CGPoint(x: clampedX, y: clampedY)
    }
}

struct SpeedPress: Equatable {
    enum Phase: Equatable {
        case idle
        case down(start: CGPoint, current: CGPoint)
        case holding(
            start: CGPoint,
            current: CGPoint,
            baseWordsPerMinute: Int,
            isAdjustingSpeed: Bool
        )
        case scrubbing(start: CGPoint, current: CGPoint, anchorIndex: Int)
    }

    struct Update: Equatable {
        var startsHoldTimer = false
        var cancelsHoldTimer = false
        var startsPlayback = false
        var pausesPlayback = false
        var wordsPerMinute: Int?
        var scrubIndex: Int?
        var scrubPosition: Double?
        var coastBy = 0
    }

    static let dragSlop: CGFloat = 12
    static let pointsPerFiveWPM: CGFloat = 3
    static let pointsPerWord: CGFloat = 18
    static let pointsPerWordVertical: CGFloat = 30
    static let maxMomentumDistance: CGFloat = 216
    static let speedRange = 150...600
    static let speedStep = 5
    static let holdDelay = Duration.milliseconds(20)
    static let bubbleRevealAnimation = Animation.spring(response: 0.11, dampingFraction: 0.78)

    private(set) var phase = Phase.idle

    var isDown: Bool {
        if case .down = phase {
            return true
        }
        return false
    }

    var isHolding: Bool {
        if case .holding = phase {
            return true
        }
        return false
    }

    var isScrubbing: Bool {
        if case .scrubbing = phase {
            return true
        }
        return false
    }

    var isAdjustingSpeed: Bool {
        if case .holding(_, _, _, true) = phase {
            return true
        }
        return false
    }

    var baseWordsPerMinute: Int? {
        if case let .holding(_, _, baseWordsPerMinute, _) = phase {
            return baseWordsPerMinute
        }
        return nil
    }

    var bubbleLocation: CGPoint? {
        if case let .holding(_, current, _, _) = phase {
            return current
        }
        return nil
    }

    static func pointsPerWord(for orientation: SpeedOrientation) -> CGFloat {
        switch orientation {
        case .horizontal:
            return pointsPerWord
        case .vertical:
            return pointsPerWordVertical
        }
    }

    mutating func land(at location: CGPoint) -> Update {
        guard phase == .idle else {
            return Update()
        }
        phase = .down(start: location, current: location)
        return Update(startsHoldTimer: true)
    }

    mutating func hold(baseWordsPerMinute: Int) -> Update {
        guard case let .down(start, current) = phase else {
            return Update()
        }
        phase = .holding(
            start: start,
            current: current,
            baseWordsPerMinute: Self.clampSpeed(baseWordsPerMinute),
            isAdjustingSpeed: false
        )
        return Update(startsPlayback: true)
    }

    mutating func move(
        to location: CGPoint,
        currentIndex: Int,
        tokenCount: Int,
        velocityX: CGFloat = 0,
        orientation: SpeedOrientation = .horizontal
    ) -> Update {
        switch phase {
        case .idle:
            return land(at: location)

        case let .down(start, _):
            let deltaX = location.x - start.x
            let deltaY = location.y - start.y
            let primaryDelta = orientation == .horizontal ? deltaX : deltaY
            let crossDelta = orientation == .horizontal ? deltaY : deltaX
            if abs(primaryDelta) > Self.dragSlop && abs(primaryDelta) >= abs(crossDelta) {
                phase = .scrubbing(start: start, current: location, anchorIndex: currentIndex)
                let continuousPosition = Self.scrubPosition(
                    anchor: currentIndex,
                    delta: primaryDelta,
                    itemCount: tokenCount,
                    orientation: orientation
                )
                let targetIndex = Self.scrubIndex(
                    anchor: currentIndex,
                    delta: primaryDelta,
                    itemCount: tokenCount,
                    orientation: orientation
                )
                return Update(
                    cancelsHoldTimer: true,
                    scrubIndex: targetIndex,
                    scrubPosition: continuousPosition
                )
            }
            phase = .down(start: start, current: location)
            return Update()

        case let .holding(start, _, baseWordsPerMinute, wasAdjusting):
            let deltaX = location.x - start.x
            let isAdjusting = wasAdjusting || abs(deltaX) > Self.dragSlop
            phase = .holding(
                start: start,
                current: location,
                baseWordsPerMinute: baseWordsPerMinute,
                isAdjustingSpeed: isAdjusting
            )
            guard isAdjusting else {
                return Update()
            }
            let updatedSpeed = Self.speedUpdate(
                from: baseWordsPerMinute,
                deltaX: deltaX,
                velocityX: velocityX
            )
            return Update(wordsPerMinute: updatedSpeed)

        case let .scrubbing(start, _, anchorIndex):
            phase = .scrubbing(start: start, current: location, anchorIndex: anchorIndex)
            let primaryDelta = orientation == .horizontal
                ? location.x - start.x
                : location.y - start.y
            let continuousPosition = Self.scrubPosition(
                anchor: anchorIndex,
                delta: primaryDelta,
                itemCount: tokenCount,
                orientation: orientation
            )
            let targetIndex = Self.scrubIndex(
                anchor: anchorIndex,
                delta: primaryDelta,
                itemCount: tokenCount,
                orientation: orientation
            )
            return Update(
                scrubIndex: targetIndex,
                scrubPosition: continuousPosition
            )
        }
    }

    mutating func end(
        at location: CGPoint? = nil,
        predictedLocation: CGPoint,
        velocityX: CGFloat = 0,
        orientation: SpeedOrientation = .horizontal
    ) -> Update {
        switch phase {
        case .idle:
            return Update()

        case .down:
            phase = .idle
            return Update(cancelsHoldTimer: true, pausesPlayback: true)

        case let .holding(start, current, baseWordsPerMinute, wasAdjusting):
            phase = .idle
            if wasAdjusting {
                return Update(pausesPlayback: true)
            }
            let finalPoint = location ?? current
            let deltaX = finalPoint.x - start.x
            if abs(deltaX) > Self.dragSlop {
                let finalSpeed = Self.speedUpdate(
                    from: baseWordsPerMinute,
                    deltaX: deltaX,
                    velocityX: velocityX
                )
                return Update(pausesPlayback: true, wordsPerMinute: finalSpeed)
            }
            return Update(pausesPlayback: true)

        case let .scrubbing(_, current, _):
            phase = .idle
            let extraDelta = orientation == .horizontal
                ? predictedLocation.x - current.x
                : predictedLocation.y - current.y
            let clampedDelta = min(
                max(extraDelta, -Self.maxMomentumDistance),
                Self.maxMomentumDistance
            )
            let stepPoints = Self.pointsPerWord(for: orientation)
            let coastBy = Int((-clampedDelta / stepPoints).rounded())
            return Update(coastBy: coastBy)
        }
    }

    mutating func cancel() -> Update {
        guard phase != .idle else {
            return Update()
        }
        phase = .idle
        return Update(cancelsHoldTimer: true, pausesPlayback: true)
    }

    static func clampSpeed(_ wordsPerMinute: Int) -> Int {
        min(max(wordsPerMinute, speedRange.lowerBound), speedRange.upperBound)
    }

    static func adjustedSpeed(
        from baseWordsPerMinute: Int,
        deltaX: CGFloat,
        velocityX: CGFloat = 0
    ) -> Int {
        let sign: CGFloat = deltaX >= 0 ? 1 : -1
        let magnitude = abs(deltaX)
        let linearSteps = magnitude / pointsPerFiveWPM
        let acceleratedSteps = (magnitude * magnitude) / (pointsPerFiveWPM * 75)
        let velocityBoost = min(abs(velocityX) / 280, 1.8) * (magnitude > 0 ? 6 : 0)
        let signedVelocity = velocityX >= 0 ? velocityBoost : -velocityBoost
        let rawSteps = sign * (linearSteps + acceleratedSteps) + signedVelocity
        let roundedSteps = Int(rawSteps.rounded())
        return clampSpeed(baseWordsPerMinute + roundedSteps * speedStep)
    }

    private static func speedUpdate(
        from baseWordsPerMinute: Int,
        deltaX: CGFloat,
        velocityX: CGFloat
    ) -> Int {
        let effectiveDeltaX = deltaX > 0
            ? max(deltaX - dragSlop, 0)
            : min(deltaX + dragSlop, 0)
        return adjustedSpeed(
            from: baseWordsPerMinute,
            deltaX: effectiveDeltaX,
            velocityX: velocityX
        )
    }

    static func scrubIndex(
        anchor: Int,
        delta: CGFloat,
        itemCount: Int,
        orientation: SpeedOrientation = .horizontal
    ) -> Int {
        guard itemCount > 0 else {
            return 0
        }
        let stepPoints = pointsPerWord(for: orientation)
        let wordOffset = Int((-delta / stepPoints).rounded())
        return min(max(anchor + wordOffset, 0), itemCount - 1)
    }

    static func scrubIndex(
        anchor: Int,
        deltaX: CGFloat,
        tokenCount: Int
    ) -> Int {
        scrubIndex(
            anchor: anchor,
            delta: deltaX,
            itemCount: tokenCount,
            orientation: .horizontal
        )
    }

    static func scrubPosition(
        anchor: Int,
        delta: CGFloat,
        itemCount: Int,
        orientation: SpeedOrientation = .horizontal
    ) -> Double {
        guard itemCount > 0 else {
            return 0
        }
        let stepPoints = pointsPerWord(for: orientation)
        let rawPosition = CGFloat(anchor) + (-delta / stepPoints)
        let damped = SpeedBubblePhysics.rubberBand(
            value: rawPosition,
            minBound: 0,
            maxBound: CGFloat(itemCount - 1),
            coefficient: 0.30,
            limit: 0.75
        )
        return Double(damped)
    }
}
