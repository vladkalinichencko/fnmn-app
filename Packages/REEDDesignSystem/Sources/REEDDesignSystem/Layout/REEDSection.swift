import SwiftUI

public struct REEDSection<Content: View, Accessory: View>: View {
    public let title: String
    private let onTitleTap: (() -> Void)?
    private let accessory: Accessory
    private let content: Content

    public init(
        _ title: String,
        onTitleTap: (() -> Void)? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.onTitleTap = onTitleTap
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.gap) {
            HStack(alignment: .firstTextBaseline) {
                if let onTitleTap {
                    Button(action: onTitleTap) {
                        HStack(spacing: REEDSpacing.xs) {
                            Text(title)
                                .font(REEDTypography.sectionTitle)
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.forward")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(REEDColor.metaText)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title)
                        .font(REEDTypography.sectionTitle)
                }
                Spacer(minLength: REEDSpacing.xs)
                accessory
            }
            content
        }
    }
}

public extension REEDSection where Accessory == EmptyView {
    init(
        _ title: String,
        onTitleTap: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title,
            onTitleTap: onTitleTap,
            accessory: {
                EmptyView()
            },
            content: content
        )
    }
}
