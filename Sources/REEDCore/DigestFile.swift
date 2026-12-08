import Foundation

public actor DigestFile {
    private let root: URL
    private let cache: URL

    public init(
        url root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "REED"),
        cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "REED")
    ) {
        self.root = root
        self.cache = cache
    }

    public func loadIndex() throws -> DigestIndex {
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            return DigestIndex()
        }
        return try Self.decoder().decode(DigestIndex.self, from: Data(contentsOf: indexURL))
    }

    public func saveIndex(_ index: DigestIndex) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.encoder().encode(index).write(to: indexURL, options: .atomic)
    }

    public func add(tar: URL) throws -> Digest {
        let stagingFolder = cache.appending(path: "digest-staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingFolder) }

        let package = try DeliveryArchive(url: tar).unpack(decoder: Self.decoder()) { (_: DigestPackage, entryPath: String) throws -> URL? in
            try Self.check(entryPath)
            return stagingFolder.appending(path: entryPath)
        }
        try Self.check(package)

        let digestFolder = folder(of: package.id)
        let digestsDirectory = digestFolder.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: digestsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: digestFolder)
        try FileManager.default.moveItem(at: stagingFolder, to: digestFolder)
        try Self.encoder().encode(package).write(to: digestFolder.appending(path: "package.json"), options: .atomic)
        return Digest(package: package, folder: digestFolder)
    }

    public func packages(existing: [Digest] = []) throws -> [Digest] {
        let digestsDirectory = cache.appending(path: "digests")
        guard FileManager.default.fileExists(atPath: digestsDirectory.path) else {
            return []
        }

        var existingByFolderName: [String: Digest] = [:]
        for existingDigest in existing {
            existingByFolderName[existingDigest.folder.lastPathComponent] = existingDigest
        }

        let digestFolders = try FileManager.default.contentsOfDirectory(
            at: digestsDirectory,
            includingPropertiesForKeys: nil
        )
        var digests: [Digest] = []
        for digestFolder in digestFolders {
            let packageURL = digestFolder.appending(path: "package.json")
            guard FileManager.default.fileExists(atPath: packageURL.path) else {
                continue
            }
            if let cachedDigest = existingByFolderName[digestFolder.lastPathComponent] {
                digests.append(cachedDigest)
                continue
            }
            guard let packageData = try? Data(contentsOf: packageURL),
                  let package = try? Self.decoder().decode(DigestPackage.self, from: packageData) else {
                continue
            }
            digests.append(Digest(package: package, folder: digestFolder))
        }
        return digests.sorted { $0.package.window.to > $1.package.window.to }
    }

    public func evict(keeping: Int, existing: [Digest] = []) throws {
        let digests = try packages(existing: existing)
        for digest in digests.dropFirst(keeping) {
            try? FileManager.default.removeItem(at: digest.folder)
        }
    }

    public func saveMedia(_ data: Data, as name: String, of digest: Digest) throws -> String {
        let relativePath = "media/\(name)"
        try Self.check(relativePath)
        let mediaURL = digest.url(of: relativePath)
        try FileManager.default.createDirectory(at: mediaURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: mediaURL, options: .atomic)
        return relativePath
    }

    private var indexURL: URL {
        root.appending(path: "digests.json")
    }

    private func folder(of id: String) -> URL {
        cache.appending(path: "digests").appending(path: Self.name(of: id))
    }

    private static func name(of id: String) -> String {
        id.replacingOccurrences(of: "/", with: "-")
    }

    private static func check(_ package: DigestPackage) throws {
        guard package.schema == DigestPackage.supportedSchema else {
            throw DigestFileError.unsupportedSchema(package.schema)
        }
        let packageID = package.id
        guard !packageID.isEmpty,
              packageID != ".",
              packageID != "..",
              !packageID.hasPrefix("/"),
              !packageID.contains("\\") else {
            throw DigestFileError.unsafeID(packageID)
        }
    }

    private static func check(_ path: String) throws {
        guard PackagePath.isSafe(path) else {
            throw DigestFileError.unsafePath(path)
        }
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

public enum DigestFileError: Error, Equatable, LocalizedError {
    case unsafePath(String)
    case unsafeID(String)
    case unsupportedSchema(Int)

    public var errorDescription: String? {
        switch self {
        case let .unsafePath(path): "The digest names a file outside its folder (\(path))."
        case let .unsafeID(id): "The digest names an id that cannot be a folder (\(id))."
        case let .unsupportedSchema(schema): "The digest uses schema \(schema); this app reads schema \(DigestPackage.supportedSchema)."
        }
    }
}
