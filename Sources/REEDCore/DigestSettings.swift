import Foundation

public struct DigestSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var hours: [Int] {
        didSet {
            let normalized = Self.normalizedHours(hours)
            if hours != normalized {
                hours = normalized
            }
        }
    }
    public var threshold: Double
    public var limit: Int
    public var networks: [String: Network]
    public var sources: [String: Source]

    public struct Network: Codable, Equatable, Sendable {
        public var recommendations: Bool
        public var topics: [String]
        public var threshold: Double?
        public var limit: Int?

        public init(
            recommendations: Bool = false,
            topics: [String] = [],
            threshold: Double? = nil,
            limit: Int? = nil
        ) {
            self.recommendations = recommendations
            self.topics = topics
            self.threshold = threshold
            self.limit = limit
        }

        private enum CodingKeys: String, CodingKey {
            case recommendations, topics, threshold, limit
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            recommendations = try container.decodeIfPresent(Bool.self, forKey: .recommendations) ?? false
            topics = try container.decodeIfPresent([String].self, forKey: .topics) ?? []
            threshold = try container.decodeIfPresent(Double.self, forKey: .threshold)
            limit = try container.decodeIfPresent(Int.self, forKey: .limit)
        }
    }

    public struct Source: Codable, Equatable, Sendable {
        public var topics: [String]
        public var threshold: Double?
        public var limit: Int?

        public init(topics: [String] = [], threshold: Double? = nil, limit: Int? = nil) {
            self.topics = topics
            self.threshold = threshold
            self.limit = limit
        }

        private enum CodingKeys: String, CodingKey {
            case topics, threshold, limit
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            topics = try container.decodeIfPresent([String].self, forKey: .topics) ?? []
            threshold = try container.decodeIfPresent(Double.self, forKey: .threshold)
            limit = try container.decodeIfPresent(Int.self, forKey: .limit)
        }
    }

    public static let fileName = "digest-settings.json"

    public init(
        enabled: Bool = true,
        hours: [Int] = [8, 20],
        threshold: Double = 0.5,
        limit: Int = 40,
        networks: [String: Network] = [:],
        sources: [String: Source] = [:]
    ) {
        self.enabled = enabled
        self.hours = Self.normalizedHours(hours)
        self.threshold = threshold
        self.limit = limit
        self.networks = networks
        self.sources = sources
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hours, threshold, limit, networks, sources
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        let decodedHours = try container.decodeIfPresent([Int].self, forKey: .hours) ?? [8, 20]
        hours = Self.normalizedHours(decodedHours)
        threshold = try container.decodeIfPresent(Double.self, forKey: .threshold) ?? 0.5
        limit = try container.decodeIfPresent(Int.self, forKey: .limit) ?? 40
        networks = try container.decodeIfPresent([String: Network].self, forKey: .networks) ?? [:]
        sources = try container.decodeIfPresent([String: Source].self, forKey: .sources) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(hours, forKey: .hours)
        try container.encode(threshold, forKey: .threshold)
        try container.encode(limit, forKey: .limit)
        try container.encode(networks, forKey: .networks)
        try container.encode(sources, forKey: .sources)
    }

    public static func normalizedHours(_ rawHours: [Int]) -> [Int] {
        var uniqueHours = Set<Int>()
        for hour in rawHours {
            uniqueHours.insert(min(max(hour, 0), 23))
        }
        return uniqueHours.sorted()
    }

    public static func load(from folder: URL) -> DigestSettings {
        let settingsURL = folder.appending(path: fileName)
        guard let settingsData = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(DigestSettings.self, from: settingsData) else {
            return DigestSettings()
        }
        return settings
    }

    public func save(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: folder.appending(path: Self.fileName), options: .atomic)
    }
}
