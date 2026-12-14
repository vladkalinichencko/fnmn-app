import SwiftUI

public struct REEDGlassGroup<Content: View>: View {
    public let spacing: CGFloat
    private let content: Content

    public init(
        spacing: CGFloat = REEDMetrics.listRowSpacing,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(macOS 26, iOS 26, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content
                }
            }
        } else {
            HStack(spacing: spacing) {
                content
            }
        }
    }
}
