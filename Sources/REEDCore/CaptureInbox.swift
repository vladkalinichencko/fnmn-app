import Foundation

public struct CaptureInbox: Sendable {
    public static let appGroup = "group.local.reed.reader"

    public enum Entry: Equatable, Sendable {
        case link(URL)
        case file(URL)
    }

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public init?(appGroup: String = Self.appGroup) {
        guard let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            return nil
        }
        self.init(directory: containerURL.appending(path: "Inbox"))
    }

    public func drop(link: URL) throws {
        let entryFolder = try makeEntry()
        try Data(link.absoluteString.utf8).write(to: entryFolder.appending(path: Self.linkName))
    }

    public func drop(file: URL) throws {
        let entryFolder = try makeEntry()
        try FileManager.default.copyItem(at: file, to: entryFolder.appending(path: file.lastPathComponent))
    }

    public func take() -> [Entry] {
        let fileManager = FileManager.default
        let entryNames = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()

        return entryNames.compactMap { entryName in
            let entryFolder = directory.appending(path: entryName)
            defer { try? fileManager.removeItem(at: entryFolder) }

            let entryFiles = (try? fileManager.contentsOfDirectory(at: entryFolder, includingPropertiesForKeys: nil)) ?? []
            if let linkText = try? String(contentsOf: entryFolder.appending(path: Self.linkName), encoding: .utf8),
               let capturedURL = URL(string: linkText) {
                return .link(capturedURL)
            }

            guard let capturedFile = entryFiles.first else {
                return nil
            }
            let stagingFolder = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
            let stagedFileURL = stagingFolder.appending(path: capturedFile.lastPathComponent)
            guard (try? fileManager.createDirectory(at: stagingFolder, withIntermediateDirectories: true)) != nil,
                  (try? fileManager.moveItem(at: capturedFile, to: stagedFileURL)) != nil else {
                return nil
            }
            return .file(stagedFileURL)
        }
    }

    private static let linkName = "link.txt"

    private func makeEntry() throws -> URL {
        let entryFolder = directory.appending(path: "\(String(format: "%020.6f", Date.now.timeIntervalSince1970))-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: entryFolder, withIntermediateDirectories: true)
        return entryFolder
    }
}
