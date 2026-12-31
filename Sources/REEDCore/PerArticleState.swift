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

        let localFoldedTime = local.foldedUpdatedAt ?? .distantPast
        let remoteFoldedTime = remote.foldedUpdatedAt ?? .distantPast
        if remoteFoldedTime > localFoldedTime {
            result.folded = remote.folded
            result.foldedUpdatedAt = remote.foldedUpdatedAt
        }

        let localLineTime = local.readingLineUpdatedAt ?? .distantPast
        let remoteLineTime = remote.readingLineUpdatedAt ?? .distantPast
        if remoteLineTime > localLineTime {
            result.readingLine = remote.readingLine
            result.readingLineUpdatedAt = remote.readingLineUpdatedAt
        }

        let localCollectionsTime = local.collectionsUpdatedAt ?? .distantPast
        let remoteCollectionsTime = remote.collectionsUpdatedAt ?? .distantPast
        if remoteCollectionsTime > localCollectionsTime {
            result.collections = remote.collections
            result.collectionsUpdatedAt = remote.collectionsUpdatedAt
        } else if remoteCollectionsTime == localCollectionsTime {
            if local.collections == nil && remote.collections != nil {
                result.collections = remote.collections
            }
        }

        let localTitleTime = local.customTitleUpdatedAt ?? .distantPast
        let remoteTitleTime = remote.customTitleUpdatedAt ?? .distantPast
        if remoteTitleTime > localTitleTime {
            result.customTitle = remote.customTitle
            result.customTitleUpdatedAt = remote.customTitleUpdatedAt
        }

        result.addedAt = earliestDate(local.addedAt, remote.addedAt)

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
                let annotationDate = annotation.updatedAt ?? .distantPast
                return annotationDate > deletedDate
            }
            .sorted { left, right in
                if left.piece != right.piece {
                    return left.piece < right.piece
                }
                return left.id.uuidString < right.id.uuidString
            }

        if let resetDate = mergedResetAt {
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

        return result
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

public enum CoordinatedFileIO {
    public static func readData(at url: URL) throws -> Data {
        var coordinationError: NSError?
        var readError: Error?
        var payload = Data()
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            do {
                payload = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error
            }
        }
        if let error = coordinationError ?? readError {
            throw error
        }
        return payload
    }

    public static func writeAtomically(_ data: Data, to destination: URL) throws {
        let parentDirectory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let tempName = ".\(destination.lastPathComponent).\(UUID().uuidString).tmp"
        let siblingTempURL = parentDirectory.appending(path: tempName)

        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinationError
        ) { coordinatedURL in
            do {
                try data.write(to: siblingTempURL, options: [])
                if FileManager.default.fileExists(atPath: coordinatedURL.path) {
                    _ = try FileManager.default.replaceItemAt(coordinatedURL, withItemAt: siblingTempURL)
                } else {
                    try FileManager.default.moveItem(at: siblingTempURL, to: coordinatedURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: siblingTempURL)
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError {
            throw error
        }
    }
}

public struct PerArticleStateStore: Sendable {
    public let cloudRoot: URL

    public init(cloudRoot: URL) {
        self.cloudRoot = cloudRoot
    }

    public var itemsDirectory: URL {
        cloudRoot.appending(path: "items", directoryHint: .isDirectory)
    }

    public var collectionsFileURL: URL {
        cloudRoot.appending(path: "collections.json")
    }

    private static let hexAlphabet: [UInt8] = Array("0123456789abcdef".utf8)

    public static func folderName(for itemID: String) -> String {
        let digest = SHA256.hash(data: Data(itemID.utf8))
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(hexAlphabet[Int(byte >> 4)])
            bytes.append(hexAlphabet[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static let packageFileName = "package.json"

    public func itemFolder(for itemID: String) -> URL {
        itemsDirectory.appending(path: Self.folderName(for: itemID), directoryHint: .isDirectory)
    }

    public func stateFileURL(for itemID: String) -> URL {
        itemFolder(for: itemID).appending(path: "state.json")
    }

    public func packageFileURL(for itemID: String) -> URL {
        itemFolder(for: itemID).appending(path: Self.packageFileName)
    }

    public func readState(for itemID: String) throws -> PerArticleState? {
        try readState(at: stateFileURL(for: itemID))
    }

    public func readState(at stateURL: URL) throws -> PerArticleState? {
        try loadAndResolveConflicts(at: stateURL, merging: PerArticleState.merged)
    }

    public func readStateFast(at stateURL: URL, decoder: JSONDecoder = JSONDecoder()) throws -> PerArticleState? {
        let data = try Data(contentsOf: stateURL)
        return try decoder.decode(PerArticleState.self, from: data)
    }

    public func writeState(_ state: PerArticleState) throws {
        let stateURL = stateFileURL(for: state.itemID)
        let finalState: PerArticleState
        if let existing = try readState(at: stateURL) {
            finalState = PerArticleState.merged(existing, with: state)
        } else {
            finalState = state
        }
        let data = try JSONEncoder().encode(finalState)
        try CoordinatedFileIO.writeAtomically(data, to: stateURL)
    }

    public func removeState(for itemID: String) {
        let folderURL = itemFolder(for: itemID)
        guard FileManager.default.fileExists(atPath: folderURL.path) else {
            return
        }
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
            writingItemAt: folderURL,
            options: .forDeleting,
            error: &coordinationError
        ) { coordinatedURL in
            try? FileManager.default.removeItem(at: coordinatedURL)
        }
    }

    public func allStateFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: itemsDirectory.path) else {
            return []
        }
        let folders = try FileManager.default.contentsOfDirectory(
            at: itemsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        )
        var stateFiles: [URL] = []
        for folder in folders {
            let stateFile = folder.appending(path: "state.json")
            if CloudFolder.contains(stateFile) {
                stateFiles.append(stateFile)
            }
        }
        return stateFiles.sorted { left, right in
            left.path < right.path
        }
    }

    public func readAllStates() throws -> [String: PerArticleState] {
        var statesByID: [String: PerArticleState] = [:]
        for stateURL in try allStateFiles() {
            guard CloudFolder.isLocal(stateURL), let state = try readState(at: stateURL) else {
                continue
            }
            if let existing = statesByID[state.itemID] {
                statesByID[state.itemID] = PerArticleState.merged(existing, with: state)
            } else {
                statesByID[state.itemID] = state
            }
        }
        return statesByID
    }

    public func readCollections() throws -> CollectionsIndex {
        try loadAndResolveConflicts(at: collectionsFileURL, merging: CollectionsIndex.merged) ?? CollectionsIndex()
    }

    public func writeCollections(_ index: CollectionsIndex) throws {
        let merged = CollectionsIndex.merged(try readCollections(), with: index)
        try CoordinatedFileIO.writeAtomically(JSONEncoder().encode(merged), to: collectionsFileURL)
    }

    private func loadAndResolveConflicts<Value: Codable>(
        at url: URL,
        merging merge: (Value, Value) -> Value
    ) throws -> Value? {
        guard CloudFolder.contains(url) else {
            return nil
        }
        try CloudFolder.requireLocal(url)
        let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        let duplicates = Self.duplicateConflictURLs(for: url)
        let allConflictURLs = versions.map(\.url) + duplicates
        let result = try Self.resolveVersions(at: url, conflicts: allConflictURLs, merging: merge)
        for version in versions {
            version.isResolved = true
        }
        for duplicate in duplicates {
            try? FileManager.default.removeItem(at: duplicate)
        }
        return result
    }

    private static let stateDuplicateRegex = try? NSRegularExpression(pattern: "^state (?:\\d+|\\(\\d+\\))\\.json$")
    private static let collectionsDuplicateRegex = try? NSRegularExpression(pattern: "^collections (?:\\d+|\\(\\d+\\))\\.json$")

    private static func duplicateRegex(for url: URL) -> NSRegularExpression? {
        let filename = url.lastPathComponent
        if filename == "state.json" {
            return stateDuplicateRegex
        }
        if filename == "collections.json" {
            return collectionsDuplicateRegex
        }
        let baseName = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension
        let pattern = "^" + NSRegularExpression.escapedPattern(for: baseName)
            + " (?:\\d+|\\(\\d+\\))\\."
            + NSRegularExpression.escapedPattern(for: fileExtension) + "$"
        return try? NSRegularExpression(pattern: pattern)
    }

    static func hasCommonDuplicateSibling(for url: URL) -> Bool {
        let directory = url.deletingLastPathComponent()
        let baseName = url.deletingPathExtension().lastPathComponent
        let fileExtension = url.pathExtension
        for suffix in [" 2", " (2)"] {
            let candidatePath = directory.appending(path: "\(baseName)\(suffix).\(fileExtension)").path
            if access(candidatePath, F_OK) == 0 {
                return true
            }
        }
        return false
    }

    static func duplicateConflictURLs(for url: URL) -> [URL] {
        let directory = url.deletingLastPathComponent()
        guard let siblingNames = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              let regex = duplicateRegex(for: url) else {
            return []
        }
        return siblingNames
            .filter { name in
                let range = NSRange(name.startIndex..., in: name)
                return regex.firstMatch(in: name, range: range) != nil
            }
            .sorted()
            .map { directory.appending(path: $0) }
    }

    static func resolveVersions<Value: Codable>(
        at url: URL,
        conflicts: [URL],
        merging merge: (Value, Value) -> Value
    ) throws -> Value {
        let decoder = JSONDecoder()
        func decode(_ file: URL) throws -> Value {
            try decoder.decode(Value.self, from: CoordinatedFileIO.readData(at: file))
        }

        var combined = try decode(url)
        for conflict in conflicts {
            combined = merge(combined, try decode(conflict))
        }
        if !conflicts.isEmpty {
            try CoordinatedFileIO.writeAtomically(JSONEncoder().encode(combined), to: url)
        }
        return combined
    }
}

public enum PerArticleStateMigration {
    public struct Result: Equatable, Sendable {
        public let migratedItemCount: Int
        public let migratedCollectionCount: Int

        public init(migratedItemCount: Int, migratedCollectionCount: Int) {
            self.migratedItemCount = migratedItemCount
            self.migratedCollectionCount = migratedCollectionCount
        }
    }

    public static func state(
        for itemID: String,
        from snapshot: LibrarySnapshot,
        progress: ReadingProgress,
        at timestamp: Date = .now
    ) -> PerArticleState {
        let reading = progress.readings[itemID]
        let annotations = snapshot.annotations.filter { annotation in
            annotation.materialID == itemID
        }
        let collections = snapshot.placements[itemID]
        let customTitle = snapshot.titles[itemID]
        let position = progress.positions[itemID]
        let readThrough = progress.readThrough[itemID]
        let folded = progress.folded[itemID] ?? []
        let readingLine = progress.lines[itemID]

        return PerArticleState(
            itemID: itemID,
            position: position,
            positionUpdatedAt: position != nil ? timestamp : nil,
            progress: reading?.progress,
            lastOpened: reading?.openedAt,
            lastOpenedUpdatedAt: reading?.openedAt,
            readThrough: readThrough,
            readThroughUpdatedAt: readThrough != nil ? timestamp : nil,
            isRead: reading?.isRead ?? false,
            isReadUpdatedAt: (reading?.isRead == true) ? timestamp : nil,
            folded: folded,
            foldedUpdatedAt: !folded.isEmpty ? timestamp : nil,
            readingLine: readingLine,
            readingLineUpdatedAt: readingLine != nil ? timestamp : nil,
            annotations: annotations,
            deletedAnnotationTimestamps: [:],
            collections: collections,
            collectionsUpdatedAt: collections != nil ? timestamp : nil,
            customTitle: customTitle,
            customTitleUpdatedAt: customTitle != nil ? timestamp : nil,
            addedAt: snapshot.addedAt[itemID],
            deletedAt: snapshot.deletedAt[itemID]
        )
    }

    public static func migrate(
        snapshot: LibrarySnapshot,
        progress: ReadingProgress,
        into cloudRoot: URL,
        at timestamp: Date = .now
    ) throws -> Result {
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        var itemIDs = Set(snapshot.articles.map(\.material.id))
        itemIDs.formUnion(snapshot.placements.keys)
        itemIDs.formUnion(snapshot.titles.keys)
        itemIDs.formUnion(snapshot.annotations.map(\.materialID))
        itemIDs.formUnion(snapshot.deletedAt.keys)
        itemIDs.formUnion(progress.readings.keys)
        itemIDs.formUnion(progress.positions.keys)

        for itemID in itemIDs.sorted() {
            let itemState = state(for: itemID, from: snapshot, progress: progress, at: timestamp)
            try store.writeState(itemState)
        }

        var collectionsIndex = try store.readCollections()
        for albumName in snapshot.albums {
            collectionsIndex.upsert(albumName, at: timestamp)
        }
        if !collectionsIndex.entries.isEmpty {
            try store.writeCollections(collectionsIndex)
        }

        return Result(
            migratedItemCount: itemIDs.count,
            migratedCollectionCount: snapshot.albums.count
        )
    }

    @discardableResult
    public static func backfillDeletedTombstones(
        from snapshot: LibrarySnapshot,
        into cloudRoot: URL
    ) throws -> Int {
        guard !snapshot.deletedAt.isEmpty else {
            return 0
        }
        let store = PerArticleStateStore(cloudRoot: cloudRoot)
        var writtenCount = 0
        for (itemID, deletedDate) in snapshot.deletedAt.sorted(by: { $0.key < $1.key }) {
            let existing = try store.readState(for: itemID)
            if let existingDeleted = existing?.deletedAt, existingDeleted >= deletedDate {
                continue
            }
            var nextState = existing ?? PerArticleState(itemID: itemID)
            nextState.deletedAt = deletedDate
            try store.writeState(nextState)
            writtenCount += 1
        }
        return writtenCount
    }

    public static func apply(
        states: [String: PerArticleState],
        collections: CollectionsIndex,
        to snapshot: LibrarySnapshot,
        progress: ReadingProgress
    ) -> (snapshot: LibrarySnapshot, progress: ReadingProgress) {
        var nextSnapshot = snapshot
        var nextProgress = progress

        let activeCollections = collections.activeNames
        let hasAuthoritativeCollections = !collections.entries.isEmpty
        let activeCollectionSet = Set(activeCollections)
        let deletedCollectionNames = Set(
            collections.entries.values
                .filter { !$0.isActive }
                .map(\.name)
        )
        if hasAuthoritativeCollections {
            nextSnapshot.albums = activeCollections
        } else {
            for name in activeCollections where !nextSnapshot.albums.contains(name) {
                nextSnapshot.albums.append(name)
            }
            if !deletedCollectionNames.isEmpty {
                nextSnapshot.albums.removeAll { deletedCollectionNames.contains($0) }
            }
        }

        var articleIndexByID: [String: Int] = [:]
        articleIndexByID.reserveCapacity(nextSnapshot.articles.count)
        for (index, entry) in nextSnapshot.articles.enumerated() {
            articleIndexByID[entry.material.id] = index
        }
        var replacedAnnotationsByID: [String: [Annotation]] = [:]

        for (itemID, itemState) in states {
            if let deletion = itemState.deletedAt {
                let delivery = articleIndexByID[itemID].flatMap { nextSnapshot.articles[$0].deliveredAt }
                let imported = delivery ?? nextSnapshot.addedAt[itemID] ?? .distantPast
                if imported <= deletion && (nextSnapshot.deletedAt[itemID] ?? .distantPast) < deletion {
                    nextSnapshot.delete(itemID, at: deletion)
                    nextProgress = nextProgress.applying(.forget(itemID: itemID))
                    articleIndexByID.removeAll(keepingCapacity: true)
                    for (index, entry) in nextSnapshot.articles.enumerated() {
                        articleIndexByID[entry.material.id] = index
                    }
                }
                if (itemState.addedAt ?? .distantPast) <= deletion {
                    continue
                }
            }
            if let deletion = nextSnapshot.deletedAt[itemID], (itemState.addedAt ?? .distantPast) <= deletion {
                continue
            }

            if let itemCollections = itemState.collections {
                let filtered = hasAuthoritativeCollections
                    ? itemCollections.filter { activeCollectionSet.contains($0) }
                    : itemCollections.filter { !deletedCollectionNames.contains($0) }
                nextSnapshot.placements[itemID] = filtered
                if !hasAuthoritativeCollections {
                    for name in filtered where !nextSnapshot.albums.contains(name) {
                        nextSnapshot.albums.append(name)
                    }
                }
            }

            if itemState.customTitle != nil || itemState.customTitleUpdatedAt != nil {
                let title = itemState.customTitle.flatMap { $0.isEmpty ? nil : $0 }
                nextSnapshot.titles[itemID] = title
                if let index = articleIndexByID[itemID] {
                    let entry = nextSnapshot.articles[index]
                    if let effectiveTitle = title ?? entry.originalTitle, effectiveTitle != entry.material.title {
                        nextSnapshot.articles[index] = entry.renamed(to: effectiveTitle)
                    }
                }
            }

            if let addedAt = itemState.addedAt, nextSnapshot.addedAt[itemID] == nil {
                nextSnapshot.addedAt[itemID] = addedAt
            }

            replacedAnnotationsByID[itemID] = itemState.annotations

            if itemState.resetAt != nil {
                nextProgress = nextProgress.applying(.reset(itemID: itemID))
            }
            let localReading = nextProgress.readings[itemID]
            let localOpenedTime = localReading?.openedAt ?? .distantPast
            let remoteOpenedTime = itemState.lastOpenedUpdatedAt ?? itemState.lastOpened ?? .distantPast
            let remotePositionTime = itemState.positionUpdatedAt ?? remoteOpenedTime
            let localHasNewerSession = itemState.resetAt == nil
                && localReading?.openedAt != nil
                && localOpenedTime > max(remoteOpenedTime, remotePositionTime)

            if !localHasNewerSession {
                if itemState.position != nil || itemState.positionUpdatedAt != nil {
                    nextProgress.positions[itemID] = itemState.position
                }
                if itemState.readThrough != nil || itemState.readThroughUpdatedAt != nil {
                    nextProgress.readThrough[itemID] = itemState.readThrough
                }
                if itemState.readingLine != nil || itemState.readingLineUpdatedAt != nil {
                    nextProgress.lines[itemID] = itemState.readingLine
                }
            }
            if !itemState.folded.isEmpty || itemState.foldedUpdatedAt != nil {
                nextProgress.folded[itemID] = itemState.folded.isEmpty ? nil : itemState.folded
            }

            var reading = localReading ?? MaterialReading()
            if !localHasNewerSession, itemState.lastOpened != nil || itemState.lastOpenedUpdatedAt != nil {
                reading.openedAt = itemState.lastOpened
            }
            if itemState.isRead || itemState.isReadUpdatedAt != nil {
                reading.isRead = itemState.isRead
            }
            if !localHasNewerSession, itemState.progress != nil || itemState.positionUpdatedAt != nil {
                reading.progress = itemState.progress
            }
            nextProgress.readings[itemID] = reading == MaterialReading() ? nil : reading
        }

        if hasAuthoritativeCollections {
            for (itemID, names) in nextSnapshot.placements {
                let filtered = names.filter { activeCollectionSet.contains($0) }
                if filtered.count != names.count {
                    nextSnapshot.placements[itemID] = filtered
                }
            }
        }

        if !replacedAnnotationsByID.isEmpty {
            var updatedAnnotations = nextSnapshot.annotations.filter { replacedAnnotationsByID[$0.materialID] == nil }
            for itemID in states.keys.sorted() {
                if let itemAnnotations = replacedAnnotationsByID[itemID], !itemAnnotations.isEmpty {
                    updatedAnnotations.append(contentsOf: itemAnnotations)
                }
            }
            nextSnapshot.annotations = updatedAnnotations
        }

        return (nextSnapshot, nextProgress)
    }
}
