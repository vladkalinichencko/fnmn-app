import REEDCore
import REEDDesignSystem
import SwiftUI
import UIKit

struct ItemGrid: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false

    var body: some View {
        REEDCardColumns(items: items, idealWidth: REEDMetrics.cardIdealWidth) { item in
            ItemTile(
                item: item,
                album: album,
                query: query,
                dimmed: dimmed,
                showsEmptyProgress: showsEmptyProgress
            )
        }
    }
}

struct ItemTile: View {
    let item: LibraryItem
    var album: String?
    var query = ""
    var dimmed = false
    var showsEmptyProgress = false
    var collectionLabel: String?
    var matchedExcerpt: String?
    var matchedSpans: [TextSpan] = []
    var onOpen: (() -> Void)?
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
            unifiedTile(job: activeImportJob)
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

    private func unifiedTile(job: ImportJob?) -> some View {
        let displayedProgress = job?.fraction ?? progress

        return REEDTile(progress: displayedProgress, showsEmptyProgress: showsEmptyProgress) {
            if let itemCover = item.cover {
                CoverImage(cover: itemCover, cornerRadius: 0) {
                    excerptBackdrop
                }
                .saturation(dimmed ? 0.4 : 1)
                .opacity(dimmed ? 0.78 : 1)
            } else {
                excerptBackdrop
                    .opacity(dimmed ? 0.78 : 1)
            }
        } caption: {
            VStack(alignment: .leading, spacing: REEDSpacing.xs) {
                header(job)
                title.lineLimit(3)
                if let collectionLabel, !collectionLabel.isEmpty {
                    Label(collectionLabel, systemImage: "rectangle.stack")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(REEDColor.metaText)
                        .lineLimit(1)
                }
                if let activeImportJob = job {
                    JobStatus(phase: activeImportJob.phase)
                }
            }
        }
    }

    private var excerptBackdrop: some View {
        ZStack(alignment: .topLeading) {
            REEDColor.plateTint
            if let matchedExcerpt, !matchedExcerpt.isEmpty {
                Text(AttributedString.highlighted(matchedExcerpt, spans: matchedSpans))
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let itemExcerpt = item.excerpt, !itemExcerpt.isEmpty {
                itemText(itemExcerpt, matching: query)
                    .font(.callout)
                    .foregroundStyle(REEDColor.metaText)
                    .lineSpacing(2)
                    .multilineTextAlignment(.leading)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let sourceName = item.source?.name {
                Text(sourceName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(REEDColor.metaText)
                    .padding(REEDMetrics.cardPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var title: some View {
        itemTitle(item.title, matching: query)
            .font(.title3.weight(.black))
            .foregroundStyle(dimmed ? REEDColor.metaText : .primary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
    }

    private func header(_ job: ImportJob?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if let materialSource = item.source {
                Text(materialSource.name)
                    .lineLimit(1)
            } else if let addedDate = item.addedAt {
                Text(addedDate.formatted(date: .numeric, time: .omitted))
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(REEDColor.metaText)
    }

    private func open() {
        if let onOpen {
            onOpen()
            return
        }
        ItemOpener(library: library, imports: imports, navigation: navigation, openURL: openURL).open(item)
    }

    private func tap() {
        if let selection, selection.isSelecting {
            selection.toggle(item.id)
        } else {
            open()
        }
    }
}

enum ItemOpenTarget: Equatable {
    case screen(Route)
    case web(URL)
    case file(URL)
}

@MainActor
struct ItemOpener {
    let library: LibraryModel
    let imports: ImportJobs
    let navigation: WindowNavigation
    let openURL: OpenURLAction

    static func target(
        for item: LibraryItem,
        original: Original?,
        job: ImportJob?
    ) -> ItemOpenTarget {
        guard item.kind == .link || item.kind == .hub else {
            return .screen(.item(item.id))
        }
        if job?.primaryAction != nil {
            return .screen(.item(item.id))
        }
        switch original {
        case let .web(webURL)?:
            return .web(webURL)
        case let .file(fileURL)?:
            return .file(fileURL)
        case nil:
            return .screen(.item(item.id))
        }
    }

    func open(_ item: LibraryItem) {
        let destination = Self.target(
            for: item,
            original: library.original(of: item.id, page: item.originalURL),
            job: imports.job(of: item.id)
        )
        switch destination {
        case let .screen(route):
            navigation.open(route)
        case let .web(webURL):
            openURL(webURL)
        case let .file(fileURL):
            Task {
                await library.preview(fileURL)
            }
        }
    }
}

struct MenuEntry: Equatable {
    var id: String
    var kind: LibraryItem.Kind
    var title: String
    var originalURL: URL?

    init(_ item: LibraryItem) {
        id = item.id
        kind = item.kind
        title = item.title
        originalURL = item.originalURL
    }

    init(id: String, kind: LibraryItem.Kind, title: String = "", originalURL: URL?) {
        self.id = id
        self.kind = kind
        self.title = title
        self.originalURL = originalURL
    }
}

struct ItemMenuFacts: Equatable {
    var job: ImportJob? = nil
    var hasOriginal = false
    var status: ItemStatus = .unread
    var archived = false
    var removable = false
}

struct ItemMenuPlan: Equatable {
    let jobs: [ImportJob]
    let formattable: [MenuEntry]
    let readable: [MenuEntry]
    let started: [MenuEntry]
    let markRead: Bool
    let removable: [MenuEntry]
    let archive: Bool
    let single: MenuEntry?
}

func itemMenuPlan(items: [MenuEntry], facts: (MenuEntry) -> ItemMenuFacts) -> ItemMenuPlan {
    let entries = items.map { (item: $0, facts: facts($0)) }
    let readable = entries.filter { $0.item.kind != .link && $0.item.kind != .hub }
    return ItemMenuPlan(
        jobs: entries.compactMap { $0.facts.job },
        formattable: entries.compactMap { item, facts in
            item.kind == .link && facts.hasOriginal && facts.job == nil ? item : nil
        },
        readable: readable.map(\.item),
        started: readable.filter { $0.facts.status.isStarted }.map(\.item),
        markRead: readable.contains { !$0.facts.status.isRead },
        removable: entries.filter { $0.facts.removable }.map(\.item),
        archive: entries.contains { !$0.facts.archived },
        single: items.count == 1 ? items.first : nil
    )
}

struct ItemActions: View {
    let items: [LibraryItem]
    var album: String?
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(\.itemSelection) private var selection

    var body: some View {
        let menuPlan = itemMenuPlan(items: items.map(MenuEntry.init)) { menuEntry in
            ItemMenuFacts(
                job: imports.job(of: menuEntry.id),
                hasOriginal: library.original(of: menuEntry.id, page: menuEntry.originalURL) != nil,
                status: library.progress.status(of: menuEntry.id),
                archived: library.snapshot.isArchived(menuEntry.id),
                removable: album.map { collectionName in
                    library.snapshot.albums(of: menuEntry.id).contains(collectionName)
                } ?? false
            )
        }

        if items.count == 1, let selection, let singleItem = items.first {
            let isSelected = selection.contains(singleItem.id)
            Button(
                isSelected ? "Deselect" : "Select Multiple",
                systemImage: isSelected ? "circle" : "checkmark.circle"
            ) {
                selection.toggleFromMenu(singleItem.id)
            }
            Divider()
        }

        ForEach(menuPlan.jobs) { importJob in
            JobActions(job: importJob)
            Divider()
        }

        if let singleEntry = menuPlan.single,
           menuPlan.jobs.isEmpty,
           let warnings = imports.recentWarnings[singleEntry.id] {
            Section(Set(warnings.map(\.summary)).sorted().joined(separator: " ")) {
                if singleEntry.kind == .video,
                   let videoURL = singleEntry.originalURL,
                   warnings.contains(where: { $0.retryAction == .captions }) {
                    Button("Retry Captions", systemImage: "captions.bubble") {
                        imports.send(.submit(.retryCaptions(itemID: singleEntry.id, url: videoURL), id: UUID()))
                    }
                }
                Button("Copy Warning Details", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = warnings.map(\.developerReport).joined(separator: "\n\n")
                }
            }
        }

        if !menuPlan.formattable.isEmpty {
            Button("Format Again", systemImage: "arrow.clockwise") {
                for formattableEntry in menuPlan.formattable {
                    formatAgain(formattableEntry)
                }
                finishBatch()
            }
            Divider()
        }

        Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
            dialogs.send(.pickAlbum(itemIDs: items.map(\.id)))
            finishBatch()
        }

        if let album, !menuPlan.removable.isEmpty {
            Button("Remove from Collection", systemImage: "rectangle.stack.badge.minus") {
                Task {
                    for removableEntry in menuPlan.removable {
                        await library.apply(.removeFromCollection(album, itemID: removableEntry.id))
                    }
                    finishBatch()
                }
            }
        }

        if !menuPlan.readable.isEmpty {
            Button(
                menuPlan.markRead ? "Mark as Read" : "Mark as Unread",
                systemImage: menuPlan.markRead ? "checkmark.circle" : "circle"
            ) {
                for readableEntry in menuPlan.readable {
                    library.apply(.setRead(menuPlan.markRead, itemID: readableEntry.id))
                }
                Task {
                    for readableEntry in menuPlan.readable {
                        await library.apply(.setArchived(menuPlan.markRead, itemID: readableEntry.id))
                    }
                    finishBatch()
                }
            }
            if !menuPlan.started.isEmpty {
                Button("Remove from Continue", systemImage: "arrow.counterclockwise") {
                    for startedEntry in menuPlan.started {
                        library.apply(.reset(itemID: startedEntry.id))
                    }
                    finishBatch()
                }
            }
        }

        if let singleEntry = menuPlan.single {
            Button("Rename", systemImage: "pencil") {
                dialogs.sendAfterMenu(.renameMaterial(itemID: singleEntry.id, title: singleEntry.title))
            }
        }
        if let singleEntry = menuPlan.single, let originalPageURL = singleEntry.originalURL {
            ShareLink(item: originalPageURL)
        }
        if let singleEntry = menuPlan.single {
            OpenOriginalButton(itemID: singleEntry.id, page: singleEntry.originalURL)
        }

        Button(menuPlan.archive ? "Archive" : "Unarchive", systemImage: "archivebox") {
            Task {
                for libraryItem in items {
                    if !menuPlan.archive {
                        library.apply(.setRead(false, itemID: libraryItem.id))
                    }
                    await library.apply(.setArchived(menuPlan.archive, itemID: libraryItem.id))
                }
                finishBatch()
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            dialogs.sendAfterMenu(.confirmDelete(itemIDs: items.map(\.id)))
            finishBatch()
        }
        .tint(REEDColor.destructive)
    }

    private func finishBatch() {
        if items.count > 1 {
            selection?.end()
        }
    }

    private func formatAgain(_ entry: MenuEntry) {
        guard let originalSource = library.original(of: entry.id, page: entry.originalURL) else {
            return
        }
        switch originalSource {
        case let .web(webURL):
            imports.send(.submit(.refresh(itemID: entry.id, url: webURL), id: UUID()))
        case let .file(fileURL):
            imports.send(.submit(.file(fileURL), id: UUID()))
        }
    }
}

extension ImportJob {
    var primaryAction: (title: String, symbol: String)? {
        switch phase {
        case let .failed(issue, _, _):
            if issue.retryAction == .captions || input.retryKind == .captions {
                return ("Retry Captions", "captions.bubble")
            }
            return ("Try Again", "arrow.clockwise")
        case .stopped:
            return ("Resume", "arrow.clockwise")
        case .duplicate:
            return ("Open Existing", "arrow.up.right")
        case .preparing:
            return nil
        }
    }

    @MainActor
    func performPrimaryAction(imports: ImportJobs, navigation: WindowNavigation) {
        if let duplicateItemID {
            navigation.open(.item(duplicateItemID))
            imports.send(.dismiss(id))
        } else {
            imports.send(.retry(id))
        }
    }
}

struct PreparingTile: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    private var actionButtonRadius: CGFloat {
        REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding)
    }

    var body: some View {
        TileCard(progress: job.fraction) {
            VStack(alignment: .leading, spacing: 8) {
                itemTitle(job.title)
                    .font(.title3.weight(.black))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                JobStatus(phase: job.phase)
                if let action = job.primaryAction {
                    Button {
                        job.performPrimaryAction(imports: imports, navigation: navigation)
                    } label: {
                        Text(action.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(REEDColor.onAccent)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background {
                                RoundedRectangle(cornerRadius: actionButtonRadius, style: .continuous)
                                    .fill(REEDColor.accent)
                            }
                            .glassEffect(
                                .regular.tint(REEDColor.accent).interactive(),
                                in: .rect(cornerRadius: actionButtonRadius, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
        .contextMenu {
            JobActions(job: job)
        }
    }
}

struct JobStatus: View {
    let phase: ImportJob.Phase
    @Environment(LibraryModel.self) private var library

    var body: some View {
        statusContent
            .animation(REEDMotion.snappy, value: phase)
    }

    @ViewBuilder
    private var statusContent: some View {
        switch phase {
        case let .preparing(importStep, _, _):
            REEDStatusLine(
                text: importStep.text,
                symbolName: importStep.symbol,
                isSpinning: importStep.fraction == nil,
                tone: .active,
                lineLimit: 1
            )
        case let .failed(issue, _, _):
            REEDStatusLine(
                text: issue.summary,
                symbolName: "exclamationmark.triangle",
                tone: .failed,
                lineLimit: 3
            )
        case .stopped:
            REEDStatusLine(
                text: "Stopped waiting",
                symbolName: "pause.circle",
                lineLimit: 1
            )
        case let .duplicate(itemID):
            REEDStatusLine(
                text: "Already in \(library.snapshot.location(of: itemID))",
                symbolName: "checkmark.circle",
                lineLimit: 2
            )
        }
    }
}

struct JobActions: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports
    @Environment(WindowNavigation.self) private var navigation

    var body: some View {
        if let action = job.primaryAction {
            Button(action.title, systemImage: action.symbol) {
                job.performPrimaryAction(imports: imports, navigation: navigation)
            }
        }
        if let report = job.issue?.developerReport {
            Button("Copy Error Details", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = report
            }
        }
        if job.isPreparing {
            Button("Stop Waiting", systemImage: "stop.circle") {
                imports.send(.stopWaiting(job.id))
            }
        }
        if job.serverJobID != nil {
            Button("Cancel on Companion", systemImage: "xmark.circle", role: .destructive) {
                imports.send(.cancelOnServer(job.id))
            }
            .tint(REEDColor.destructive)
        }
        if !job.isPreparing {
            Button("Dismiss", systemImage: "xmark") {
                imports.send(.dismiss(job.id))
            }
        }
    }
}

struct TileCard<Content: View>: View {
    let progress: Double?
    let color: Color
    let content: Content

    init(progress: Double? = nil, color: Color = REEDColor.accent, @ViewBuilder content: () -> Content) {
        self.progress = progress
        self.color = color
        self.content = content()
    }

    var body: some View {
        REEDTileCard(progress: progress, progressColor: color, aspectRatio: REEDMetrics.cardAspect) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

struct CoverImage<Fallback: View>: View {
    let cover: Cover
    var cornerRadius: CGFloat
    var side: CGFloat?
    var size: CGSize?
    var showsVignette = true
    let fallback: Fallback
    @Environment(LibraryModel.self) private var library

    init(
        cover: Cover,
        cornerRadius: CGFloat = REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding),
        side: CGFloat? = nil,
        size: CGSize? = nil,
        showsVignette: Bool = true,
        @ViewBuilder fallback: () -> Fallback
    ) {
        self.cover = cover
        self.cornerRadius = cornerRadius
        self.side = side
        self.size = size
        self.showsVignette = showsVignette
        self.fallback = fallback()
    }

    var body: some View {
        if let size {
            picture.frame(width: size.width, height: size.height)
        } else if let side {
            picture.frame(width: side, height: side)
        } else {
            picture.frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        }
    }

    private var coverURL: URL {
        switch cover {
        case let .articleFile(materialID, _), let .stored(materialID):
            library.coverFile(materialID)
        case let .remote(remoteURL):
            remoteURL
        }
    }

    private var picture: some View {
        let clipShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let vignetteShape = RoundedRectangle(
            cornerRadius: cornerRadius > 0 ? cornerRadius : REEDRadius.tile,
            style: .continuous
        )
        return FileImage(url: coverURL, contentMode: .fill) { _ in
            fallback
        }
        .background(Fallback.self == EmptyView.self ? Color.secondary.opacity(0.1) : Color.clear)
        .overlay {
            if showsVignette, side == nil, size == nil {
                vignetteShape
                    .stroke(REEDColor.cardVignette, lineWidth: 20)
                    .blur(radius: 12)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(clipShape)
    }
}

extension CoverImage where Fallback == EmptyView {
    init(
        cover: Cover,
        cornerRadius: CGFloat = REEDRadius.concentric(REEDRadius.tile, inset: REEDMetrics.cardPadding),
        side: CGFloat? = nil
    ) {
        self.init(cover: cover, cornerRadius: cornerRadius, side: side) {
            EmptyView()
        }
    }
}

extension ImportJob {
    var symbol: String {
        switch phase {
        case let .preparing(importStep, _, _):
            importStep.symbol
        case .failed:
            "exclamationmark.triangle"
        case .stopped:
            "pause.circle"
        case .duplicate:
            "checkmark.circle"
        }
    }
}

extension LibraryItem.Kind {
    var badge: String? {
        switch self {
        case .article:
            nil
        case .video:
            "play.fill"
        case .book:
            "book.closed"
        case .link:
            "arrow.up.right"
        case .hub:
            "rectangle.stack"
        }
    }
}
