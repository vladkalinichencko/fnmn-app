import SwiftUI

public struct REEDTile<Backdrop: View, Caption: View>: View {
    public var aspectRatio: CGFloat
    public var progress: Double?
    public var progressColor: Color
    public var showsEmptyProgress: Bool
    public var showsFade: Bool
    private let backdrop: Backdrop
    private let caption: Caption

    public init(
        aspectRatio: CGFloat = REEDMetrics.cardAspect,
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        showsEmptyProgress: Bool = false,
        showsFade: Bool = true,
        @ViewBuilder backdrop: () -> Backdrop,
        @ViewBuilder caption: () -> Caption
    ) {
        self.aspectRatio = aspectRatio
        self.progress = progress
        self.progressColor = progressColor
        self.showsEmptyProgress = showsEmptyProgress
        self.showsFade = showsFade
        self.backdrop = backdrop()
        self.caption = caption()
    }

    public var body: some View {
        let tileShape = RoundedRectangle(cornerRadius: REEDRadius.tile, style: .continuous)

        SingleCardInSlotLayout(aspectRatio: aspectRatio) {
            Color.clear
                .overlay {
                    backdrop
                }
                .overlay {
                    if showsFade {
                        LinearGradient(
                            stops: REEDTileGradient.fade,
                            startPoint: UnitPoint(x: 0.5, y: 0.35),
                            endPoint: .bottom
                        )
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    caption
                        .reedCaptionPill(
                            progress: progress,
                            progressColor: progressColor,
                            showsEmptyProgress: showsEmptyProgress
                        )
                }
                .reedCardShell(in: tileShape)
        }
    }
}

public struct REEDMatchWell<Content: View>: View {
    public var cornerRadius: CGFloat
    public var aspectRatio: CGFloat?
    private let content: Content

    public init(
        cornerRadius: CGFloat = REEDRadius.tile,
        aspectRatio: CGFloat? = REEDMetrics.cardAspect,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.aspectRatio = aspectRatio
        self.content = content()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let card = content
            .padding(REEDMetrics.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                shape.fill(
                    REEDColor.wellFill.shadow(
                        .inner(color: REEDColor.wellShadow, radius: 4, x: 0, y: 1.5)
                    )
                )
            }
            .clipShape(shape)
            .contentShape(shape)

        if let aspectRatio {
            SingleCardInSlotLayout(aspectRatio: aspectRatio) {
                card
            }
        } else {
            card
        }
    }
}

public extension View {
    func reedCaptionPill(
        progress: Double? = nil,
        progressColor: Color = REEDColor.accent,
        showsEmptyProgress: Bool = false
    ) -> some View {
        let bottomCaptionPadding = (showsEmptyProgress || (progress ?? 0) > 0)
            ? REEDMetrics.progressClearance - (REEDMetrics.cardPadding - 2)
            : 0

        return padding(REEDMetrics.cardPadding - 2)
            .padding(.bottom, bottomCaptionPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: REEDRadius.caption))
            .reedProgressLine(
                progress,
                cornerRadius: REEDRadius.caption,
                color: progressColor,
                showsEmpty: showsEmptyProgress
            )
            .padding(REEDMetrics.captionInset)
    }
}

extension View {
    func reedCardShell(in shape: RoundedRectangle) -> some View {
        background(shape.fill(REEDColor.plateTint))
            .clipShape(shape)
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .contentShape(shape)
    }
}

struct SingleCardInSlotLayout: Layout {
    let aspectRatio: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let slotWidth = REEDMetrics.cardWidth(in: proposal.width ?? REEDMetrics.cardIdealWidth)
        return REEDCollectionStack<EmptyView>.cardSize(forWidth: slotWidth, aspectRatio: aspectRatio)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let cardProposal = ProposedViewSize(bounds.size)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: cardProposal)
        }
    }
}

enum REEDTileGradient {
    static let fade: [Gradient.Stop] = (0 ... 12).map { stepIndex in
        let normalizedStep = Double(stepIndex) / 12
        let smoothOpacity = normalizedStep * normalizedStep * (3 - 2 * normalizedStep)
        return Gradient.Stop(color: REEDColor.plateTint.opacity(smoothOpacity), location: normalizedStep)
    }
}
