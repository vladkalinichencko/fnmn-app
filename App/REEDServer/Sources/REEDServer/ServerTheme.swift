import REEDCore
import SwiftUI

enum ServerTheme {
    enum Spacing {
        static let xs: CGFloat = REEDDesign.Spacing.xs
        static let sm: CGFloat = REEDDesign.Spacing.sm
        static let md: CGFloat = REEDDesign.Spacing.md
        static let lg: CGFloat = REEDDesign.Spacing.gutter
    }

    enum Metrics {
        static let popoverWidth: CGFloat = 320
        static let jobsMaxHeight: CGFloat = 240
        static let iconColumnWidth: CGFloat = 18
        static let qrSize: CGFloat = 96
    }

    static let accent = REEDDesign.accent
}
