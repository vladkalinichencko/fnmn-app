import REEDDesignSystem
import SwiftUI

enum ItemLayout: String, CaseIterable {
    case grid
    case list

    static let storageKey = "libraryLayout"

    var title: String {
        switch self {
        case .grid:
            "Grid"
        case .list:
            "List"
        }
    }

    var pageWidth: REEDPageWidth {
        switch self {
        case .grid:
            .grid
        case .list:
            .list
        }
    }
}

struct LayoutPicker: View {
    enum Presentation {
        case inline
        case segmented
    }

    @Binding var selection: ItemLayout
    var presentation: Presentation = .inline

    var body: some View {
        switch presentation {
        case .inline:
            picker
                .pickerStyle(.inline)
                .labelsHidden()
        case .segmented:
            picker
                .pickerStyle(.segmented)
        }
    }

    private var picker: some View {
        Picker("Layout", selection: $selection) {
            ForEach(ItemLayout.allCases, id: \.self) { layoutOption in
                Text(layoutOption.title).tag(layoutOption)
            }
        }
    }
}

enum ListThumbMetrics {
    static let width: CGFloat = 40
    static let size = REEDCollectionStack<EmptyView>.cardSize(forWidth: width)
    static let height: CGFloat = size.height
    static let cornerRadius: CGFloat = REEDRadius.scaledTile(forWidth: width)
}

struct CardList<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        REEDCardList(items: items, content: content)
            .frame(maxWidth: REEDMetrics.listMaxWidth, alignment: .leading)
    }
}
