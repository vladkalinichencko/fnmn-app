import Foundation

public struct TextMatch: Equatable, Sendable {
    public let piece: Int
    public let span: TextSpan

    public init(piece: Int, span: TextSpan) {
        self.piece = piece
        self.span = span
    }
}

public enum ReadingSearch {
    private static let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    @concurrent
    public static func matches(of query: String, in texts: [Int: String]) async -> [TextMatch] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            return []
        }
        var matches: [TextMatch] = []
        for piece in texts.keys.sorted() {
            if Task.isCancelled {
                return []
            }
            matches += spans(of: trimmedQuery, in: texts[piece] ?? "").map { TextMatch(piece: piece, span: $0) }
        }
        return matches
    }

    public static func spans(of needle: String, in text: String) -> [TextSpan] {
        let nsText = text as NSString
        var spans: [TextSpan] = []
        var searchStart = 0

        while searchStart < nsText.length {
            let matchRange = nsText.range(
                of: needle,
                options: options,
                range: NSRange(location: searchStart, length: nsText.length - searchStart)
            )
            guard matchRange.location != NSNotFound, matchRange.length > 0 else {
                break
            }
            spans.append(TextSpan(start: matchRange.location, length: matchRange.length))
            searchStart = matchRange.location + matchRange.length
        }
        return spans
    }
}
