import SwiftUI

public extension View {
    func reedFloatingBar(cornerRadius: CGFloat = REEDRadius.floatingBar) -> some View {
        modifier(REEDFloatingBarModifier(cornerRadius: cornerRadius))
    }

    func reedFloatingCapsule() -> some View {
        modifier(REEDFloatingCapsuleModifier())
    }
}

private struct REEDFloatingBarModifier: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(macOS 26, iOS 26, *) {
            content
                .padding(.horizontal, REEDSpacing.gap)
                .padding(.vertical, REEDSpacing.md)
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDSpacing.sm)
        } else {
            content
                .padding(.horizontal, REEDSpacing.gap)
                .padding(.vertical, REEDSpacing.md)
                .background(.regularMaterial, in: .rect(cornerRadius: cornerRadius))
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDSpacing.sm)
        }
    }
}

private struct REEDFloatingCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, iOS 26, *) {
            content
                .frame(minHeight: REEDMetrics.touchTarget)
                .padding(.horizontal, REEDSpacing.gap)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDMetrics.listRowSpacing)
        } else {
            content
                .frame(minHeight: REEDMetrics.touchTarget)
                .padding(.horizontal, REEDSpacing.gap)
                .background(.regularMaterial, in: .capsule)
                .padding(.horizontal, REEDSpacing.gutter)
                .padding(.vertical, REEDMetrics.listRowSpacing)
        }
    }
}
