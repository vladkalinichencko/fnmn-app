import SwiftUI

public enum REEDPageWidth: Equatable, Sendable {
    case grid
    case list

    public func leadingInset(for containerWidth: CGFloat) -> CGFloat {
        let maxWidth = self == .list ? REEDMetrics.listMaxWidth : REEDMetrics.gridMaxWidth
        guard containerWidth > maxWidth else {
            return REEDSpacing.gutter
        }
        return max((containerWidth - maxWidth) / 2, REEDSpacing.gutter)
    }

    public func trailingInset(for containerWidth: CGFloat) -> CGFloat {
        switch self {
        case .list:
            REEDSpacing.gutter
        case .grid:
            leadingInset(for: containerWidth)
        }
    }
}

public extension View {
    func reedPageColumn(_ mode: REEDPageWidth) -> some View {
        REEDPageColumnLayout(mode: mode) {
            self
        }
    }
}

private struct REEDPageColumnLayout: Layout {
    let mode: REEDPageWidth

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let child = subviews.first else {
            return .zero
        }
        let proposedWidth = proposal.width ?? 0
        let leading = mode.leadingInset(for: proposedWidth)
        let trailing = mode.trailingInset(for: proposedWidth)
        let innerWidth = max(proposedWidth - leading - trailing, 0)
        let childSize = child.sizeThatFits(
            ProposedViewSize(width: innerWidth, height: proposal.height)
        )
        return CGSize(
            width: proposedWidth > 0 ? proposedWidth : childSize.width + leading + trailing,
            height: childSize.height
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let child = subviews.first else {
            return
        }
        let leading = mode.leadingInset(for: bounds.width)
        let trailing = mode.trailingInset(for: bounds.width)
        let innerWidth = max(bounds.width - leading - trailing, 0)
        child.place(
            at: CGPoint(x: bounds.minX + leading, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: innerWidth, height: bounds.height)
        )
    }
}

public struct REEDCardColumns<Item: Identifiable, Content: View>: View {
    public let items: [Item]
    public var idealWidth: CGFloat
    public var spacing: CGFloat
    public var rowSpacing: CGFloat?
    public var height: ((Item, CGFloat) -> Double)?
    public var limit: ((Int) -> Int)?
    public var separates: Bool
    private let content: (Item) -> Content

    @State private var width: CGFloat = 0

    public init(
        items: [Item],
        idealWidth: CGFloat,
        spacing: CGFloat = REEDSpacing.gap,
        rowSpacing: CGFloat? = nil,
        height: ((Item, CGFloat) -> Double)? = nil,
        limit: ((Int) -> Int)? = nil,
        separates: Bool = false,
        @ViewBuilder content: @escaping (Item) -> Content
    ) {
        self.items = items
        self.idealWidth = idealWidth
        self.spacing = spacing
        self.rowSpacing = rowSpacing
        self.height = height
        self.limit = limit
        self.separates = separates
        self.content = content
    }

    public var body: some View {
        gridContent
            .animation(REEDMotion.snappy, value: items.map(\.id))
    }

    @ViewBuilder
    private var gridContent: some View {
        if let height {
            masonryColumns(height: height)
        } else if separates || limit != nil {
            masonryColumns { _, _ in
                1
            }
        } else {
            GlassEffectContainer(spacing: 0) {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: idealWidth), spacing: spacing, alignment: .top)],
                    alignment: .leading,
                    spacing: rowSpacing ?? spacing
                ) {
                    ForEach(items) { item in
                        cardItem(item)
                    }
                }
            }
        }
    }

    private func cardItem(_ item: Item) -> some View {
        content(item)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
    }

    private func masonryColumns(height: (Item, CGFloat) -> Double) -> some View {
        let columnCount = Self.columns(forWidth: width, idealWidth: idealWidth, spacing: spacing)
        let maxItemCount: Int = if let limit {
            limit(columnCount)
        } else {
            items.count
        }
        let visibleItems = Array(items.prefix(maxItemCount))
        let columnWidth = max((width - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount), 1)
        let columns = Self.split(visibleItems, into: columnCount, columnWidth: columnWidth, height: height)

        return HStack(alignment: .top, spacing: spacing) {
            ForEach(columns.indices, id: \.self) { columnIndex in
                masonryColumn(columns[columnIndex])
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

    private func masonryColumn(_ column: [Item]) -> some View {
        LazyVStack(spacing: rowSpacing ?? spacing) {
            ForEach(column.indices, id: \.self) { index in
                if separates, index > 0 {
                    Divider()
                }
                cardItem(column[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    public nonisolated static func columns(forWidth width: CGFloat, idealWidth: CGFloat, spacing: CGFloat) -> Int {
        guard width > 0 else {
            return 1
        }
        return max(1, Int((width + spacing) / (idealWidth + spacing)))
    }

    public nonisolated static func itemWidth(forWidth width: CGFloat, idealWidth: CGFloat, spacing: CGFloat) -> CGFloat {
        guard width > 0 else {
            return idealWidth
        }
        let count = columns(forWidth: width, idealWidth: idealWidth, spacing: spacing)
        return max((width - spacing * CGFloat(count - 1)) / CGFloat(count), 0)
    }

    public nonisolated static func split(
        _ items: [Item],
        into count: Int,
        columnWidth: CGFloat,
        height: (Item, CGFloat) -> Double
    ) -> [[Item]] {
        var columns = Array(repeating: [Item](), count: max(count, 1))
        var columnHeights = Array(repeating: 0.0, count: columns.count)

        for item in items {
            let shortest = columnHeights.indices.min {
                columnHeights[$0] < columnHeights[$1]
            } ?? 0
            columns[shortest].append(item)
            columnHeights[shortest] += height(item, columnWidth)
        }

        return columns
    }
}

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
        if !items.isEmpty {
            LazyVStack(spacing: spacing) {
                ForEach(items) { rowItem in
                    content(rowItem)
                }
            }
        }
    }
}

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
