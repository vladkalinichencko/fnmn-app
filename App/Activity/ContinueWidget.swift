import REEDDesignSystem
import SwiftUI
import WidgetKit

struct ContinueEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct ContinueProvider: TimelineProvider {
    func placeholder(in context: Context) -> ContinueEntry {
        ContinueEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (ContinueEntry) -> Void) {
        completion(ContinueEntry(date: .now, snapshot: WidgetStore.read() ?? .placeholder))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ContinueEntry>) -> Void) {
        let entry = ContinueEntry(date: .now, snapshot: WidgetStore.read() ?? WidgetSnapshot())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(21_600))))
    }
}

struct ContinueWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "REEDContinue", provider: ContinueProvider()) { entry in
            ContinueEntryView(entry: entry)
        }
        .configurationDisplayName("Continue")
        .description("Where reading stopped, and what waits next.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge, .systemExtraLargePortrait])
    }
}

struct ContinueEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ContinueEntry

    private func stream(count: Int) -> (items: [WidgetItem], othersStart: Int?) {
        let snapshot = entry.snapshot
        let items = Array(snapshot.items.prefix(count))
        var known = Set(items.map(\.id))
        var others: [WidgetItem] = []
        if items.isEmpty, let spare = snapshot.spare(at: entry.date) {
            others.append(spare)
            known.insert(spare.id)
        }
        let remaining = count - items.count - others.count
        if remaining > 0 {
            for spare in snapshot.spares(from: entry.date, count: remaining) where known.insert(spare.id).inserted {
                others.append(spare)
            }
        }
        return (items + others, others.isEmpty ? nil : items.count)
    }

    var body: some View {
        GeometryReader { geometry in
            let plan = WidgetLayout.continuePlan(for: family)
            let stream = stream(count: plan.itemCount)
            ContinueContent(items: stream.items, othersStart: stream.othersStart, plan: plan, size: geometry.size)
        }
        .containerBackground(.background, for: .widget)
        .tint(REEDColor.accent)
    }
}

private struct ContinueContent: View {
    let items: [WidgetItem]
    let othersStart: Int?
    let plan: WidgetLayout.ContinuePlan
    let size: CGSize

    var body: some View {
        Group {
            if items.isEmpty {
                REEDWidgetEmptyState(title: "Everything read", systemImage: "checkmark.circle")
                    .widgetAccentable()
                    .widgetURL(URL(string: "reed://continue"))
            } else if plan.columns > 1 {
                ContinueColumns(items: items, othersStart: othersStart, size: size)
            } else {
                ContinueColumn(items: items, othersStart: othersStart, plan: plan, size: size)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private enum ContinueCell {
    case item(Int)
    case header(String)
}

private func sectionTitle(othersStart: Int?) -> String {
    othersStart == 0 ? "Other" : "Continue"
}

private func continueCells(items: [WidgetItem], othersStart: Int?, in range: Range<Int>) -> [ContinueCell] {
    var cells: [ContinueCell] = []
    for index in range where index < items.count {
        if let othersStart, othersStart > 0, index == othersStart {
            cells.append(.header("Other"))
        }
        cells.append(.item(index))
    }
    return cells
}

private struct ContinueColumn: View {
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
            WidgetSectionHeader(title: sectionTitle(othersStart: othersStart))
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = featured && index == 0
                    let itemCell = ItemCell(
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

private struct ContinueColumns: View {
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
            column(range: 0 ..< 3, title: sectionTitle(othersStart: othersStart), skipFeatured: true)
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
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, title == sectionTitle(othersStart: othersStart) ? 0 : REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = index == 0
                    let itemCell = ItemCell(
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

private struct ItemCell: View {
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

private struct WidgetCover: View {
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


