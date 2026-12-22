import Foundation
import os
import SQLite3

public struct SearchIndex: Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let maxFTSHits = 400
    private static let maxShortHits = 200

    private final class Database: @unchecked Sendable {
        let queue = DispatchQueue(label: "reed.search.sqlite", qos: .userInitiated)
        let db: OpaquePointer
        let cancelFlag = OSAllocatedUnfairLock(initialState: false)

        init?() {
            var handle: OpaquePointer?
            guard sqlite3_open_v2(
                ":memory:",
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
            let createSQL = """
            CREATE VIRTUAL TABLE IF NOT EXISTS docs USING fts5(
                item_id UNINDEXED,
                kind UNINDEXED,
                piece UNINDEXED,
                seconds UNINDEXED,
                raw UNINDEXED,
                folded,
                tokenize='trigram'
            );
            """
            guard sqlite3_exec(db, createSQL, nil, nil, nil) == SQLITE_OK else {
                sqlite3_close(db)
                return nil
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

        func insert(bodies: [String: SearchBody], plainText: @Sendable (String) -> String) {
            queue.sync {
                sqlite3_exec(db, "BEGIN TRANSACTION;", nil, nil, nil)
                let sql = "INSERT INTO docs(item_id, kind, piece, seconds, raw, folded) VALUES (?, ?, ?, ?, ?, ?);"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                    return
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
                        let folded = TextFold.folded(clean)
                        bindAndStep(
                            statement,
                            itemID: body.materialID,
                            kind: 0,
                            piece: paragraph.piece,
                            seconds: nil,
                            raw: clean,
                            folded: folded
                        )
                    }
                    for cue in body.cues {
                        let clean = plainText(cue.text)
                        guard !clean.isEmpty else {
                            continue
                        }
                        let folded = TextFold.folded(clean)
                        bindAndStep(
                            statement,
                            itemID: body.materialID,
                            kind: 1,
                            piece: nil,
                            seconds: cue.seconds,
                            raw: clean,
                            folded: folded
                        )
                    }
                }
                sqlite3_exec(db, "COMMIT;", nil, nil, nil)
            }
        }

        private func bindAndStep(
            _ statement: OpaquePointer,
            itemID: String,
            kind: Int32,
            piece: Int?,
            seconds: Double?,
            raw: String,
            folded: String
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
            sqlite3_bind_text(statement, 5, raw, -1, SearchIndex.sqliteTransient)
            sqlite3_bind_text(statement, 6, folded, -1, SearchIndex.sqliteTransient)
            sqlite3_step(statement)
        }

        func query(foldedQuery: String, originalQuery: String) -> [SearchHit] {
            queue.sync {
                if cancelFlag.withLock({ $0 }) {
                    return []
                }
                let useFTS = foldedQuery.count >= 3
                let sql = useFTS
                    ? "SELECT item_id, kind, piece, seconds, raw FROM docs WHERE docs MATCH ? LIMIT ?;"
                    : "SELECT item_id, kind, piece, seconds, raw FROM docs WHERE folded LIKE ? ESCAPE '\\' LIMIT ?;"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    return []
                }
                defer {
                    sqlite3_finalize(statement)
                }

                let parameter: String
                let limit: Int32
                if useFTS {
                    let escaped = foldedQuery.replacingOccurrences(of: "\"", with: "\"\"")
                    parameter = "\"\(escaped)\""
                    limit = Int32(SearchIndex.maxFTSHits)
                } else {
                    let escaped = foldedQuery
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "%", with: "\\%")
                        .replacingOccurrences(of: "_", with: "\\_")
                    parameter = "%\(escaped)%"
                    limit = Int32(SearchIndex.maxShortHits)
                }

                sqlite3_bind_text(statement, 1, parameter, -1, SearchIndex.sqliteTransient)
                sqlite3_bind_int(statement, 2, limit)

                var results: [SearchHit] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let rawItemID = sqlite3_column_text(statement, 0),
                          let rawTextPointer = sqlite3_column_text(statement, 4) else {
                        continue
                    }
                    let itemID = String(cString: rawItemID)
                    let kindCode = sqlite3_column_int(statement, 1)
                    let source: SearchSource = kindCode == 1 ? .transcript : .text
                    let piece: Int? = sqlite3_column_type(statement, 2) == SQLITE_NULL
                        ? nil
                        : Int(sqlite3_column_int64(statement, 2))
                    let seconds: Double? = sqlite3_column_type(statement, 3) == SQLITE_NULL
                        ? nil
                        : sqlite3_column_double(statement, 3)
                    let rawText = String(cString: rawTextPointer)
                    guard let firstSpan = ReadingSearch.spans(of: originalQuery, in: rawText).first else {
                        continue
                    }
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
    }

    private let database: Database?

    private init(database: Database?) {
        self.database = database
    }

    public static func load(
        bodies: [String: SearchBody],
        plainText: @escaping @Sendable (String) -> String
    ) async -> SearchIndex {
        let database = await Task.detached(priority: .userInitiated) { () -> Database? in
            guard let instance = Database() else {
                return nil
            }
            instance.insert(bodies: bodies, plainText: plainText)
            return instance
        }.value
        return SearchIndex(database: database)
    }

    public static func fastPlainText(_ markdown: String) -> String {
        markdown
            .replacing(/!\[([^\]]*)\]\([^)]*\)/) { $0.1 }
            .replacing(/\[([^\]]*)\]\([^)]*\)/) { $0.1 }
            .replacing(/[*_~`#]/, with: "")
            .replacing(/\s+/, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
        var collectedHits: [SearchHit] = articles.compactMap { article in
            guard article.searchText.contains(foldedQuery) else {
                return nil
            }
            let summaryText = article.excerpt ?? article.material.byline ?? article.material.sourceURL?.host() ?? ""
            return SearchHit(itemID: article.material.id, source: .material, text: summaryText)
        }

        if !collectedHits.isEmpty {
            await yield(collectedHits)
        }
        guard !Task.isCancelled else {
            return []
        }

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
                await yield(bodyHits)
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
            if let firstSpan = ReadingSearch.spans(of: query, in: matchedText).first {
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
            await yield(annotationHits)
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
