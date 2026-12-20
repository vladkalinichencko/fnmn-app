import REEDCore
import Foundation

@MainActor
final class JournalSync {
    private var pending: [JournalEvent] = []
    private let file: LibraryFile
    let device = JournalSync.deviceID

    init(file: LibraryFile) {
        self.file = file
    }

    static var deviceID: String {
        if let storedDeviceID = UserDefaults.standard.string(forKey: "deviceID") {
            return storedDeviceID
        }

        let generatedDeviceID = UUID().uuidString
        UserDefaults.standard.set(generatedDeviceID, forKey: "deviceID")
        return generatedDeviceID
    }

    func record(_ change: JournalEvent.Change) {
        pending.append(contentsOf: JournalEvent.events(for: change, at: .now))
    }

    func flush() async throws {
        let eventsToFlush = pending
        pending = []
        do {
            try await file.appendJournal(eventsToFlush, device: device)
        } catch {
            pending = eventsToFlush + pending
            throw error
        }
    }

    func logState() {
        SyncLog.library.log("Journal device: \(self.device, privacy: .public); unwritten events: \(self.pending.count, privacy: .public)")
    }
}
