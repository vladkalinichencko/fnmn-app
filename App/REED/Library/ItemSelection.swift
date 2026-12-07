import SwiftUI

@MainActor @Observable
final class ItemSelection {
    private(set) var selected: Set<String>?

    var isSelecting: Bool {
        selected != nil
    }

    var ids: Set<String> {
        selected ?? []
    }

    func toggleFromMenu(_ id: String) {
        withAnimation(.snappy) {
            if selected == nil {
                selected = [id]
            } else {
                toggle(id)
            }
        }
    }

    func end() {
        withAnimation(.snappy) {
            selected = nil
        }
    }

    func contains(_ id: String) -> Bool {
        selected?.contains(id) ?? false
    }

    func toggle(_ id: String) {
        guard var updatedIDs = selected else {
            return
        }
        if updatedIDs.contains(id) {
            updatedIDs.remove(id)
        } else {
            updatedIDs.insert(id)
        }
        selected = updatedIDs
    }
}

extension EnvironmentValues {
    @Entry var itemSelection: ItemSelection?
}

extension View {
    func itemSelection(album: String? = nil) -> some View {
        modifier(ItemSelectionModifier(album: album))
    }
}

private struct ItemSelectionModifier: ViewModifier {
    var album: String?
    @State private var selection = ItemSelection()
    @Environment(LibraryModel.self) private var library

    func body(content: Content) -> some View {
        let selectedItems = selection.ids.compactMap { itemID in
            library.queries.item(itemID)
        }

        content
            .environment(\.itemSelection, selection)
            .toolbar {
                if selection.isSelecting, !selectedItems.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Actions", systemImage: "ellipsis.circle") {
                            ItemActions(items: selectedItems, album: album)
                        }
                    }
                }
                if selection.isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") {
                            selection.end()
                        }
                    }
                }
            }
    }
}

struct SelectionMark: View {
    let itemID: String
    @Environment(\.itemSelection) private var selection

    var body: some View {
        if let selection, selection.isSelecting {
            Group {
                if selection.contains(itemID) {
                    mark("checkmark.circle.fill").foregroundStyle(.tint)
                } else {
                    mark("circle").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func mark(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3.weight(.semibold))
            .padding(7)
            .background(.ultraThinMaterial, in: .circle)
            .padding(6)
    }
}
