import SwiftUI

public struct REEDIconRowLabel: View {
    public let title: String
    public let systemImage: String

    public init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: REEDSpacing.sm) {
            Image(systemName: systemImage)
                .font(.body)
                .frame(width: REEDMetrics.iconColumnWidth, alignment: .center)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
        }
    }
}
