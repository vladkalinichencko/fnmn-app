import SwiftUI

public struct REEDSegmentedProgressLine: View {
    public let segments: [(weight: Double, fill: Double)]
    public var color: Color
    public var spacing: CGFloat

    public init(
        segments: [(weight: Double, fill: Double)],
        color: Color = REEDColor.accent,
        spacing: CGFloat = 3
    ) {
        self.segments = segments
        self.color = color
        self.spacing = spacing
    }

    public var body: some View {
        let normalized = segments.map { segment in
            (
                weight: max(segment.weight, 0.001),
                fill: min(max(segment.fill, 0), 1)
            )
        }
        SegmentedProgressLayout(
            segments: normalized,
            spacing: spacing,
            thickness: REEDMetrics.progressThickness
        ) {
            ForEach(normalized.indices, id: \.self) { index in
                Capsule()
                    .fill(.quaternary)
                if normalized[index].fill > 0 {
                    Capsule()
                        .fill(color)
                }
            }
        }
        .frame(height: REEDMetrics.progressThickness)
    }
}

private struct SegmentedProgressLayout: Layout {
    let segments: [(weight: Double, fill: Double)]
    let spacing: CGFloat
    let thickness: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? thickness)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !segments.isEmpty else {
            return
        }
        let totalSpacing = spacing * CGFloat(max(segments.count - 1, 0))
        let availableWidth = max(bounds.width - totalSpacing, 0)
        let totalWeight = segments.reduce(0) { $0 + $1.weight }
        var cursorX = bounds.minX
        var viewIndex = 0
        for segment in segments {
            guard viewIndex < subviews.count else {
                break
            }
            let ratio = totalWeight > 0 ? CGFloat(segment.weight / totalWeight) : 0
            let trackWidth = availableWidth * ratio
            subviews[viewIndex].place(
                at: CGPoint(x: cursorX, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: trackWidth, height: bounds.height)
            )
            viewIndex += 1
            if segment.fill > 0, viewIndex < subviews.count {
                let fillWidth = max(trackWidth * CGFloat(segment.fill), min(thickness, trackWidth))
                subviews[viewIndex].place(
                    at: CGPoint(x: cursorX, y: bounds.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: fillWidth, height: bounds.height)
                )
                viewIndex += 1
            }
            cursorX += trackWidth + spacing
        }
    }
}

public struct REEDProgressLine: View {
    public let progress: Double?
    public var color: Color

    public static let inset: CGFloat = REEDMetrics.progressInset
    public static let thickness: CGFloat = REEDMetrics.progressThickness
    public static let rowMaxWidth: CGFloat = REEDMetrics.progressRowMaxWidth

    public static var clearance: CGFloat {
        REEDMetrics.progressClearance
    }

    public init(progress: Double?, color: Color = REEDColor.accent) {
        self.progress = progress
        self.color = color
    }

    public var body: some View {
        let clampedProgress = min(max(progress ?? 0, 0), 1)
        ProgressFillLayout(progress: clampedProgress, minWidth: REEDMetrics.progressThickness) {
            Capsule()
                .fill(.quaternary)
            if clampedProgress > 0 {
                Capsule()
                    .fill(color)
            }
        }
        .frame(height: REEDMetrics.progressThickness)
    }
}

private struct ProgressFillLayout: Layout {
    let progress: Double
    let minWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? minWidth)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let background = subviews.first else {
            return
        }
        background.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(bounds.size)
        )
        guard subviews.count > 1 else {
            return
        }
        let fillWidth = min(max(bounds.width * progress, minWidth), bounds.width)
        subviews[1].place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: fillWidth, height: bounds.height)
        )
    }
}

public extension View {
    func reedProgressLine(
        _ progress: Double?,
        cornerRadius: CGFloat,
        color: Color = REEDColor.accent,
        showsEmpty: Bool = false
    ) -> some View {
        overlay(alignment: .bottom) {
            if showsEmpty || (progress ?? 0) > 0 {
                REEDProgressLine(progress: progress, color: color)
                    .padding(.horizontal, cornerRadius)
                    .padding(.bottom, REEDMetrics.progressInset)
                    .allowsHitTesting(false)
            }
        }
    }
}

public struct REEDProgressRing: View {
    public let fraction: Double?
    public var lineWidth: CGFloat

    public init(fraction: Double?, lineWidth: CGFloat = 3) {
        self.fraction = fraction
        self.lineWidth = lineWidth
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(.secondary.opacity(0.3), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction ?? 0, 0), 1))
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
    }
}
