import REEDCore
import SwiftUI

enum ItemLayout: String, CaseIterable {
    case grid, list

    var title: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
        }
    }
}

struct LayoutPicker: View {
    @Binding var selection: ItemLayout

    var body: some View {
        Picker("Layout", selection: $selection) {
            ForEach(ItemLayout.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
    }
}

struct CardList<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 {
                        Divider()
                    }
                    content(item)
                }
            }
            .plate(cornerRadius: Tokens.plateRadius)
        }
    }
}

struct ItemList: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false

    var body: some View {
        CardList(items: items) { item in
            ItemRow(item: item, album: album, query: query, dimmed: dimmed)
        }
    }
}

struct ItemRow: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @Environment(\.itemSelection) private var selection

    private var progress: Double? {
        library.progress.readings[item.id]?.progress
    }

    private var job: ImportJob? {
        imports.job(of: item.id)
    }

    var body: some View {
        let job = job
        Button(action: tap) {
            HStack(alignment: .top, spacing: 12) {
                thumb
                VStack(alignment: .leading, spacing: 4) {
                    itemText(item.title, matching: query)
                        .font(.headline)
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(2)
                    meta(job)
                    if let job {
                        JobStatus(phase: job.phase)
                    }
                    if let excerpt = item.excerpt {
                        itemText(excerpt, matching: query)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if let shown = job?.fraction ?? progress, shown > 0 {
                        ProgressLine(progress: shown, color: job == nil ? Tokens.accent : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(.rect)
            .overlay(alignment: .topTrailing) { SelectionMark(itemID: item.id) }
        }
        .buttonStyle(.plain)
        .zoomSource(of: item.id)
        .draggable(item.id)
        .contextMenu { ItemActions(items: [item], album: album) }
    }

    private var thumb: some View {
        Group {
            if let cover = item.cover {
                CoverImage(cover: cover, cornerRadius: WidgetLayout.coverRadius, side: 48)
                    .saturation(dimmed ? 0.4 : 1)
                    .opacity(dimmed ? 0.78 : 1)
            } else {
                RoundedRectangle(cornerRadius: WidgetLayout.coverRadius, style: .continuous)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: item.kind.badge ?? "doc.text")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: 48, height: 48)
    }

    private func meta(_ job: ImportJob?) -> some View {
        HStack(spacing: 6) {
            if let date = item.addedAt {
                Text(date.formatted(date: .numeric, time: .omitted))
            } else if let source = item.source {
                Text(source.name).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let symbol = job?.symbol ?? item.kind.badge {
                Image(systemName: symbol)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func open() {
        ItemOpener(library: library, navigation: navigation, openURL: openURL).open(item)
    }

    private func tap() {
        if let selection, selection.isSelecting {
            selection.toggle(item.id)
        } else {
            open()
        }
    }
}

struct PreparingRow: View {
    let job: ImportJob

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: job.symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .background(.quaternary, in: .rect(cornerRadius: WidgetLayout.coverRadius))
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title)
                    .font(.headline)
                    .lineLimit(2)
                JobStatus(phase: job.phase)
                if let fraction = job.fraction, fraction > 0 {
                    ProgressLine(progress: fraction, color: .secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .contextMenu { JobActions(job: job) }
    }
}

func itemText(_ text: String, matching query: String) -> Text {
    guard !query.isEmpty else {
        return Text(text)
    }
    return Text(AttributedString.highlighted(text, spans: ReadingSearch.spans(of: query, in: text)))
}
