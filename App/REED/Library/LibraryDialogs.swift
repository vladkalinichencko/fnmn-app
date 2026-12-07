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
    case let .addLink(draft): .addingLink(draft)
    case .pickFile: .pickingFile
    case let .nameAlbum(itemIDs): .namingAlbum(adding: itemIDs, draft: "")
    case let .renameAlbum(name): .renamingAlbum(name: name, draft: name)
    case let .typeAlbumName(text):
        switch dialog {
        case let .namingAlbum(adding, _): .namingAlbum(adding: adding, draft: text)
        case let .renamingAlbum(name, _): .renamingAlbum(name: name, draft: text)
        default: dialog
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
    case let .pickAlbum(itemIDs): .pickingAlbum(itemIDs: itemIDs)
    case let .confirmDelete(itemIDs): .confirmingDelete(itemIDs: itemIDs)
    case let .confirmAlbumDelete(name): .confirmingAlbumDelete(name)
    case let .openSettings(pane): .settings(pane)
    case .dismiss: .none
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
        Binding(get: { matches(self.dialog) }, set: { if !$0, matches(self.dialog) { self.send(.dismiss) } })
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
            .sheet(isPresented: dialogs.isShowing { if case .addingLink = $0 { true } else { false } }) {
                if case let .addingLink(draft) = dialogs.dialog {
                    sheetContent { LinkSheet(initial: draft) }
                }
            }
            .fileImporter(
                isPresented: dialogs.isShowing { $0 == .pickingFile },
                allowedContentTypes: [.item]
            ) { result in
                guard case let .success(url) = result else { return }
                imports.send(.submit(.file(url), id: UUID()))
            }
            .sheet(isPresented: dialogs.isShowing { if case .pickingAlbum = $0 { true } else { false } }) {
                if case let .pickingAlbum(itemIDs) = dialogs.dialog {
                    sheetContent { AlbumPicker(itemIDs: itemIDs) }
                }
            }
            .sheet(isPresented: dialogs.isShowing { if case .settings = $0 { true } else { false } }) {
                if case let .settings(pane) = dialogs.dialog {
                    sheetContent { SettingsScreen(pane: pane) }
                        .presentationDetents([.medium, .large])
                }
            }
            .alert("New Collection", isPresented: dialogs.isShowing { if case .namingAlbum = $0 { true } else { false } }, presenting: dialogs.dialog.albumItems) { itemIDs in
                TextField("Name", text: draftBinding)
                Button("Create") { createAlbum(adding: itemIDs) }
                Button("Cancel", role: .cancel) { dialogs.send(.dismiss) }
            }
            .alert("Rename Collection", isPresented: dialogs.isShowing { if case .renamingAlbum = $0 { true } else { false } }, presenting: dialogs.dialog.renamedAlbum) { name in
                TextField("Name", text: draftBinding)
                Button("Rename") { rename(name) }
                Button("Cancel", role: .cancel) { dialogs.send(.dismiss) }
            }
            .alert("Rename Material", isPresented: dialogs.isShowing {
                if case .renamingMaterial = $0 {
                    return true
                }
                return false
            }, presenting: dialogs.dialog.renamedMaterial) { itemID in
                TextField("Title", text: materialTitleBinding)
                Button("Rename") {
                    renameMaterial(itemID)
                }
                Button("Cancel", role: .cancel) {
                    dialogs.send(.dismiss)
                }
            }
            .confirmationDialog(
                dialogs.dialog.deletedItems?.count == 1 ? "Delete this item?" : "Delete these items?",
                isPresented: dialogs.isShowing { if case .confirmingDelete = $0 { true } else { false } },
                titleVisibility: .visible,
                presenting: dialogs.dialog.deletedItems
            ) { itemIDs in
                Button("Delete", role: .destructive) {
                    Task {
                        for itemID in itemIDs {
                            imports.send(.deleted(itemID: itemID))
                            await library.apply(.delete(itemID: itemID))
                        }
                    }
                }
            } message: { itemIDs in
                Text(itemIDs.count == 1 ? "Its place, highlights and notes are deleted too." : "Their places, highlights and notes are deleted too.")
            }
            .confirmationDialog(
                "Delete this collection?",
                isPresented: dialogs.isShowing { if case .confirmingAlbumDelete = $0 { true } else { false } },
                titleVisibility: .visible,
                presenting: dialogs.dialog.deletedAlbum
            ) { name in
                Button("Delete Collection", role: .destructive) { Task { await library.apply(.deleteCollection(name)) } }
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
        Binding(get: { dialogs.dialog.draft }, set: { dialogs.send(.typeAlbumName($0)) })
    }

    private var materialTitleBinding: Binding<String> {
        Binding(
            get: { dialogs.dialog.draft },
            set: { dialogs.send(.typeMaterialTitle($0)) }
        )
    }

    private func createAlbum(adding itemIDs: [String]?) {
        let name = dialogs.dialog.draft
        Task {
            await library.apply(.createCollection(name))
            if let itemIDs {
                await library.apply(.addToCollection(name, itemIDs: itemIDs))
            }
        }
    }

    private func rename(_ name: String) {
        let newName = dialogs.dialog.draft
        Task { await library.apply(.renameCollection(name, to: newName)) }
    }

    private func renameMaterial(_ itemID: String) {
        let newTitle = dialogs.dialog.draft
        Task {
            await library.apply(.renameMaterial(itemID: itemID, title: newTitle))
        }
    }
}

private extension LibraryDialog {
    var draft: String {
        switch self {
        case let .namingAlbum(_, draft), let .renamingAlbum(_, draft), let .renamingMaterial(_, _, draft): draft
        default: ""
        }
    }

    var albumItems: [String]?? {
        if case let .namingAlbum(itemIDs, _) = self {
            return itemIDs
        }
        return nil
    }

    var renamedAlbum: String? {
        if case let .renamingAlbum(name, _) = self {
            return name
        }
        return nil
    }

    var renamedMaterial: String? {
        if case let .renamingMaterial(itemID, _, _) = self {
            return itemID
        }
        return nil
    }

    var deletedItems: [String]? {
        if case let .confirmingDelete(itemIDs) = self {
            return itemIDs
        }
        return nil
    }

    var deletedAlbum: String? {
        if case let .confirmingAlbumDelete(name) = self { name } else { nil }
    }
}
