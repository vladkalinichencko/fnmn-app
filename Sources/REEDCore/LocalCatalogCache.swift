import Foundation
import SQLite3

public enum CatalogDownloadState: String, Codable, Equatable, Sendable {
    case local
    case placeholder
}

public struct CatalogDiskEntry: Equatable, Sendable {
    public let id: String
    public let path: String
    public let contentMtime: Date?
    public let stateMtime: Date?
    public let isPlaceholder: Bool
    public let fallbackTitle: String

    public init(
        id: String,
        path: String,
        contentMtime: Date?,
        stateMtime: Date?,
        isPlaceholder: Bool,
        fallbackTitle: String
    ) {
        self.id = id
        self.path = path
        self.contentMtime = contentMtime
        self.stateMtime = stateMtime
        self.isPlaceholder = isPlaceholder
        self.fallbackTitle = fallbackTitle
    }
}

public struct CachedCatalogRow: Equatable, Sendable {
    public var id: String
    public var path: String
    public var contentMtime: Date?
    public var stateMtime: Date?
    public var downloadState: CatalogDownloadState
    public var title: String
    public var byline: String?
    public var kind: String
    public var snippet: String?
    public var readAt: Date?
    public var lastOpened: Date?
    public var readShare: Double
    public var collections: [String]
    public var annotations: [Annotation]

    public init(
        id: String,
        path: String,
        contentMtime: Date? = nil,
        stateMtime: Date? = nil,
        downloadState: CatalogDownloadState = .local,
        title: String,
        byline: String? = nil,
        kind: String = "article",
        snippet: String? = nil,
        readAt: Date? = nil,
        lastOpened: Date? = nil,
        readShare: Double = 0,
        collections: [String] = [],
        annotations: [Annotation] = []
    ) {
        self.id = id
        self.path = path
        self.contentMtime = contentMtime
        self.stateMtime = stateMtime
        self.downloadState = downloadState
        self.title = title
        self.byline = byline
        self.kind = kind
        self.snippet = snippet
        self.readAt = readAt
        self.lastOpened = lastOpened
        self.readShare = readShare
        self.collections = collections
        self.annotations = annotations
    }
}

public struct ParsedCatalogItem: Equatable, Sendable {
    public var row: CachedCatalogRow
    public var bodyText: String
    public var preserveExistingBodyText: Bool

    public init(
        row: CachedCatalogRow,
        bodyText: String = "",
        preserveExistingBodyText: Bool = false
    ) {
        self.row = row
        self.bodyText = bodyText
        self.preserveExistingBodyText = preserveExistingBodyText
    }
}

public struct CatalogRefreshStats: Equatable, Sendable {
    public var parsed: Int
    public var skipped: Int
    public var placeholders: Int
    public var removed: Int
    public var indexWrites: Int

    public init(
        parsed: Int = 0,
        skipped: Int = 0,
        placeholders: Int = 0,
        removed: Int = 0,
        indexWrites: Int = 0
    ) {
        self.parsed = parsed
        self.skipped = skipped
        self.placeholders = placeholders
        self.removed = removed
        self.indexWrites = indexWrites
    }
}

public enum LocalCatalogCacheError: Error, Equatable {
    case openFailed(String)
    case statementFailed(String)
}

public final class LocalCatalogCache: @unchecked Sendable {
    public let databaseURL: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "local.reed.catalog.cache")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public static func defaultURL() -> URL {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "catalog.sqlite")
    }

    public init(databaseURL: URL = LocalCatalogCache.defaultURL()) throws {
        self.databaseURL = databaseURL
        try openAndMigrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func close() {
        queue.sync {
            if let handle = db {
                sqlite3_close(handle)
                db = nil
            }
        }
    }

    public func refresh(
        from entries: [CatalogDiskEntry],
        parse: (CatalogDiskEntry) throws -> ParsedCatalogItem
    ) throws -> CatalogRefreshStats {
        try queue.sync {
            let existingByID = try fetchMetadataByID()
            var stats = CatalogRefreshStats()
            var seenIDs = Set<String>()

            try execute("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for entry in entries {
                    seenIDs.insert(entry.id)
                    let targetDownloadState: CatalogDownloadState = entry.isPlaceholder ? .placeholder : .local

                    if let existing = existingByID[entry.id],
                       existing.path == entry.path,
                       existing.downloadState == targetDownloadState,
                       timestampsMatch(existing.contentMtime, entry.contentMtime),
                       timestampsMatch(existing.stateMtime, entry.stateMtime) {
                        stats.skipped += 1
                        continue
                    }

                    if entry.isPlaceholder {
                        let cachedTitle = existingByID[entry.id]?.title ?? entry.fallbackTitle
                        let placeholderRow = CachedCatalogRow(
                            id: entry.id,
                            path: entry.path,
                            contentMtime: entry.contentMtime,
                            stateMtime: entry.stateMtime,
                            downloadState: .placeholder,
                            title: cachedTitle,
                            byline: nil,
                            kind: "article",
                            snippet: nil,
                            readAt: nil,
                            lastOpened: nil,
                            readShare: 0,
                            collections: [],
                            annotations: []
                        )
                        try upsertRowLocked(placeholderRow, bodyText: "")
                        stats.placeholders += 1
                        stats.indexWrites += 1
                        continue
                    }

                    let parsedItem = try parse(entry)
                    var normalizedRow = parsedItem.row
                    normalizedRow.id = entry.id
                    normalizedRow.contentMtime = entry.contentMtime
                    normalizedRow.stateMtime = entry.stateMtime
                    normalizedRow.path = entry.path
                    normalizedRow.downloadState = .local
                    try upsertRowLocked(
                        normalizedRow,
                        bodyText: parsedItem.bodyText,
                        preserveExistingBodyText: parsedItem.preserveExistingBodyText
                    )
                    stats.parsed += 1
                    stats.indexWrites += 1
                }

                for existingID in existingByID.keys where !seenIDs.contains(existingID) {
                    try deleteRowLocked(id: existingID)
                    stats.removed += 1
                    stats.indexWrites += 1
                }

                try execute("COMMIT;")
            } catch {
                try? execute("ROLLBACK;")
                throw error
            }
            return stats
        }
    }

    public func upsert(_ row: CachedCatalogRow, bodyText: String = "") throws {
        try queue.sync {
            try upsertRowLocked(row, bodyText: bodyText)
        }
    }

    public func delete(id: String) throws {
        try queue.sync {
            try deleteRowLocked(id: id)
        }
    }

    public func row(for id: String) throws -> CachedCatalogRow? {
        try queue.sync {
            let sql = """
            SELECT id, path, content_mtime, state_mtime, download_state, title, byline, kind,
                   snippet, archived_at, last_opened, read_share, collections_json, annotations_json
            FROM items WHERE id = ?1 LIMIT 1;
            """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, index: 1, value: id)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                return nil
            }
            return decodeRow(from: statement)
        }
    }

    public func allRows() throws -> [CachedCatalogRow] {
        try queue.sync {
            let sql = """
            SELECT id, path, content_mtime, state_mtime, download_state, title, byline, kind,
                   snippet, archived_at, last_opened, read_share, collections_json, annotations_json
            FROM items ORDER BY id ASC;
            """
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            var rows: [CachedCatalogRow] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                rows.append(decodeRow(from: statement))
            }
            return rows
        }
    }

    public func searchFTS(_ query: String) throws -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return []
        }
        let tokens = trimmed
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            return []
        }
        let ftsExpression = tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")

        return try queue.sync {
            let sql = "SELECT item_id FROM items_fts WHERE items_fts MATCH ?1 ORDER BY rank;"
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, index: 1, value: ftsExpression)
            var matchedIDs: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let text = readText(statement, column: 0) {
                    matchedIDs.append(text)
                }
            }
            return matchedIDs
        }
    }

    public static func scanDiskEntries(in cloudRoot: URL) throws -> [CatalogDiskEntry] {
        var entries: [CatalogDiskEntry] = []
        let deliveriesFolder = cloudRoot.appending(path: "deliveries", directoryHint: .isDirectory)
        let itemsFolder = cloudRoot.appending(path: "items", directoryHint: .isDirectory)

        if FileManager.default.fileExists(atPath: deliveriesFolder.path) {
            let deliveryEntries = try StorageEntryScanner.scan(folder: deliveriesFolder)
                .filter { $0.url.pathExtension == "tar" }
            for entry in deliveryEntries {
                let stem = entry.url.deletingPathExtension().lastPathComponent
                let stateURL = itemsFolder.appending(path: stem).appending(path: "state.json")
                let stateMtime = modificationDate(of: stateURL)
                entries.append(
                    CatalogDiskEntry(
                        id: stem,
                        path: entry.url.path,
                        contentMtime: entry.modificationDate,
                        stateMtime: stateMtime,
                        isPlaceholder: entry.isPlaceholder,
                        fallbackTitle: stem
                    )
                )
            }
        }

        if FileManager.default.fileExists(atPath: itemsFolder.path) {
            let seenIDs = Set(entries.map(\.id))
            let folderEntries = try StorageEntryScanner.scan(folder: itemsFolder)
            for folderEntry in folderEntries where !seenIDs.contains(folderEntry.id) {
                let packageURL = folderEntry.url.appending(path: "package.json")
                let stateURL = folderEntry.url.appending(path: "state.json")
                let hasPackage = CloudFolder.contains(packageURL)
                let hasState = CloudFolder.contains(stateURL)
                guard hasPackage || hasState || folderEntry.isPlaceholder else {
                    continue
                }
                let isPlaceholder = folderEntry.isPlaceholder
                    || (hasPackage && !CloudFolder.isLocal(packageURL))
                entries.append(
                    CatalogDiskEntry(
                        id: folderEntry.id,
                        path: folderEntry.url.path,
                        contentMtime: modificationDate(of: packageURL) ?? folderEntry.modificationDate,
                        stateMtime: modificationDate(of: stateURL),
                        isPlaceholder: isPlaceholder,
                        fallbackTitle: folderEntry.id
                    )
                )
            }
        }

        return entries.sorted { left, right in
            left.id < right.id
        }
    }

    private struct RowMetadata {
        let path: String
        let contentMtime: Date?
        let stateMtime: Date?
        let downloadState: CatalogDownloadState
        let title: String
    }

    private func openAndMigrate() throws {
        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let openResult = sqlite3_open_v2(
            databaseURL.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard openResult == SQLITE_OK, let handle else {
            let errorMessage = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed"
            if let handle {
                sqlite3_close(handle)
            }
            throw LocalCatalogCacheError.openFailed(errorMessage)
        }
        db = handle

        var targetURL = databaseURL
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? targetURL.setResourceValues(resourceValues)

        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA synchronous = NORMAL;")
        try execute(
            """
            CREATE TABLE IF NOT EXISTS items (
                id TEXT PRIMARY KEY,
                path TEXT NOT NULL,
                content_mtime REAL,
                state_mtime REAL,
                download_state TEXT NOT NULL,
                title TEXT NOT NULL,
                byline TEXT,
                kind TEXT NOT NULL,
                snippet TEXT,
                archived_at REAL,
                last_opened REAL,
                read_share REAL NOT NULL DEFAULT 0,
                collections_json TEXT NOT NULL DEFAULT '[]',
                annotations_json TEXT NOT NULL DEFAULT '[]'
            );
            """
        )
        try execute(
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
                item_id UNINDEXED,
                title,
                byline,
                snippet,
                body_text,
                annotations_text
            );
            """
        )
    }

    private func fetchMetadataByID() throws -> [String: RowMetadata] {
        let sql = "SELECT id, path, content_mtime, state_mtime, download_state, title FROM items;"
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        var map: [String: RowMetadata] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = readText(statement, column: 0),
                  let path = readText(statement, column: 1),
                  let downloadRaw = readText(statement, column: 4),
                  let title = readText(statement, column: 5) else {
                continue
            }
            let downloadState = CatalogDownloadState(rawValue: downloadRaw) ?? .local
            map[id] = RowMetadata(
                path: path,
                contentMtime: readDate(statement, column: 2),
                stateMtime: readDate(statement, column: 3),
                downloadState: downloadState,
                title: title
            )
        }
        return map
    }

    private func upsertRowLocked(
        _ row: CachedCatalogRow,
        bodyText: String,
        preserveExistingBodyText: Bool = false
    ) throws {
        let collectionsString = String(decoding: (try? encoder.encode(row.collections)) ?? Data("[]".utf8), as: UTF8.self)
        let annotationsString = String(decoding: (try? encoder.encode(row.annotations)) ?? Data("[]".utf8), as: UTF8.self)
        let resolvedBodyText = preserveExistingBodyText
            ? (try readBodyTextLocked(id: row.id) ?? bodyText)
            : bodyText

        let sql = """
        INSERT INTO items (
            id, path, content_mtime, state_mtime, download_state, title, byline, kind,
            snippet, archived_at, last_opened, read_share, collections_json, annotations_json
        ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
        ON CONFLICT(id) DO UPDATE SET
            path = excluded.path,
            content_mtime = excluded.content_mtime,
            state_mtime = excluded.state_mtime,
            download_state = excluded.download_state,
            title = excluded.title,
            byline = excluded.byline,
            kind = excluded.kind,
            snippet = excluded.snippet,
            archived_at = excluded.archived_at,
            last_opened = excluded.last_opened,
            read_share = excluded.read_share,
            collections_json = excluded.collections_json,
            annotations_json = excluded.annotations_json;
        """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, index: 1, value: row.id)
        bindText(statement, index: 2, value: row.path)
        bindOptionalDate(statement, index: 3, value: row.contentMtime)
        bindOptionalDate(statement, index: 4, value: row.stateMtime)
        bindText(statement, index: 5, value: row.downloadState.rawValue)
        bindText(statement, index: 6, value: row.title)
        bindOptionalText(statement, index: 7, value: row.byline)
        bindText(statement, index: 8, value: row.kind)
        bindOptionalText(statement, index: 9, value: row.snippet)
        bindOptionalDate(statement, index: 10, value: row.readAt)
        bindOptionalDate(statement, index: 11, value: row.lastOpened)
        sqlite3_bind_double(statement, 12, row.readShare)
        bindText(statement, index: 13, value: collectionsString)
        bindText(statement, index: 14, value: annotationsString)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw LocalCatalogCacheError.statementFailed(lastErrorMessage())
        }

        try deleteFTSLocked(id: row.id)
        let annotationsText = row.annotations
            .map { "\($0.text) \($0.note)" }
            .joined(separator: "\n")
        let ftsSQL = """
        INSERT INTO items_fts (item_id, title, byline, snippet, body_text, annotations_text)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6);
        """
        let ftsStatement = try prepare(ftsSQL)
        defer { sqlite3_finalize(ftsStatement) }
        bindText(ftsStatement, index: 1, value: row.id)
        bindText(ftsStatement, index: 2, value: row.title)
        bindText(ftsStatement, index: 3, value: row.byline ?? "")
        bindText(ftsStatement, index: 4, value: row.snippet ?? "")
        bindText(ftsStatement, index: 5, value: resolvedBodyText)
        bindText(ftsStatement, index: 6, value: annotationsText)

        guard sqlite3_step(ftsStatement) == SQLITE_DONE else {
            throw LocalCatalogCacheError.statementFailed(lastErrorMessage())
        }
    }

    private func readBodyTextLocked(id: String) throws -> String? {
        let statement = try prepare("SELECT body_text FROM items_fts WHERE item_id = ?1 LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        bindText(statement, index: 1, value: id)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return readText(statement, column: 0)
    }

    private func deleteRowLocked(id: String) throws {
        let statement = try prepare("DELETE FROM items WHERE id = ?1;")
        defer { sqlite3_finalize(statement) }
        bindText(statement, index: 1, value: id)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw LocalCatalogCacheError.statementFailed(lastErrorMessage())
        }
        try deleteFTSLocked(id: id)
    }

    private func deleteFTSLocked(id: String) throws {
        let statement = try prepare("DELETE FROM items_fts WHERE item_id = ?1;")
        defer { sqlite3_finalize(statement) }
        bindText(statement, index: 1, value: id)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw LocalCatalogCacheError.statementFailed(lastErrorMessage())
        }
    }

    private func decodeRow(from statement: OpaquePointer) -> CachedCatalogRow {
        let id = readText(statement, column: 0) ?? ""
        let path = readText(statement, column: 1) ?? ""
        let contentMtime = readDate(statement, column: 2)
        let stateMtime = readDate(statement, column: 3)
        let downloadRaw = readText(statement, column: 4) ?? CatalogDownloadState.local.rawValue
        let title = readText(statement, column: 5) ?? ""
        let byline = readText(statement, column: 6)
        let kind = readText(statement, column: 7) ?? "article"
        let snippet = readText(statement, column: 8)
        let readAt = readDate(statement, column: 9)
        let lastOpened = readDate(statement, column: 10)
        let readShare = sqlite3_column_double(statement, 11)
        let collectionsRaw = readText(statement, column: 12) ?? "[]"
        let annotationsRaw = readText(statement, column: 13) ?? "[]"

        let collections = (try? decoder.decode([String].self, from: Data(collectionsRaw.utf8))) ?? []
        let annotations = (try? decoder.decode([Annotation].self, from: Data(annotationsRaw.utf8))) ?? []

        return CachedCatalogRow(
            id: id,
            path: path,
            contentMtime: contentMtime,
            stateMtime: stateMtime,
            downloadState: CatalogDownloadState(rawValue: downloadRaw) ?? .local,
            title: title,
            byline: byline,
            kind: kind,
            snippet: snippet,
            readAt: readAt,
            lastOpened: lastOpened,
            readShare: readShare,
            collections: collections,
            annotations: annotations
        )
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw LocalCatalogCacheError.statementFailed(lastErrorMessage())
        }
        return statement
    }

    private func execute(_ sql: String) throws {
        var errorMessagePointer: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(db, sql, nil, nil, &errorMessagePointer)
        if status != SQLITE_OK {
            let message = errorMessagePointer.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errorMessagePointer)
            throw LocalCatalogCacheError.statementFailed(message)
        }
    }

    private func bindText(_ statement: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(statement, index, value, -1, Self.transientDestructor)
    }

    private func bindOptionalText(_ statement: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(statement, index: index, value: value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bindOptionalDate(_ statement: OpaquePointer, index: Int32, value: Date?) {
        if let value {
            sqlite3_bind_double(statement, index, value.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func readText(_ statement: OpaquePointer, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, column) else {
            return nil
        }
        return String(cString: pointer)
    }

    private func readDate(_ statement: OpaquePointer, column: Int32) -> Date? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else {
            return nil
        }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
    }

    private func lastErrorMessage() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }

    private func timestampsMatch(_ left: Date?, _ right: Date?) -> Bool {
        switch (left, right) {
        case (nil, nil):
            return true
        case let (first?, second?):
            return abs(first.timeIntervalSince1970 - second.timeIntervalSince1970) < 0.001
        default:
            return false
        }
    }

    private static func modificationDate(of fileURL: URL) -> Date? {
        var targetURL = fileURL
        targetURL.removeAllCachedResourceValues()
        return try? targetURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
