import CoreGraphics

public enum REEDMetrics {
    public static let cardAspect: CGFloat = 0.74
    public static let cardPadding: CGFloat = 16
    public static let captionInset: CGFloat = 8
    public static let listRowSpacing: CGFloat = 6
    public static let cardShadowOpacity: Double = 0.04
    public static let cardShadowRadius: CGFloat = 1.5
    public static let embedHeight: CGFloat = 180

    public static let readingFraction: CGFloat = 0.6
    public static let minReadingWidth: CGFloat = 560

    public static let progressInset: CGFloat = 8
    public static let progressThickness: CGFloat = 3
    public static let progressRowMaxWidth: CGFloat = 140

    public static var progressClearance: CGFloat {
        progressInset + progressThickness + 5
    }

    public static let popoverWidth: CGFloat = 320
    public static let jobsMaxHeight: CGFloat = 240
    public static let iconColumnWidth: CGFloat = 20
    public static let headerButtonSize: CGFloat = 28
    public static let qrSize: CGFloat = 96
    public static let touchTarget: CGFloat = 44

    public static let widgetSpacing: CGFloat = 4
    public static let widgetGap: CGFloat = 8
    public static let widgetHeaderHeight: CGFloat = 16

    public static func readingWidth(in width: CGFloat) -> CGFloat {
        min(width, max(width * readingFraction, minReadingWidth))
    }
}
