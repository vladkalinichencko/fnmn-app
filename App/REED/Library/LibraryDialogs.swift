import REEDCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPane: Equatable {
    case library
    case digest
}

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
    case settings(SettingsPane)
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
    case openSettings(SettingsPane)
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
    case let .openSettings(pane):
        .settings(pane)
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

extension View {
    func libraryDialogs() -> some View {
        modifier(LibraryDialogsModifier())
    }
}

private struct LibraryDialogsModifier: ViewModifier {
    @Environment(LibraryDialogs.self) private var dialogs
    @Environment(LibraryModel.self) private var library
    @Environment(ImportJobs.self) private var imports
    @Environment(ServerLink.self) private var server
    @Environment(DigestModel.self) private var digests
    @Environment(WindowNavigation.self) private var navigation

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: dialogs.isShowing(\.isAddingLink)) {
                if case let .addingLink(initialURLText) = dialogs.dialog {
                    sheetContent {
                        LinkSheet(initial: initialURLText)
                    }
                }
            }
            .fileImporter(
                isPresented: dialogs.isShowing { dialog in
                    dialog == .pickingFile
                },
                allowedContentTypes: [.item]
            ) { pickerResult in
                guard case let .success(pickedFileURL) = pickerResult else {
                    return
                }
                imports.send(.submit(.file(pickedFileURL), id: UUID()))
            }
            .sheet(isPresented: dialogs.isShowing(\.isPickingAlbum)) {
                if case let .pickingAlbum(targetItemIDs) = dialogs.dialog {
                    sheetContent {
                        AlbumPicker(itemIDs: targetItemIDs)
                    }
                }
            }
            .sheet(isPresented: dialogs.isShowing(\.isSettings)) {
                if case let .settings(settingsPane) = dialogs.dialog {
                    sheetContent {
                        SettingsScreen(pane: settingsPane)
                    }
                    .presentationDetents([.medium, .large])
                }
            }
            .alert(
                "New Collection",
                isPresented: dialogs.isShowing(\.isNamingAlbum),
                presenting: dialogs.dialog.albumItems
            ) { targetItemIDs in
                TextField("Name", text: draftBinding)
                Button("Create") {
                    createAlbum(adding: targetItemIDs)
                }
                Button("Cancel", role: .cancel) {
                    dialogs.send(.dismiss)
                }
            }
            .alert(
                "Rename Collection",
                isPresented: dialogs.isShowing(\.isRenamingAlbum),
                presenting: dialogs.dialog.renamedAlbum
            ) { collectionName in
                TextField("Name", text: draftBinding)
                Button("Rename") {
                    rename(collectionName)
                }
                Button("Cancel", role: .cancel) {
                    dialogs.send(.dismiss)
                }
            }
            .alert(
                "Rename Material",
                isPresented: dialogs.isShowing(\.isRenamingMaterial),
                presenting: dialogs.dialog.renamedMaterial
            ) { materialItemID in
                TextField("Title", text: materialTitleBinding)
                Button("Rename") {
                    renameMaterial(materialItemID)
                }
                Button("Cancel", role: .cancel) {
                    dialogs.send(.dismiss)
                }
            }
            .confirmationDialog(
                dialogs.dialog.deletedItems?.count == 1 ? "Delete this item?" : "Delete these items?",
                isPresented: dialogs.isShowing(\.isConfirmingDelete),
                titleVisibility: .visible,
                presenting: dialogs.dialog.deletedItems
            ) { targetItemIDs in
                Button("Delete", role: .destructive) {
                    Task {
                        for itemID in targetItemIDs {
                            imports.send(.deleted(itemID: itemID))
                            await library.apply(.delete(itemID: itemID))
                        }
                    }
                }
            } message: { targetItemIDs in
                Text(
                    targetItemIDs.count == 1
                        ? "Its place, highlights and notes are deleted too."
                        : "Their places, highlights and notes are deleted too."
                )
            }
            .confirmationDialog(
                "Delete this collection?",
                isPresented: dialogs.isShowing(\.isConfirmingAlbumDelete),
                titleVisibility: .visible,
                presenting: dialogs.dialog.deletedAlbum
            ) { collectionName in
                Button("Delete Collection", role: .destructive) {
                    Task {
                        await library.apply(.deleteCollection(collectionName))
                    }
                }
            } message: { _ in
                Text("Items stay in the library.")
            }
    }

    private func sheetContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .environment(library)
            .environment(server)
            .environment(imports)
            .environment(digests)
            .environment(navigation)
            .environment(dialogs)
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: {
                dialogs.dialog.draft
            },
            set: { updatedDraft in
                dialogs.send(.typeAlbumName(updatedDraft))
            }
        )
    }

    private var materialTitleBinding: Binding<String> {
        Binding(
            get: {
                dialogs.dialog.draft
            },
            set: { updatedTitle in
                dialogs.send(.typeMaterialTitle(updatedTitle))
            }
        )
    }

    private func createAlbum(adding itemIDs: [String]?) {
        let collectionName = dialogs.dialog.draft
        Task {
            await library.apply(.createCollection(collectionName))
            if let itemIDs {
                await library.apply(.addToCollection(collectionName, itemIDs: itemIDs))
            }
        }
    }

    private func rename(_ name: String) {
        let updatedCollectionName = dialogs.dialog.draft
        Task {
            await library.apply(.renameCollection(name, to: updatedCollectionName))
        }
    }

    private func renameMaterial(_ itemID: String) {
        let updatedTitle = dialogs.dialog.draft
        Task {
            await library.apply(.renameMaterial(itemID: itemID, title: updatedTitle))
        }
    }
}

private extension LibraryDialog {
    var isAddingLink: Bool {
        if case .addingLink = self {
            return true
        }
        return false
    }

    var isPickingAlbum: Bool {
        if case .pickingAlbum = self {
            return true
        }
        return false
    }

    var isSettings: Bool {
        if case .settings = self {
            return true
        }
        return false
    }

    var isNamingAlbum: Bool {
        if case .namingAlbum = self {
            return true
        }
        return false
    }

    var isRenamingAlbum: Bool {
        if case .renamingAlbum = self {
            return true
        }
        return false
    }

    var isRenamingMaterial: Bool {
        if case .renamingMaterial = self {
            return true
        }
        return false
    }

    var isConfirmingDelete: Bool {
        if case .confirmingDelete = self {
            return true
        }
        return false
    }

    var isConfirmingAlbumDelete: Bool {
        if case .confirmingAlbumDelete = self {
            return true
        }
        return false
    }

    var draft: String {
        switch self {
        case let .namingAlbum(_, draftText),
             let .renamingAlbum(_, draftText),
             let .renamingMaterial(_, _, draftText):
            draftText
        default:
            ""
        }
    }

    var albumItems: [String]?? {
        if case let .namingAlbum(targetItemIDs, _) = self {
            return targetItemIDs
        }
        return nil
    }

    var renamedAlbum: String? {
        if case let .renamingAlbum(collectionName, _) = self {
            return collectionName
        }
        return nil
    }

    var renamedMaterial: String? {
        if case let .renamingMaterial(materialItemID, _, _) = self {
            return materialItemID
        }
        return nil
    }

    var deletedItems: [String]? {
        if case let .confirmingDelete(targetItemIDs) = self {
            return targetItemIDs
        }
        return nil
    }

    var deletedAlbum: String? {
        if case let .confirmingAlbumDelete(collectionName) = self {
            return collectionName
        }
        return nil
    }
}
