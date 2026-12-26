import Foundation

public struct JournalEvent: Codable, Equatable, Sendable {
    public enum Change: Codable, Equatable, Sendable {
        case library(LibraryChange)
        case progress(ProgressChange)

        private enum CodingKeys: String, CodingKey {
            case library
            case progress
        }

        private enum PayloadKey: String, CodingKey {
            case value = "_0"
        }

        private struct LegacyLibraryKey: CodingKey {
            let stringValue: String
            var intValue: Int? {
                nil
            }

            init?(stringValue: String) {
                self.stringValue = stringValue
            }

            init?(intValue: Int) {
                nil
            }
        }

        private struct LegacySetArchivedPayload: Decodable {
            let _0: Bool
            let itemID: String
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.progress) {
                let payload = try container.nestedContainer(keyedBy: PayloadKey.self, forKey: .progress)
                self = .progress(try payload.decode(ProgressChange.self, forKey: .value))
                return
            }
            let payload = try container.nestedContainer(keyedBy: PayloadKey.self, forKey: .library)
            if let libraryContainer = try? payload.nestedContainer(keyedBy: LegacyLibraryKey.self, forKey: .value),
               let setArchivedKey = LegacyLibraryKey(stringValue: "setArchived"),
               libraryContainer.contains(setArchivedKey) {
                let legacy = try libraryContainer.decode(LegacySetArchivedPayload.self, forKey: setArchivedKey)
                self = .progress(.setRead(legacy._0, itemID: legacy.itemID))
                return
            }
            self = .library(try payload.decode(LibraryChange.self, forKey: .value))
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .library(change):
                var payload = container.nestedContainer(keyedBy: PayloadKey.self, forKey: .library)
                try payload.encode(change, forKey: .value)
            case let .progress(change):
                var payload = container.nestedContainer(keyedBy: PayloadKey.self, forKey: .progress)
                try payload.encode(change, forKey: .value)
            }
        }
    }

    public let time: Date
    public let change: Change

    public init(time: Date, change: Change) {
        self.time = time
        self.change = change
    }

    public static func events(for change: Change, at time: Date) -> [JournalEvent] {
        switch change {
        case let .library(.addToCollection(name, itemIDs)):
            itemIDs.map { JournalEvent(time: time, change: .library(.addToCollection(name, itemIDs: [$0]))) }
        default:
            [JournalEvent(time: time, change: change)]
        }
    }

    public var key: String? {
        switch change {
        case let .progress(.open(itemID)): "opened:\(itemID)"
        case let .progress(.openGroup(id)): "openedGroup:\(id)"
        case let .progress(.setRead(_, itemID)): "read:\(itemID)"
        case let .progress(.savePosition(_, itemID, _)): "position:\(itemID)"
        case let .progress(.readThrough(_, itemID)): "readThrough:\(itemID)"
        case let .progress(.line(_, itemID)): "line:\(itemID)"
        case let .progress(.fold(_, itemID)): "fold:\(itemID)"
        case let .progress(.reset(itemID)): "reset:\(itemID)"
        case let .library(.addToCollection(name, itemIDs)) where itemIDs.count == 1: "placement:\(itemIDs[0]):\(name)"
        case let .library(.removeFromCollection(name, itemID)): "placement:\(itemID):\(name)"
        case let .library(.removeAnnotation(id)): "removed:\(id)"
        case let .library(.renameMaterial(itemID, _)): "title:\(itemID)"
        default: nil
        }
    }
}

public func compacted(_ events: [JournalEvent]) -> [JournalEvent] {
    var latestIndexByKey: [String: Int] = [:]
    for (index, event) in events.enumerated() {
        if let eventKey = event.key {
            latestIndexByKey[eventKey] = index
        }
    }
    return events.enumerated()
        .filter { index, event in event.key.map { latestIndexByKey[$0] == index } ?? true }
        .map(\.element)
        .sorted { $0.time < $1.time }
}

public struct JournalKnowledge: Codable, Equatable, Sendable {
    public var applied: [String: Int] = [:]
    public var clock: [String: Date] = [:]

    public init() {
    }

    public mutating func record(_ event: JournalEvent) {
        if let eventKey = event.key {
            clock[eventKey] = max(clock[eventKey] ?? .distantPast, event.time)
        }
    }
}

public func merge(
    _ events: [JournalEvent],
    into catalog: LibrarySnapshot,
    _ progress: ReadingProgress,
    sync: JournalKnowledge
) -> (catalog: LibrarySnapshot, progress: ReadingProgress, sync: JournalKnowledge) {
    var mergedCatalog = catalog
    var mergedProgress = progress
    var mergedSync = sync

    for event in events.sorted(by: { $0.time < $1.time }) {
        if let eventKey = event.key, (mergedSync.clock[eventKey] ?? .distantPast) >= event.time {
            continue
        }

        switch event.change {
        case let .library(change):
            if let annotationID = change.annotationID,
               let removedAt = mergedSync.clock["removed:\(annotationID)"],
               event.time <= removedAt {
                continue
            }
            let updatedCatalog = mergedCatalog.applyingJournal(change, at: event.time)
            mergedProgress = updatedCatalog.progressChanges(since: mergedCatalog).reduce(mergedProgress) {
                $0.applying($1)
            }
            mergedCatalog = updatedCatalog
            if let eventKey = event.key {
                mergedSync.clock[eventKey] = event.time
            }

        case let .progress(.reset(itemID)):
            let previousProgress = mergedProgress
            mergedProgress = mergedProgress.applying(.reset(itemID: itemID), at: event.time)

            func isFieldNewer(_ fieldName: String) -> Bool {
                (mergedSync.clock["\(fieldName):\(itemID)"] ?? .distantPast) > event.time
            }

            if isFieldNewer("position") {
                mergedProgress.positions[itemID] = previousProgress.positions[itemID]
                mergedProgress.readings[itemID, default: MaterialReading()].progress = previousProgress.readings[itemID]?.progress
            }
            if isFieldNewer("readThrough") {
                mergedProgress.readThrough[itemID] = previousProgress.readThrough[itemID]
            }
            if isFieldNewer("line") {
                mergedProgress.lines[itemID] = previousProgress.lines[itemID]
            }
            if isFieldNewer("opened") {
                mergedProgress.readings[itemID, default: MaterialReading()].openedAt = previousProgress.readings[itemID]?.openedAt
            }
            if isFieldNewer("read") {
                mergedProgress.readings[itemID, default: MaterialReading()].isRead = previousProgress.readings[itemID]?.isRead ?? false
            }
            if let eventKey = event.key {
                mergedSync.clock[eventKey] = event.time
            }

        case let .progress(change):
            if let itemID = change.readingItemID,
               let resetAt = mergedSync.clock["reset:\(itemID)"],
               event.time <= resetAt {
                continue
            }
            mergedProgress = mergedProgress.applying(change, at: event.time)
            if let eventKey = event.key {
                mergedSync.clock[eventKey] = event.time
            }
        }
    }

    return (mergedCatalog, mergedProgress, mergedSync)
}

extension LibrarySnapshot {
    func applyingJournal(_ change: LibraryChange, at date: Date) -> LibrarySnapshot {
        switch change {
        case let .createCollection(name):
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, !albums.contains(trimmedName) else {
                return self
            }
            var updatedSnapshot = self
            updatedSnapshot.albums.append(trimmedName)
            return updatedSnapshot

        case let .renameCollection(name, newName):
            let trimmedNewName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard albums.contains(name), !trimmedNewName.isEmpty, trimmedNewName != name, !albums.contains(trimmedNewName) else {
                return self
            }
            var updatedSnapshot = self
            updatedSnapshot.albums = updatedSnapshot.albums.map { $0 == name ? trimmedNewName : $0 }
            updatedSnapshot.placements = updatedSnapshot.placements.mapValues { collectionNames in
                LibrarySnapshot.ordered(collectionNames.map { $0 == name ? trimmedNewName : $0 })
            }
            return updatedSnapshot

        default:
            return (try? applying(change, at: date)) ?? self
        }
    }
}

extension LibraryChange {
    fileprivate var annotationID: UUID? {
        switch self {
        case let .mark(_, target), let .unmark(_, target), let .note(_, target):
            Annotation.id(materialID: target.materialID, piece: target.piece)
        default:
            nil
        }
    }
}

extension ProgressChange {
    fileprivate var readingItemID: String? {
        switch self {
        case let .open(itemID),
             let .setRead(_, itemID),
             let .savePosition(_, itemID, _),
             let .readThrough(_, itemID),
             let .line(_, itemID):
            itemID
        case .openGroup, .fold, .reset, .restart, .forget:
            nil
        }
    }
}
