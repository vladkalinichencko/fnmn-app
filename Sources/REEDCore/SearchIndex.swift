import CryptoKit
import Foundation
@_exported import SearchEngine

public typealias ReadingSearch = TextMatcher

public struct SearchIndex: Sendable {
    private let database: FullTextDatabase?

    private init(database: FullTextDatabase?) {
        self.database = database
    }

    public func isCurrent(forManifest manifestSignature: String) -> Bool {
        database?.isCurrent(forManifest: manifestSignature) ?? false
    }

    public static func openExisting(
        storageURL: URL,
        expectedManifestSignature: String? = nil
    ) async -> (index: SearchIndex, isUpToDate: Bool, incomplete: Bool)? {
        guard let opened = await FullTextDatabase.openExisting(
            storageURL: storageURL,
            expectedManifestSignature: expectedManifestSignature
        ) else {
            return nil
        }
        return (
            index: SearchIndex(database: opened.database),
            isUpToDate: opened.isUpToDate,
            incomplete: opened.incomplete
        )
    }

    public static func load(
        bodies: [String: SearchBody],
        plainText: @escaping @Sendable (String) -> String,
        storageURL: URL? = nil,
        manifestSignature: String? = nil,
        incomplete: Bool = false
    ) async -> SearchIndex {
        let signature = manifestSignature ?? Self.computeSignature(for: bodies)
        let database = await FullTextDatabase.load(
            signature: signature,
            storageURL: storageURL,
            incomplete: incomplete
        ) {
            Self.records(from: bodies, plainText: plainText)
        }
        return SearchIndex(database: database)
    }

    public static func fastPlainText(_ markdown: String) -> String {
        PlainTextExtractor.extract(markdown)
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
                  let firstSpan = TextMatcher.spans(of: query, in: clean, wholeWords: true).first else {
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
                  let firstSpan = TextMatcher.spans(of: query, in: clean, wholeWords: true).first else {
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

    private static func records(
        from bodies: [String: SearchBody],
        plainText: @Sendable (String) -> String
    ) -> [FullTextRecord] {
        var result: [FullTextRecord] = []
        for (_, body) in bodies {
            for paragraph in body.paragraphs {
                let clean = plainText(paragraph.markdown)
                guard !clean.isEmpty else {
                    continue
                }
                result.append(
                    FullTextRecord(
                        documentID: body.materialID,
                        kind: 0,
                        piece: paragraph.piece,
                        seconds: nil,
                        text: clean
                    )
                )
            }
            for cue in body.cues {
                let clean = plainText(cue.text)
                guard !clean.isEmpty else {
                    continue
                }
                result.append(
                    FullTextRecord(
                        documentID: body.materialID,
                        kind: 1,
                        piece: nil,
                        seconds: cue.seconds,
                        text: clean
                    )
                )
            }
        }
        return result
    }

    private static func computeSignature(for bodies: [String: SearchBody]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(FullTextDatabase.schemaVersion.utf8))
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
        let materialHits = Self.materialTitleHits(query: query, articles: articles)
        let materialHitsByItemID = Dictionary(grouping: materialHits, by: \.itemID)
        var collectedHits = materialHits
        var yieldedItemIDs: Set<String> = []

        if let database {
            let dbHits = await streamDatabaseHits(
                database: database,
                foldedQuery: foldedQuery,
                query: query,
                materialHitsByItemID: materialHitsByItemID,
                yieldedItemIDs: &yieldedItemIDs,
                yield: yield
            )
            guard !Task.isCancelled else {
                return []
            }
            collectedHits += dbHits
        }

        let annotationHits = Self.matchingAnnotations(
            annotations,
            query: query,
            foldedQuery: foldedQuery
        )
        guard !Task.isCancelled else {
            return []
        }
        if !annotationHits.isEmpty {
            collectedHits += annotationHits
            let completed = await yieldAnnotationHits(
                annotationHits,
                materialHitsByItemID: materialHitsByItemID,
                yieldedItemIDs: &yieldedItemIDs,
                yield: yield
            )
            guard completed else {
                return []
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
            let fuzzyHits = Self.fuzzyMaterialHits(query: query, articles: articles)
            collectedHits = fuzzyHits
            for hit in fuzzyHits where !yieldedItemIDs.contains(hit.itemID) {
                guard !Task.isCancelled else {
                    return []
                }
                yieldedItemIDs.insert(hit.itemID)
                await yield([hit])
            }
        }

        return Self.sortHits(collectedHits, addedAt: addedAt)
    }

    private func streamDatabaseHits(
        database: FullTextDatabase,
        foldedQuery: String,
        query: String,
        materialHitsByItemID: [String: [SearchHit]],
        yieldedItemIDs: inout Set<String>,
        yield: @MainActor ([SearchHit]) -> Void
    ) async -> [SearchHit] {
        var collected: [SearchHit] = []
        database.resetCancellation()
        let stream = database.streamQuery(foldedQuery: foldedQuery, originalQuery: query)
        await withTaskCancellationHandler {
            for await rawBatch in stream {
                guard !Task.isCancelled else {
                    return
                }
                let batch = rawBatch.map { match in
                    SearchHit(
                        itemID: match.documentID,
                        source: match.kind == 1 ? .transcript : .text,
                        piece: match.piece,
                        seconds: match.seconds,
                        text: match.text,
                        span: match.span
                    )
                }
                collected += batch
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
            database.cancelQuery()
        }
        return collected
    }

    private func yieldAnnotationHits(
        _ annotationHits: [SearchHit],
        materialHitsByItemID: [String: [SearchHit]],
        yieldedItemIDs: inout Set<String>,
        yield: @MainActor ([SearchHit]) -> Void
    ) async -> Bool {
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
                return false
            }
            let materialPrefix = yieldedItemIDs.contains(itemID) ? [] : (materialHitsByItemID[itemID] ?? [])
            yieldedItemIDs.insert(itemID)
            await yield(materialPrefix + (annotationByItemID[itemID] ?? []))
        }
        return true
    }

    private static func materialTitleHits(query: String, articles: [ArticleEntry]) -> [SearchHit] {
        articles.compactMap { article in
            guard !TextMatcher.spans(of: query, in: article.searchText, wholeWords: true).isEmpty else {
                return nil
            }
            let summaryText = article.excerpt ?? article.material.byline ?? article.material.sourceURL?.host() ?? ""
            let summarySpan = TextMatcher.spans(of: query, in: summaryText, wholeWords: true).first
                ?? TextMatcher.spans(of: query, in: summaryText).first
            return SearchHit(
                itemID: article.material.id,
                source: .material,
                text: summaryText,
                span: summarySpan
            )
        }
    }

    private static func matchingAnnotations(
        _ annotations: [Annotation],
        query: String,
        foldedQuery: String
    ) -> [SearchHit] {
        var annotationHits: [SearchHit] = []
        for annotation in annotations {
            guard !Task.isCancelled else {
                return []
            }
            guard let matchedText = matchedAnnotationText(annotation, foldedQuery: foldedQuery),
                  let firstSpan = TextMatcher.spans(of: query, in: matchedText, wholeWords: true).first else {
                continue
            }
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
        return annotationHits
    }

    private static func matchedAnnotationText(
        _ annotation: Annotation,
        foldedQuery: String
    ) -> String? {
        if !annotation.note.isEmpty, TextFold.folded(annotation.note).contains(foldedQuery) {
            return annotation.note
        }
        if let matchingMark = annotation.marks.first(where: { TextFold.folded($0.quote).contains(foldedQuery) }) {
            return matchingMark.quote
        }
        if TextFold.folded(annotation.text).contains(foldedQuery) {
            return annotation.text
        }
        return nil
    }

    private static func fuzzyMaterialHits(query: String, articles: [ArticleEntry]) -> [SearchHit] {
        articles.compactMap { article in
            guard TextMatcher.fuzzyMatches(query: query, in: article.searchText) else {
                return nil
            }
            let summaryText = article.excerpt ?? article.material.byline ?? article.material.sourceURL?.host() ?? ""
            let summarySpan = TextMatcher.fuzzySpans(query: query, in: summaryText).first
            return SearchHit(
                itemID: article.material.id,
                source: .material,
                text: summaryText,
                span: summarySpan
            )
        }
    }

    private static func sortHits(_ hits: [SearchHit], addedAt: [String: Date]) -> [SearchHit] {
        let sourceOrder = Dictionary(uniqueKeysWithValues: SearchSource.allCases.enumerated().map { ($1, $0) })
        return hits.sorted { left, right in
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
