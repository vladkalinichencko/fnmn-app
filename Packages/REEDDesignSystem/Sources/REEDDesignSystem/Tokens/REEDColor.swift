import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public enum REEDColor {
    public static let accent = Color.red
    public static let metaText = Color.primary.opacity(0.72)
    public static let subtleCardFill = Color.primary.opacity(0.045)
    public static let hoverFill = Color.primary.opacity(0.06)
    public static let expandedFill = Color.primary.opacity(0.05)
    public static let readOpacity = 0.6

    public static var canvas: Color {
        #if canImport(UIKit)
        Color(
            uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(white: 0.05, alpha: 1)
                    : UIColor(white: 0.985, alpha: 1)
            }
        )
        #elseif canImport(AppKit)
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return isDark
                    ? NSColor(white: 0.05, alpha: 1)
                    : NSColor(white: 0.985, alpha: 1)
            }
        )
        #else
        Color.clear
        #endif
    }

    public static var plateTint: Color {
        #if canImport(UIKit)
        Color(uiColor: .secondarySystemGroupedBackground)
        #elseif canImport(AppKit)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color.secondary.opacity(0.12)
        #endif
    }
}
