import CoreGraphics

public enum REEDRadius {
    public static let control: CGFloat = 10
    public static let row: CGFloat = 10
    public static let cover: CGFloat = 10
    public static let floatingBar: CGFloat = 24
    public static let plate: CGFloat = 28
    public static let tile: CGFloat = 38

    public static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(outer - inset, 0)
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
