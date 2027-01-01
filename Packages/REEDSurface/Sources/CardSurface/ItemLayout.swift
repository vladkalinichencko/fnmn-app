import REEDDesignSystem
import SwiftUI

public enum ItemLayout: String, CaseIterable, Sendable {
    case grid
    case list

    public static let storageKey = "libraryLayout"

    public var title: String {
        switch self {
        case .grid:
            "Grid"
        case .list:
            "List"
        }
    }

    public var pageWidth: REEDPageWidth {
        switch self {
        case .grid:
            .grid
        case .list:
            .list
        }
    }
}

public struct LayoutPicker: View {
    public enum Presentation {
        case inline
        case segmented
    }

    @Binding public var selection: ItemLayout
    public var presentation: Presentation

    public init(selection: Binding<ItemLayout>, presentation: Presentation = .inline) {
        _selection = selection
        self.presentation = presentation
    }

    public var body: some View {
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

public enum ListThumbMetrics {
    public static let width: CGFloat = 40
    public static let size = REEDCollectionStack<EmptyView>.cardSize(forWidth: width)
    public static let height: CGFloat = size.height
    public static let cornerRadius: CGFloat = REEDRadius.scaledTile(forWidth: width)
}

public struct CardList<Item: Identifiable, Content: View>: View {
    public let items: [Item]
    @ViewBuilder public let content: (Item) -> Content

    public init(items: [Item], @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.content = content
    }

    public var body: some View {
        REEDCardList(items: items, content: content)
            .frame(maxWidth: REEDMetrics.listMaxWidth, alignment: .leading)
    }
}
