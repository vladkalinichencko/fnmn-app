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

    private var featured: Bool {
        plan.featured && !items.isEmpty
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
        let count = max(items.count, 1)
        let approximateRowHeight = max((size.height - WidgetLayout.headerHeight - WidgetLayout.gap * CGFloat(count)) / CGFloat(count + (featured ? 1 : 0)), 0)
        return max(min(approximateRowHeight * REEDMetrics.cardAspect, size.width * 0.24), 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WidgetLayout.gap) {
            WidgetSectionHeader(title: sectionTitle(othersStart: othersStart))
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = featured && index == 0
                    ItemCell(
                        item: items[index],
                        prominent: isFeatured || plan.rows == 1,
                        reserveCoverSlot: !isFeatured && reservesCompactCoverSlot,
                        fixedCoverWidth: isFeatured ? nil : compactCoverWidth
                    )
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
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
        (size.width - WidgetLayout.gap) / 2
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
        HStack(alignment: .top, spacing: WidgetLayout.gap) {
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
        let reservesSlot = reservesCoverSlot(in: range, skipFeatured: skipFeatured)
        let compactCoverWidth = max(min(columnWidth * 0.24, 48), 0)

        return VStack(alignment: .leading, spacing: WidgetLayout.gap) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                switch cell {
                case .header(let title):
                    WidgetSectionHeader(title: title)
                        .padding(.top, title == sectionTitle(othersStart: othersStart) ? 0 : REEDSpacing.xs)
                case .item(let index):
                    let isFeatured = index == 0
                    ItemCell(
                        item: items[index],
                        prominent: isFeatured,
                        reserveCoverSlot: !isFeatured && reservesSlot,
                        fixedCoverWidth: isFeatured ? nil : compactCoverWidth
                    )
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: columnWidth, height: size.height, alignment: .topLeading)
    }
}

private struct ItemCell: View {
    let item: WidgetItem
    var prominent: Bool = false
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
        VStack(alignment: .leading, spacing: REEDSpacing.xs) {
            Text(item.source ?? item.kind.capitalized)
                .font(REEDTypography.widgetMeta)
                .foregroundStyle(REEDColor.metaText)
                .lineLimit(1)
            Text(item.title)
                .font(titleFont)
                .foregroundStyle(.primary)
                .lineLimit(titleLineLimit)
                .multilineTextAlignment(.leading)
            ProgressLine(progress: item.progress)
                .frame(maxWidth: REEDMetrics.progressRowMaxWidth, alignment: .leading)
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


