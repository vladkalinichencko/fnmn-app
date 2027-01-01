import CryptoKit
import Foundation

public struct PerArticleState: Codable, Equatable, Sendable {
    public var itemID: String
    public var position: ReadingPosition?
    public var positionUpdatedAt: Date?
    public var progress: Double?
    public var lastOpened: Date?
    public var lastOpenedUpdatedAt: Date?
    public var readThrough: Int?
    public var readThroughUpdatedAt: Date?
    public var isRead: Bool
    public var isReadUpdatedAt: Date?
    public var folded: [Int]
    public var foldedUpdatedAt: Date?
    public var readingLine: ReadingLine?
    public var readingLineUpdatedAt: Date?
    public var annotations: [Annotation]
    public var deletedAnnotationTimestamps: [UUID: Date]
    public var collections: [String]?
    public var collectionsUpdatedAt: Date?
    public var customTitle: String?
    public var customTitleUpdatedAt: Date?
    public var addedAt: Date?
    public var resetAt: Date?
    public var deletedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case itemID
        case position
        case positionUpdatedAt
        case progress
        case lastOpened
        case lastOpenedUpdatedAt
        case archivedAt
        case archivedAtUpdatedAt
        case readThrough
        case readThroughUpdatedAt
        case isRead
        case isReadUpdatedAt
        case folded
        case foldedUpdatedAt
        case readingLine
        case readingLineUpdatedAt
        case annotations
        case deletedAnnotationTimestamps
        case collections
        case collectionsUpdatedAt
        case customTitle
        case customTitleUpdatedAt
        case addedAt
        case resetAt
        case deletedAt
    }

    public init(
        itemID: String,
        position: ReadingPosition? = nil,
        positionUpdatedAt: Date? = nil,
        progress: Double? = nil,
        lastOpened: Date? = nil,
        lastOpenedUpdatedAt: Date? = nil,
        readThrough: Int? = nil,
        readThroughUpdatedAt: Date? = nil,
        isRead: Bool = false,
        isReadUpdatedAt: Date? = nil,
        folded: [Int] = [],
        foldedUpdatedAt: Date? = nil,
        readingLine: ReadingLine? = nil,
        readingLineUpdatedAt: Date? = nil,
        annotations: [Annotation] = [],
        deletedAnnotationTimestamps: [UUID: Date] = [:],
        collections: [String]? = nil,
        collectionsUpdatedAt: Date? = nil,
        customTitle: String? = nil,
        customTitleUpdatedAt: Date? = nil,
        addedAt: Date? = nil,
        resetAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.itemID = itemID
        self.position = position
        self.positionUpdatedAt = positionUpdatedAt
        self.progress = progress
        self.lastOpened = lastOpened
        self.lastOpenedUpdatedAt = lastOpenedUpdatedAt
        self.readThrough = readThrough
        self.readThroughUpdatedAt = readThroughUpdatedAt
        self.isRead = isRead
        self.isReadUpdatedAt = isReadUpdatedAt
        self.folded = folded
        self.foldedUpdatedAt = foldedUpdatedAt
        self.readingLine = readingLine
        self.readingLineUpdatedAt = readingLineUpdatedAt
        self.annotations = annotations
        self.deletedAnnotationTimestamps = deletedAnnotationTimestamps
        self.collections = collections
        self.collectionsUpdatedAt = collectionsUpdatedAt
        self.customTitle = customTitle
        self.customTitleUpdatedAt = customTitleUpdatedAt
        self.addedAt = addedAt
        self.resetAt = resetAt
        self.deletedAt = deletedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try container.decode(String.self, forKey: .itemID)
        position = try container.decodeIfPresent(ReadingPosition.self, forKey: .position)
        positionUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .positionUpdatedAt)
        progress = try container.decodeIfPresent(Double.self, forKey: .progress)
        lastOpened = try container.decodeIfPresent(Date.self, forKey: .lastOpened)
        lastOpenedUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .lastOpenedUpdatedAt)
        readThrough = try container.decodeIfPresent(Int.self, forKey: .readThrough)
        readThroughUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .readThroughUpdatedAt)
        var decodedIsRead = try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        var decodedIsReadUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .isReadUpdatedAt)
        let legacyArchivedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAt)
        let legacyArchivedAtUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .archivedAtUpdatedAt)
        if let legacyArchivedTime = legacyArchivedAtUpdatedAt ?? legacyArchivedAt,
           legacyArchivedTime > (decodedIsReadUpdatedAt ?? .distantPast) {
            decodedIsRead = legacyArchivedAt != nil
            decodedIsReadUpdatedAt = legacyArchivedTime
        }
        isRead = decodedIsRead
        isReadUpdatedAt = decodedIsReadUpdatedAt
        folded = try container.decodeIfPresent([Int].self, forKey: .folded) ?? []
        foldedUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .foldedUpdatedAt)
        readingLine = try container.decodeIfPresent(ReadingLine.self, forKey: .readingLine)
        readingLineUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .readingLineUpdatedAt)
        annotations = try container.decodeIfPresent([Annotation].self, forKey: .annotations) ?? []
        deletedAnnotationTimestamps = try container.decodeIfPresent([UUID: Date].self, forKey: .deletedAnnotationTimestamps) ?? [:]
        collections = try container.decodeIfPresent([String].self, forKey: .collections)
        collectionsUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .collectionsUpdatedAt)
        customTitle = try container.decodeIfPresent(String.self, forKey: .customTitle)
        customTitleUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .customTitleUpdatedAt)
        addedAt = try container.decodeIfPresent(Date.self, forKey: .addedAt)
        resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(itemID, forKey: .itemID)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(positionUpdatedAt, forKey: .positionUpdatedAt)
        try container.encodeIfPresent(progress, forKey: .progress)
        try container.encodeIfPresent(lastOpened, forKey: .lastOpened)
        try container.encodeIfPresent(lastOpenedUpdatedAt, forKey: .lastOpenedUpdatedAt)
        try container.encodeIfPresent(readThrough, forKey: .readThrough)
        try container.encodeIfPresent(readThroughUpdatedAt, forKey: .readThroughUpdatedAt)
        try container.encode(isRead, forKey: .isRead)
        try container.encodeIfPresent(isReadUpdatedAt, forKey: .isReadUpdatedAt)
        try container.encode(folded, forKey: .folded)
        try container.encodeIfPresent(foldedUpdatedAt, forKey: .foldedUpdatedAt)
        try container.encodeIfPresent(readingLine, forKey: .readingLine)
        try container.encodeIfPresent(readingLineUpdatedAt, forKey: .readingLineUpdatedAt)
        try container.encode(annotations, forKey: .annotations)
        try container.encode(deletedAnnotationTimestamps, forKey: .deletedAnnotationTimestamps)
        try container.encodeIfPresent(collections, forKey: .collections)
        try container.encodeIfPresent(collectionsUpdatedAt, forKey: .collectionsUpdatedAt)
        try container.encodeIfPresent(customTitle, forKey: .customTitle)
        try container.encodeIfPresent(customTitleUpdatedAt, forKey: .customTitleUpdatedAt)
        try container.encodeIfPresent(addedAt, forKey: .addedAt)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
    }

    public static func merged(_ local: PerArticleState, with remote: PerArticleState) -> PerArticleState {
        let deletion = latestDate(local.deletedAt, remote.deletedAt)
        if let deletion {
            let localSurvives = (local.addedAt ?? .distantPast) > deletion
            let remoteSurvives = (remote.addedAt ?? .distantPast) > deletion
            if !localSurvives && !remoteSurvives {
                return PerArticleState(itemID: local.itemID, deletedAt: deletion)
            }
            if localSurvives != remoteSurvives {
                var restored = localSurvives ? local : remote
                restored.deletedAt = deletion
                return restored
            }
        }
        var result = local
        result.deletedAt = deletion
        let mergedResetAt = latestDate(local.resetAt, remote.resetAt)
        result.resetAt = mergedResetAt

        mergeReadingFields(into: &result, local: local, remote: remote)
        mergeMetadataFields(into: &result, local: local, remote: remote)
        mergeAnnotations(into: &result, local: local, remote: remote)
        if let resetDate = mergedResetAt {
            applyResetBoundary(to: &result, resetDate: resetDate)
        }
        return result
    }

    private static func mergeReadingFields(
        into result: inout PerArticleState,
        local: PerArticleState,
        remote: PerArticleState
    ) {
        let localLastOpenedTime = local.lastOpenedUpdatedAt ?? local.lastOpened ?? .distantPast
        let remoteLastOpenedTime = remote.lastOpenedUpdatedAt ?? remote.lastOpened ?? .distantPast
        if remoteLastOpenedTime > localLastOpenedTime {
            result.lastOpened = remote.lastOpened
            result.lastOpenedUpdatedAt = remote.lastOpenedUpdatedAt ?? remote.lastOpened
        } else if remoteLastOpenedTime == localLastOpenedTime {
            result.lastOpened = latestDate(local.lastOpened, remote.lastOpened)
            result.lastOpenedUpdatedAt = latestDate(local.lastOpenedUpdatedAt, remote.lastOpenedUpdatedAt)
        }

        let localPositionTime = local.positionUpdatedAt ?? .distantPast
        let remotePositionTime = remote.positionUpdatedAt ?? .distantPast
        if remotePositionTime > localPositionTime {
            result.position = remote.position
            result.progress = remote.progress
            result.positionUpdatedAt = remote.positionUpdatedAt
        } else if remotePositionTime == localPositionTime {
            if isFurther(remote.position, progress: remote.progress, than: local.position, progress: local.progress) {
                result.position = remote.position
                result.progress = remote.progress
            }
        }

        let localReadThroughTime = local.readThroughUpdatedAt ?? .distantPast
        let remoteReadThroughTime = remote.readThroughUpdatedAt ?? .distantPast
        if remoteReadThroughTime > localReadThroughTime {
            result.readThrough = remote.readThrough
            result.readThroughUpdatedAt = remote.readThroughUpdatedAt
        } else if remoteReadThroughTime == localReadThroughTime {
            result.readThrough = maxOptional(local.readThrough, remote.readThrough)
        }

        let localIsReadTime = local.isReadUpdatedAt ?? .distantPast
        let remoteIsReadTime = remote.isReadUpdatedAt ?? .distantPast
        if remoteIsReadTime > localIsReadTime {
            result.isRead = remote.isRead
            result.isReadUpdatedAt = remote.isReadUpdatedAt
        } else if remoteIsReadTime == localIsReadTime {
            result.isRead = local.isRead || remote.isRead
        }
    }

    private static func mergeMetadataFields(
        into result: inout PerArticleState,
        local: PerArticleState,
        remote: PerArticleState
    ) {
        if (remote.foldedUpdatedAt ?? .distantPast) > (local.foldedUpdatedAt ?? .distantPast) {
            result.folded = remote.folded
            result.foldedUpdatedAt = remote.foldedUpdatedAt
        }

        if (remote.readingLineUpdatedAt ?? .distantPast) > (local.readingLineUpdatedAt ?? .distantPast) {
            result.readingLine = remote.readingLine
            result.readingLineUpdatedAt = remote.readingLineUpdatedAt
        }

        let localCollectionsTime = local.collectionsUpdatedAt ?? .distantPast
        let remoteCollectionsTime = remote.collectionsUpdatedAt ?? .distantPast
        if remoteCollectionsTime > localCollectionsTime {
            result.collections = remote.collections
            result.collectionsUpdatedAt = remote.collectionsUpdatedAt
        } else if remoteCollectionsTime == localCollectionsTime, local.collections == nil && remote.collections != nil {
            result.collections = remote.collections
        }

        if (remote.customTitleUpdatedAt ?? .distantPast) > (local.customTitleUpdatedAt ?? .distantPast) {
            result.customTitle = remote.customTitle
            result.customTitleUpdatedAt = remote.customTitleUpdatedAt
        }

        result.addedAt = earliestDate(local.addedAt, remote.addedAt)
    }

    private static func mergeAnnotations(
        into result: inout PerArticleState,
        local: PerArticleState,
        remote: PerArticleState
    ) {
        var mergedTombstones = local.deletedAnnotationTimestamps
        for (annotationID, deletedDate) in remote.deletedAnnotationTimestamps {
            mergedTombstones[annotationID] = max(mergedTombstones[annotationID] ?? .distantPast, deletedDate)
        }
        result.deletedAnnotationTimestamps = mergedTombstones

        var annotationsByID: [UUID: Annotation] = [:]
        for annotation in local.annotations {
            annotationsByID[annotation.id] = annotation
        }
        for remoteAnnotation in remote.annotations {
            if let existing = annotationsByID[remoteAnnotation.id] {
                let existingDate = existing.updatedAt ?? .distantPast
                let remoteDate = remoteAnnotation.updatedAt ?? .distantPast
                if remoteDate > existingDate {
                    annotationsByID[remoteAnnotation.id] = remoteAnnotation
                } else if remoteDate == existingDate {
                    annotationsByID[remoteAnnotation.id] = mergeTiedAnnotation(existing, remoteAnnotation)
                }
            } else {
                annotationsByID[remoteAnnotation.id] = remoteAnnotation
            }
        }
        result.annotations = annotationsByID.values
            .filter { annotation in
                guard let deletedDate = mergedTombstones[annotation.id] else {
                    return true
                }
                return (annotation.updatedAt ?? .distantPast) > deletedDate
            }
            .sorted { left, right in
                if left.piece != right.piece {
                    return left.piece < right.piece
                }
                return left.id.uuidString < right.id.uuidString
            }
    }

    private static func applyResetBoundary(to result: inout PerArticleState, resetDate: Date) {
        if (result.positionUpdatedAt ?? .distantPast) <= resetDate {
            result.position = nil
            result.progress = nil
        }
        if (result.readThroughUpdatedAt ?? .distantPast) <= resetDate {
            result.readThrough = nil
        }
        if (result.readingLineUpdatedAt ?? .distantPast) <= resetDate {
            result.readingLine = nil
        }
        if (result.lastOpenedUpdatedAt ?? result.lastOpened ?? .distantPast) <= resetDate {
            result.lastOpened = nil
        }
        if (result.isReadUpdatedAt ?? .distantPast) <= resetDate {
            result.isRead = false
        }
    }

    private static func mergeTiedAnnotation(_ left: Annotation, _ right: Annotation) -> Annotation {
        var merged = left
        var seenMarks = Set(left.marks)
        for mark in right.marks where seenMarks.insert(mark).inserted {
            merged.marks.append(mark)
        }
        if merged.note.isEmpty && !right.note.isEmpty {
            merged.note = right.note
        }
        return merged
    }

    private static func isFurther(
        _ candidate: ReadingPosition?,
        progress candidateProgress: Double?,
        than current: ReadingPosition?,
        progress currentProgress: Double?
    ) -> Bool {
        if let candidateProgress, let currentProgress, candidateProgress != currentProgress {
            return candidateProgress > currentProgress
        }
        if let candidatePiece = candidate?.pieceIndex, let currentPiece = current?.pieceIndex {
            return candidatePiece > currentPiece
        }
        if let candidateSeconds = candidate?.videoSeconds, let currentSeconds = current?.videoSeconds {
            return candidateSeconds > currentSeconds
        }
        return candidate != nil && current == nil
    }

    private static func latestDate(_ left: Date?, _ right: Date?) -> Date? {
        switch (left, right) {
        case let (first?, second?):
            return max(first, second)
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }

    private static func earliestDate(_ left: Date?, _ right: Date?) -> Date? {
        switch (left, right) {
        case let (first?, second?):
            return min(first, second)
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }

    private static func maxOptional(_ left: Int?, _ right: Int?) -> Int? {
        switch (left, right) {
        case let (first?, second?):
            return max(first, second)
        case let (first?, nil):
            return first
        case let (nil, second?):
            return second
        case (nil, nil):
            return nil
        }
    }
}

public struct CollectionsIndex: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var name: String
        public var createdAt: Date
        public var updatedAt: Date
        public var deletedAt: Date?

        public init(name: String, createdAt: Date, updatedAt: Date, deletedAt: Date? = nil) {
            self.name = name
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.deletedAt = deletedAt
        }

        public var isActive: Bool {
            guard let deletedAt else {
                return true
            }
            return updatedAt > deletedAt
        }
    }

    public var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    public var activeNames: [String] {
        entries.values
            .filter(\.isActive)
            .sorted { left, right in
                if left.createdAt != right.createdAt {
                    return left.createdAt < right.createdAt
                }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
            .map(\.name)
    }

    public mutating func upsert(_ name: String, at date: Date = .now) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        if var existing = entries[trimmed] {
            existing.updatedAt = max(existing.updatedAt, date)
            entries[trimmed] = existing
        } else {
            entries[trimmed] = Entry(name: trimmed, createdAt: date, updatedAt: date, deletedAt: nil)
        }
    }

    public mutating func delete(_ name: String, at date: Date = .now) {
        if var existing = entries[name] {
            existing.deletedAt = max(existing.deletedAt ?? .distantPast, date)
            entries[name] = existing
        } else {
            entries[name] = Entry(name: name, createdAt: date, updatedAt: .distantPast, deletedAt: date)
        }
    }

    public mutating func rename(_ oldName: String, to newName: String, at date: Date = .now) {
        let createdAt = entries[oldName]?.createdAt ?? date
        delete(oldName, at: date)
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty else {
            return
        }
        entries[trimmedNew] = Entry(name: trimmedNew, createdAt: createdAt, updatedAt: date, deletedAt: nil)
    }

    public static func merged(_ left: CollectionsIndex, with right: CollectionsIndex) -> CollectionsIndex {
        var combined = left.entries
        for (name, rightEntry) in right.entries {
            if let leftEntry = combined[name] {
                let createdAt = min(leftEntry.createdAt, rightEntry.createdAt)
                let updatedAt = max(leftEntry.updatedAt, rightEntry.updatedAt)
                let deletedAt: Date?
                switch (leftEntry.deletedAt, rightEntry.deletedAt) {
                case let (first?, second?):
                    deletedAt = max(first, second)
                case let (first?, nil):
                    deletedAt = first
                case let (nil, second?):
                    deletedAt = second
                case (nil, nil):
                    deletedAt = nil
                }
                combined[name] = Entry(
                    name: name,
                    createdAt: createdAt,
                    updatedAt: updatedAt,
                    deletedAt: deletedAt
                )
            } else {
                combined[name] = rightEntry
            }
        }
        return CollectionsIndex(entries: combined)
    }
}
