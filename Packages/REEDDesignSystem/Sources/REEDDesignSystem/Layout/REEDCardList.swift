import SwiftUI

public struct REEDCardList<Item: Identifiable, Content: View>: View {
    public let items: [Item]
    public var spacing: CGFloat
    private let content: (Item) -> Content

    public init(
        items: [Item],
        spacing: CGFloat = REEDMetrics.listRowSpacing,
        @ViewBuilder content: @escaping (Item) -> Content
    ) {
        self.items = items
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            LazyVStack(spacing: spacing) {
                ForEach(items) { rowItem in
                    content(rowItem)
                }
            }
        }
    }
}
