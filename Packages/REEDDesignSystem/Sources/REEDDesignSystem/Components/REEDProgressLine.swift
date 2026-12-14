import SwiftUI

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
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)
                if let progress, progress > 0 {
                    Capsule()
                        .fill(color)
                        .frame(
                            width: max(
                                geometry.size.width * min(max(progress, 0), 1),
                                REEDMetrics.progressThickness
                            )
                        )
                }
            }
        }
        .frame(height: REEDMetrics.progressThickness)
    }
}

public extension View {
    func reedProgressLine(
        _ progress: Double?,
        cornerRadius: CGFloat,
        color: Color = REEDColor.accent
    ) -> some View {
        overlay(alignment: .bottom) {
            if let progress, progress > 0 {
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
