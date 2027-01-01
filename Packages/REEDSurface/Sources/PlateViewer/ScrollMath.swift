import CoreGraphics

public func scrollViewBottomOverscroll(
    contentOffsetY: CGFloat,
    contentHeight: CGFloat,
    boundsHeight: CGFloat,
    topInset: CGFloat,
    bottomInset: CGFloat
) -> CGFloat {
    let minOffsetY = -topInset
    let maxOffsetY = max(contentHeight + bottomInset - boundsHeight, minOffsetY)
    return max(contentOffsetY - maxOffsetY, 0)
}
