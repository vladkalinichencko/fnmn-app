import CryptoKit
import Foundation
import os
import SQLite3

public struct SearchIndex: Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let schemaVersion = "u61-v3"
    private static let maxTotalHits = 5_000
    private static let streamBatchLimit = 25

    private enum OpenMode {
        case readOnlyExisting
        case readWriteExisting
        case readWriteCreate
    }

    private final class Database: @unchecked Sendable {
        let queue = DispatchQueue(label: "reed.search.sqlite", qos: .userInitiated)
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
                    let instance = Unmanaged<Database>.fromOpaque(pointer).takeUnretainedValue()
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
                sqlite3_bind_text(statement, 1, key, -1, SearchIndex.sqliteTransient)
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
            bodies: [String: SearchBody],
            plainText: @Sendable (String) -> String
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

                for (_, body) in bodies {
                    for paragraph in body.paragraphs {
                        let clean = plainText(paragraph.markdown)
                        guard !clean.isEmpty else {
                            continue
                        }
                        bindAndStep(
                            statement,
                            itemID: body.materialID,
                            kind: 0,
                            piece: paragraph.piece,
                            seconds: nil,
                            text: clean
                        )
                    }
                    for cue in body.cues {
                        let clean = plainText(cue.text)
                        guard !clean.isEmpty else {
                            continue
                        }
                        bindAndStep(
                            statement,
                            itemID: body.materialID,
                            kind: 1,
                            piece: nil,
                            seconds: cue.seconds,
                            text: clean
                        )
                    }
                }

                var metaStatement: OpaquePointer?
                let metaSQL = "INSERT INTO meta(key, value) VALUES (?, ?);"
                if sqlite3_prepare_v2(db, metaSQL, -1, &metaStatement, nil) == SQLITE_OK, let metaStatement {
                    sqlite3_bind_text(metaStatement, 1, "signature", -1, SearchIndex.sqliteTransient)
                    sqlite3_bind_text(metaStatement, 2, signature, -1, SearchIndex.sqliteTransient)
                    sqlite3_step(metaStatement)
                    sqlite3_reset(metaStatement)
                    sqlite3_clear_bindings(metaStatement)
                    sqlite3_bind_text(metaStatement, 1, "incomplete", -1, SearchIndex.sqliteTransient)
                    sqlite3_bind_text(metaStatement, 2, incomplete ? "1" : "0", -1, SearchIndex.sqliteTransient)
                    sqlite3_step(metaStatement)
                    sqlite3_finalize(metaStatement)
                }
                sqlite3_exec(db, "COMMIT;", nil, nil, nil)
                sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
                return true
            }
        }

        private func bindAndStep(
            _ statement: OpaquePointer,
            itemID: String,
            kind: Int32,
            piece: Int?,
            seconds: Double?,
            text: String
        ) {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            sqlite3_bind_text(statement, 1, itemID, -1, SearchIndex.sqliteTransient)
            sqlite3_bind_int(statement, 2, kind)
            if let piece {
                sqlite3_bind_int64(statement, 3, Int64(piece))
            } else {
                sqlite3_bind_null(statement, 3)
            }
            if let seconds {
                sqlite3_bind_double(statement, 4, seconds)
            } else {
                sqlite3_bind_null(statement, 4)
            }
            sqlite3_bind_text(statement, 5, text, -1, SearchIndex.sqliteTransient)
            sqlite3_step(statement)
        }

        func streamQuery(foldedQuery: String, originalQuery: String) -> AsyncStream<[SearchHit]> {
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

                    sqlite3_bind_text(statement, 1, matchExpression, -1, SearchIndex.sqliteTransient)
                    sqlite3_bind_int(statement, 2, Int32(SearchIndex.maxTotalHits))

                    var currentItemID: String?
                    var currentBatch: [SearchHit] = []
                    while sqlite3_step(statement) == SQLITE_ROW {
                        if self.cancelFlag.withLock({ $0 }) {
                            return
                        }
                        guard let rawItemID = sqlite3_column_text(statement, 0),
                              let rawTextPointer = sqlite3_column_text(statement, 4) else {
                            continue
                        }
                        let itemID = String(cString: rawItemID)
                        let rawText = String(cString: rawTextPointer)
                        guard let firstSpan = ReadingSearch.spans(of: originalQuery, in: rawText, wholeWords: true).first else {
                            continue
                        }
                        let kindCode = sqlite3_column_int(statement, 1)
                        let source: SearchSource = kindCode == 1 ? .transcript : .text
                        let piece: Int? = sqlite3_column_type(statement, 2) == SQLITE_NULL
                            ? nil
                            : Int(sqlite3_column_int64(statement, 2))
                        let seconds: Double? = sqlite3_column_type(statement, 3) == SQLITE_NULL
                            ? nil
                            : sqlite3_column_double(statement, 3)
                        let excerpt = SearchExcerpt.around(rawText, span: firstSpan)
                        let hit = SearchHit(
                            itemID: itemID,
                            source: source,
                            piece: piece,
                            seconds: seconds,
                            text: excerpt.text,
                            span: excerpt.span
                        )
                        if let activeItemID = currentItemID, activeItemID != itemID {
                            continuation.yield(currentBatch)
                            currentBatch.removeAll(keepingCapacity: true)
                        }
                        currentItemID = itemID
                        currentBatch.append(hit)
                        if currentBatch.count >= SearchIndex.streamBatchLimit {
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

    private let database: Database?
    private let storedSignatureValue: String?

    private init(database: Database?, storedSignature: String? = nil) {
        self.database = database
        self.storedSignatureValue = storedSignature
    }

    public func isCurrent(forManifest manifestSignature: String) -> Bool {
        storedSignatureValue == Self.qualifiedSignature(manifestSignature)
    }

    public static func openExisting(
        storageURL: URL,
        expectedManifestSignature: String? = nil
    ) async -> (index: SearchIndex, isUpToDate: Bool, incomplete: Bool)? {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: storageURL.path) else {
                return nil
            }
            let candidate: Database?
            if let readOnly = Database(path: storageURL.path, mode: .readOnlyExisting),
               readOnly.hasDocsTable() {
                candidate = readOnly
            } else if let readWrite = Database(path: storageURL.path, mode: .readWriteExisting),
                      readWrite.hasDocsTable() {
                candidate = readWrite
            } else {
                return nil
            }
            guard let database = candidate else {
                return nil
            }
            let storedSignature = database.storedSignature()
            let incomplete = database.storedMetadata(key: "incomplete") == "1"
            let isUpToDate: Bool
            if let expectedManifestSignature {
                isUpToDate = storedSignature == Self.qualifiedSignature(expectedManifestSignature)
            } else {
                isUpToDate = storedSignature?.hasPrefix("\(Self.schemaVersion):") == true
            }
            return (
                index: SearchIndex(database: database, storedSignature: storedSignature),
                isUpToDate: isUpToDate,
                incomplete: incomplete
            )
        }.value
    }

    public static func load(
        bodies: [String: SearchBody],
        plainText: @escaping @Sendable (String) -> String,
        storageURL: URL? = nil,
        manifestSignature: String? = nil,
        incomplete: Bool = false
    ) async -> SearchIndex {
        let signature = manifestSignature.map(Self.qualifiedSignature)
            ?? Self.qualifiedSignature(Self.computeSignature(for: bodies))
        let database = await Task.detached(priority: .userInitiated) { () -> Database? in
            if let storageURL {
                try? FileManager.default.createDirectory(
                    at: storageURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if FileManager.default.fileExists(atPath: storageURL.path),
                   let existing = Database(path: storageURL.path, mode: .readOnlyExisting),
                   existing.hasDocsTable(),
                   existing.storedSignature() == signature {
                    return existing
                }
                let tempURL = storageURL.appendingPathExtension("building-\(UUID().uuidString)")
                Self.removeDatabaseFiles(at: tempURL)
                let built = Self.writeDatabase(
                    at: tempURL,
                    signature: signature,
                    incomplete: incomplete,
                    bodies: bodies,
                    plainText: plainText
                )
                guard built else {
                    Self.removeDatabaseFiles(at: tempURL)
                    return nil
                }
                guard rename(tempURL.path, storageURL.path) == 0 else {
                    Self.removeDatabaseFiles(at: tempURL)
                    return nil
                }
                return Database(path: storageURL.path, mode: .readOnlyExisting)
            }
            guard let memory = Database(path: ":memory:", mode: .readWriteCreate) else {
                return nil
            }
            _ = memory.rebuild(
                signature: signature,
                incomplete: incomplete,
                bodies: bodies,
                plainText: plainText
            )
            return memory
        }.value
        return SearchIndex(database: database, storedSignature: signature)
    }

    private static func writeDatabase(
        at url: URL,
        signature: String,
        incomplete: Bool,
        bodies: [String: SearchBody],
        plainText: @Sendable (String) -> String
    ) -> Bool {
        guard let builder = Database(path: url.path, mode: .readWriteCreate) else {
            return false
        }
        return builder.rebuild(
            signature: signature,
            incomplete: incomplete,
            bodies: bodies,
            plainText: plainText
        )
    }

    private static func removeDatabaseFiles(at url: URL) {
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        try? manager.removeItem(at: URL(fileURLWithPath: url.path + "-journal"))
    }

    private static func qualifiedSignature(_ raw: String) -> String {
        "\(schemaVersion):\(raw)"
    }

    private struct ReplacementRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String) {
            self.regex = try! NSRegularExpression(pattern: pattern)
            self.template = template
        }
    }

    private static let fastPlainTextRules: [ReplacementRule] = [
        ReplacementRule(#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
        ReplacementRule(#"\[([^\]]*)\]\([^)]*\)"#, "$1"),
        ReplacementRule(#"\\(?:text|mathrm|mathbf|mathit|mathcal|operatorname)\{([^}]*)\}"#, "$1"),
        ReplacementRule(#"\\(?:l?dots|cdots|vdots|ddots)\b"#, "…"),
        ReplacementRule(#"\\(?:left|right|big|Big|bigg|Bigg)\b"#, ""),
        ReplacementRule(#"\\[,;:! ]"#, " "),
        ReplacementRule(#"\\[a-zA-Z]+\*?"#, " "),
        ReplacementRule(#"\$\$([^$]*)\$\$"#, "$1"),
        ReplacementRule(#"\$([^$]*)\$"#, "$1"),
        ReplacementRule(#"\\\[|\\\]|\\\(|\\\)"#, " "),
        ReplacementRule(#"[*_~`#{}^]"#, ""),
        ReplacementRule(#"\s+"#, " "),
        ReplacementRule(#"[ ]+([,;:.!?\)\]])"#, "$1"),
        ReplacementRule(#"([\(\[])[ ]+"#, "$1")
    ]

    public static func fastPlainText(_ markdown: String) -> String {
        let buffer = NSMutableString(string: markdown)
        for rule in fastPlainTextRules {
            rule.regex.replaceMatches(
                in: buffer,
                range: NSRange(location: 0, length: buffer.length),
                withTemplate: rule.template
            )
        }
        return (buffer as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func bodyHits(
        in body: SearchBody,
        query: String,
        plainText: @Sendable (String) -> String
    ) -> [SearchHit] {
        guard query.contains(where: { !$0.isWhitespace }) else {
            return []
        }
        var results: [SearchHit] = []
        for paragraph in body.paragraphs {
            let clean = plainText(paragraph.markdown)
            guard !clean.isEmpty,
                  let firstSpan = ReadingSearch.spans(of: query, in: clean, wholeWords: true).first else {
                continue
            }
            let excerpt = SearchExcerpt.around(clean, span: firstSpan)
            results.append(
                SearchHit(
                    itemID: body.materialID,
                    source: .text,
                    piece: paragraph.piece,
                    text: excerpt.text,
                    span: excerpt.span
                )
            )
        }
        for cue in body.cues {
            let clean = plainText(cue.text)
            guard !clean.isEmpty,
                  let firstSpan = ReadingSearch.spans(of: query, in: clean, wholeWords: true).first else {
                continue
            }
            let excerpt = SearchExcerpt.around(clean, span: firstSpan)
            results.append(
                SearchHit(
                    itemID: body.materialID,
                    source: .transcript,
                    seconds: cue.seconds,
                    text: excerpt.text,
                    span: excerpt.span
                )
            )
        }
        return results
    }

    private static func computeSignature(for bodies: [String: SearchBody]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(schemaVersion.utf8))
        let separator = Data([0])
        for key in bodies.keys.sorted() {
            guard let body = bodies[key] else {
                continue
            }
            hasher.update(data: Data(key.utf8))
            hasher.update(data: separator)
            hasher.update(data: Data("\(body.paragraphs.count):\(body.cues.count)".utf8))
            hasher.update(data: separator)
            for paragraph in body.paragraphs {
                hasher.update(data: Data("\(paragraph.piece):".utf8))
                hasher.update(data: Data(paragraph.markdown.utf8))
                hasher.update(data: separator)
            }
            for cue in body.cues {
                hasher.update(data: Data("\(cue.seconds):".utf8))
                hasher.update(data: Data(cue.text.utf8))
                hasher.update(data: separator)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func hits(
        query: String,
        articles: [ArticleEntry],
        annotations: [Annotation],
        addedAt: [String: Date],
        yield: @MainActor ([SearchHit]) -> Void = { _ in }
    ) async -> [SearchHit] {
        guard query.contains(where: { !$0.isWhitespace }) else {
            return []
        }

        let foldedQuery = TextFold.folded(query)
        let materialHits: [SearchHit] = articles.compactMap { article in
            guard !ReadingSearch.spans(of: query, in: article.searchText, wholeWords: true).isEmpty else {
                return nil
            }
            let summaryText = article.excerpt ?? article.material.byline ?? article.material.sourceURL?.host() ?? ""
            let summarySpan = ReadingSearch.spans(of: query, in: summaryText, wholeWords: true).first
                ?? ReadingSearch.spans(of: query, in: summaryText).first
            return SearchHit(
                itemID: article.material.id,
                source: .material,
                text: summaryText,
                span: summarySpan
            )
        }
        var materialHitsByItemID: [String: [SearchHit]] = [:]
        for hit in materialHits {
            materialHitsByItemID[hit.itemID, default: []].append(hit)
        }
        var collectedHits = materialHits
        var yieldedItemIDs: Set<String> = []

        if let database {
            database.cancelFlag.withLock { $0 = false }
            let stream = database.streamQuery(foldedQuery: foldedQuery, originalQuery: query)
            await withTaskCancellationHandler {
                for await batch in stream {
                    guard !Task.isCancelled else {
                        return
                    }
                    collectedHits += batch
                    guard let itemID = batch.first?.itemID else {
                        continue
                    }
                    let materialPrefix = yieldedItemIDs.contains(itemID)
                        ? []
                        : (materialHitsByItemID[itemID] ?? [])
                    yieldedItemIDs.insert(itemID)
                    await yield(materialPrefix + batch)
                }
            } onCancel: {
                database.cancelFlag.withLock { $0 = true }
            }
            guard !Task.isCancelled else {
                return []
            }
        }

        var annotationHits: [SearchHit] = []
        for annotation in annotations {
            guard !Task.isCancelled else {
                return []
            }
            let matchedText: String
            if !annotation.note.isEmpty, TextFold.folded(annotation.note).contains(foldedQuery) {
                matchedText = annotation.note
            } else if let matchingMark = annotation.marks.first(where: { TextFold.folded($0.quote).contains(foldedQuery) }) {
                matchedText = matchingMark.quote
            } else if TextFold.folded(annotation.text).contains(foldedQuery) {
                matchedText = annotation.text
            } else {
                continue
            }
            if let firstSpan = ReadingSearch.spans(of: query, in: matchedText, wholeWords: true).first {
                let excerpt = SearchExcerpt.around(matchedText, span: firstSpan)
                annotationHits.append(
                    SearchHit(
                        itemID: annotation.materialID,
                        source: .annotation,
                        piece: annotation.openingPiece,
                        seconds: annotation.seconds,
                        text: excerpt.text,
                        span: excerpt.span
                    )
                )
            }
        }
        guard !Task.isCancelled else {
            return []
        }
        if !annotationHits.isEmpty {
            collectedHits += annotationHits
            var annotationOrder: [String] = []
            var annotationByItemID: [String: [SearchHit]] = [:]
            for hit in annotationHits {
                if annotationByItemID[hit.itemID] == nil {
                    annotationOrder.append(hit.itemID)
                    annotationByItemID[hit.itemID] = []
                }
                annotationByItemID[hit.itemID]?.append(hit)
            }
            for itemID in annotationOrder {
                guard !Task.isCancelled else {
                    return []
                }
                let materialPrefix = yieldedItemIDs.contains(itemID) ? [] : (materialHitsByItemID[itemID] ?? [])
                yieldedItemIDs.insert(itemID)
                await yield(materialPrefix + (annotationByItemID[itemID] ?? []))
            }
        }

        for hit in materialHits where !yieldedItemIDs.contains(hit.itemID) {
            guard !Task.isCancelled else {
                return []
            }
            yieldedItemIDs.insert(hit.itemID)
            await yield(materialHitsByItemID[hit.itemID] ?? [hit])
        }

        if collectedHits.isEmpty {
            let fuzzyHits: [SearchHit] = articles.compactMap { article in
                guard ReadingSearch.fuzzyMatches(query: query, in: article.searchText) else {
                    return nil
                }
                let summaryText = article.excerpt ?? article.material.byline ?? article.material.sourceURL?.host() ?? ""
                let summarySpan = ReadingSearch.fuzzySpans(query: query, in: summaryText).first
                return SearchHit(
                    itemID: article.material.id,
                    source: .material,
                    text: summaryText,
                    span: summarySpan
                )
            }
            if !fuzzyHits.isEmpty {
                collectedHits = fuzzyHits
                for hit in fuzzyHits where !yieldedItemIDs.contains(hit.itemID) {
                    guard !Task.isCancelled else {
                        return []
                    }
                    yieldedItemIDs.insert(hit.itemID)
                    await yield([hit])
                }
            }
        }

        let sourceOrder = Dictionary(uniqueKeysWithValues: SearchSource.allCases.enumerated().map { ($1, $0) })
        return collectedHits.sorted { left, right in
            let leftOrder = sourceOrder[left.source] ?? 0
            let rightOrder = sourceOrder[right.source] ?? 0
            if leftOrder != rightOrder {
                return leftOrder < rightOrder
            }
            let leftDate = addedAt[left.itemID] ?? .distantPast
            let rightDate = addedAt[right.itemID] ?? .distantPast
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            if left.piece != right.piece {
                return (left.piece ?? 0) < (right.piece ?? 0)
            }
            return (left.seconds ?? 0) < (right.seconds ?? 0)
        }
    }
}
