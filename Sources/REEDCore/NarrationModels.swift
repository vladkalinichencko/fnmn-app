import Foundation

public struct NarrationBlock: Codable, Equatable, Sendable {
    public let index: Int
    public let text: String

    public init(index: Int, text: String) {
        self.index = index
        self.text = text
    }
}

public struct NarrationRequest: Codable, Equatable, Sendable {
    public let itemID: String
    public let title: String
    public let blocks: [NarrationBlock]
    public let voice: String?

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case title
        case blocks
        case voice
    }

    public init(itemID: String, title: String, blocks: [NarrationBlock], voice: String? = nil) {
        self.itemID = itemID
        self.title = title
        self.blocks = blocks
        self.voice = voice
    }
}

public struct NarrationSegment: Codable, Equatable, Sendable {
    public let piece: Int
    public let start: Double
    public let end: Double
    public let text: String

    public init(piece: Int, start: Double, end: Double, text: String) {
        self.piece = piece
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct NarrationTimeline: Codable, Equatable, Sendable {
    public let itemID: String
    public let model: String
    public let duration: Double
    public let format: String
    public let segments: [NarrationSegment]

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case model
        case duration
        case format
        case segments
    }

    public init(
        itemID: String,
        model: String,
        duration: Double,
        format: String,
        segments: [NarrationSegment]
    ) {
        self.itemID = itemID
        self.model = model
        self.duration = duration
        self.format = format
        self.segments = segments
    }
}

public struct NarrationStatus: Codable, Equatable, Sendable {
    public let available: Bool
    public let model: String?
    public let backend: String?
    public let reason: String?

    public init(
        available: Bool,
        model: String? = nil,
        backend: String? = nil,
        reason: String? = nil
    ) {
        self.available = available
        self.model = model
        self.backend = backend
        self.reason = reason
    }
}
