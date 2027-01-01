import CorePrimitives
import Foundation

public enum LibraryCollections: ThrowingFeatureReducer {
    public struct State: Equatable, Sendable {
        public var albums: [String]
        public var placements: [String: [String]]

        public init(albums: [String] = [], placements: [String: [String]] = [:]) {
            self.albums = albums
            self.placements = placements
        }
    }

    public enum Action: Equatable, Sendable {
        case create(String)
        case rename(String, to: String)
        case delete(String)
        case add(String, itemIDs: [String])
        case remove(String, itemID: String)
    }

    public static func reduce(_ state: inout State, action: Action) throws {
        switch action {
        case let .create(name):
            state.albums.append(try freshAlbumName(name, in: state.albums))

        case let .rename(name, newName):
            let validatedName = try freshAlbumName(newName, in: state.albums, replacing: name)
            state.albums = state.albums.map { $0 == name ? validatedName : $0 }
            state.placements = state.placements.mapValues { collectionNames in
                LibrarySnapshot.ordered(collectionNames.map { $0 == name ? validatedName : $0 })
            }

        case let .delete(name):
            state.albums.removeAll { $0 == name }
            state.placements = state.placements.mapValues { collectionNames in
                LibrarySnapshot.ordered(collectionNames.filter { $0 != name })
            }

        case let .add(name, itemIDs):
            let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                return
            }
            if !state.albums.contains(cleaned) {
                state.albums.append(cleaned)
            }
            for itemID in itemIDs {
                let current = state.placements[itemID] ?? []
                state.placements[itemID] = LibrarySnapshot.ordered(current + [cleaned])
            }

        case let .remove(name, itemID):
            let current = state.placements[itemID] ?? []
            state.placements[itemID] = LibrarySnapshot.ordered(current.filter { $0 != name })
        }
    }

    private static func freshAlbumName(
        _ name: String,
        in albums: [String],
        replacing current: String? = nil
    ) throws -> String {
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

public enum LibraryAnnotations: FeatureReducer {
    public enum Action: Equatable, Sendable {
        case mark(TextMark, AnnotationTarget, date: Date)
        case unmark(TextMark, AnnotationTarget, date: Date)
        case note(String, AnnotationTarget, date: Date)
        case remove(UUID)
    }

    public static func reduce(_ annotations: inout [Annotation], action: Action) {
        switch action {
        case let .mark(mark, target, date):
            annotations = annotations.marking(mark, at: target, date: date)

        case let .unmark(mark, target, date):
            annotations = annotations.unmarking(mark, at: target, date: date)

        case let .note(text, target, date):
            annotations = annotations.noting(text, at: target, date: date)

        case let .remove(id):
            annotations.removeAll { $0.id == id }
        }
    }
}

public enum LibraryMaterials: ThrowingFeatureReducer {
    public enum Action: Equatable, Sendable {
        case rename(itemID: String, title: String)
        case delete(itemID: String, date: Date)
    }

    public static func reduce(_ snapshot: inout LibrarySnapshot, action: Action) throws {
        switch action {
        case let .rename(itemID, title):
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                throw LibraryError.emptyMaterialTitle
            }
            snapshot.titles[itemID] = trimmedTitle
            if let articleIndex = snapshot.articles.firstIndex(where: { $0.material.id == itemID }) {
                snapshot.articles[articleIndex] = snapshot.articles[articleIndex].renamed(to: trimmedTitle)
            }

        case let .delete(itemID, date):
            snapshot.delete(itemID, at: date)
        }
    }
}
