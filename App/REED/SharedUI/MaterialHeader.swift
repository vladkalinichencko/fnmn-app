import REEDCore
import REEDDesignSystem
import SwiftUI

struct MaterialHeader: View {
    let title: String
    let source: SourceRef?
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.readerTextScale) private var textScale
    @AppStorage(ReaderAppearance.fontKey) private var readerFont = ReaderFont.system

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            if let source {
                Button(source.name) {
                    navigation.open(.source(source.id))
                }
                .font(REEDTypography.meta)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }

            Text(title)
                .font(readerFont.font(.largeTitle, scale: textScale).bold())
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") {
                        ClipboardAdapter.copy(title)
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
