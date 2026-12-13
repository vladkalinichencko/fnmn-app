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
            switch event.change {
            case let .library(.setArchived(expectedArchived, itemID)):
                if let state = states[itemID] {
                    let stateTime = state.archivedAtUpdatedAt ?? state.archivedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    if !stateIsNewer && state.isArchived != expectedArchived {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "archivedAt",
                                journalValue: expectedArchived ? "archived" : "active",
                                stateValue: state.isArchived ? "archived" : "active",
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            case let .library(.renameMaterial(itemID, expectedTitle)):
                if let state = states[itemID] {
                    let stateTime = state.customTitleUpdatedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    if !stateIsNewer && state.customTitle != expectedTitle {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "customTitle",
                                journalValue: expectedTitle,
                                stateValue: state.customTitle ?? "nil",
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            case let .library(.addToCollection(name, itemIDs)) where itemIDs.count == 1:
                let itemID = itemIDs[0]
                if let state = states[itemID] {
                    let stateTime = state.collectionsUpdatedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    let present = state.collections?.contains(name) ?? false
                    if !stateIsNewer && !present {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "collections",
                                journalValue: "+\(name)",
                                stateValue: (state.collections ?? []).joined(separator: ","),
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            case let .library(.removeFromCollection(name, itemID)):
                if let state = states[itemID] {
                    let stateTime = state.collectionsUpdatedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    let stillPresent = state.collections?.contains(name) ?? false
                    if !stateIsNewer && stillPresent {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "collections",
                                journalValue: "-\(name)",
                                stateValue: (state.collections ?? []).joined(separator: ","),
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            case let .progress(.setRead(expectedRead, itemID)):
                if let state = states[itemID] {
                    let stateTime = state.isReadUpdatedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    if !stateIsNewer && state.isRead != expectedRead {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "isRead",
                                journalValue: expectedRead ? "true" : "false",
                                stateValue: state.isRead ? "true" : "false",
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            case let .progress(.readThrough(expectedPiece, itemID)):
                if let state = states[itemID] {
                    let stateTime = state.readThroughUpdatedAt
                    let stateIsNewer = stateTime.map { $0 >= event.time } ?? false
                    if !stateIsNewer && state.readThrough != expectedPiece {
                        contradictions.append(
                            JournalContradiction(
                                itemID: itemID,
                                field: "readThrough",
                                journalValue: expectedPiece.map(String.init) ?? "nil",
                                stateValue: state.readThrough.map(String.init) ?? "nil",
                                journalTime: event.time,
                                stateTime: stateTime
                            )
                        )
                    }
                }

            default:
                break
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
