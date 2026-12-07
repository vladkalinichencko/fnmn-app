import Foundation

public enum LibraryChange: Codable, Equatable, Sendable {
    case setArchived(Bool, itemID: String)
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
}

extension LibrarySnapshot {
    public func applying(_ change: LibraryChange, at date: Date = .now) throws -> LibrarySnapshot {
        var next = self
        switch change {
        case let .setArchived(isArchived, itemID):
            next.archived.removeAll { $0 == itemID }
            if isArchived { next.archived.append(itemID) }
        case let .createCollection(name):
            next.albums.append(try next.freshAlbumName(name))
        case let .renameCollection(name, newName):
            let newName = try next.freshAlbumName(newName, replacing: name)
            next.albums = next.albums.map { $0 == name ? newName : $0 }
            next.placements = next.placements.mapValues { names in
                LibrarySnapshot.ordered(names.map { $0 == name ? newName : $0 })
            }
        case let .deleteCollection(name):
            next.albums.removeAll { $0 == name }
            next.placements = next.placements.mapValues { names in
                LibrarySnapshot.ordered(names.filter { $0 != name })
            }
        case let .addToCollection(name, itemIDs):
            for itemID in itemIDs { next.place(itemID, in: [name]) }
        case let .removeFromCollection(name, itemID):
            next.placements[itemID] = LibrarySnapshot.ordered(next.albums(of: itemID).filter { $0 != name })
        case let .mark(mark, target):
            next.annotations = next.annotations.marking(mark, at: target, date: date)
        case let .unmark(mark, target):
            next.annotations = next.annotations.unmarking(mark, at: target, date: date)
        case let .note(text, target):
            next.annotations = next.annotations.noting(text, at: target, date: date)
        case let .removeAnnotation(id):
            next.annotations.removeAll { $0.id == id }
        case let .renameMaterial(itemID, title):
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                throw LibraryError.emptyMaterialTitle
            }
            next.titles[itemID] = title
            if let index = next.articles.firstIndex(where: { $0.material.id == itemID }) {
                next.articles[index] = next.articles[index].renamed(to: title)
            }
        case let .delete(itemID):
            let page = articles.first { $0.material.id == itemID }?.material.sourceURL.map(SourceIndex.key)
            next.articles.removeAll { $0.material.id == itemID }
            next.forgetMarks(of: itemID)
            next.placements[itemID] = nil
            next.archived.removeAll { $0 == itemID }
            next.addedAt[itemID] = nil
            next.articleRevisions[itemID] = nil
            next.titles[itemID] = nil
            next.deletedAt[itemID] = date
            if let page {
                next.deletedAt["page:\(page)"] = date
            }
        }
        return next
    }

    private func freshAlbumName(_ name: String, replacing current: String? = nil) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LibraryError.emptyAlbumName }
        guard name == current || !albums.contains(name) else { throw LibraryError.albumNameTaken(name) }
        return name
    }
}
