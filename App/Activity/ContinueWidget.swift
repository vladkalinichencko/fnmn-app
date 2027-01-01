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


