import Foundation

public struct JournalContradiction: Equatable, Sendable {
    public let itemID: String
    public let field: String
    public let journalValue: String
    public let stateValue: String
    public let journalTime: Date
    public let stateTime: Date?

    public init(
        itemID: String,
        field: String,
        journalValue: String,
        stateValue: String,
        journalTime: Date,
        stateTime: Date?
    ) {
        self.itemID = itemID
        self.field = field
        self.journalValue = journalValue
        self.stateValue = stateValue
        self.journalTime = journalTime
        self.stateTime = stateTime
    }

    public var logLine: String {
        let formatter = ISO8601DateFormatter()
        let journalStamp = formatter.string(from: journalTime)
        let stateStamp = stateTime.map { formatter.string(from: $0) } ?? "none"
        return "[\(journalStamp)] item=\(itemID) field=\(field) journal=\(journalValue) state=\(stateValue) stateTime=\(stateStamp)"
    }
}

public enum JournalAudit {
    public static func detectContradictions(
        events: [JournalEvent],
        states allStates: [String: PerArticleState]
    ) -> [JournalContradiction] {
        let states = allStates.filter { _, state in
            guard let deletedAt = state.deletedAt else {
                return true
            }
            return (state.addedAt ?? .distantPast) > deletedAt
        }
        var latestByKey: [String: JournalEvent] = [:]
        var deleteEvents: [String: JournalEvent] = [:]

        for event in events {
            if let key = event.key {
                if let existing = latestByKey[key], existing.time >= event.time {
                    continue
                }
                latestByKey[key] = event
            } else if case let .library(.delete(itemID)) = event.change {
                if let existing = deleteEvents[itemID], existing.time >= event.time {
                    continue
                }
                deleteEvents[itemID] = event
            }
        }

        var contradictions: [JournalContradiction] = []

        for event in latestByKey.values.sorted(by: { $0.time < $1.time }) {
            if let found = contradiction(for: event, states: states) {
                contradictions.append(found)
            }
        }

        for (itemID, deleteEvent) in deleteEvents.sorted(by: { $0.key < $1.key }) {
            if let state = states[itemID] {
                let readdedAfterDelete = state.addedAt.map { $0 > deleteEvent.time } ?? false
                if !readdedAfterDelete {
                    contradictions.append(
                        JournalContradiction(
                            itemID: itemID,
                            field: "deleted",
                            journalValue: "deleted",
                            stateValue: "present",
                            journalTime: deleteEvent.time,
                            stateTime: state.addedAt
                        )
                    )
                }
            }
        }

        return contradictions
    }

    private static func contradiction(
        for event: JournalEvent,
        states: [String: PerArticleState]
    ) -> JournalContradiction? {
        switch event.change {
        case let .library(.renameMaterial(itemID, expectedTitle)):
            guard let state = states[itemID],
                  !isNewer(state.customTitleUpdatedAt, than: event.time),
                  state.customTitle != expectedTitle else {
                return nil
            }
            return JournalContradiction(
                itemID: itemID,
                field: "customTitle",
                journalValue: expectedTitle,
                stateValue: state.customTitle ?? "nil",
                journalTime: event.time,
                stateTime: state.customTitleUpdatedAt
            )

        case let .library(.addToCollection(name, itemIDs)) where itemIDs.count == 1:
            let itemID = itemIDs[0]
            guard let state = states[itemID],
                  !isNewer(state.collectionsUpdatedAt, than: event.time),
                  !(state.collections?.contains(name) ?? false) else {
                return nil
            }
            return JournalContradiction(
                itemID: itemID,
                field: "collections",
                journalValue: "+\(name)",
                stateValue: (state.collections ?? []).joined(separator: ","),
                journalTime: event.time,
                stateTime: state.collectionsUpdatedAt
            )

        case let .library(.removeFromCollection(name, itemID)):
            guard let state = states[itemID],
                  !isNewer(state.collectionsUpdatedAt, than: event.time),
                  state.collections?.contains(name) ?? false else {
                return nil
            }
            return JournalContradiction(
                itemID: itemID,
                field: "collections",
                journalValue: "-\(name)",
                stateValue: (state.collections ?? []).joined(separator: ","),
                journalTime: event.time,
                stateTime: state.collectionsUpdatedAt
            )

        case let .progress(.setRead(expectedRead, itemID)):
            guard let state = states[itemID],
                  !isNewer(state.isReadUpdatedAt, than: event.time),
                  state.isRead != expectedRead else {
                return nil
            }
            return JournalContradiction(
                itemID: itemID,
                field: "isRead",
                journalValue: expectedRead ? "true" : "false",
                stateValue: state.isRead ? "true" : "false",
                journalTime: event.time,
                stateTime: state.isReadUpdatedAt
            )

        case let .progress(.readThrough(expectedPiece, itemID)):
            guard let state = states[itemID],
                  !isNewer(state.readThroughUpdatedAt, than: event.time),
                  state.readThrough != expectedPiece else {
                return nil
            }
            return JournalContradiction(
                itemID: itemID,
                field: "readThrough",
                journalValue: expectedPiece.map(String.init) ?? "nil",
                stateValue: state.readThrough.map(String.init) ?? "nil",
                journalTime: event.time,
                stateTime: state.readThroughUpdatedAt
            )

        default:
            return nil
        }
    }

    private static func isNewer(_ stateTime: Date?, than eventTime: Date) -> Bool {
        stateTime.map { $0 >= eventTime } ?? false
    }

    public static func writeLog(_ contradictions: [JournalContradiction], to logURL: URL) throws {
        let fileManager = FileManager.default
        guard !contradictions.isEmpty else {
            if fileManager.fileExists(atPath: logURL.path) {
                try fileManager.removeItem(at: logURL)
            }
            return
        }
        let lines = Set(contradictions.map(\.logLine)).sorted()
        let report = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let size = try? logURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size == report.count, (try? Data(contentsOf: logURL)) == report {
            return
        }
        try fileManager.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try report.write(to: logURL, options: .atomic)
    }
}
