import REEDCore
import REEDDesignSystem
import SwiftUI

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
    var removable = false
}

struct ItemMenuPlan: Equatable {
    let jobs: [ImportJob]
    let formattable: [MenuEntry]
    let started: [MenuEntry]
    let markRead: Bool
    let removable: [MenuEntry]
    let single: MenuEntry?
}

func itemMenuPlan(items: [MenuEntry], facts: (MenuEntry) -> ItemMenuFacts) -> ItemMenuPlan {
    let entries = items.map { (item: $0, facts: facts($0)) }
    return ItemMenuPlan(
        jobs: entries.compactMap { $0.facts.job },
        formattable: entries.compactMap { item, facts in
            item.kind == .link && facts.hasOriginal && facts.job == nil ? item : nil
        },
        started: entries.filter { $0.item.kind != .link && $0.item.kind != .hub && $0.facts.status.isStarted }.map(\.item),
        markRead: entries.contains { !$0.facts.status.isRead },
        removable: entries.filter { $0.facts.removable }.map(\.item),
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
            Section(UserFacingIssue.combinedSummary(warnings)) {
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
                library.send(.applyBatch(menuPlan.removable.map { .removeFromCollection(album, itemID: $0.id) }))
                finishBatch()
            }
        }

        Button(
            menuPlan.markRead ? "Mark Read" : "Mark Unread",
            systemImage: menuPlan.markRead ? "checkmark.circle" : "circle"
        ) {
            for libraryItem in items {
                library.apply(.setRead(menuPlan.markRead, itemID: libraryItem.id))
            }
            finishBatch()
        }
        if !menuPlan.started.isEmpty {
            Button("Remove from Continue", systemImage: "arrow.counterclockwise") {
                for startedEntry in menuPlan.started {
                    library.apply(.reset(itemID: startedEntry.id))
                }
                finishBatch()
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
