import REEDCore
import Foundation

struct JournalRead {
    let events: [JournalEvent]
    let applied: [String: Int]
    let waiting: [String]
}

@MainActor
final class JournalSync {
    private var known = JournalKnowledge()
    private var pending: [JournalEvent] = []
    private let file: LibraryFile
    let device: String

    init(file: LibraryFile) {
        self.file = file
        if let storedDeviceID = UserDefaults.standard.string(forKey: "deviceID") {
            device = storedDeviceID
            return
        }

        let generatedDeviceID = UUID().uuidString
        UserDefaults.standard.set(generatedDeviceID, forKey: "deviceID")
        device = generatedDeviceID
    }

    func load() async throws {
        known = try await file.loadSync()
    }

    func record(_ change: JournalEvent.Change) {
        for journalEvent in JournalEvent.events(for: change, at: .now) {
            known.record(journalEvent)
            pending.append(journalEvent)
        }
    }

    func flush() async throws {
        let eventsToFlush = pending
        pending = []
        do {
            try await file.appendJournal(eventsToFlush, device: device)
            try await persist()
        } catch {
            pending = eventsToFlush + pending
            throw error
        }
    }

    func folderToRead() async -> URL? {
        guard let journalFolderURL = await file.journalFolder() else {
            return nil
        }
        return CloudFolder.contains(journalFolderURL) ? journalFolderURL : nil
    }

    func pendingRead() async throws -> JournalRead {
        let unreadBatch = try await file.unreadJournalEvents(except: "", sync: known)
        return JournalRead(
            events: unreadBatch.events,
            applied: unreadBatch.applied,
            waiting: unreadBatch.waiting
        )
    }

    func merging(
        _ events: [JournalEvent],
        into snapshot: LibrarySnapshot,
        _ progress: ReadingProgress
    ) -> (catalog: LibrarySnapshot, progress: ReadingProgress, sync: JournalKnowledge) {
        merge(events, into: snapshot, progress, sync: known)
    }

    func replayingAnnotations(_ events: [JournalEvent], into snapshot: LibrarySnapshot) -> LibrarySnapshot {
        REEDCore.replayingAnnotations(events + pending, into: snapshot)
    }

    func commit(_ sync: JournalKnowledge? = nil, applied: [String: Int]) {
        known.applied = applied
        for (clockKey, clockDate) in sync?.clock ?? [:] {
            known.clock[clockKey] = max(known.clock[clockKey] ?? .distantPast, clockDate)
        }
    }

    func save() async throws {
        try await persist()
    }

    private func persist() async throws {
        try await file.saveSync(known)
    }

    func logState() {
        SyncLog.library.log("Journal device: \(self.device, privacy: .public); unwritten events: \(self.pending.count, privacy: .public); read offsets: \(self.known.applied, privacy: .public); event clocks: \(self.known.clock, privacy: .public)")
    }
}
