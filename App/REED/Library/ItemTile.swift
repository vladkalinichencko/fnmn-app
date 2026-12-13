import REEDCore
import SwiftUI

struct ItemGrid: View {
    let items: [LibraryItem]
    var album: String?
    var query = ""
    var dimmed = false

    var body: some View {
        CardColumns(items: items, idealWidth: 170) { item in
            ItemTile(item: item, album: album, query: query, dimmed: dimmed)
        }
    }
}

struct ItemTile: View {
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
            Group {
                if let itemCover = item.cover {
                    coverTile(itemCover, job: activeImportJob)
                } else {
                    TileCard(
                        progress: activeImportJob?.fraction ?? progress,
                        color: activeImportJob == nil ? Tokens.accent : .secondary
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            header(activeImportJob)
                            title
                            if let itemExcerpt = item.excerpt {
                                itemText(itemExcerpt, matching: query)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(activeImportJob == nil ? 6 : 3)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                            if let activeImportJob {
                                JobStatus(phase: activeImportJob.phase)
                            }
                        }
                    }
                }
            }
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

    private func coverTile(_ cover: Cover, job: ImportJob?) -> some View {
        let displayedProgress = job?.fraction ?? progress
        let bottomCaptionPadding = (displayedProgress ?? 0) > 0
            ? ProgressLine.clearance - (Tokens.tilePadding - 2)
            : 0

        return Color.clear
            .aspectRatio(Tokens.tileAspect, contentMode: .fit)
            .overlay {
                CoverImage(cover: cover, cornerRadius: 0)
                    .saturation(dimmed ? 0.4 : 1)
                    .opacity(dimmed ? 0.78 : 1)
            }
            .overlay {
                LinearGradient(stops: Self.fade, startPoint: .center, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    header(job)
                    title.lineLimit(3)
                    if let activeImportJob = job {
                        JobStatus(phase: activeImportJob.phase)
                    }
                }
                .padding(Tokens.tilePadding - 2)
                .padding(.bottom, bottomCaptionPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .progressLine(
                    displayedProgress,
                    cornerRadius: Tokens.captionRadius,
                    color: job == nil ? Tokens.accent : .secondary
                )
                .glassEffect(.regular, in: .rect(cornerRadius: Tokens.captionRadius, style: .continuous))
                .padding(Tokens.captionInset)
            }
            .clipShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
            .contentShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
    }

    private static let fade: [Gradient.Stop] = (0 ... 12).map { stepIndex in
        let normalizedStep = Double(stepIndex) / 12
        let smoothOpacity = normalizedStep * normalizedStep * (3 - 2 * normalizedStep)
        return Gradient.Stop(color: Tokens.plateTint.opacity(smoothOpacity), location: normalizedStep)
    }

    private var title: some View {
        itemText(item.title, matching: query)
            .font(.title3.weight(.black))
            .foregroundStyle(dimmed ? .secondary : .primary)
            .lineLimit(4)
            .multilineTextAlignment(.leading)
    }

    private func header(_ job: ImportJob?) -> some View {
        HStack(alignment: .firstTextBaseline) {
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
        .font(.subheadline.weight(.semibold))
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

@MainActor
struct ItemOpener {
    let library: LibraryModel
    let navigation: WindowNavigation
    let openURL: OpenURLAction

    func open(_ item: LibraryItem) {
        if item.kind == .link || item.kind == .hub {
            switch library.original(of: item.id, page: item.originalURL) {
            case let .web(webURL)?:
                openURL(webURL)
            case let .file(fileURL)?:
                Task {
                    await library.preview(fileURL)
                }
            case nil:
                break
            }
        } else {
            navigation.open(.item(item.id))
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
    var jobs: [ImportJob] = []
    var formattable: [MenuEntry] = []
    var readable: [MenuEntry] = []
    var started: [MenuEntry] = []
    var markRead = false
    var removable: [MenuEntry] = []
    var archive = false
    var single: MenuEntry?
}

func itemMenuPlan(items: [MenuEntry], facts: (MenuEntry) -> ItemMenuFacts) -> ItemMenuPlan {
    var menuPlan = ItemMenuPlan()
    menuPlan.jobs = items.compactMap { menuEntry in
        facts(menuEntry).job
    }
    menuPlan.formattable = items.filter { menuEntry in
        let entryFacts = facts(menuEntry)
        return menuEntry.kind == .link && entryFacts.hasOriginal && entryFacts.job == nil
    }
    menuPlan.readable = items.filter { menuEntry in
        menuEntry.kind != .link && menuEntry.kind != .hub
    }
    menuPlan.started = menuPlan.readable.filter { menuEntry in
        facts(menuEntry).status.isStarted
    }
    menuPlan.markRead = !menuPlan.readable.isEmpty && !menuPlan.readable.allSatisfy { menuEntry in
        facts(menuEntry).status.isRead
    }
    menuPlan.removable = items.filter { menuEntry in
        facts(menuEntry).removable
    }
    menuPlan.archive = !items.isEmpty && !items.allSatisfy { menuEntry in
        facts(menuEntry).archived
    }
    menuPlan.single = items.count == 1 ? items[0] : nil
    return menuPlan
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
                    await library.apply(.setArchived(menuPlan.archive, itemID: libraryItem.id))
                }
                finishBatch()
            }
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            dialogs.sendAfterMenu(.confirmDelete(itemIDs: items.map(\.id)))
            finishBatch()
        }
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
            imports.send(.submit(.link(webURL), id: UUID()))
        case let .file(fileURL):
            imports.send(.submit(.file(fileURL), id: UUID()))
        }
    }
}

struct PreparingTile: View {
    let job: ImportJob

    var body: some View {
        TileCard(progress: job.fraction, color: .secondary) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: job.symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text(job.title)
                    .font(.title3.weight(.black))
                    .lineLimit(3)
                Spacer(minLength: 0)
                JobStatus(phase: job.phase)
            }
        }
        .contextMenu {
            JobActions(job: job)
        }
    }
}

struct JobStatus: View {
    let phase: ImportJob.Phase

    var body: some View {
        HStack(spacing: 6) {
            switch phase {
            case let .preparing(importStep, _, _):
                if importStep.fraction == nil {
                    ProgressView()
                        .controlSize(.mini)
                        .progressViewStyle(GraySpinner())
                }
                Text(importStep.text)
                    .lineLimit(1)
            case let .failed(issue, _, _):
                Text(issue.summary)
                    .lineLimit(3)
            case .stopped:
                Text("Stopped waiting")
                    .lineLimit(1)
            case let .duplicate(_, notice):
                Text(notice)
                    .lineLimit(2)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct JobActions: View {
    let job: ImportJob
    @Environment(ImportJobs.self) private var imports

    var body: some View {
        switch job.phase {
        case .failed, .stopped:
            Button("Try Again", systemImage: "arrow.clockwise") {
                imports.send(.retry(job.id))
            }
            if job.serverJobID != nil {
                Button("Cancel on Server", systemImage: "xmark.circle", role: .destructive) {
                    imports.send(.cancelOnServer(job.id))
                }
            }
            Button("Dismiss", systemImage: "xmark") {
                imports.send(.dismiss(job.id))
            }
        case .duplicate:
            Button("Dismiss", systemImage: "xmark") {
                imports.send(.dismiss(job.id))
            }
        case .preparing:
            Button("Stop Waiting", systemImage: "stop.circle") {
                imports.send(.stopWaiting(job.id))
            }
            if job.serverJobID != nil {
                Button("Cancel on Server", systemImage: "xmark.circle", role: .destructive) {
                    imports.send(.cancelOnServer(job.id))
                }
            }
        }
    }
}

struct TileCard<Content: View>: View {
    let progress: Double?
    let color: Color
    let content: Content

    init(progress: Double? = nil, color: Color = Tokens.accent, @ViewBuilder content: () -> Content) {
        self.progress = progress
        self.color = color
        self.content = content()
    }

    var body: some View {
        content
            .padding(Tokens.tilePadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .aspectRatio(Tokens.tileAspect, contentMode: .fit)
            .progressLine(progress, cornerRadius: Tokens.tileRadius, color: color)
            .plate(cornerRadius: Tokens.tileRadius)
            .contentShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
    }
}

struct CoverImage: View {
    let cover: Cover
    var cornerRadius: CGFloat = Tokens.concentric(Tokens.tileRadius, inset: Tokens.tilePadding)
    var side: CGFloat?
    @Environment(LibraryModel.self) private var library

    var body: some View {
        if let side {
            picture.frame(width: side, height: side)
        } else {
            picture.frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
        }
    }

    private var picture: some View {
        Color.clear
            .background(Color.secondary.opacity(0.1))
            .overlay {
                switch cover {
                case let .articleFile(materialID, _), let .stored(materialID):
                    FileImage(url: library.coverFile(materialID), contentMode: .fill)
                case let .remote(remoteURL):
                    FileImage(url: remoteURL, contentMode: .fill)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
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
