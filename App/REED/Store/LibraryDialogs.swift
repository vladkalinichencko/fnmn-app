import REEDCore
import SwiftUI

enum LibraryDialog: Equatable {
    case none
    case addingLink(String)
    case pickingFile
    case namingAlbum(adding: [String]?, draft: String)
    case renamingAlbum(name: String, draft: String)
    case renamingMaterial(itemID: String, title: String, draft: String)
    case pickingAlbum(itemIDs: [String])
    case confirmingDelete(itemIDs: [String])
    case confirmingAlbumDelete(String)
    case confirmingAnnotationDelete(UUID)
    case settings

    var removal: (title: String, button: String, message: String, change: LibraryChange)? {
        switch self {
        case let .confirmingAlbumDelete(name):
            ("Delete this collection?", "Delete Collection", "Items stay in the library.", .deleteCollection(name))
        case let .confirmingAnnotationDelete(id):
            ("Delete this annotation?", "Delete Annotation", "This removes the note and highlights from this passage.", .removeAnnotation(id))
        default:
            nil
        }
    }
}

enum DialogAction {
    case addLink(String)
    case pickFile
    case nameAlbum(adding: [String]?)
    case renameAlbum(String)
    case typeAlbumName(String)
    case renameMaterial(itemID: String, title: String)
    case typeMaterialTitle(String)
    case pickAlbum(itemIDs: [String])
    case confirmDelete(itemIDs: [String])
    case confirmAlbumDelete(String)
    case confirmAnnotationDelete(UUID)
    case openSettings
    case dismiss
}

func dialogReduce(_ dialog: LibraryDialog, _ action: DialogAction) -> LibraryDialog {
    switch action {
    case let .addLink(draft):
        .addingLink(draft)
    case .pickFile:
        .pickingFile
    case let .nameAlbum(itemIDs):
        .namingAlbum(adding: itemIDs, draft: "")
    case let .renameAlbum(name):
        .renamingAlbum(name: name, draft: name)
    case let .typeAlbumName(text):
        switch dialog {
        case let .namingAlbum(adding, _):
            .namingAlbum(adding: adding, draft: text)
        case let .renamingAlbum(name, _):
            .renamingAlbum(name: name, draft: text)
        default:
            dialog
        }
    case let .renameMaterial(itemID, title):
        .renamingMaterial(itemID: itemID, title: title, draft: title)
    case let .typeMaterialTitle(text):
        switch dialog {
        case let .renamingMaterial(itemID, title, _):
            .renamingMaterial(itemID: itemID, title: title, draft: text)
        default:
            dialog
        }
    case let .pickAlbum(itemIDs):
        .pickingAlbum(itemIDs: itemIDs)
    case let .confirmDelete(itemIDs):
        .confirmingDelete(itemIDs: itemIDs)
    case let .confirmAlbumDelete(name):
        .confirmingAlbumDelete(name)
    case let .confirmAnnotationDelete(id):
        .confirmingAnnotationDelete(id)
    case .openSettings:
        .settings
    case .dismiss:
        .none
    }
}

@MainActor @Observable
final class LibraryDialogs {
    private(set) var dialog = LibraryDialog.none

    @ObservationIgnored private var afterMenu: Task<Void, Never>?

    func send(_ action: DialogAction) {
        afterMenu?.cancel()
        afterMenu = nil
        dialog = dialogReduce(dialog, action)
    }

    func sendAfterMenu(_ action: DialogAction) {
        afterMenu?.cancel()
        afterMenu = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else {
                return
            }
            send(action)
        }
    }

    func isShowing(_ matches: @escaping (LibraryDialog) -> Bool) -> Binding<Bool> {
        Binding(
            get: {
                matches(self.dialog)
            },
            set: { isPresented in
                if !isPresented, matches(self.dialog) {
                    self.send(.dismiss)
                }
            }
        )
    }
}
