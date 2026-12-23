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
        let chrome = CGFloat(headerCount) * (WidgetLayout.headerHeight + WidgetLayout.gap)
        return max((size.height - chrome - WidgetLayout.gap * CGFloat(rowUnits + 1)) / CGFloat(rowUnits + 2), 0)
    }

    private var featuredHeight: CGFloat {
        guard featured else {
            return 0
        }
        if rowUnits == 0 {
            return max(size.height - CGFloat(headerCount) * (WidgetLayout.headerHeight + WidgetLayout.gap), 0)
        }
        return max(unit * 2 + WidgetLayout.gap, 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WidgetLayout.gap) {
            WidgetSectionHeader(title: sectionTitle(othersStart: othersStart))
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                case .item(let index):
                    let cell = ItemCell(
                        item: items[index],
                        prominent: (featured && index == 0) || plan.rows == 1,
                        adaptive: plan.rows != 1
                    )
                    if featured && index == 0 {
                        cell.frame(width: size.width, height: featuredHeight)
                    } else if featured {
                        cell.frame(height: unit)
                    } else {
                        cell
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

    private var columnWidth: CGFloat {
        (size.width - WidgetLayout.gap) / 2
    }

    var body: some View {
        HStack(alignment: .top, spacing: WidgetLayout.gap) {
            column(range: 0 ..< 3, title: sectionTitle(othersStart: othersStart))
            column(range: 3 ..< 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    private func column(range: Range<Int>, title: String? = nil) -> some View {
        var cells = continueCells(items: items, othersStart: othersStart, in: range)
        if let title {
            cells.insert(.header(title), at: 0)
        }
        var headers = 0
        var units = 0
        var featured = false
        for cell in cells {
            switch cell {
            case .header:
                headers += 1
            case .item(let index):
                units += index == 0 ? 2 : 1
                featured = featured || index == 0
            }
        }
        let chrome = CGFloat(headers) * WidgetLayout.headerHeight
            + WidgetLayout.gap * CGFloat(max(cells.count - 1, 0))
            + (featured ? WidgetLayout.gap : 0)
        let unit = max((size.height - chrome) / CGFloat(max(units, 1)), 0)
        return VStack(alignment: .leading, spacing: WidgetLayout.gap) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                case .item(let index):
                    let cell = ItemCell(item: items[index], prominent: index == 0)
                    if index == 0 {
                        cell.frame(width: columnWidth, height: max(unit * 2 + WidgetLayout.gap, 0))
                    } else {
                        cell.frame(height: unit)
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
    var adaptive: Bool = true

    @Environment(\.widgetRenderingMode) private var renderingMode

    private var showsCover: Bool {
        renderingMode == .fullColor && WidgetStore.cover(named: item.cover) != nil
    }

    private var titleFont: Font {
        prominent ? REEDTypography.widgetTitle : REEDTypography.widgetTitleCompact
    }

    var body: some View {
        Link(destination: item.deepLink) { face }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var face: some View {
        GeometryReader { geometry in
            let coverWidth = max(min(geometry.size.height * REEDMetrics.cardAspect, geometry.size.width * 0.34), 0)
            Group {
                if showsCover {
                    REEDRow(
                        alignment: .top,
                        spacing: WidgetLayout.gap,
                        horizontalPadding: 0,
                        verticalPadding: 0
                    ) {
                        WidgetCover(name: item.cover, width: coverWidth)
                    } content: {
                        label
                    }
                } else {
                    label
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var label: some View {
        Group {
            if adaptive {
                ViewThatFits(in: .vertical) {
                    content(lines: 4)
                    content(lines: 3)
                    content(lines: 2)
                    content(lines: 1)
                }
            } else {
                VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                    Text(item.title)
                        .font(titleFont)
                        .foregroundStyle(.primary)
                        .lineLimit(prominent ? 4 : 2)
                        .multilineTextAlignment(.leading)
                    meta
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetAccentable()
    }

    private func content(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            Text(item.title)
                .font(titleFont)
                .foregroundStyle(.primary)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
            meta
        }
    }

    private var meta: some View {
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            Text(item.source ?? item.kind.capitalized)
                .font(REEDTypography.widgetMeta)
                .foregroundStyle(REEDColor.metaText)
                .lineLimit(1)
            if item.progress > 0 {
                ProgressLine(progress: item.progress)
                    .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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


