import REEDCore
import REEDDesignSystem
import SwiftUI

private struct SpeedGapAfterKey: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

struct SpeedRibbonView: View, @preconcurrency Animatable {
    let rows: [SpeedRow]
    let orientation: SpeedOrientation
    var position: Double
    let font: Font
    let itemSpacing: CGFloat
    let maxWordWidth: CGFloat

    var animatableData: Double {
        get {
            position
        }
        set {
            position = newValue
        }
    }

    private var windowRadius: Int {
        orientation == .horizontal ? 9 : 12
    }

    var body: some View {
        let centerIndex = min(max(Int(position.rounded()), 0), max(rows.count - 1, 0))
        let lowerBound = max(0, centerIndex - windowRadius)
        let upperBound = min(rows.count, centerIndex + windowRadius + 1)

        SpeedRibbonLayout(
            orientation: orientation,
            position: position,
            windowStart: lowerBound,
            itemSpacing: itemSpacing,
            maxWordWidth: maxWordWidth
        ) {
            ForEach(lowerBound..<upperBound, id: \.self) { index in
                let row = rows[index]
                let distance = abs(Double(index) - position)
                let extraGap: CGFloat = orientation == .vertical && row.pause == .paragraph
                    ? itemSpacing * 0.9
                    : 0
                RibbonWord(
                    text: row.text,
                    font: font,
                    distance: distance
                )
                .layoutValue(key: SpeedGapAfterKey.self, value: extraGap)
            }
        }
    }
}

private struct RibbonWord: View {
    let text: String
    let font: Font
    let distance: Double

    var body: some View {
        let emphasis = max(0, 1 - distance)
        let inkOpacity = if emphasis > 0 {
            REEDColor.ribbonNeighborOpacity
                + (REEDColor.ribbonActiveOpacity - REEDColor.ribbonNeighborOpacity) * emphasis
        } else {
            max(
                REEDColor.ribbonMinOpacity,
                REEDColor.ribbonNeighborOpacity - (distance - 1) * REEDColor.ribbonFalloffStep
            )
        }

        wordText(emphasis: emphasis)
            .font(font.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.35)
            .opacity(inkOpacity)
    }

    private func wordText(emphasis: Double) -> Text {
        guard emphasis > 0.35 else {
            return Text(text)
                .foregroundStyle(.primary)
        }
        let characters = Array(text)
        let pivot = SpeedText.pivot(of: text)
        let prefix = String(characters.prefix(pivot))
        let pivotCharacter = characters.indices.contains(pivot) ? String(characters[pivot]) : ""
        let suffix = characters.indices.contains(pivot) ? String(characters.dropFirst(pivot + 1)) : ""
        let prefixText = Text(prefix).foregroundStyle(.primary)
        let pivotText = Text(pivotCharacter)
            .fontWeight(.bold)
            .foregroundStyle(emphasis > 0.55 ? REEDColor.accent : .primary)
        let suffixText = Text(suffix).foregroundStyle(.primary)
        return prefixText + pivotText + suffixText
    }
}

private struct SpeedRibbonLayout: Layout {
    let orientation: SpeedOrientation
    let position: Double
    let windowStart: Int
    let itemSpacing: CGFloat
    let maxWordWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(
            width: proposal.width ?? maxWordWidth,
            height: proposal.height ?? 160
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else {
            return
        }
        let naturalSizes = subviews.map { subview in
            subview.sizeThatFits(.unspecified)
        }
        let fittedSizes = zip(subviews, naturalSizes).map { subview, size in
            if size.width > maxWordWidth {
                return subview.sizeThatFits(ProposedViewSize(width: maxWordWidth, height: nil))
            }
            return size
        }
        var centers = Array(repeating: CGFloat(0), count: subviews.count)
        for index in 1..<subviews.count {
            let previousExtent = primaryExtent(fittedSizes[index - 1])
            let currentExtent = primaryExtent(fittedSizes[index])
            let gap = itemSpacing + subviews[index - 1][SpeedGapAfterKey.self]
            centers[index] = centers[index - 1] + previousExtent / 2 + gap + currentExtent / 2
        }

        let localPosition = position - Double(windowStart)
        let focusCenter = interpolatedCenter(
            at: localPosition,
            centers: centers,
            averageStep: averageStep(for: fittedSizes)
        )

        for index in subviews.indices {
            let axisOffset = centers[index] - focusCenter
            let size = fittedSizes[index]
            switch orientation {
            case .horizontal:
                subviews[index].place(
                    at: CGPoint(x: bounds.midX + axisOffset, y: bounds.midY),
                    anchor: .center,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
            case .vertical:
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + REEDSpacing.gutter, y: bounds.midY + axisOffset),
                    anchor: .leading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
            }
        }
    }

    private func primaryExtent(_ size: CGSize) -> CGFloat {
        switch orientation {
        case .horizontal:
            return size.width
        case .vertical:
            return size.height
        }
    }

    private func averageStep(for sizes: [CGSize]) -> CGFloat {
        guard !sizes.isEmpty else {
            return 48
        }
        let total = sizes.reduce(CGFloat(0)) { $0 + primaryExtent($1) }
        return (total / CGFloat(sizes.count)) + itemSpacing
    }

    private func interpolatedCenter(
        at localPosition: Double,
        centers: [CGFloat],
        averageStep: CGFloat
    ) -> CGFloat {
        let lastIndex = centers.count - 1
        if localPosition <= 0 {
            return centers[0] + CGFloat(localPosition) * averageStep
        }
        if localPosition >= Double(lastIndex) {
            return centers[lastIndex] + CGFloat(localPosition - Double(lastIndex)) * averageStep
        }
        let lowerIndex = Int(floor(localPosition))
        let upperIndex = min(lowerIndex + 1, lastIndex)
        let fraction = CGFloat(localPosition - Double(lowerIndex))
        return centers[lowerIndex] + (centers[upperIndex] - centers[lowerIndex]) * fraction
    }
}
