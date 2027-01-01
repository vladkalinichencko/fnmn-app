import REEDDesignSystem
import SwiftUI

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
                        Menu("Actions", systemImage: "ellipsis") {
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
            if selection.contains(itemID) {
                REEDCornerBadge(systemImage: "checkmark.circle.fill", foregroundStyle: REEDColor.accent)
            } else {
                REEDCornerBadge(systemImage: "circle", foregroundStyle: .secondary)
            }
        }
    }
}
