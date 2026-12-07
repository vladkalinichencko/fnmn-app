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
        let job = job
        Button(action: tap) {
            Group {
                if let cover = item.cover {
                    coverTile(cover, job: job)
                } else {
                    TileCard(progress: job?.fraction ?? progress, color: job == nil ? Tokens.accent : .secondary) {
                        VStack(alignment: .leading, spacing: 8) {
                            header(job)
                            title
                            if let excerpt = item.excerpt {
                                itemText(excerpt, matching: query)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(job == nil ? 6 : 3)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 0)
                            if let job {
                                JobStatus(phase: job.phase)
                            }
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) { SelectionMark(itemID: item.id) }
        }
        .buttonStyle(.plain)
        .zoomSource(of: item.id)
        .draggable(item.id)
        .contextMenu { ItemActions(items: [item], album: album) }
    }

    private func coverTile(_ cover: Cover, job: ImportJob?) -> some View {
        let progress = job?.fraction ?? progress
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
                    if let job { JobStatus(phase: job.phase) }
                }
                .padding(Tokens.tilePadding - 2)
                .padding(.bottom, (progress ?? 0) > 0 ? ProgressLine.clearance - (Tokens.tilePadding - 2) : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .progressLine(progress, cornerRadius: Tokens.captionRadius, color: job == nil ? Tokens.accent : .secondary)
                .glassEffect(.regular, in: .rect(cornerRadius: Tokens.captionRadius, style: .continuous))
                .padding(Tokens.captionInset)
            }
            .clipShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
            .contentShape(.rect(cornerRadius: Tokens.tileRadius, style: .continuous))
    }

    private static let fade: [Gradient.Stop] = (0 ... 12).map { step in
        let t = Double(step) / 12
        return Gradient.Stop(color: Tokens.plateTint.opacity(t * t * (3 - 2 * t)), location: t)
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
            case let .web(url)?: openURL(url)
            case let .file(url)?: Task { await library.preview(url) }
            case nil: break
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
    var plan = ItemMenuPlan()
    plan.jobs = items.compactMap { facts($0).job }
    plan.formattable = items.filter { item in
        let fact = facts(item)
        return item.kind == .link && fact.hasOriginal && fact.job == nil
    }
    plan.readable = items.filter { $0.kind != .link && $0.kind != .hub }
    plan.started = plan.readable.filter { facts($0).status.isStarted }
    plan.markRead = !plan.readable.isEmpty && !plan.readable.allSatisfy { facts($0).status.isRead }
    plan.removable = items.filter { facts($0).removable }
    plan.archive = !items.isEmpty && !items.allSatisfy { facts($0).archived }
    plan.single = items.count == 1 ? items[0] : nil
    return plan
}

struct ItemActions: View {
    let items: [LibraryItem]
    var album: String?
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(\.itemSelection) private var selection

    var body: some View {
        let plan = itemMenuPlan(items: items.map(MenuEntry.init)) { entry in
            ItemMenuFacts(
                job: imports.job(of: entry.id),
                hasOriginal: library.original(of: entry.id, page: entry.originalURL) != nil,
                status: library.progress.status(of: entry.id),
                archived: library.snapshot.isArchived(entry.id),
                removable: album.map { library.snapshot.albums(of: entry.id).contains($0) } ?? false
            )
        }
        if items.count == 1, let selection, let item = items.first {
            Button(selection.contains(item.id) ? "Deselect" : "Select Multiple", systemImage: selection.contains(item.id) ? "circle" : "checkmark.circle") {
                selection.toggleFromMenu(item.id)
            }
            Divider()
        }
        ForEach(plan.jobs) { job in
            JobActions(job: job)
            Divider()
        }
        if !plan.formattable.isEmpty {
            Button("Format Again", systemImage: "arrow.clockwise") {
                for item in plan.formattable {
                    formatAgain(item)
                }
                finishBatch()
            }
            Divider()
        }
        Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") {
            dialogs.send(.pickAlbum(itemIDs: items.map(\.id)))
            finishBatch()
        }
        if let album, !plan.removable.isEmpty {
            Button("Remove from Collection", systemImage: "rectangle.stack.badge.minus") {
                Task {
                    for item in plan.removable {
                        await library.apply(.removeFromCollection(album, itemID: item.id))
                    }
                    finishBatch()
                }
            }
        }
        if !plan.readable.isEmpty {
            Button(plan.markRead ? "Mark as Read" : "Mark as Unread", systemImage: plan.markRead ? "checkmark.circle" : "circle") {
                for item in plan.readable {
                    library.apply(.setRead(plan.markRead, itemID: item.id))
                }
                Task {
                    for item in plan.readable {
                        await library.apply(.setArchived(plan.markRead, itemID: item.id))
                    }
                    finishBatch()
                }
            }
            if !plan.started.isEmpty {
                Button("Remove from Continue", systemImage: "arrow.counterclockwise") {
                    for item in plan.started {
                        library.apply(.reset(itemID: item.id))
                    }
                    finishBatch()
                }
            }
        }
        if let entry = plan.single {
            Button("Rename", systemImage: "pencil") {
                dialogs.sendAfterMenu(.renameMaterial(itemID: entry.id, title: entry.title))
            }
        }
        if let entry = plan.single, let url = entry.originalURL {
            ShareLink(item: url)
        }
        if let entry = plan.single {
            OpenOriginalButton(itemID: entry.id, page: entry.originalURL)
        }
        Button(plan.archive ? "Archive" : "Unarchive", systemImage: "archivebox") {
            Task {
                for item in items {
                    await library.apply(.setArchived(plan.archive, itemID: item.id))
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
        guard let original = library.original(of: entry.id, page: entry.originalURL) else {
            return
        }
        switch original {
        case let .web(url): imports.send(.submit(.link(url), id: UUID()))
        case let .file(url): imports.send(.submit(.file(url), id: UUID()))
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
        .contextMenu { JobActions(job: job) }
    }
}

struct JobStatus: View {
    let phase: ImportJob.Phase

    var body: some View {
        HStack(spacing: 6) {
            switch phase {
            case let .preparing(step, _):
                if step.fraction == nil {
                    ProgressView().controlSize(.mini).progressViewStyle(GraySpinner())
                }
                Text(step.text).lineLimit(1)
            case let .failed(message, _):
                Text(message).lineLimit(3)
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
        if case .failed = job.phase {
            Button("Try Again", systemImage: "arrow.clockwise") { imports.send(.retry(job.id)) }
            Button("Dismiss", systemImage: "xmark") { imports.send(.dismiss(job.id)) }
        } else {
            Button("Stop", systemImage: "stop.circle") { imports.send(.dismiss(job.id)) }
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
                case let .remote(url):
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension ImportJob {
    var symbol: String {
        switch phase {
        case let .preparing(step, _): step.symbol
        case .failed: "exclamationmark.triangle"
        }
    }
}

extension LibraryItem.Kind {
    var badge: String? {
        switch self {
        case .article: nil
        case .video: "play.fill"
        case .book: "book.closed"
        case .link: "arrow.up.right"
        case .hub: "rectangle.stack"
        }
    }
}
