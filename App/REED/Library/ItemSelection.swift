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

    func begin() {
        selected = []
    }

    func end() {
        selected = nil
    }

    func contains(_ id: String) -> Bool {
        selected?.contains(id) ?? false
    }

    func toggle(_ id: String) {
        guard var ids = selected else {
            return
        }
        if ids.contains(id) {
            ids.remove(id)
        } else {
            ids.insert(id)
        }
        selected = ids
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
        let items = selection.ids.compactMap { library.queries.item($0) }
        content
            .environment(\.itemSelection, selection)
            .toolbar {
                if selection.isSelecting, !items.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Actions", systemImage: "ellipsis.circle") {
                            ItemActions(items: items, album: album)
                        }
                    }
                }
                if selection.isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") { selection.end() }
                    }
                }
                if !selection.isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Select", systemImage: "checkmark.circle") { selection.begin() }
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
