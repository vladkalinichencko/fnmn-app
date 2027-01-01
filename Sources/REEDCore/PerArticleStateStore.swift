import CryptoKit
import FolderSync
import Foundation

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
