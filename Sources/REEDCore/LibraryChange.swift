import Foundation

public enum LibraryChange: Codable, Equatable, Sendable {
    case createCollection(String)
    case renameCollection(String, to: String)
    case deleteCollection(String)
    case addToCollection(String, itemIDs: [String])
    case removeFromCollection(String, itemID: String)
    case mark(TextMark, AnnotationTarget)
    case unmark(TextMark, AnnotationTarget)
    case note(String, AnnotationTarget)
    case removeAnnotation(UUID)
    case renameMaterial(itemID: String, title: String)
    case delete(itemID: String)

    public var isAnnotationOnly: Bool {
        switch self {
        case .mark, .unmark, .note, .removeAnnotation:
            true
        case .createCollection,
             .renameCollection,
             .deleteCollection,
             .addToCollection,
             .removeFromCollection,
             .renameMaterial,
             .delete:
            false
        }
    }
}

extension LibrarySnapshot {
    public func applying(_ change: LibraryChange, at date: Date = .now) throws -> LibrarySnapshot {
        var updatedSnapshot = self
        switch change {
        case let .createCollection(name):
            try applyCollection(&updatedSnapshot, action: .create(name))
        case let .renameCollection(name, newName):
            try applyCollection(&updatedSnapshot, action: .rename(name, to: newName))
        case let .deleteCollection(name):
            try applyCollection(&updatedSnapshot, action: .delete(name))
        case let .addToCollection(name, itemIDs):
            try applyCollection(&updatedSnapshot, action: .add(name, itemIDs: itemIDs))
        case let .removeFromCollection(name, itemID):
            try applyCollection(&updatedSnapshot, action: .remove(name, itemID: itemID))
        case let .mark(mark, target):
            LibraryAnnotations.reduce(&updatedSnapshot.annotations, action: .mark(mark, target, date: date))
        case let .unmark(mark, target):
            LibraryAnnotations.reduce(&updatedSnapshot.annotations, action: .unmark(mark, target, date: date))
        case let .note(text, target):
            LibraryAnnotations.reduce(&updatedSnapshot.annotations, action: .note(text, target, date: date))
        case let .removeAnnotation(id):
            LibraryAnnotations.reduce(&updatedSnapshot.annotations, action: .remove(id))
        case let .renameMaterial(itemID, title):
            try LibraryMaterials.reduce(&updatedSnapshot, action: .rename(itemID: itemID, title: title))
        case let .delete(itemID):
            try LibraryMaterials.reduce(&updatedSnapshot, action: .delete(itemID: itemID, date: date))
        }
        return updatedSnapshot
    }

    private func applyCollection(
        _ snapshot: inout LibrarySnapshot,
        action: LibraryCollections.Action
    ) throws {
        var collectionState = LibraryCollections.State(
            albums: snapshot.albums,
            placements: snapshot.placements
        )
        try LibraryCollections.reduce(&collectionState, action: action)
        snapshot.albums = collectionState.albums
        snapshot.placements = collectionState.placements
    }

    mutating func delete(_ itemID: String, at date: Date) {
        let sourcePageKey = articles
            .first { $0.material.id == itemID }?
            .material.sourceURL
            .map(SourceIndex.key)
        articles.removeAll { $0.material.id == itemID }
        forgetMarks(of: itemID)
        placements[itemID] = nil
        addedAt[itemID] = nil
        articleRevisions[itemID] = nil
        titles[itemID] = nil
        deletedAt[itemID] = date
        if let sourcePageKey, !itemID.hasPrefix("link:") {
            deletedAt["page:\(sourcePageKey)"] = date
        }
    }
}
