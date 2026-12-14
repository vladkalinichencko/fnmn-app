import SwiftUI

public struct REEDWidgetSectionHeader: View {
    public let title: String

    public init(title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(REEDTypography.widgetHeader)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct REEDWidgetEmptyState: View {
    public let title: String
    public let systemImage: String

    public init(title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.sm) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
