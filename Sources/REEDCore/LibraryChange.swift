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

    public var isAnnotationOnly: Bool {
        switch self {
        case .mark, .unmark, .note, .removeAnnotation:
            true
        case .setArchived,
             .createCollection,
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
        case let .setArchived(isArchived, itemID):
            updatedSnapshot.archived.removeAll { $0 == itemID }
            if isArchived {
                updatedSnapshot.archived.append(itemID)
            }

        case let .createCollection(name):
            updatedSnapshot.albums.append(try updatedSnapshot.freshAlbumName(name))

        case let .renameCollection(name, newName):
            let validatedName = try updatedSnapshot.freshAlbumName(newName, replacing: name)
            updatedSnapshot.albums = updatedSnapshot.albums.map { $0 == name ? validatedName : $0 }
            updatedSnapshot.placements = updatedSnapshot.placements.mapValues { collectionNames in
                LibrarySnapshot.ordered(collectionNames.map { $0 == name ? validatedName : $0 })
            }

        case let .deleteCollection(name):
            updatedSnapshot.albums.removeAll { $0 == name }
            updatedSnapshot.placements = updatedSnapshot.placements.mapValues { collectionNames in
                LibrarySnapshot.ordered(collectionNames.filter { $0 != name })
            }

        case let .addToCollection(name, itemIDs):
            for itemID in itemIDs {
                updatedSnapshot.place(itemID, in: [name])
            }

        case let .removeFromCollection(name, itemID):
            updatedSnapshot.placements[itemID] = LibrarySnapshot.ordered(
                updatedSnapshot.albums(of: itemID).filter { $0 != name }
            )

        case let .mark(mark, target):
            updatedSnapshot.annotations = updatedSnapshot.annotations.marking(mark, at: target, date: date)

        case let .unmark(mark, target):
            updatedSnapshot.annotations = updatedSnapshot.annotations.unmarking(mark, at: target, date: date)

        case let .note(text, target):
            updatedSnapshot.annotations = updatedSnapshot.annotations.noting(text, at: target, date: date)

        case let .removeAnnotation(id):
            updatedSnapshot.annotations.removeAll { $0.id == id }

        case let .renameMaterial(itemID, title):
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                throw LibraryError.emptyMaterialTitle
            }
            updatedSnapshot.titles[itemID] = trimmedTitle
            if let articleIndex = updatedSnapshot.articles.firstIndex(where: { $0.material.id == itemID }) {
                updatedSnapshot.articles[articleIndex] = updatedSnapshot.articles[articleIndex].renamed(to: trimmedTitle)
            }

        case let .delete(itemID):
            let sourcePageKey = articles
                .first { $0.material.id == itemID }?
                .material.sourceURL
                .map(SourceIndex.key)
            updatedSnapshot.articles.removeAll { $0.material.id == itemID }
            updatedSnapshot.forgetMarks(of: itemID)
            updatedSnapshot.placements[itemID] = nil
            updatedSnapshot.archived.removeAll { $0 == itemID }
            updatedSnapshot.addedAt[itemID] = nil
            updatedSnapshot.articleRevisions[itemID] = nil
            updatedSnapshot.titles[itemID] = nil
            updatedSnapshot.deletedAt[itemID] = date
            if let sourcePageKey {
                updatedSnapshot.deletedAt["page:\(sourcePageKey)"] = date
            }
        }
        return updatedSnapshot
    }

    private func freshAlbumName(_ name: String, replacing current: String? = nil) throws -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LibraryError.emptyAlbumName
        }
        guard trimmedName == current || !albums.contains(trimmedName) else {
            throw LibraryError.albumNameTaken(trimmedName)
        }
        return trimmedName
    }
}
