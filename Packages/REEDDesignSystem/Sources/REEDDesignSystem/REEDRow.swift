import SwiftUI

public struct REEDCornerBadge: View {
    public let systemImage: String
    public var foregroundStyle: Color
    public var showsBacking: Bool

    public init(
        systemImage: String,
        foregroundStyle: Color = REEDColor.accent,
        showsBacking: Bool = true
    ) {
        self.systemImage = systemImage
        self.foregroundStyle = foregroundStyle
        self.showsBacking = showsBacking
    }

    public var body: some View {
        let icon = Image(systemName: systemImage)
            .font(.title3.weight(.semibold))
            .foregroundStyle(foregroundStyle)

        if showsBacking {
            icon
                .padding(7)
                .background(.ultraThinMaterial, in: .circle)
                .padding(6)
        } else {
            icon
        }
    }
}

public struct REEDRow<Leading: View, Content: View, Trailing: View>: View {
    public var alignment: VerticalAlignment
    public var spacing: CGFloat
    public var horizontalPadding: CGFloat
    public var verticalPadding: CGFloat
    private let leading: Leading
    private let content: Content
    private let trailing: Trailing

    public init(
        alignment: VerticalAlignment = .center,
        spacing: CGFloat = REEDSpacing.md,
        horizontalPadding: CGFloat = REEDSpacing.md,
        verticalPadding: CGFloat = REEDSpacing.sm,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.alignment = alignment
        self.spacing = spacing
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.leading = leading()
        self.content = content()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: alignment, spacing: spacing) {
            leading
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .contentShape(.rect)
    }
}

public extension REEDRow where Trailing == EmptyView {
    init(
        alignment: VerticalAlignment = .top,
        spacing: CGFloat = REEDSpacing.md,
        horizontalPadding: CGFloat = REEDSpacing.md,
        verticalPadding: CGFloat = 10,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            alignment: alignment,
            spacing: spacing,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            leading: leading,
            content: content,
            trailing: {
                EmptyView()
            }
        )
    }
}
