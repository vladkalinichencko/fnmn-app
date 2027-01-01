import SwiftUI

public struct REEDFanCardTransform: Equatable, Sendable {
    public let degrees: Double
    public let offset: CGSize

    public init(degrees: Double, offset: CGSize) {
        self.degrees = degrees
        self.offset = offset
    }
}

public struct REEDCollectionStack<Front: View>: View {
    public nonisolated static var fanTransforms: [REEDFanCardTransform] {
        [
            REEDFanCardTransform(degrees: -4, offset: CGSize(width: -6, height: 3)),
            REEDFanCardTransform(degrees: 0, offset: CGSize(width: 0, height: -3)),
            REEDFanCardTransform(degrees: 5, offset: CGSize(width: 6, height: -3)),
        ]
    }

    public nonisolated static var singleCardTransform: REEDFanCardTransform {
        REEDFanCardTransform(degrees: -3, offset: .zero)
    }

    public var aspectRatio: CGFloat
    public var cardWidth: CGFloat?
    public var showsBackingSheets: Bool
    private let front: Front

    public init(
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        cardWidth: CGFloat? = nil,
        showsBackingSheets: Bool = true,
        @ViewBuilder front: () -> Front
    ) {
        self.aspectRatio = aspectRatio
        self.cardWidth = cardWidth
        self.showsBackingSheets = showsBackingSheets
        self.front = front()
    }

    public var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)
        let activeTransforms = showsBackingSheets ? Self.fanTransforms : [Self.singleCardTransform]

        CollectionFanLayout(
            aspectRatio: aspectRatio,
            explicitCardWidth: cardWidth,
            transforms: activeTransforms
        ) {
            if showsBackingSheets {
                backingSheet(shape: tileShape, depth: 2)
                    .rotationEffect(.degrees(Self.fanTransforms[2].degrees))
                backingSheet(shape: tileShape, depth: 1)
                    .rotationEffect(.degrees(Self.fanTransforms[1].degrees))
            }
            front
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .reedCardShell(in: tileShape)
                .rotationEffect(.degrees(activeTransforms[0].degrees))
        }
    }

    private func backingSheet(shape: RoundedRectangle, depth: Int) -> some View {
        shape
            .fill(REEDColor.stackCardTint(depth: depth))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    public nonisolated static func cardSize(
        forWidth width: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) -> CGSize {
        let safeWidth = max(width, 0)
        let safeAspect = max(aspectRatio, 0.01)
        return CGSize(width: safeWidth, height: safeWidth / safeAspect)
    }

    public nonisolated static func boundingSize(
        for cardSize: CGSize,
        showsBackingSheets: Bool = true
    ) -> CGSize {
        let transforms = showsBackingSheets ? fanTransforms : [singleCardTransform]
        return fanMetrics(for: cardSize, transforms: transforms).size
    }

    public nonisolated static func maxCardWidth(
        fitting availableWidth: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) -> CGFloat {
        REEDFanGeometry.maxCardWidth(fitting: availableWidth, aspectRatio: aspectRatio)
    }

    fileprivate nonisolated static func fanMetrics(
        for cardSize: CGSize,
        transforms: [REEDFanCardTransform]
    ) -> (size: CGSize, centerOffset: CGSize) {
        REEDFanGeometry.metrics(for: cardSize, transforms: transforms)
    }
}

private enum REEDFanGeometry {
    struct PrecomputedTransform: Sendable {
        let offset: CGSize
        let absCos: CGFloat
        let absSin: CGFloat
    }

    nonisolated static let fanTransforms = REEDCollectionStack<EmptyView>.fanTransforms
    nonisolated static let singleTransform = REEDCollectionStack<EmptyView>.singleCardTransform

    nonisolated static let precomputedFan: [PrecomputedTransform] = fanTransforms.map { transform in
        let radians = transform.degrees * .pi / 180
        return PrecomputedTransform(
            offset: transform.offset,
            absCos: abs(cos(radians)),
            absSin: abs(sin(radians))
        )
    }

    nonisolated static let precomputedSingle: [PrecomputedTransform] = {
        let radians = singleTransform.degrees * .pi / 180
        return [
            PrecomputedTransform(
                offset: singleTransform.offset,
                absCos: abs(cos(radians)),
                absSin: abs(sin(radians))
            )
        ]
    }()

    nonisolated static func maxCardWidth(
        fitting availableWidth: CGFloat,
        aspectRatio: CGFloat
    ) -> CGFloat {
        guard availableWidth > 0 else {
            return 0
        }
        let safeAspect = max(aspectRatio, 0.01)
        var maxWidth = CGFloat.infinity
        for rightCard in precomputedFan {
            let rightSlope = (rightCard.absCos + rightCard.absSin / safeAspect) / 2
            for leftCard in precomputedFan {
                let leftSlope = (leftCard.absCos + leftCard.absSin / safeAspect) / 2
                let spanSlope = rightSlope + leftSlope
                guard spanSlope > 0 else {
                    continue
                }
                let baseSpan = rightCard.offset.width - leftCard.offset.width
                let candidateWidth = (availableWidth - baseSpan) / spanSlope
                maxWidth = min(maxWidth, candidateWidth)
            }
        }
        return max(maxWidth, 0)
    }

    nonisolated static func metrics(
        for cardSize: CGSize,
        transforms: [REEDFanCardTransform]
    ) -> (size: CGSize, centerOffset: CGSize) {
        guard !transforms.isEmpty else {
            return (.zero, .zero)
        }
        let precomputed: [PrecomputedTransform]
        if transforms == fanTransforms {
            precomputed = precomputedFan
        } else if transforms.count == 1 && transforms[0] == singleTransform {
            precomputed = precomputedSingle
        } else {
            precomputed = transforms.map { transform in
                let radians = transform.degrees * .pi / 180
                return PrecomputedTransform(
                    offset: transform.offset,
                    absCos: abs(cos(radians)),
                    absSin: abs(sin(radians))
                )
            }
        }
        var minX = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var minY = CGFloat.infinity
        var maxY = -CGFloat.infinity

        for transform in precomputed {
            let halfWidth = (cardSize.width * transform.absCos + cardSize.height * transform.absSin) / 2
            let halfHeight = (cardSize.width * transform.absSin + cardSize.height * transform.absCos) / 2
            minX = min(minX, transform.offset.width - halfWidth)
            maxX = max(maxX, transform.offset.width + halfWidth)
            minY = min(minY, transform.offset.height - halfHeight)
            maxY = max(maxY, transform.offset.height + halfHeight)
        }

        let boxSize = CGSize(width: max(maxX - minX, 0), height: max(maxY - minY, 0))
        let centerOffset = CGSize(width: -(minX + maxX) / 2, height: -(minY + maxY) / 2)
        return (boxSize, centerOffset)
    }
}

private struct CollectionFanLayout: Layout {
    let aspectRatio: CGFloat
    let explicitCardWidth: CGFloat?
    let transforms: [REEDFanCardTransform]

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let cardSize = resolvedCardSize(for: proposal.width)
        let box = REEDCollectionStack<EmptyView>.boundingSize(for: cardSize, showsBackingSheets: true)
        return CGSize(width: proposal.width ?? box.width, height: box.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let cardSize = resolvedCardSize(for: bounds.width)
        let metrics = REEDCollectionStack<EmptyView>.fanMetrics(
            for: cardSize,
            transforms: REEDCollectionStack<EmptyView>.fanTransforms
        )
        let orderedTransforms = Array(transforms.reversed())
        let cardProposal = ProposedViewSize(cardSize)

        for (index, subview) in subviews.enumerated() {
            let transform = index < orderedTransforms.count ? orderedTransforms[index] : orderedTransforms[0]
            let center = CGPoint(
                x: bounds.midX + metrics.centerOffset.width + transform.offset.width,
                y: bounds.midY + metrics.centerOffset.height + transform.offset.height
            )
            subview.place(at: center, anchor: .center, proposal: cardProposal)
        }
    }

    private func resolvedCardSize(for proposedWidth: CGFloat?) -> CGSize {
        let fittingWidth = proposedWidth.map { width in
            REEDCollectionStack<EmptyView>.maxCardWidth(fitting: width, aspectRatio: aspectRatio)
        }
        let chosenWidth: CGFloat
        if let explicitCardWidth, explicitCardWidth > 0 {
            if let fittingWidth {
                chosenWidth = min(explicitCardWidth, fittingWidth)
            } else {
                chosenWidth = explicitCardWidth
            }
        } else {
            chosenWidth = fittingWidth ?? REEDMetrics.cardIdealWidth
        }
        return REEDCollectionStack<EmptyView>.cardSize(forWidth: chosenWidth, aspectRatio: aspectRatio)
    }
}
