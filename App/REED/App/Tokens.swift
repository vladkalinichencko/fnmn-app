import REEDDesignSystem
import SwiftUI

typealias CardColumns = REEDCardColumns
typealias DisclosureChevron = REEDDisclosureChevron
typealias GraySpinner = REEDGraySpinner
typealias Loading = REEDLoadingView

enum Tokens {
    static let accent = REEDColor.accent
    static let gutter: CGFloat = REEDSpacing.gutter
    static let gap: CGFloat = REEDSpacing.gap
    static let sectionGap: CGFloat = REEDSpacing.section
    static let tileRadius: CGFloat = REEDRadius.tile
    static let tilePadding: CGFloat = REEDMetrics.cardPadding
    static let tileAspect: CGFloat = REEDMetrics.cardAspect
    static let plateRadius: CGFloat = REEDRadius.plate
    static let embedHeight: CGFloat = REEDMetrics.embedHeight
    static let readOpacity = REEDColor.readOpacity
    static let canvas = REEDColor.canvas
    static let plateTint = REEDColor.plateTint
    static let metaText = REEDColor.metaText
    static let cardShadowOpacity: Double = REEDMetrics.cardShadowOpacity
    static let cardShadowRadius: CGFloat = REEDMetrics.cardShadowRadius
    static let listRowSpacing: CGFloat = REEDMetrics.listRowSpacing
    static let sectionTitle = REEDTypography.sectionTitle
    static let readingFraction: CGFloat = REEDMetrics.readingFraction
    static let minReading: CGFloat = REEDMetrics.minReadingWidth
    static let captionInset: CGFloat = REEDMetrics.captionInset
    static let captionRadius: CGFloat = REEDRadius.caption
    static let codeRadius: CGFloat = REEDRadius.code

    static func readingWidth(in width: CGFloat) -> CGFloat {
        REEDMetrics.readingWidth(in: width)
    }

    static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        REEDRadius.concentric(outer, inset: inset)
    }
}

extension View {
    func plate(cornerRadius: CGFloat) -> some View {
        reedPlate(cornerRadius: cornerRadius)
    }

    func plate(in shape: some Shape) -> some View {
        reedPlate(in: shape)
    }
}
