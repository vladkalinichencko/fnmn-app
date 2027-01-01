import REEDDesignSystem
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
