import REEDCore
import SwiftUI

struct ShelfScreen: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation
    @State private var query = ""

    var body: some View {
        @Bindable var navigation = navigation
        RouteStack(path: $navigation.shelf) {
            shelfContent
                .itemSelection()
                .searchResults(query: $query) { searchQuery in
                    SearchResults(
                        query: searchQuery,
                        include: self.shelfHit,
                        groups: self.shelfGroups
                    )
                }
                .screenSearch($query)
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

        switch currentPhase {
        case .content:
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.sectionGap * 1.4) {
                    if !annotationGroups.isEmpty {
                        ShelfSection("Annotations", route: .annotations) {
                            VStack(alignment: .leading, spacing: Tokens.sectionGap) {
                                ForEach(annotationGroups.prefix(2)) { annotationGroup in
                                    AnnotationGroupSection(group: annotationGroup) { totalAnnotations in
                                        totalAnnotations == 1 ? 2 : totalAnnotations
                                    }
                                }
                            }
                        }
                    }
                    if !archivedItems.isEmpty {
                        ShelfSection("Archive", route: .archive) {
                            ItemGrid(items: Array(archivedItems.prefix(4)), dimmed: true)
                        }
                    }
                }
                .padding(.horizontal, Tokens.gutter)
                .padding(.bottom, Tokens.sectionGap)
            }
            .background(Tokens.canvas)
        case .settling:
            Loading()
        case let .waiting(pendingCount):
            ContentUnavailableView {
                Label("Waiting for iCloud", systemImage: "icloud.and.arrow.down")
            } description: {
                Text("\(pendingCount) \(pendingCount == 1 ? "file is" : "files are") still downloading from iCloud. The shelf fills in when they arrive.")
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

    private var annotatedIDs: Set<String> {
        Set(library.snapshot.annotations.map(\.materialID))
    }

    private var archivedIDs: Set<String> {
        Set(library.queries.archivedItems.map(\.id))
    }

    private func shelfHit(_ hit: SearchHit) -> Bool {
        switch hit.source {
        case .annotation:
            annotatedIDs.contains(hit.itemID)
        case .material:
            archivedIDs.contains(hit.itemID)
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
        VStack(alignment: .leading, spacing: Tokens.gap) {
            Button {
                navigation.open(route)
            } label: {
                Text("\(title) \(Text(Image(systemName: "chevron.forward")).font(.title3.weight(.semibold)).foregroundStyle(.secondary).baselineOffset(Self.chevronRise))")
                    .font(Tokens.sectionTitle)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            content
        }
    }

    private static var chevronRise: CGFloat {
        (UIFont.preferredFont(forTextStyle: .title1).capHeight - UIFont.preferredFont(forTextStyle: .title3).capHeight) / 2
    }
}

struct AnnotationsScreen: View {
    @Environment(LibraryModel.self) private var library
    @State private var query = ""
    @State private var debouncedQuery = ""

    var body: some View {
        let annotationGroups = debouncedQuery.isEmpty
            ? library.queries.annotationGroups
            : library.queries.annotationGroups(matching: debouncedQuery)
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.sectionGap) {
                ForEach(annotationGroups) { annotationGroup in
                    AnnotationGroupSection(group: annotationGroup)
                }
            }
            .padding(.horizontal, Tokens.gutter)
            .padding(.vertical, Tokens.gap)
        }
        .background(Tokens.canvas)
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

        VStack(alignment: .leading, spacing: Tokens.gap) {
            Button {
                navigation.open(.item(group.item.id))
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(group.item.title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(group.annotations.count, format: .number)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            CardColumns(
                items: annotationEntries,
                idealWidth: 300,
                spacing: Tokens.sectionGap,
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
    @AppStorage("itemLayout.archive") private var layout = ItemLayout.grid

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
            .padding(.horizontal, Tokens.gutter)
        }
        .background(Tokens.canvas)
        .noResults(for: debouncedQuery, when: filteredArchivedItems.isEmpty)
        .screenSearch($query)
        .debouncedSearch(query, into: $debouncedQuery)
        .navigationTitle("Archive")
        .itemSelection()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("Layout") {
                        LayoutPicker(selection: $layout)
                    }
                } label: {
                    Label("View Options", systemImage: "eye")
                        .foregroundStyle(.primary)
                }
            }
        }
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
    @Environment(LibraryModel.self) private var library
    @Environment(WindowNavigation.self) private var navigation
    @State private var quoteHeight: CGFloat = 0

    var body: some View {
        let annotation = entry.annotation
        Button {
            navigation.open(.item(annotation.materialID, piece: annotation.piece))
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                if showsTitle {
                    Text(entry.item.title)
                        .font(.headline)
                        .foregroundStyle(.secondary)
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
                Task {
                    await library.apply(.removeAnnotation(annotation.id))
                }
            }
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
        Text(Self.marked(annotation))
            .font(.system(.callout, design: .serif))
            .padding(Tokens.tilePadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .rotationEffect(.degrees(Self.quoteTurn))
            .plate(in: TurnedRectangle(cornerRadius: Tokens.plateRadius, degrees: Self.quoteTurn))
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
        Text(text)
            .font(.callout.weight(.semibold))
            .padding(Tokens.tilePadding - 2)
            .background {
                Rectangle()
                    .fill(.thickMaterial)
                    .overlay(Tokens.canvas.opacity(0.85))
                    .mask {
                        RoundedRectangle(cornerRadius: Tokens.plateRadius, style: .continuous)
                            .padding(30)
                            .blur(radius: 12)
                    }
                    .padding(-24)
            }
            .frame(maxWidth: alone ? .infinity : nil, alignment: .leading)
    }
}
