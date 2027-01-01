import REEDDesignSystem
import SearchEngine
import SwiftUI

public enum DisplayTitle {
    public static func breakable(_ text: String) -> String {
        guard text.contains(".") || text.contains("/") else {
            return text
        }
        let indices = breakIndices(in: text)
        guard !indices.isEmpty else {
            return text
        }
        var result = text
        for index in indices.sorted().reversed() {
            result.insert("\u{200B}", at: index)
        }
        return result
    }

    public static func breakIndices(in text: String) -> [String.Index] {
        var result: [String.Index] = []
        var tokenStart = text.startIndex
        while tokenStart < text.endIndex {
            while tokenStart < text.endIndex, text[tokenStart].isWhitespace {
                tokenStart = text.index(after: tokenStart)
            }
            var tokenEnd = tokenStart
            while tokenEnd < text.endIndex, !text[tokenEnd].isWhitespace {
                tokenEnd = text.index(after: tokenEnd)
            }
            if tokenStart < tokenEnd, looksLikeDomain(text[tokenStart..<tokenEnd]) {
                result.append(contentsOf: domainBreakIndices(in: text, range: tokenStart..<tokenEnd))
            }
            tokenStart = tokenEnd
        }
        return result
    }

    private static func domainBreakIndices(
        in text: String,
        range: Range<String.Index>
    ) -> [String.Index] {
        var indices: [String.Index] = []
        var current = range.lowerBound
        while current < range.upperBound {
            let next = text.index(after: current)
            if next < range.upperBound, shouldBreak(after: text[current], before: text[next]) {
                indices.append(next)
            }
            current = next
        }
        return indices
    }

    private static func shouldBreak(after character: Character, before following: Character) -> Bool {
        if character == "." {
            return following.isASCII && (following.isLetter || following.isNumber)
        }
        return character == "/" && following != "/"
    }

    private static func looksLikeDomain(_ token: Substring) -> Bool {
        var current = token.startIndex
        while current < token.endIndex {
            if token[current] == ".",
               current > token.startIndex {
                let previous = token[token.index(before: current)]
                let nextIndex = token.index(after: current)
                if nextIndex < token.endIndex {
                    let next = token[nextIndex]
                    if previous.isASCII,
                       previous.isLetter || previous.isNumber,
                       next.isASCII,
                       next.isLetter {
                        return true
                    }
                }
            }
            current = token.index(after: current)
        }
        return false
    }
}

public extension AttributedString {
    static func highlighted(
        _ text: String,
        spans: [TextSpan],
        color: Color = REEDColor.accent.opacity(0.18),
        breakDomains: Bool = false
    ) -> AttributedString {
        var highlightedText = AttributedString(text)
        for span in spans {
            guard let matchedRange = span.range(in: text) else {
                continue
            }

            let startOffset = text.distance(from: text.startIndex, to: matchedRange.lowerBound)
            let endOffset = text.distance(from: text.startIndex, to: matchedRange.upperBound)
            let attributedStart = highlightedText.characters.index(highlightedText.startIndex, offsetBy: startOffset)
            let attributedEnd = highlightedText.characters.index(highlightedText.startIndex, offsetBy: endOffset)
            highlightedText[attributedStart..<attributedEnd].backgroundColor = color
        }
        if breakDomains {
            let indices = DisplayTitle.breakIndices(in: text)
            for breakIndex in indices.sorted().reversed() {
                let offset = text.distance(from: text.startIndex, to: breakIndex)
                let insertionIndex = highlightedText.characters.index(highlightedText.startIndex, offsetBy: offset)
                var breakSpace = AttributedString("\u{200B}")
                if offset > 0, insertionIndex < highlightedText.endIndex {
                    let beforeIndex = highlightedText.characters.index(before: insertionIndex)
                    if highlightedText[beforeIndex..<insertionIndex].backgroundColor == color,
                       highlightedText[insertionIndex..<highlightedText.characters.index(after: insertionIndex)].backgroundColor == color {
                        breakSpace.backgroundColor = color
                    }
                }
                highlightedText.insert(breakSpace, at: insertionIndex)
            }
        }
        return highlightedText
    }
}
