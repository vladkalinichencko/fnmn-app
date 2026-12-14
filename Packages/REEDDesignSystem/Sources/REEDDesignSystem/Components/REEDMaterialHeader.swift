import SwiftUI

public struct REEDMaterialHeader: View {
    public let title: String
    public var sourceName: String?
    public var titleFont: Font
    public var onSourceTap: (() -> Void)?

    public init(
        title: String,
        sourceName: String? = nil,
        titleFont: Font = .largeTitle.bold(),
        onSourceTap: (() -> Void)? = nil
    ) {
        self.title = title
        self.sourceName = sourceName
        self.titleFont = titleFont
        self.onSourceTap = onSourceTap
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if let sourceName {
                if let onSourceTap {
                    Button(sourceName, action: onSourceTap)
                        .font(REEDTypography.meta)
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                } else {
                    Text(sourceName)
                        .font(REEDTypography.meta)
                        .foregroundStyle(.secondary)
                }
            }

            Text(title)
                .font(titleFont)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
