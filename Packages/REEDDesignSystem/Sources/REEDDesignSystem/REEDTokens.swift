import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum REEDColor {
    public static let accent = Color.primary
    public static let destructive = Color.red
    public static var onAccent: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? .black : .white
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
            }
        )
        #else
        Color.white
        #endif
    }
    public static let metaText = Color.primary.opacity(0.72)
    public static let subtleCardFill = Color.primary.opacity(0.03)
    public static let hoverFill = Color.primary.opacity(0.06)
    public static let expandedFill = Color.primary.opacity(0.05)
    public static let imagePlaceholder = Color.secondary.opacity(0.1)
    public static let readOpacity = 0.6
    public static let narrationDimmedOpacity = 0.42
    public static let ribbonActiveOpacity = 1.0
    public static let ribbonNeighborOpacity = 0.25
    public static let ribbonMinOpacity = 0.10
    public static let ribbonFalloffStep = 0.04
    public static let lineGlowDarkOpacity = 0.6
    public static let lineGlowLightOpacity = 0.9
    public static var wellFill: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 0.06, alpha: 1)
                    : UIColor(white: 0.915, alpha: 1)
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: 0.06, alpha: 1)
                    : NSColor(white: 0.915, alpha: 1)
            }
        )
        #else
        Color.primary.opacity(0.05)
        #endif
    }

    public static var wellShadow: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.black.withAlphaComponent(0.55)
                    : UIColor.black.withAlphaComponent(0.16)
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor.black.withAlphaComponent(0.55)
                    : NSColor.black.withAlphaComponent(0.16)
            }
        )
        #else
        Color.black.opacity(0.16)
        #endif
    }

    public static let lightCardVignetteAlpha: CGFloat = 0.24
    public static let darkCardVignetteAlpha: CGFloat = 0.18

    public static var cardVignette: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: darkCardWhite, alpha: darkCardVignetteAlpha)
                    : UIColor(white: lightCardWhite, alpha: lightCardVignetteAlpha)
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: darkCardWhite, alpha: darkCardVignetteAlpha)
                    : NSColor(white: lightCardWhite, alpha: lightCardVignetteAlpha)
            }
        )
        #else
        plateTint.opacity(lightCardVignetteAlpha)
        #endif
    }

    public static let lightCanvasWhite: CGFloat = 0.945
    public static let lightCardWhite: CGFloat = 1.0
    public static let darkCanvasWhite: CGFloat = 0.04
    public static let darkCardWhite: CGFloat = 0.135
    public static let stackDepthSteps: CGFloat = 3

    public static var canvas: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: darkCanvasWhite, alpha: 1)
                    : UIColor(white: lightCanvasWhite, alpha: 1)
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                    ? NSColor(white: darkCanvasWhite, alpha: 1)
                    : NSColor(white: lightCanvasWhite, alpha: 1)
            }
        )
        #else
        .clear
        #endif
    }

    public static var plateTint: Color {
        stackCardTint(depth: 0)
    }

    public static func stackCardTint(depth: Int) -> Color {
        let fraction = min(max(CGFloat(depth), 0) / stackDepthSteps, 1)
        #if canImport(UIKit)
        return Color(
            uiColor: UIColor { traits in
                let isDark = traits.userInterfaceStyle == .dark
                let cardWhite = isDark ? darkCardWhite : lightCardWhite
                let canvasWhite = isDark ? darkCanvasWhite : lightCanvasWhite
                let white = cardWhite + (canvasWhite - cardWhite) * fraction
                return UIColor(white: white, alpha: 1)
            }
        )
        #elseif canImport(AppKit)
        return Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let cardWhite = isDark ? darkCardWhite : lightCardWhite
                let canvasWhite = isDark ? darkCanvasWhite : lightCanvasWhite
                let white = cardWhite + (canvasWhite - cardWhite) * fraction
                return NSColor(white: white, alpha: 1)
            }
        )
        #else
        return Color.secondary.opacity(0.12)
        #endif
    }
}

public enum REEDSpacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let gap: CGFloat = 14
    public static let gutter: CGFloat = 16
    public static let section: CGFloat = 28
}

public enum REEDRadius {
    public static let control: CGFloat = 10
    public static let row: CGFloat = 10
    public static let floatingBar: CGFloat = 24
    public static let toast: CGFloat = REEDMetrics.touchTarget / 2
    public static let plate: CGFloat = 28
    public static let tile: CGFloat = 38

    public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(outer - inset, 0)
    }

    public static func scaledTile(forWidth width: CGFloat) -> CGFloat {
        tile * (max(width, 0) / REEDMetrics.cardIdealWidth)
    }

    public static var caption: CGFloat {
        concentric(tile, inset: REEDMetrics.captionInset)
    }

    public static var code: CGFloat {
        concentric(plate, inset: REEDMetrics.cardPadding)
    }

    public static var serverCard: CGFloat {
        concentric(plate, inset: REEDSpacing.gutter)
    }

    public static var qr: CGFloat {
        concentric(serverCard, inset: REEDSpacing.xs)
    }
}

public enum REEDTypography {
    public static let sectionTitle = Font.title.bold()
    public static let groupTitle = Font.title3.weight(.bold)
    public static let cardTitle = Font.title3.weight(.black)
    public static let rowTitle = Font.headline
    public static let meta = Font.subheadline.weight(.semibold)
    public static let widgetHeader = Font.caption2.weight(.medium)
    public static let widgetMeta = Font.caption2.weight(.medium)
    public static let widgetTitle = Font.headline.weight(.bold)
    public static let widgetTitleCompact = Font.subheadline.weight(.semibold)
    public static let timestamp = Font.footnote.monospacedDigit()
}

public enum REEDMetrics {
    public static let cardIdealWidth: CGFloat = 170
    public static let cardAspect: CGFloat = 0.74
    public static let cardPadding: CGFloat = 16
    public static let captionInset: CGFloat = 8
    public static let listRowSpacing: CGFloat = 6
    public static let cardShadowOpacity: Double = 0
    public static let cardShadowRadius: CGFloat = 0
    public static let embedHeight: CGFloat = 180
    public static let listMaxWidth: CGFloat = 760
    public static let gridMaxWidth: CGFloat = 1280
    public static let readingFraction: CGFloat = 0.6
    public static let minReadingWidth: CGFloat = 560
    public static let readingAnchorFraction: CGFloat = 0.25
    public static let readingAnchor = UnitPoint(x: 0.5, y: readingAnchorFraction)
    public static let progressInset: CGFloat = 8
    public static let progressThickness: CGFloat = 3
    public static let progressRowMaxWidth: CGFloat = 140
    public static let popoverWidth: CGFloat = 320
    public static let jobsMaxHeight: CGFloat = 240
    public static let iconColumnWidth: CGFloat = 20
    public static let headerButtonSize: CGFloat = 28
    public static let qrSize: CGFloat = 96
    public static let touchTarget: CGFloat = 44
    public static let widgetSpacing: CGFloat = 4
    public static let widgetGap: CGFloat = 8
    public static let widgetHeaderHeight: CGFloat = 16
    public static let pagePushGap: CGFloat = 56
    public static let nextArticleRevealDistance: CGFloat = 260
    public static let tabBarClearance: CGFloat = 64

    public static var progressClearance: CGFloat {
        progressInset + progressThickness + 5
    }

    public static func readingWidth(in width: CGFloat) -> CGFloat {
        min(width, max(width * readingFraction, minReadingWidth))
    }

    public static func cardWidth(in slotWidth: CGFloat) -> CGFloat {
        max(slotWidth, 0)
    }

    public static func captionWidth(in slotWidth: CGFloat) -> CGFloat {
        cardWidth(in: slotWidth)
    }
}

public enum REEDMotion {
    public static let snappy = Animation.snappy(duration: 0.2)
    public static let smooth = Animation.smooth(duration: 0.25)
    public static let contentsToggle = Animation.spring(duration: 0.34, bounce: 0.08)
    public static let contentsReveal = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 1.0)
    public static let pagePush = Animation.easeInOut(duration: 1.0)
    public static let pagePushDuration: TimeInterval = 1.0
    public static let markReadConfirmHold: TimeInterval = 0.14
}

public extension View {
    func reedCanvasBackground(_ color: Color = REEDColor.canvas) -> some View {
        background {
            color.ignoresSafeArea()
        }
    }
}
