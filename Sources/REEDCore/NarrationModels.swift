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

public enum NarrationAlignment: String, Codable, Equatable, Sendable {
    case model
    case proportional
    case mixed
}

public struct NarrationWord: Codable, Equatable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double
    public let charStart: Int?
    public let charEnd: Int?

    enum CodingKeys: String, CodingKey {
        case text
        case start
        case end
        case charStart = "char_start"
        case charEnd = "char_end"
    }

    public init(
        text: String,
        start: Double,
        end: Double,
        charStart: Int? = nil,
        charEnd: Int? = nil
    ) {
        self.text = text
        self.start = start
        self.end = end
        self.charStart = charStart
        self.charEnd = charEnd
    }
}

public struct NarrationSegment: Codable, Equatable, Sendable {
    public let piece: Int
    public let start: Double
    public let end: Double
    public let text: String
    public let alignment: NarrationAlignment?
    public let words: [NarrationWord]

    enum CodingKeys: String, CodingKey {
        case piece
        case start
        case end
        case text
        case alignment
        case words
    }

    public init(
        piece: Int,
        start: Double,
        end: Double,
        text: String,
        alignment: NarrationAlignment? = nil,
        words: [NarrationWord] = []
    ) {
        self.piece = piece
        self.start = start
        self.end = end
        self.text = text
        self.alignment = alignment
        self.words = words
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        piece = try container.decode(Int.self, forKey: .piece)
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        text = try container.decode(String.self, forKey: .text)
        alignment = try container.decodeIfPresent(NarrationAlignment.self, forKey: .alignment)
        words = try container.decodeIfPresent([NarrationWord].self, forKey: .words) ?? []
    }
}

public struct NarrationTimeline: Codable, Equatable, Sendable {
    public let itemID: String
    public let model: String
    public let duration: Double
    public let format: String
    public let alignment: NarrationAlignment?
    public let segments: [NarrationSegment]

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case model
        case duration
        case format
        case alignment
        case segments
    }

    public init(
        itemID: String,
        model: String,
        duration: Double,
        format: String,
        alignment: NarrationAlignment? = nil,
        segments: [NarrationSegment]
    ) {
        self.itemID = itemID
        self.model = model
        self.duration = duration
        self.format = format
        self.alignment = alignment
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
