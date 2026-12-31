import Foundation

public enum ItemStatus: Equatable, Sendable {
    case unread
    case started
    case read

    public var isRead: Bool {
        self == .read
    }

    public var isStarted: Bool {
        self == .started
    }

    public var canMarkReadAndAdvance: Bool {
        !isRead
    }
}

public struct ReadingProgress: Codable, Equatable, Sendable {
    public var positions: [String: ReadingPosition] = [:]
    public var readThrough: [String: Int] = [:]
    public var readings: [String: MaterialReading] = [:]
    public var folded: [String: [Int]] = [:]
    public var lines: [String: ReadingLine] = [:]
    public var groupsOpened: [String: Date] = [:]

    public init() {
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        positions = try container.decode([String: ReadingPosition].self, forKey: .positions)
        readThrough = try container.decode([String: Int].self, forKey: .readThrough)
        readings = try container.decode([String: MaterialReading].self, forKey: .readings)
        folded = try container.decodeIfPresent([String: [Int]].self, forKey: .folded) ?? [:]
        lines = try container.decodeIfPresent([String: ReadingLine].self, forKey: .lines) ?? [:]
        groupsOpened = try container.decodeIfPresent([String: Date].self, forKey: .groupsOpened) ?? [:]
    }

    public func applying(_ change: ProgressChange, at date: Date = .now) -> ReadingProgress {
        var next = self
        switch change {
        case let .open(itemID):
            next.readings[itemID, default: MaterialReading()].openedAt = date
        case let .openGroup(id):
            next.groupsOpened[id] = date
        case let .setRead(isRead, itemID):
            next.readings[itemID, default: MaterialReading()].isRead = isRead
        case let .savePosition(position, itemID, progress):
            next.positions[itemID] = position
            next.readings[itemID, default: MaterialReading()].progress = progress
        case let .readThrough(piece, itemID):
            next.readThrough[itemID] = piece
        case let .line(line, itemID):
            next.lines[itemID] = line
        case let .reset(itemID):
            next.positions[itemID] = nil
            next.readThrough[itemID] = nil
            next.lines[itemID] = nil
            next.readings[itemID] = nil
        case let .fold(headings, itemID):
            next.folded[itemID] = headings
        case let .restart(itemID):
            next.positions[itemID] = nil
            next.readThrough[itemID] = nil
            next.lines[itemID] = nil
            next.folded[itemID] = nil
        case let .forget(itemID):
            next.positions[itemID] = nil
            next.readThrough[itemID] = nil
            next.lines[itemID] = nil
            next.folded[itemID] = nil
            next.readings[itemID] = nil
        }
        return next
    }

    public var readIDs: Set<String> {
        Set(readings.compactMap { itemID, reading in
            reading.isRead ? itemID : nil
        })
    }

    public func status(of itemID: String) -> ItemStatus {
        if readings[itemID]?.isRead == true {
            return .read
        }
        if readings[itemID]?.openedAt != nil || positions[itemID] != nil || readThrough[itemID] != nil {
            return .started
        }
        return .unread
    }

    public func isPieceRead(_ piece: Int, of itemID: String, current: Int?) -> Bool {
        if readings[itemID]?.isRead == true {
            return true
        }
        if let readThroughPiece = readThrough[itemID], piece <= readThroughPiece {
            return true
        }
        if let readingLine = lines[itemID], piece < readingLine.piece {
            return true
        }
        guard let current else {
            return false
        }
        return piece < current
    }

    public func readShare(of piece: Int, in itemID: String, line: ReadingLine) -> Double {
        if readings[itemID]?.isRead == true || piece < line.piece {
            return 1
        }
        return piece == line.piece ? line.fraction : 0
    }

    public func openingPiece(of itemID: String, place: Int?, count: Int) -> Int? {
        if readings[itemID]?.isRead == true {
            return place
        }
        let nextPiece = readThrough[itemID].map { $0 + 1 }
        guard let openingCandidate = [place, nextPiece].compactMap(\.self).max() else {
            return nil
        }
        return min(openingCandidate, max(count - 1, 0))
    }
}

public enum ProgressChange: Codable, Equatable, Sendable {
    case open(itemID: String)
    case openGroup(id: String)
    case setRead(Bool, itemID: String)
    case savePosition(ReadingPosition, itemID: String, progress: Double)
    case readThrough(piece: Int?, itemID: String)
    case line(ReadingLine?, itemID: String)
    case fold([Int], itemID: String)
    case reset(itemID: String)
    case restart(itemID: String)
    case forget(itemID: String)
}

public struct ReadingLine: Codable, Equatable, Hashable, Sendable {
    public var piece: Int
    public var fraction: Double

    public init(piece: Int, fraction: Double) {
        self.piece = piece
        self.fraction = fraction
    }

    public static func merged(_ lines: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var mergedRanges: [ClosedRange<Double>] = []
        let sortedRanges = lines
            .filter { $0.upperBound > $0.lowerBound }
            .sorted { $0.lowerBound < $1.lowerBound }

        for range in sortedRanges {
            if let lastRange = mergedRanges.last, range.lowerBound < lastRange.upperBound - 1 {
                mergedRanges[mergedRanges.count - 1] = lastRange.lowerBound...max(lastRange.upperBound, range.upperBound)
            } else {
                mergedRanges.append(range)
            }
        }
        return mergedRanges
    }

    public static func stops(within content: ClosedRange<Double>, lines: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let boundaryRanges = [content.lowerBound...content.lowerBound] + lines + [content.upperBound...content.upperBound]
        return zip(boundaryRanges.indices, boundaryRanges.indices.dropFirst()).compactMap { aboveIndex, belowIndex in
            let gapTop = boundaryRanges[aboveIndex].upperBound
            let gapBottom = boundaryRanges[belowIndex].lowerBound
            if gapBottom - gapTop > 80 {
                return (gapTop + 8)...(gapBottom - 8)
            }
            let midpoint = (gapTop + gapBottom) / 2
            return aboveIndex == 0 || belowIndex == boundaryRanges.count - 1 ? nil : midpoint...midpoint
        }
    }

    public static func nearest(to y: Double, in stops: [ClosedRange<Double>]) -> Double? {
        stops.map { min(max(y, $0.lowerBound), $0.upperBound) }.min { abs($0 - y) < abs($1 - y) }
    }
}

extension LibrarySnapshot {
    public func progressChanges(since previous: LibrarySnapshot) -> [ProgressChange] {
        let currentDigestByID = Dictionary(articles.map { ($0.material.id, $0.textDigest) }, uniquingKeysWith: { $1 })
        var changes: [ProgressChange] = []
        for article in previous.articles {
            let materialID = article.material.id
            if let currentDigest = currentDigestByID[materialID] {
                if currentDigest != article.textDigest {
                    changes.append(.restart(itemID: materialID))
                }
            } else {
                changes.append(.forget(itemID: materialID))
            }
        }
        return changes
    }

    public func continuedID(_ progress: ReadingProgress) -> String? {
        let knownMaterialIDs = Set(articles.map(\.material.id))
        let openedMaterials = progress.readings.compactMap { materialID, reading -> (String, Date)? in
            guard let openedAt = reading.openedAt,
                  knownMaterialIDs.contains(materialID) else {
                return nil
            }
            guard progress.status(of: materialID).isStarted else {
                return nil
            }
            return (materialID, openedAt)
        }
        if let latestMaterialID = openedMaterials.max(by: { $0.1 < $1.1 })?.0 {
            return latestMaterialID
        }
        let startedArticles = articles.filter {
            progress.status(of: $0.material.id).isStarted
        }
        return startedArticles.first { progress.positions[$0.material.id] != nil }?.material.id
    }
}
