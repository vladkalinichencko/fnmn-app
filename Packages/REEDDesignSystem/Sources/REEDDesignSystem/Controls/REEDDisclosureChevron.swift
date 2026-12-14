import SwiftUI

public struct REEDDisclosureChevron: View {
    public let open: Bool
    public var width: CGFloat

    public init(open: Bool, width: CGFloat = 18) {
        self.open = open
        self.width = width
    }

    public var body: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: width, height: width)
            .accessibilityHidden(true)
    }
}
