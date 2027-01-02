import CryptoKit
import Foundation
import os
import SQLite3

public struct FullTextRecord: Equatable, Sendable {
    public let documentID: String
    public let kind: Int32
    public let piece: Int?
    public let seconds: Double?
    public let text: String

    public init(
        documentID: String,
        kind: Int32 = 0,
        piece: Int? = nil,
        seconds: Double? = nil,
        text: String
    ) {
        self.documentID = documentID
        self.kind = kind
        self.piece = piece
        self.seconds = seconds
        self.text = text
    }
}

public struct FullTextMatch: Equatable, Sendable {
    public let documentID: String
    public let kind: Int32
    public let piece: Int?
    public let seconds: Double?
    public let text: String
    public let span: TextSpan

    public init(
        documentID: String,
        kind: Int32,
        piece: Int?,
        seconds: Double?,
        text: String,
        span: TextSpan
    ) {
        self.documentID = documentID
        self.kind = kind
        self.piece = piece
        self.seconds = seconds
        self.text = text
        self.span = span
    }
}

public struct FullTextDatabase: Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    public static let schemaVersion = "u61-v3"
    private static let maxTotalHits = 5_000
    private static let streamBatchLimit = 25

    private enum OpenMode {
        case readOnlyExisting
        case readWriteExisting
        case readWriteCreate
    }

    private final class Connection: @unchecked Sendable {
        let queue = DispatchQueue(label: "search.engine.sqlite", qos: .userInitiated)
        let db: OpaquePointer
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)

        init?(path: String, mode: OpenMode) {
            let flags: Int32
            switch mode {
            case .readOnlyExisting:
                flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
            case .readWriteExisting:
                flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
            case .readWriteCreate:
                flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            }
            var handle: OpaquePointer?
            guard sqlite3_open_v2(
                path,
                &handle,
                flags,
                nil
            ) == SQLITE_OK, let handle else {
                if let handle {
                    sqlite3_close(handle)
                }
                return nil
            }
            db = handle
            if mode == .readWriteCreate {
                sqlite3_exec(db, "PRAGMA journal_mode=DELETE;", nil, nil, nil)
                sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
            }
            let context = Unmanaged.passUnretained(self).toOpaque()
            sqlite3_progress_handler(
                db,
                2_000,
                { pointer in
                    guard let pointer else {
                        return 0
                    }
                    let instance = Unmanaged<Connection>.fromOpaque(pointer).takeUnretainedValue()
                    return instance.cancelFlag.withLock { $0 } ? 1 : 0
                },
                context
            )
        }

        deinit {
            sqlite3_progress_handler(db, 0, nil, nil)
            sqlite3_close(db)
        }

        func hasDocsTable() -> Bool {
            queue.sync {
                let sql = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'docs' LIMIT 1;"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    return false
                }
                defer {
                    sqlite3_finalize(statement)
                }
                return sqlite3_step(statement) == SQLITE_ROW
            }
        }

        func storedMetadata(key: String) -> String? {
            queue.sync {
                let sql = "SELECT value FROM meta WHERE key = ? LIMIT 1;"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    return nil
                }
                defer {
                    sqlite3_finalize(statement)
                }
                sqlite3_bind_text(statement, 1, key, -1, FullTextDatabase.sqliteTransient)
                guard sqlite3_step(statement) == SQLITE_ROW,
                      let rawValue = sqlite3_column_text(statement, 0) else {
                    return nil
                }
                return String(cString: rawValue)
            }
        }

        func storedSignature() -> String? {
            storedMetadata(key: "signature")
        }

        func rebuild(
            signature: String,
            incomplete: Bool,
            records: [FullTextRecord]
        ) -> Bool {
            queue.sync {
                let createSQL = """
                DROP TABLE IF EXISTS docs;
                DROP TABLE IF EXISTS meta;
                CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
                CREATE VIRTUAL TABLE docs USING fts5(
                    item_id UNINDEXED,
                    kind UNINDEXED,
                    piece UNINDEXED,
                    seconds UNINDEXED,
                    text,
                    tokenize='unicode61 remove_diacritics 2'
                );
                """
                guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else {
                    return false
                }
                sqlite3_exec(db, "PRAGMA synchronous=OFF;", nil, nil, nil)
                sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil)
                let sql = "INSERT INTO docs(item_id, kind, piece, seconds, text) VALUES (?, ?, ?, ?, ?);"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                    return false
                }
                defer {
                    sqlite3_finalize(statement)
                }

                for record in records {
                    guard !record.text.isEmpty else {
                        continue
                    }
                    bindAndStep(statement, record: record)
                }

                var metaStatement: OpaquePointer?
                let metaSQL = "INSERT INTO meta(key, value) VALUES (?, ?);"
                if sqlite3_prepare_v2(db, metaSQL, -1, &metaStatement, nil) == SQLITE_OK, let metaStatement {
                    sqlite3_bind_text(metaStatement, 1, "signature", -1, FullTextDatabase.sqliteTransient)
                    sqlite3_bind_text(metaStatement, 2, signature, -1, FullTextDatabase.sqliteTransient)
                    sqlite3_step(metaStatement)
                    sqlite3_reset(metaStatement)
                    sqlite3_clear_bindings(metaStatement)
                    sqlite3_bind_text(metaStatement, 1, "incomplete", -1, FullTextDatabase.sqliteTransient)
                    sqlite3_bind_text(metaStatement, 2, incomplete ? "1" : "0", -1, FullTextDatabase.sqliteTransient)
                    sqlite3_step(metaStatement)
                    sqlite3_finalize(metaStatement)
                }
                sqlite3_exec(db, "COMMIT;", nil, nil, nil)
                sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
                return true
            }
        }

        private func bindAndStep(_ statement: OpaquePointer, record: FullTextRecord) {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            sqlite3_bind_text(statement, 1, record.documentID, -1, FullTextDatabase.sqliteTransient)
            sqlite3_bind_int(statement, 2, record.kind)
            if let piece = record.piece {
                sqlite3_bind_int64(statement, 3, Int64(piece))
            } else {
                sqlite3_bind_null(statement, 3)
            }
            if let seconds = record.seconds {
                sqlite3_bind_double(statement, 4, seconds)
            } else {
                sqlite3_bind_null(statement, 4)
            }
            sqlite3_bind_text(statement, 5, record.text, -1, FullTextDatabase.sqliteTransient)
            sqlite3_step(statement)
        }

        func streamQuery(foldedQuery: String, originalQuery: String) -> AsyncStream<[FullTextMatch]> {
            AsyncStream { continuation in
                continuation.onTermination = { [weak self] termination in
                    if case .cancelled = termination {
                        self?.cancelFlag.withLock { $0 = true }
                    }
                }
                self.queue.async { [weak self] in
                    defer {
                        continuation.finish()
                    }
                    guard let self else {
                        return
                    }
                    if self.cancelFlag.withLock({ $0 }) {
                        return
                    }
                    guard let matchExpression = Self.ftsExpression(from: foldedQuery) else {
                        return
                    }
                    let sql = """
                    SELECT item_id, kind, piece, seconds, text
                    FROM docs
                    WHERE docs MATCH ?
                    LIMIT ?;
                    """
                    var statement: OpaquePointer?
                    guard sqlite3_prepare_v2(self.db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                        return
                    }
                    defer {
                        sqlite3_finalize(statement)
                    }

                    sqlite3_bind_text(statement, 1, matchExpression, -1, FullTextDatabase.sqliteTransient)
                    sqlite3_bind_int(statement, 2, Int32(FullTextDatabase.maxTotalHits))

                    var currentDocumentID: String?
                    var currentBatch: [FullTextMatch] = []
                    while sqlite3_step(statement) == SQLITE_ROW {
                        if self.cancelFlag.withLock({ $0 }) {
                            return
                        }
                        guard let rawDocumentID = sqlite3_column_text(statement, 0),
                              let rawTextPointer = sqlite3_column_text(statement, 4) else {
                            continue
                        }
                        let documentID = String(cString: rawDocumentID)
                        let rawText = String(cString: rawTextPointer)
                        guard let firstSpan = TextMatcher.spans(of: originalQuery, in: rawText, wholeWords: true).first else {
                            continue
                        }
                        let kindCode = sqlite3_column_int(statement, 1)
                        let piece: Int? = sqlite3_column_type(statement, 2) == SQLITE_NULL
                            ? nil
                            : Int(sqlite3_column_int64(statement, 2))
                        let seconds: Double? = sqlite3_column_type(statement, 3) == SQLITE_NULL
                            ? nil
                            : sqlite3_column_double(statement, 3)
                        let excerpt = SearchExcerpt.around(rawText, span: firstSpan)
                        let match = FullTextMatch(
                            documentID: documentID,
                            kind: kindCode,
                            piece: piece,
                            seconds: seconds,
                            text: excerpt.text,
                            span: excerpt.span
                        )
                        if let activeDocumentID = currentDocumentID, activeDocumentID != documentID {
                            continuation.yield(currentBatch)
                            currentBatch.removeAll(keepingCapacity: true)
                        }
                        currentDocumentID = documentID
                        currentBatch.append(match)
                        if currentBatch.count >= FullTextDatabase.streamBatchLimit {
                            continuation.yield(currentBatch)
                            currentBatch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !currentBatch.isEmpty {
                        continuation.yield(currentBatch)
                    }
                }
            }
        }

        private static func ftsExpression(from foldedQuery: String) -> String? {
            let tokens = foldedQuery
                .split { character in
                    !(character.isLetter || character.isNumber)
                }
                .map { token in
                    String(token).replacingOccurrences(of: "\"", with: "\"\"")
                }
                .filter { !$0.isEmpty }
            guard !tokens.isEmpty else {
                return nil
            }
            if tokens.count == 1 {
                return "\"\(tokens[0])\""
            }
            let phrase = tokens.joined(separator: " ")
            return "\"\(phrase)\""
        }
    }

    private let connection: Connection?
    private let storedSignatureValue: String?

    private init(connection: Connection?, storedSignature: String? = nil) {
        self.connection = connection
        self.storedSignatureValue = storedSignature
    }

    public static func qualifiedSignature(_ raw: String) -> String {
        "\(schemaVersion):\(raw)"
    }

    public func isCurrent(forManifest manifestSignature: String) -> Bool {
        storedSignatureValue == Self.qualifiedSignature(manifestSignature)
    }

    public func resetCancellation() {
        connection?.cancelFlag.withLock { $0 = false }
    }

    public func cancelQuery() {
        connection?.cancelFlag.withLock { $0 = true }
    }

    public func streamQuery(foldedQuery: String, originalQuery: String) -> AsyncStream<[FullTextMatch]> {
        guard let connection else {
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
        return connection.streamQuery(foldedQuery: foldedQuery, originalQuery: originalQuery)
    }

    public static func openExisting(
        storageURL: URL,
        expectedManifestSignature: String? = nil
    ) async -> (database: FullTextDatabase, isUpToDate: Bool, incomplete: Bool)? {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: storageURL.path) else {
                return nil
            }
            let candidate: Connection?
            if let readOnly = Connection(path: storageURL.path, mode: .readOnlyExisting),
               readOnly.hasDocsTable() {
                candidate = readOnly
            } else if let readWrite = Connection(path: storageURL.path, mode: .readWriteExisting),
                      readWrite.hasDocsTable() {
                candidate = readWrite
            } else {
                return nil
            }
            guard let connection = candidate else {
                return nil
            }
            let storedSignature = connection.storedSignature()
            let incomplete = connection.storedMetadata(key: "incomplete") == "1"
            let isUpToDate: Bool
            if let expectedManifestSignature {
                isUpToDate = storedSignature == Self.qualifiedSignature(expectedManifestSignature)
            } else {
                isUpToDate = storedSignature?.hasPrefix("\(Self.schemaVersion):") == true
            }
            return (
                database: FullTextDatabase(connection: connection, storedSignature: storedSignature),
                isUpToDate: isUpToDate,
                incomplete: incomplete
            )
        }.value
    }

    public static func load(
        signature rawSignature: String,
        storageURL: URL? = nil,
        incomplete: Bool = false,
        buildRecords: @escaping @Sendable () -> [FullTextRecord]
    ) async -> FullTextDatabase {
        let signature = Self.qualifiedSignature(rawSignature)
        let connection = await Task.detached(priority: .userInitiated) { () -> Connection? in
            if let storageURL {
                try? FileManager.default.createDirectory(
                    at: storageURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if FileManager.default.fileExists(atPath: storageURL.path),
                   let existing = Connection(path: storageURL.path, mode: .readOnlyExisting),
                   existing.hasDocsTable(),
                   existing.storedSignature() == signature {
                    return existing
                }
                let records = buildRecords()
                let tempURL = storageURL.appendingPathExtension("building-\(UUID().uuidString)")
                Self.removeDatabaseFiles(at: tempURL)
                let built = Self.writeDatabase(
                    at: tempURL,
                    signature: signature,
                    incomplete: incomplete,
                    records: records
                )
                guard built else {
                    Self.removeDatabaseFiles(at: tempURL)
                    return nil
                }
                guard rename(tempURL.path, storageURL.path) == 0 else {
                    Self.removeDatabaseFiles(at: tempURL)
                    return nil
                }
                return Connection(path: storageURL.path, mode: .readOnlyExisting)
            }
            guard let memory = Connection(path: ":memory:", mode: .readWriteCreate) else {
                return nil
            }
            let records = buildRecords()
            _ = memory.rebuild(
                signature: signature,
                incomplete: incomplete,
                records: records
            )
            return memory
        }.value
        return FullTextDatabase(connection: connection, storedSignature: signature)
    }

    public static func computeSignature(for records: [FullTextRecord]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(schemaVersion.utf8))
        let separator = Data([0])
        for record in records {
            hasher.update(data: Data(record.documentID.utf8))
            hasher.update(data: separator)
            hasher.update(data: Data("\(record.kind):\(record.piece ?? -1):\(record.seconds ?? -1):".utf8))
            hasher.update(data: Data(record.text.utf8))
            hasher.update(data: separator)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func writeDatabase(
        at url: URL,
        signature: String,
        incomplete: Bool,
        records: [FullTextRecord]
    ) -> Bool {
        guard let builder = Connection(path: url.path, mode: .readWriteCreate) else {
            return false
        }
        return builder.rebuild(
            signature: signature,
            incomplete: incomplete,
            records: records
        )
    }

    private static func removeDatabaseFiles(at url: URL) {
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-journal"))
    }
}
