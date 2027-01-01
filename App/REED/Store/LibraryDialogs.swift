import CorePrimitives
import REEDCore
import SwiftUI

enum LibraryDialog: Equatable, FeatureReducer {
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

    static func reduce(_ dialog: inout LibraryDialog, action: DialogAction) {
        switch action {
        case let .addLink(draft):
            dialog = .addingLink(draft)
        case .pickFile:
            dialog = .pickingFile
        case let .nameAlbum(itemIDs):
            dialog = .namingAlbum(adding: itemIDs, draft: "")
        case let .renameAlbum(name):
            dialog = .renamingAlbum(name: name, draft: name)
        case let .typeAlbumName(text):
            switch dialog {
            case let .namingAlbum(adding, _):
                dialog = .namingAlbum(adding: adding, draft: text)
            case let .renamingAlbum(name, _):
                dialog = .renamingAlbum(name: name, draft: text)
            default:
                break
            }
        case let .renameMaterial(itemID, title):
            dialog = .renamingMaterial(itemID: itemID, title: title, draft: title)
        case let .typeMaterialTitle(text):
            switch dialog {
            case let .renamingMaterial(itemID, title, _):
                dialog = .renamingMaterial(itemID: itemID, title: title, draft: text)
            default:
                break
            }
        case let .pickAlbum(itemIDs):
            dialog = .pickingAlbum(itemIDs: itemIDs)
        case let .confirmDelete(itemIDs):
            dialog = .confirmingDelete(itemIDs: itemIDs)
        case let .confirmAlbumDelete(name):
            dialog = .confirmingAlbumDelete(name)
        case let .confirmAnnotationDelete(id):
            dialog = .confirmingAnnotationDelete(id)
        case .openSettings:
            dialog = .settings
        case .dismiss:
            dialog = .none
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
    var next = dialog
    LibraryDialog.reduce(&next, action: action)
    return next
}

@MainActor @Observable
final class LibraryDialogs {
    private(set) var dialog = LibraryDialog.none

    @ObservationIgnored private let afterMenu = LatestTask()

    func send(_ action: DialogAction) {
        afterMenu.cancel()
        dialog = dialogReduce(dialog, action)
    }

    func sendAfterMenu(_ action: DialogAction) {
        afterMenu.schedule(after: .milliseconds(350)) { [weak self] in
            self?.send(action)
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
