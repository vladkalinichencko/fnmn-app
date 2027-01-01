import CryptoKit
import Foundation
import REEDCore

enum NarrationCache {
    static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "REED/narration")
    }

    @concurrent
    static func directory(for request: NarrationRequest, in root: URL) async -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard !Task.isCancelled, let payload = try? encoder.encode(request) else {
            return nil
        }
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: digest, directoryHint: .isDirectory)
    }

    @concurrent
    static func load(
        in directory: URL?,
        itemID: String
    ) async -> (audioData: Data, timeline: NarrationTimeline)? {
        guard !Task.isCancelled, let directory else {
            return nil
        }
        let audioURL = directory.appending(path: "audio.wav")
        let timelineURL = directory.appending(path: "timeline.json")
        guard let timelineData = try? Data(contentsOf: timelineURL),
              let decodedTimeline = try? JSONDecoder().decode(NarrationTimeline.self, from: timelineData),
              decodedTimeline.itemID == itemID,
              !Task.isCancelled,
              let audioData = try? Data(contentsOf: audioURL),
              !audioData.isEmpty else {
            return nil
        }
        return (audioData, decodedTimeline)
    }

    @concurrent
    static func save(
        audioData: Data,
        narrationTimeline: NarrationTimeline,
        in directory: URL?
    ) async {
        guard !Task.isCancelled, let directory else {
            return
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let timelineData = try JSONEncoder().encode(narrationTimeline)
            try audioData.write(to: directory.appending(path: "audio.wav"), options: .atomic)
            try timelineData.write(to: directory.appending(path: "timeline.json"), options: .atomic)
        } catch {
            return
        }
    }
}
