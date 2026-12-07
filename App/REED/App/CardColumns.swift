import SwiftUI

struct CardColumns<Item: Identifiable, Content: View>: View {
    let items: [Item]
    var idealWidth: CGFloat
    var spacing: CGFloat = Tokens.gap
    var height: (Item, CGFloat) -> Double = { _, _ in
        1
    }
    var limit: ((Int) -> Int)? = nil
    var separates = false
    @ViewBuilder let content: (Item) -> Content

    @State private var width: CGFloat = 0

    var body: some View {
        let columnCount = Self.columns(
            forWidth: width,
            idealWidth: idealWidth,
            spacing: spacing
        )
        let maxItemCount: Int = if let limit {
            limit(columnCount)
        } else {
            items.count
        }
        let visibleItems = Array(items.prefix(maxItemCount))
        let columnWidth = max((width - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount), 1)
        let columns = Self.split(
            visibleItems,
            into: columnCount,
            columnWidth: columnWidth,
            height: height
        )

        HStack(alignment: .top, spacing: spacing) {
            ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                LazyVStack(spacing: spacing) {
                    ForEach(Array(column.enumerated()), id: \.element.id) { index, item in
                        if separates, index > 0 {
                            Divider()
                        }
                        content(item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
        .opacity(width > 0 ? 1 : 0)
    }

    static func columns(forWidth width: CGFloat, idealWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0 else {
            return 1
        }
        return max(1, Int((width + spacing) / (idealWidth + spacing)))
    }

    static func split(
        _ items: [Item],
        into count: Int,
        columnWidth: CGFloat,
        height: (Item, CGFloat) -> Double
    ) -> [[Item]] {
        var columns = Array(repeating: [Item](), count: max(count, 1))
        var columnHeights = Array(repeating: 0.0, count: columns.count)

        for item in items {
            let shortestColumnIndex = columnHeights.indices.min {
                columnHeights[$0] < columnHeights[$1]
            } ?? 0
            columns[shortestColumnIndex].append(item)
            columnHeights[shortestColumnIndex] += height(item, columnWidth)
        }

        return columns
    }
}
