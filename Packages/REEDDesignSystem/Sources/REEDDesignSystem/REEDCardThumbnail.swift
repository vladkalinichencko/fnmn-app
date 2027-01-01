import SwiftUI

public struct REEDCollectionCaption: View {
    public let title: String
    public let count: Int
    public var aspectRatio: CGFloat

    public init(
        title: String,
        count: Int,
        aspectRatio: CGFloat = REEDMetrics.cardAspect
    ) {
        self.title = title
        self.count = count
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        CollectionCaptionWidthLayout {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                Text(count, format: .number)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(REEDColor.metaText)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(title)
                    .font(REEDTypography.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .reedCaptionPill()
        }
    }
}

private struct CollectionCaptionWidthLayout: Layout {
    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let pill = subviews.first else {
            return
        }
        let pillWidth = REEDMetrics.captionWidth(in: bounds.width)
        let measured = pill.sizeThatFits(ProposedViewSize(width: pillWidth, height: bounds.height))
        pill.place(
            at: CGPoint(x: bounds.midX - pillWidth / 2, y: bounds.maxY - measured.height),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: pillWidth, height: measured.height)
        )
    }
}

public struct REEDCardThumbnail<Content: View>: View {
    public let width: CGFloat
    public var aspectRatio: CGFloat
    private let content: Content

    public init(
        width: CGFloat,
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let cardSize = REEDCollectionStack<EmptyView>.cardSize(
            forWidth: width,
            aspectRatio: aspectRatio
        )
        let tileShape = RoundedRectangle(
            cornerRadius: REEDRadius.scaledTile(forWidth: width),
            style: .continuous
        )

        content
            .frame(width: cardSize.width, height: cardSize.height)
            .reedCardShell(in: tileShape)
    }
}

public struct REEDTileCard<Content: View>: View {
    public var progress: Double?
    public var progressColor: Color
    public var aspectRatio: CGFloat?
    private let content: Content

    public init(
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        aspectRatio: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.progress = progress
        self.progressColor = progressColor
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)
        let card = content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(REEDMetrics.cardPadding)
            .padding(.bottom, (progress ?? 0) > 0 ? REEDMetrics.progressClearance - REEDMetrics.cardPadding : 0)
            .reedProgressLine(progress, cornerRadius: REEDRadius.tile, color: progressColor)
            .reedCardShell(in: shape)

        if let aspectRatio {
            SingleCardInSlotLayout(aspectRatio: aspectRatio) {
                card
            }
        } else {
            card
        }
    }
}
