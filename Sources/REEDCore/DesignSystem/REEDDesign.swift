#if canImport(SwiftUI)
import SwiftUI

public enum REEDDesign {
    public static let accent = Color.red
    public static let metaText = Color.primary.opacity(0.72)

    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 12
        public static let gutter: CGFloat = 16
        public static let gap: CGFloat = 14
        public static let section: CGFloat = 28
    }

    public enum Radius {
        public static let control: CGFloat = 10
        public static let plate: CGFloat = 28
        public static let tile: CGFloat = 38

        public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
            max(outer - inset, 0)
        }
    }

    public enum Card {
        public static let aspect: CGFloat = 0.74
        public static let padding: CGFloat = 16
        public static let captionInset: CGFloat = 8
        public static let listRowSpacing: CGFloat = 6
        public static let shadowOpacity: Double = 0.04
        public static let shadowRadius: CGFloat = 1.5

        public static var captionRadius: CGFloat {
            Radius.concentric(Radius.tile, inset: captionInset)
        }
    }
}
#endif
