import REEDCore
import SwiftUI

enum ItemLayout: String, CaseIterable {
    case grid
    case list

    var title: String {
        switch self {
        case .grid:
            "Grid"
        case .list:
            "List"
        }
    }
}

struct LayoutPicker: View {
    @Binding var selection: ItemLayout

    var body: some View {
        Picker("Layout", selection: $selection) {
            ForEach(ItemLayout.allCases, id: \.self) { layoutOption in
                Text(layoutOption.title).tag(layoutOption)
            }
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
            LazyVStack(spacing: Tokens.listRowSpacing) {
                ForEach(items) { rowItem in
                    content(rowItem)
                }
            }
        }
    }
}

struct ItemList: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false

    var body: some View {
        CardList(items: items) { libraryItem in
            ItemRow(item: libraryItem, album: album, query: query, dimmed: dimmed)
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
        let activeImportJob = job

        Button(action: tap) {
            HStack(alignment: .top, spacing: 12) {
                thumb
                VStack(alignment: .leading, spacing: 4) {
                    itemText(item.title, matching: query)
                        .font(.headline)
                        .foregroundStyle(dimmed ? Tokens.metaText : .primary)
                        .lineLimit(2)
                    meta(activeImportJob)
                    if let activeImportJob {
                        JobStatus(phase: activeImportJob.phase)
                    }
                    if let itemExcerpt = item.excerpt {
                        itemText(itemExcerpt, matching: query)
                            .font(.callout)
                            .foregroundStyle(Tokens.metaText)
                            .lineLimit(2)
                    }
                    if let displayedProgress = activeImportJob?.fraction ?? progress, displayedProgress > 0 {
                        ProgressLine(
                            progress: displayedProgress,
                            color: activeImportJob == nil ? Tokens.accent : .secondary
                        )
                        .frame(maxWidth: ProgressLine.rowMaxWidth, alignment: .leading)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(.rect)
            .overlay(alignment: .topTrailing) {
                SelectionMark(itemID: item.id)
            }
        }
        .buttonStyle(.plain)
        .zoomSource(of: item.id)
        .draggable(item.id)
        .contextMenu {
            ItemActions(items: [item], album: album)
        }
    }

    private var thumb: some View {
        Group {
            if let itemCover = item.cover {
                CoverImage(cover: itemCover, cornerRadius: WidgetLayout.coverRadius, side: 48) {
                    fallbackThumb
                }
                .saturation(dimmed ? 0.4 : 1)
                .opacity(dimmed ? 0.78 : 1)
            } else {
                fallbackThumb
            }
        }
        .frame(width: 48, height: 48)
    }

    private var fallbackThumb: some View {
        RoundedRectangle(cornerRadius: WidgetLayout.coverRadius, style: .continuous)
            .fill(.quaternary)
            .overlay {
                Image(systemName: item.kind.badge ?? "doc.text")
                    .font(.title3)
                    .foregroundStyle(Tokens.metaText)
            }
    }

    private func meta(_ job: ImportJob?) -> some View {
        HStack(spacing: 6) {
            if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            } else if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let badgeSymbol = job?.symbol ?? item.kind.badge {
                Image(systemName: badgeSymbol)
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Tokens.metaText)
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
    var item: LibraryItem?
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        let plan = JobActionPlan(job: job)

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: job.symbol)
                .font(.title3)
                .foregroundStyle(Tokens.metaText)
                .frame(width: 48, height: 48)
                .background(.quaternary, in: .rect(cornerRadius: WidgetLayout.coverRadius))
            VStack(alignment: .leading, spacing: 4) {
                Text(item?.title ?? job.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                JobStatus(phase: job.phase)
                if let importFraction = job.fraction, importFraction > 0 {
                    ProgressLine(progress: importFraction, color: .secondary)
                        .frame(maxWidth: ProgressLine.rowMaxWidth, alignment: .leading)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle = primaryActionTitle(for: plan) {
                Button(action: performPrimaryAction) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular.tint(Tokens.accent).interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(.rect)
        .contextMenu {
            if let item {
                Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
                    dialogs.send(.pickAlbum(itemIDs: [item.id]))
                }
                Divider()
            }
            JobActions(job: job)
        }
    }

    private func performPrimaryAction() {
        let plan = JobActionPlan(job: job)
        if plan.retryTitle != nil {
            imports.send(.retry(job.id))
        } else if let duplicateItemID = plan.duplicateItemID {
            navigation.open(.item(duplicateItemID))
            imports.send(.dismiss(job.id))
        }
    }

    private func primaryActionTitle(for plan: JobActionPlan) -> String? {
        if let retryTitle = plan.retryTitle {
            return retryTitle
        }
        if plan.duplicateItemID != nil {
            return "Open Existing"
        }
        return nil
    }
}

func itemText(_ text: String, matching query: String) -> Text {
    guard !query.isEmpty else {
        return Text(text)
    }
    let matchedSpans = ReadingSearch.spans(of: query, in: text)
    return Text(AttributedString.highlighted(text, spans: matchedSpans))
}
