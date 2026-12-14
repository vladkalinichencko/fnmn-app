import SwiftUI

public extension View {
    @ViewBuilder
    func reedSystemButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, iOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
                    .tint(REEDColor.accent)
            } else {
                buttonStyle(.glass)
            }
        } else {
            if prominent {
                buttonStyle(.borderedProminent)
                    .tint(REEDColor.accent)
            } else {
                buttonStyle(.bordered)
            }
        }
    }
}
