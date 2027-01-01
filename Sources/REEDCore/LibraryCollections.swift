import Foundation

public enum LibraryGrouping: String, CaseIterable, Hashable, Sendable {
    case albums, authors, types, months

    public static let storageKey = "collectionGrouping"
}

public enum GroupSort: String, CaseIterable, Hashable, Sendable {
    case standard, name, size, recent, opened

    public static let storageKey = "collectionSort"
}

public enum ItemSort: String, CaseIterable, Hashable, Sendable {
    case newest, oldest, title, opened
}

public enum ItemGrouping: String, CaseIterable, Hashable, Sendable {
    case none, authors, types, months

    var grouping: LibraryGrouping? {
        switch self {
        case .none: nil
        case .authors: .authors
        case .types: .types
        case .months: .months
        }
    }
}

public struct ItemSection: Identifiable, Sendable {
    public let id: String
    public let title: String?
    public let items: [LibraryItem]
}

public struct AlbumSummary: Identifiable, Hashable, Sendable {
    public let grouping: LibraryGrouping
    public let key: String
    public let name: String
    public let count: Int
    public let front: [LibraryItem]

    public var id: String {
        Self.id(grouping, key)
    }

    public static func id(_ grouping: LibraryGrouping, _ key: String) -> String {
        "\(grouping.rawValue):\(key)"
    }
}

public struct AnnotationGroup: Identifiable, Equatable, Sendable {
    public let item: LibraryItem
    public let annotations: [Annotation]

    public var id: String {
        item.id
    }
}
