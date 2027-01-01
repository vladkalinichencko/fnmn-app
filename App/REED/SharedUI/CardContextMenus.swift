import REEDCore
import UIKit

@MainActor
enum CardContextMenus {
    static func menu(
        for card: GridCard,
        library: LibraryModel,
        imports: ImportJobs,
        dialogs: LibraryDialogs,
        selection: ItemSelection?
    ) -> UIMenu? {
        switch card.kind {
        case let .item(item, album, _, _, _, _, _):
            return itemMenu(
                item: item,
                album: album,
                library: library,
                imports: imports,
                dialogs: dialogs,
                selection: selection
            )
        case let .collection(album, _):
            guard album.grouping == .albums else {
                return nil
            }
            return collectionMenu(album: album, dialogs: dialogs)
        }
    }

    private static func itemMenu(
        item: LibraryItem,
        album: String?,
        library: LibraryModel,
        imports: ImportJobs,
        dialogs: LibraryDialogs,
        selection: ItemSelection?
    ) -> UIMenu {
        var children: [UIMenuElement] = []
        if let selection {
            let isSelected = selection.contains(item.id)
            children.append(
                UIAction(
                    title: isSelected ? "Deselect" : "Select Multiple",
                    image: UIImage(systemName: isSelected ? "circle" : "checkmark.circle")
                ) { _ in
                    selection.toggleFromMenu(item.id)
                }
            )
        }
        children.append(
            UIAction(
                title: "Add to Collection…",
                image: UIImage(systemName: "rectangle.stack.badge.plus")
            ) { _ in
                dialogs.send(.pickAlbum(itemIDs: [item.id]))
            }
        )
        if let album, library.snapshot.albums(of: item.id).contains(album) {
            children.append(
                UIAction(
                    title: "Remove from Collection",
                    image: UIImage(systemName: "rectangle.stack.badge.minus")
                ) { _ in
                    Task {
                        await library.apply(.removeFromCollection(album, itemID: item.id))
                    }
                }
            )
        }
        let status = library.progress.status(of: item.id)
        let shouldMarkRead = !status.isRead
        children.append(
            UIAction(
                title: shouldMarkRead ? "Mark Read" : "Mark Unread",
                image: UIImage(systemName: shouldMarkRead ? "checkmark.circle" : "circle")
            ) { _ in
                library.apply(.setRead(shouldMarkRead, itemID: item.id))
            }
        )
        if item.kind != .link && item.kind != .hub && status.isStarted {
            children.append(
                UIAction(
                    title: "Remove from Continue",
                    image: UIImage(systemName: "arrow.counterclockwise")
                ) { _ in
                    library.apply(.reset(itemID: item.id))
                }
            )
        }
        children.append(
            UIAction(
                title: "Rename",
                image: UIImage(systemName: "pencil")
            ) { _ in
                dialogs.sendAfterMenu(.renameMaterial(itemID: item.id, title: item.title))
            }
        )
        if let originalURL = library.original(of: item.id, page: item.originalURL) {
            switch originalURL {
            case let .web(webURL):
                children.append(
                    UIAction(
                        title: "Open Original",
                        image: UIImage(systemName: "safari")
                    ) { _ in
                        UIApplication.shared.open(webURL)
                    }
                )
            case let .file(fileURL):
                children.append(
                    UIAction(
                        title: "Open Original",
                        image: UIImage(systemName: "doc")
                    ) { _ in
                        Task {
                            await library.preview(fileURL)
                        }
                    }
                )
            }
        }
        children.append(
            UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                dialogs.sendAfterMenu(.confirmDelete(itemIDs: [item.id]))
            }
        )
        return UIMenu(children: children)
    }

    private static func collectionMenu(album: AlbumSummary, dialogs: LibraryDialogs) -> UIMenu {
        let rename = UIAction(
            title: "Rename",
            image: UIImage(systemName: "pencil")
        ) { _ in
            dialogs.send(.renameAlbum(album.name))
        }
        let delete = UIAction(
            title: "Delete Collection",
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { _ in
            dialogs.sendAfterMenu(.confirmAlbumDelete(album.name))
        }
        return UIMenu(children: [rename, delete])
    }
}
