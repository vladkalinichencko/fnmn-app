import CryptoKit
import Foundation
import os
import SQLite3

public struct SearchIndex: Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let schemaVersion = "u61-v2"
    private static let maxTotalHits = 5_000

    private final class Database: @unchecked Sendable {
        let queue = DispatchQueue(label: "reed.search.sqlite", qos: .userInitiated)
        let db: OpaquePointer
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)

        init?(path: String) {
            var handle: OpaquePointer?
            guard sqlite3_open_v2(
                path,
                &handle,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
                nil
            ) == SQLITE_OK, let handle else {
                if let handle {
                    sqlite3_close(handle)
                }
                return nil
            }
            db = handle
            sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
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

        func storedSignature() -> String? {
            queue.sync {
                let sql = "SELECT value FROM meta WHERE key = 'signature' LIMIT 1;"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    return nil
                }
                defer {
                    sqlite3_finalize(statement)
                }
                guard sqlite3_step(statement) == SQLITE_ROW,
                      let rawValue = sqlite3_column_text(statement, 0) else {
                    return nil
                }
                return String(cString: rawValue)
            }
        }

        func rebuild(
            signature: String,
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
                let metaSQL = "INSERT INTO meta(key, value) VALUES ('signature', ?);"
                if sqlite3_prepare_v2(db, metaSQL, -1, &metaStatement, nil) == SQLITE_OK, let metaStatement {
                    sqlite3_bind_text(metaStatement, 1, signature, -1, SearchIndex.sqliteTransient)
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

        func query(foldedQuery: String, originalQuery: String) -> [SearchHit] {
            queue.sync {
                if cancelFlag.withLock({ $0 }) {
                    return []
                }
                guard let matchExpression = Self.ftsExpression(from: foldedQuery) else {
                    return []
                }
                let sql = """
                SELECT item_id, kind, piece, seconds, text
                FROM docs
                WHERE docs MATCH ?
                LIMIT ?;
                """
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    return []
                }
                defer {
                    sqlite3_finalize(statement)
                }

                sqlite3_bind_text(statement, 1, matchExpression, -1, SearchIndex.sqliteTransient)
                sqlite3_bind_int(statement, 2, Int32(SearchIndex.maxTotalHits))

                var results: [SearchHit] = []
                while sqlite3_step(statement) == SQLITE_ROW {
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
                    results.append(
                        SearchHit(
                            itemID: itemID,
                            source: source,
                            piece: piece,
                            seconds: seconds,
                            text: excerpt.text,
                            span: excerpt.span
                        )
                    )
                }
                return results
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

    private init(database: Database?) {
        self.database = database
    }

    public static func load(
        bodies: [String: SearchBody],
        plainText: @escaping @Sendable (String) -> String,
        storageURL: URL? = nil
    ) async -> SearchIndex {
        let signature = Self.computeSignature(for: bodies)
        let database = await Task.detached(priority: .userInitiated) { () -> Database? in
            if let storageURL {
                try? FileManager.default.createDirectory(
                    at: storageURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if let existing = Database(path: storageURL.path),
                   existing.storedSignature() == signature {
                    return existing
                }
                guard let fresh = Database(path: storageURL.path) else {
                    return nil
                }
                _ = fresh.rebuild(signature: signature, bodies: bodies, plainText: plainText)
                return fresh
            }
            guard let memory = Database(path: ":memory:") else {
                return nil
            }
            _ = memory.rebuild(signature: signature, bodies: bodies, plainText: plainText)
            return memory
        }.value
        return SearchIndex(database: database)
    }

    public static func fastPlainText(_ markdown: String) -> String {
        markdown
            .replacing(/!\[([^\]]*)\]\([^)]*\)/) { $0.1 }
            .replacing(/\[([^\]]*)\]\([^)]*\)/) { $0.1 }
            .replacing(/\\(?:text|mathrm|mathbf|mathit|mathcal|operatorname)\{([^}]*)\}/) { $0.1 }
            .replacing(/\\(?:left|right|big|Big|bigg|Bigg)\b/, with: "")
            .replacing(/\\[a-zA-Z]+\*?/, with: " ")
            .replacing(/\$\$([^$]*)\$\$/) { $0.1 }
            .replacing(/\$([^$]*)\$/) { $0.1 }
            .replacing(/\\\[|\\\]|\\\(|\\\)/, with: " ")
            .replacing(/[*_~`#{}^]/, with: "")
            .replacing(/[ \t]{2,}/, with: " ")
            .replacing(/[ ]*\n[ ]*/, with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
            let bodyHits = await withTaskCancellationHandler {
                await Task.detached(priority: .userInitiated) {
                    database.query(foldedQuery: foldedQuery, originalQuery: query)
                }.value
            } onCancel: {
                database.cancelFlag.withLock { $0 = true }
            }
            guard !Task.isCancelled else {
                return []
            }
            if !bodyHits.isEmpty {
                collectedHits += bodyHits
                var bodyOrder: [String] = []
                var bodyByItemID: [String: [SearchHit]] = [:]
                for hit in bodyHits {
                    if bodyByItemID[hit.itemID] == nil {
                        bodyOrder.append(hit.itemID)
                        bodyByItemID[hit.itemID] = []
                    }
                    bodyByItemID[hit.itemID]?.append(hit)
                }
                for itemID in bodyOrder {
                    guard !Task.isCancelled else {
                        return []
                    }
                    let combined = (materialHitsByItemID[itemID] ?? []) + (bodyByItemID[itemID] ?? [])
                    yieldedItemIDs.insert(itemID)
                    await yield(combined)
                }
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
