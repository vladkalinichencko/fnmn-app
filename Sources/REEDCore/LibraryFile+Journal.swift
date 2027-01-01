import FolderSync
import Foundation

extension LibraryFile {
    public func journalFolder() -> URL? {
        cloudFolder?.appending(path: "state", directoryHint: .isDirectory)
    }

    public func appendReadingMode(_ event: ReadingModeEvent, device: String) throws {
        let folder = journalFolder() ?? root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = try JSONLines.line(event, encoder: encoder)
        try JSONLines.append(line, to: folder.appending(path: "\(device).reading.jsonl"))
    }

    public func readingModes(device: String) throws -> [ReadingModeEvent] {
        let folder = journalFolder() ?? root
        let url = folder.appending(path: "\(device).reading.jsonl")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { try? decoder.decode(ReadingModeEvent.self, from: Data($0.utf8)) }
    }

    public func appendJournal(_ events: [JournalEvent], device: String, compactingAfter limit: Int = 2000) async throws {
        guard let journalDirectory = journalFolder(), !events.isEmpty else {
            return
        }
        try FileManager.default.createDirectory(at: journalDirectory, withIntermediateDirectories: true)

        let journalFileURL = await ownJournal(of: device, in: journalDirectory)
        try CoordinatedFileIO.write(at: journalFileURL, options: .forMerging) { coordinatedURL in
            try JSONLines.append(Data(try self.lines(of: events).utf8), to: coordinatedURL)
        }

        let existingEvents = try readJournal(journalFileURL)
        guard existingEvents.count > limit else {
            return
        }

        let compactedFileURL = journalDirectory.appending(path: "\(device).\(Int(Date().timeIntervalSince1970 * 1000)).jsonl")
        let compactedLines = try lines(of: compacted(existingEvents))
        try CoordinatedFileIO.write(at: compactedFileURL, options: .forReplacing) { coordinatedURL in
            try Data(compactedLines.utf8).write(to: coordinatedURL)
        }
        try CoordinatedFileIO.write(at: journalFileURL, options: .forDeleting) { coordinatedURL in
            try FileManager.default.removeItem(at: coordinatedURL)
        }
    }

    private func ownJournal(of device: String, in folder: URL) async -> URL {
        let files = (try? await CloudFolder.files(in: folder, withExtension: "jsonl")) ?? []
        return files.filter { Self.isAppendJournal($0, of: device) }.max { $0.lastPathComponent < $1.lastPathComponent }
            ?? folder.appending(path: "\(device).jsonl")
    }

    private static func isAppendJournal(_ file: URL, of device: String) -> Bool {
        let filename = file.lastPathComponent
        guard file.pathExtension == "jsonl", filename.hasPrefix("\(device).") else {
            return false
        }
        if filename == "\(device).jsonl" {
            return true
        }
        return filename.dropFirst(device.count + 1).dropLast(".jsonl".count).allSatisfy(\.isNumber)
    }

    private static func isJournal(_ file: URL, of device: String) -> Bool {
        file.pathExtension == "jsonl"
            && (file.lastPathComponent == "\(device).jsonl" || file.lastPathComponent.hasPrefix("\(device)."))
    }

    private func lines(of events: [JournalEvent]) throws -> String {
        try events.map { String(decoding: try JSONLines.line($0, encoder: encoder), as: UTF8.self) }.joined()
    }

    func readJournal(_ file: URL) throws -> [JournalEvent] {
        var rawText = ""
        try CoordinatedFileIO.read(at: file) { coordinatedURL in
            rawText = (try? String(contentsOf: coordinatedURL, encoding: .utf8)) ?? ""
        }
        return rawText.split(separator: "\n").compactMap { try? decoder.decode(JournalEvent.self, from: Data($0.utf8)) }
    }

    public func unreadJournalEvents(
        except device: String,
        sync: JournalKnowledge,
        timeout: Duration = .seconds(60)
    ) async throws -> (events: [JournalEvent], applied: [String: Int], waiting: [String]) {
        guard let journalDirectory = journalFolder(),
              let journalFiles = try? await CloudFolder.files(in: journalDirectory, withExtension: "jsonl") else {
            return ([], sync.applied, [])
        }

        let remoteJournalFiles = journalFiles.filter { !Self.isJournal($0, of: device) }
        var appliedCounts = sync.applied.filter { filename, _ in
            remoteJournalFiles.contains { $0.lastPathComponent == filename }
        }
        var unreadEvents: [JournalEvent] = []
        var pendingDownloads: [String] = []

        for journalFileURL in remoteJournalFiles {
            let journalFilename = journalFileURL.lastPathComponent
            do {
                try await CloudFolder.download(journalFileURL, timeout: timeout)
            } catch CloudFolderError.notDownloaded(_, _) {
                pendingDownloads.append(journalFilename)
                continue
            }

            var rawText = ""
            do {
                try CoordinatedFileIO.read(at: journalFileURL) { coordinatedURL in
                    rawText = (try? String(contentsOf: coordinatedURL, encoding: .utf8)) ?? ""
                }
            } catch {
                pendingDownloads.append(journalFilename)
                continue
            }

            let rawLines = rawText.split(separator: "\n", omittingEmptySubsequences: true)
            let completeLineCount = rawText.hasSuffix("\n") ? rawLines.count : max(rawLines.count - 1, 0)
            var readLineCount = appliedCounts[journalFilename] ?? 0
            for rawLine in rawLines.dropFirst(readLineCount).prefix(max(completeLineCount - readLineCount, 0)) {
                if let event = try? decoder.decode(JournalEvent.self, from: Data(rawLine.utf8)) {
                    unreadEvents.append(event)
                }
                readLineCount += 1
            }
            appliedCounts[journalFilename] = readLineCount
        }
        return (unreadEvents, appliedCounts, pendingDownloads)
    }
}
