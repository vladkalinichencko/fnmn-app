import REEDDesignSystem
import SwiftUI
import WidgetKit

enum ContinueCell {
    case item(Int)
    case header(String)
}

func continueSectionTitle(othersStart: Int?) -> String {
    othersStart == 0 ? "Other" : "Continue"
}

func continueCells(items: [WidgetItem], othersStart: Int?, in range: Range<Int>) -> [ContinueCell] {
    var cells: [ContinueCell] = []
    for index in range where index < items.count {
        if let othersStart, othersStart > 0, index == othersStart {
            cells.append(.header("Other"))
        }
        cells.append(.item(index))
    }
    return cells
}

struct ContinueColumn: View {
    let items: [WidgetItem]
    let othersStart: Int?
    let plan: WidgetLayout.ContinuePlan
    let size: CGSize

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var cells: [ContinueCell] {
        continueCells(items: items, othersStart: othersStart, in: 0 ..< items.count)
    }

    private var headerCount: Int {
        cells.count - items.count + 1
    }

    private var featured: Bool {
        plan.featured && !items.isEmpty
    }

    private var rowUnits: Int {
        items.count - (featured ? 1 : 0)
    }

    private var unit: CGFloat {
        guard featured, rowUnits > 0 else {
            return 0
        }
        let chrome = CGFloat(headerCount) * (WidgetLayout.headerHeight + REEDSpacing.md)
        return max((size.height - chrome - REEDSpacing.md * CGFloat(rowUnits + 1)) / CGFloat(rowUnits + 2), 0)
    }

    private var featuredHeight: CGFloat {
        guard featured else {
            return 0
        }
        if rowUnits == 0 {
            let chrome = CGFloat(headerCount) * (WidgetLayout.headerHeight + REEDSpacing.md)
            return max(size.height - chrome, 0)
        }
        return max(unit * 2 + REEDSpacing.md, 0)
    }

    private var reservesCompactCoverSlot: Bool {
        guard renderingMode == .fullColor else {
            return false
        }
        let startIndex = featured ? 1 : 0
        guard startIndex < items.count else {
            return false
        }
        return items[startIndex...].contains { item in
            WidgetStore.cover(named: item.cover) != nil
        }
    }

    private var compactCoverWidth: CGFloat {
        let baseHeight = featured
            ? unit
            : max((size.height - WidgetLayout.headerHeight - REEDSpacing.md * CGFloat(max(items.count, 1))) / CGFloat(max(items.count, 1)), 0)
        return max(min(baseHeight * REEDMetrics.cardAspect, size.width * 0.24), 0)
    }

    private var featuredCoverWidth: CGFloat {
        max(min(featuredHeight * REEDMetrics.cardAspect, size.width * 0.34), 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.md) {
            WidgetSectionHeader(title: continueSectionTitle(othersStart: othersStart))
            ForEach(cells.indices, id: \.self) { cellIndex in
                switch cells[cellIndex] {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = featured && index == 0
                    let itemCell = WidgetItemCell(
                        item: items[index],
                        prominent: isFeatured || plan.rows == 1,
                        showsExcerpt: isFeatured,
                        reserveCoverSlot: !isFeatured && reservesCompactCoverSlot,
                        fixedCoverWidth: isFeatured ? featuredCoverWidth : compactCoverWidth
                    )
                    if isFeatured {
                        itemCell
                            .frame(width: size.width, height: featuredHeight, alignment: .topLeading)
                    } else if featured {
                        itemCell
                            .frame(width: size.width, height: unit, alignment: .topLeading)
                    } else {
                        itemCell
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

struct ContinueColumns: View {
    let items: [WidgetItem]
    let othersStart: Int?
    let size: CGSize

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var columnWidth: CGFloat {
        (size.width - REEDSpacing.md) / 2
    }

    private func reservesCoverSlot(in range: Range<Int>, skipFeatured: Bool) -> Bool {
        guard renderingMode == .fullColor else {
            return false
        }
        let lower = skipFeatured ? range.lowerBound + 1 : range.lowerBound
        guard lower < range.upperBound, lower < items.count else {
            return false
        }
        return items[lower ..< min(range.upperBound, items.count)].contains { item in
            WidgetStore.cover(named: item.cover) != nil
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: REEDSpacing.md) {
            column(range: 0 ..< 3, title: continueSectionTitle(othersStart: othersStart), skipFeatured: true)
            column(range: 3 ..< 7, skipFeatured: false)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func column(range: Range<Int>, title: String? = nil, skipFeatured: Bool) -> some View {
        var cells = continueCells(items: items, othersStart: othersStart, in: range)
        if let title {
            cells.insert(.header(title), at: 0)
        }
        var headers = 0
        var units = 0
        var hasFeatured = false
        for cell in cells {
            switch cell {
            case .header:
                headers += 1
            case .item(let index):
                units += index == 0 ? 2 : 1
                hasFeatured = hasFeatured || index == 0
            }
        }
        let chrome = CGFloat(headers) * WidgetLayout.headerHeight
            + REEDSpacing.md * CGFloat(max(cells.count - 1, 0))
            + (hasFeatured ? REEDSpacing.md : 0)
        let unit = max((size.height - chrome) / CGFloat(max(units, 1)), 0)
        let featuredHeight = max(unit * 2 + REEDSpacing.md, 0)
        let reservesSlot = reservesCoverSlot(in: range, skipFeatured: skipFeatured)
        let compactCoverWidth = max(min(unit * REEDMetrics.cardAspect, columnWidth * 0.24), 0)
        let featuredCoverWidth = max(min(featuredHeight * REEDMetrics.cardAspect, columnWidth * 0.34), 0)

        return VStack(alignment: .leading, spacing: REEDSpacing.md) {
            ForEach(cells.indices, id: \.self) { cellIndex in
                switch cells[cellIndex] {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, title == continueSectionTitle(othersStart: othersStart) ? 0 : REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = index == 0
                    let itemCell = WidgetItemCell(
                        item: items[index],
                        prominent: isFeatured,
                        showsExcerpt: isFeatured,
                        reserveCoverSlot: !isFeatured && reservesSlot,
                        fixedCoverWidth: isFeatured ? featuredCoverWidth : compactCoverWidth
                    )
                    if isFeatured {
                        itemCell
                            .frame(width: columnWidth, height: featuredHeight, alignment: .topLeading)
                    } else {
                        itemCell
                            .frame(width: columnWidth, height: unit, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(width: columnWidth, height: size.height, alignment: .topLeading)
    }
}

struct WidgetItemCell: View {
    let item: WidgetItem
    var prominent: Bool = false
    var showsExcerpt: Bool = false
    var reserveCoverSlot: Bool = false
    var fixedCoverWidth: CGFloat?

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var hasCover: Bool {
        renderingMode == .fullColor && WidgetStore.cover(named: item.cover) != nil
    }

    private var titleFont: Font {
        prominent ? REEDTypography.widgetTitle : REEDTypography.widgetTitleCompact
    }

    private var titleLineLimit: Int {
        prominent ? 4 : 2
    }

    var body: some View {
        Link(destination: item.deepLink) {
            face
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var face: some View {
        if hasCover || reserveCoverSlot {
            let width = fixedCoverWidth ?? 72
            REEDRow(
                alignment: .top,
                spacing: WidgetLayout.gap,
                horizontalPadding: 0,
                verticalPadding: 0
            ) {
                if hasCover {
                    WidgetCover(name: item.cover, width: width)
                } else {
                    Color.clear
                        .frame(width: width, height: 1)
                }
            } content: {
                label
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            label
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xxs) {
            Text(item.source ?? item.kind.capitalized)
                .font(REEDTypography.widgetMeta)
                .foregroundStyle(REEDColor.metaText)
                .lineLimit(1)
            Text(item.title)
                .font(titleFont)
                .foregroundStyle(.primary)
                .lineLimit(titleLineLimit)
                .multilineTextAlignment(.leading)
            if showsExcerpt, let excerpt = item.excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(REEDTypography.widgetMeta)
                    .foregroundStyle(REEDColor.metaText)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            ProgressLine(progress: item.progress)
                .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
                .padding(.top, REEDSpacing.xs)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .widgetAccentable()
    }
}

struct WidgetCover: View {
    let name: String?
    let width: CGFloat

    var body: some View {
        if let url = WidgetStore.cover(named: name) {
            REEDCardThumbnail(width: width) {
                if let image = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
        }
    }
}
