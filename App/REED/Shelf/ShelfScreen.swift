import REEDCore
import REEDDesignSystem
import SwiftUI

struct ShelfScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AppLifecycleCoordinator.self) private var lifecycle
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var query = ""
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        @Bindable var navigation = navigation
        RouteStack(path: $navigation.shelf) {
            shelfContent
                .searchResults(query: $query) { searchQuery in
                    SearchResults(
                        query: searchQuery,
                        include: self.shelfHit,
                        groups: self.shelfGroups
                    )
                }
                .screenSearch($query)
                .itemSelection()
                .navigationTitle("Shelf")
                .appRefresh(title: "Shelf")
        } destination: { route in
            RouteScreen(route: route)
        }
    }

    @ViewBuilder
    private var shelfContent: some View {
        let annotationGroups = library.queries.annotationGroups
        let archivedItems = library.queries.archivedItems(library.progress)
        let currentPhase = Self.phase(
            hasContent: !annotationGroups.isEmpty || !archivedItems.isEmpty,
            settling: settling,
            waiting: waiting
        )

        let rowCount = sizeClass == .compact ? 2 : 1
        let archiveColumns = REEDCardColumns<LibraryItem, EmptyView>.columns(
            forWidth: contentWidth,
            idealWidth: REEDMetrics.cardIdealWidth,
            spacing: REEDSpacing.gap
        )
        let archiveLimit = max(archiveColumns * rowCount, 1)

        switch currentPhase {
        case .content:
            ScrollView {
                VStack(alignment: .leading, spacing: REEDSpacing.section * 1.4) {
                    if !annotationGroups.isEmpty {
                        ShelfSection("Annotations", route: .annotations) {
                            VStack(alignment: .leading, spacing: REEDSpacing.section) {
                                ForEach(annotationGroups.prefix(2)) { annotationGroup in
                                    AnnotationGroupSection(group: annotationGroup) { columnCount in
                                        columnCount * rowCount
                                    }
                                }
                            }
                        }
                    }
                    if !archivedItems.isEmpty {
                        ShelfSection("Archive", route: .archive) {
                            if layout == .grid {
                                ItemGrid(items: Array(archivedItems.prefix(archiveLimit)), dimmed: true)
                            } else {
                                ItemList(items: Array(archivedItems.prefix(archiveLimit)), dimmed: true)
                            }
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { measuredWidth in
                    contentWidth = measuredWidth
                }
                .reedPageColumn(layout.pageWidth)
                .padding(.bottom, REEDSpacing.section)
            }
            .background(REEDColor.canvas)
        case .settling:
            REEDLoadingView()
        case let .waiting(pendingCount):
            ContentUnavailableView {
                Label("Waiting for iCloud", systemImage: "icloud.and.arrow.down")
            } description: {
                Text("\(pendingCount) \(pendingCount == 1 ? "file is" : "files are") still downloading from iCloud. The shelf fills in when they arrive.")
            } actions: {
                Button("Retry") {
                    lifecycle.requestSync()
                }
                .buttonStyle(.borderedProminent)
                .tint(REEDColor.accent)
                .foregroundStyle(REEDColor.onAccent)
            }
        case .empty:
            ContentUnavailableView(
                "Nothing on the shelf",
                systemImage: "bookmark",
                description: Text("Highlights, notes and archived items appear here.")
            )
        }
    }

    private var settling: Bool {
        library.syncState == .syncing || imports.jobs.contains { job in
            job.isPreparing
        }
    }

    private var waiting: Int {
        if case let .waiting(pendingCount) = library.syncState {
            return pendingCount
        }
        return 0
    }

    private func shelfHit(_ hit: SearchHit) -> Bool {
        switch hit.source {
        case .annotation:
            library.queries.annotatedIDs.contains(hit.itemID)
        case .material:
            library.queries.archivedIDs.contains(hit.itemID)
        case .text, .transcript:
            false
        }
    }

    private func shelfGroups(_ hits: [SearchHit]) -> [(title: String, hits: [SearchHit])] {
        let annotationHits = hits.filter { hit in
            hit.source == .annotation
        }
        let archivedMaterialHits = hits.filter { hit in
            hit.source == .material
        }
        return [
            (title: "Annotations", hits: annotationHits),
            (title: "Archive", hits: archivedMaterialHits)
        ]
        .filter { section in
            !section.hits.isEmpty
        }
    }

    enum Phase: Equatable {
        case content
        case settling
        case waiting(Int)
        case empty
    }

    static func phase(hasContent: Bool, settling: Bool, waiting: Int) -> Phase {
        if hasContent {
            return .content
        }
        if settling {
            return .settling
        }
        if waiting > 0 {
            return .waiting(waiting)
        }
        return .empty
    }
}

private struct ShelfSection<Content: View>: View {
    let title: String
    let route: Route
    let content: Content
    @Environment(WindowNavigation.self) private var navigation

    init(_ title: String, route: Route, @ViewBuilder content: () -> Content) {
        self.title = title
        self.route = route
        self.content = content()
    }

    var body: some View {
        REEDSection(title, onTitleTap: {
            navigation.open(route)
        }) {
            content
        }
    }
}

struct AnnotationsScreen: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let annotationGroups = debouncedQuery.isEmpty
            ? library.queries.annotationGroups
            : library.queries.annotationGroups(matching: debouncedQuery)
        ScrollView {
            VStack(alignment: .leading, spacing: REEDSpacing.section) {
                ForEach(annotationGroups) { annotationGroup in
                    AnnotationGroupSection(group: annotationGroup)
                }
            }
            .reedPageColumn(layout.pageWidth)
            .padding(.vertical, REEDSpacing.gap)
        }
        .background(REEDColor.canvas)
        .noResults(for: debouncedQuery, when: annotationGroups.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle("Annotations")
    }
}

private struct AnnotationGroupSection: View {
    let group: AnnotationGroup
    var limit: ((Int) -> Int)? = nil
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        let annotationEntries = group.annotations.map { annotation in
            AnnotationEntry(item: group.item, annotation: annotation)
        }

        VStack(alignment: .leading, spacing: REEDSpacing.gap) {
            Button {
                navigation.open(.item(group.item.id))
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: REEDSpacing.sm) {
                    Text(group.item.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(group.annotations.count, format: .number)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(REEDColor.metaText)
                        .monospacedDigit()
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)

            REEDCardColumns(
                items: annotationEntries,
                idealWidth: 300,
                spacing: REEDSpacing.gap,
                height: { entry, _ in
                    Double(entry.weight)
                },
                limit: limit
            ) { annotationEntry in
                AnnotationCard(entry: annotationEntry, showsTitle: false)
            }
        }
    }
}

struct ArchiveScreen: View {
    @Environment(LibraryModel.self) private var library
    @State private var query = ""
    @State private var debouncedQuery = ""
    @AppStorage("libraryLayout") private var layout = ItemLayout.grid

    var body: some View {
        let filteredArchivedItems = library.queries.search(
            debouncedQuery,
            in: library.queries.archivedItems(library.progress)
        )

        ScrollView {
            Group {
                if layout == .grid {
                    ItemGrid(items: filteredArchivedItems, query: debouncedQuery, dimmed: true)
                } else {
                    ItemList(items: filteredArchivedItems, query: debouncedQuery, dimmed: true)
                }
            }
            .reedPageColumn(layout.pageWidth)
        }
        .background(REEDColor.canvas)
        .noResults(for: debouncedQuery, when: filteredArchivedItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle("Archive")
        .itemSelection()
    }
}

private struct AnnotationEntry: Identifiable {
    let item: LibraryItem
    let annotation: Annotation

    var id: UUID {
        annotation.id
    }

    static func all(in groups: [AnnotationGroup]) -> [AnnotationEntry] {
        groups.flatMap { annotationGroup in
            annotationGroup.annotations.map { annotation in
                AnnotationEntry(item: annotationGroup.item, annotation: annotation)
            }
        }
    }

    var weight: Int {
        60 + min(annotation.text.count, 260) + annotation.note.count + item.title.count / 4
    }
}

private struct AnnotationCard: View {
    let entry: AnnotationEntry
    var showsTitle = true
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(WindowNavigation.self) private var navigation
    @State private var quoteHeight: CGFloat = 0

    var body: some View {
        let annotation = entry.annotation
        Button {
            navigation.open(annotation.route)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                if showsTitle {
                    Text(entry.item.title)
                        .font(.headline)
                        .foregroundStyle(REEDColor.metaText)
                        .lineLimit(1)
                }
                composition
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = [annotation.quoted, annotation.note]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                dialogs.sendAfterMenu(.confirmAnnotationDelete(annotation.id))
            }
            .tint(REEDColor.destructive)
        }
    }

    @ViewBuilder
    private var composition: some View {
        let annotation = entry.annotation
        let annotationNote = entry.annotation.note

        ZStack(alignment: .topTrailing) {
            if !annotation.text.isEmpty {
                quote(annotation)
                    .padding(annotationNote.isEmpty ? .horizontal : .trailing, annotationNote.isEmpty ? 22 : 44)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !annotationNote.isEmpty {
                self.note(annotationNote, alone: annotation.text.isEmpty)
                    .padding(.leading, annotation.text.isEmpty ? 0 : 64)
                    .rotationEffect(.degrees(annotation.text.isEmpty ? 0 : 1), anchor: .topTrailing)
                    .padding(.top, annotation.text.isEmpty ? 0 : quoteHeight / 2)
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func quote(_ annotation: Annotation) -> some View {
        let shape = RoundedRectangle(cornerRadius: REEDRadius.plate, style: .continuous)
        return Text(Self.marked(annotation))
            .font(.system(.callout, design: .serif))
            .padding(REEDMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(shape.fill(REEDColor.plateTint))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .clipShape(shape)
            .rotationEffect(.degrees(Self.quoteTurn))
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { measuredHeight in
                quoteHeight = measuredHeight
            }
    }

    private static let quoteTurn = -1.5

    private static func marked(_ annotation: Annotation) -> AttributedString {
        let markedExcerpt = annotation.excerpt()
        var highlightedText = AttributedString(markedExcerpt.text)
        for excerptRun in markedExcerpt.runs {
            guard let attributedRange = Range(excerptRun.range, in: highlightedText) else {
                continue
            }
            switch excerptRun.mark {
            case .highlight:
                highlightedText[attributedRange].backgroundColor = .highlight
            case .strikethrough:
                highlightedText[attributedRange].strikethroughStyle = .single
            }
        }
        return highlightedText
    }

    private func note(_ text: String, alone: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: REEDRadius.plate, style: .continuous)
        return Text(text)
            .font(.callout.weight(.semibold))
            .padding(REEDMetrics.cardPadding - 2)
            .background(shape.fill(REEDColor.plateTint))
            .overlay {
                shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
            }
            .frame(maxWidth: alone ? .infinity : nil, alignment: .leading)
    }
}
