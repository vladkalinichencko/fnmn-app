import Foundation
import os

public struct SearchIndex: Sendable {
    private struct Entry: Sendable {
        let body: SearchBody
        let foldedParagraphs: [Int: String]
        let foldedCues: [Int: String]
    }

    private let bodies: [String: SearchBody]
    private let plainText: @Sendable (String) -> String
    private let cache = OSAllocatedUnfairLock(initialState: [String: Entry]())

    private init(bodies: [String: SearchBody], plainText: @escaping @Sendable (String) -> String) {
        self.bodies = bodies
        self.plainText = plainText
    }

    public static func load(bodies: [String: SearchBody], plainText: @escaping @Sendable (String) -> String) async -> SearchIndex {
        SearchIndex(bodies: bodies, plainText: plainText)
    }

    private func makeEntry(_ raw: SearchBody) -> Entry {
        let plainBody = SearchBody(
            materialID: raw.materialID,
            paragraphs: raw.paragraphs.map { SearchParagraph(piece: $0.piece, markdown: plainText($0.markdown)) },
            cues: raw.cues.map { SearchCue(seconds: $0.seconds, text: plainText($0.text)) }
        )
        return Entry(
            body: plainBody,
            foldedParagraphs: Dictionary(
                uniqueKeysWithValues: plainBody.paragraphs.map { ($0.piece, TextFold.folded($0.markdown)) }
            ),
            foldedCues: Dictionary(
                uniqueKeysWithValues: plainBody.cues.enumerated().map { ($0.offset, TextFold.folded($0.element.text)) }
            )
        )
    }

    private func entry(for materialID: String) -> Entry? {
        if let cachedEntry = cache.withLock({ $0[materialID] }) {
            return cachedEntry
        }
        guard !Task.isCancelled, let rawBody = bodies[materialID] else {
            return nil
        }
        let builtEntry = makeEntry(rawBody)
        cache.withLock { $0[materialID] = builtEntry }
        return builtEntry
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

        var pendingHits = collectedHits
        var lastFlushTime = ContinuousClock.now

        func flush() async {
            guard !pendingHits.isEmpty else {
                return
            }
            let batch = pendingHits
            pendingHits = []
            await yield(batch)
            lastFlushTime = .now
        }

        await flush()

        var wasCancelled = false
        await withTaskGroup(of: Entry?.self, returning: Void.self) { group in
            for materialID in bodies.keys {
                group.addTask { self.entry(for: materialID) }
            }
            for await entry in group {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                guard let entry else {
                    continue
                }
                var entryHits: [SearchHit] = []
                for paragraph in entry.body.paragraphs where entry.foldedParagraphs[paragraph.piece]?.contains(foldedQuery) == true {
                    entryHits += Self.matches(
                        in: paragraph.markdown,
                        of: query,
                        itemID: entry.body.materialID,
                        source: .text,
                        piece: paragraph.piece
                    )
                }
                for (cueIndex, cue) in entry.body.cues.enumerated() where entry.foldedCues[cueIndex]?.contains(foldedQuery) == true {
                    entryHits += Self.matches(
                        in: cue.text,
                        of: query,
                        itemID: entry.body.materialID,
                        source: .transcript,
                        seconds: cue.seconds
                    )
                }
                if !entryHits.isEmpty {
                    collectedHits += entryHits
                    pendingHits += entryHits
                    if pendingHits.count >= 150 || ContinuousClock.now - lastFlushTime >= .milliseconds(120) {
                        await flush()
                    }
                }
            }
        }
        if wasCancelled {
            return []
        }

        var annotationHits: [SearchHit] = []
        for annotation in annotations {
            if !annotation.note.isEmpty, TextFold.folded(annotation.note).contains(foldedQuery) {
                annotationHits += Self.matches(
                    in: annotation.note,
                    of: query,
                    itemID: annotation.materialID,
                    source: .annotation,
                    piece: annotation.piece
                )
            } else if let matchingMark = annotation.marks.first(where: { TextFold.folded($0.quote).contains(foldedQuery) }) {
                annotationHits += Self.matches(
                    in: matchingMark.quote,
                    of: query,
                    itemID: annotation.materialID,
                    source: .annotation,
                    piece: annotation.piece
                )
            } else if TextFold.folded(annotation.text).contains(foldedQuery) {
                annotationHits += Self.matches(
                    in: annotation.text,
                    of: query,
                    itemID: annotation.materialID,
                    source: .annotation,
                    piece: annotation.piece
                )
            }
        }
        if !annotationHits.isEmpty {
            collectedHits += annotationHits
            pendingHits += annotationHits
        }
        await flush()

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

    private static func matches(
        in text: String,
        of needle: String,
        itemID: String,
        source: SearchSource,
        piece: Int? = nil,
        seconds: Double? = nil
    ) -> [SearchHit] {
        ReadingSearch.spans(of: needle, in: text).map { span in
            let excerpt = SearchExcerpt.around(text, span: span)
            return SearchHit(
                itemID: itemID,
                source: source,
                piece: piece,
                seconds: seconds,
                text: excerpt.text,
                span: excerpt.span
            )
        }
    }
}
