import SwiftUI

public extension View {
    func reedSubtleCard(cornerRadius: CGFloat = REEDRadius.serverCard) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(REEDColor.subtleCardFill)
        }
    }

    func reedHoverRow(cornerRadius: CGFloat = REEDRadius.row) -> some View {
        modifier(REEDHoverRowModifier(cornerRadius: cornerRadius))
    }
}

private struct REEDHoverRowModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(isHovered ? REEDColor.hoverFill : Color.clear)
            }
            .onHover { hovering in
                isHovered = hovering
            }
    }
}
