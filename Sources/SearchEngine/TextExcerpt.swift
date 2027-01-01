import Foundation

public struct SearchExcerpt: Equatable, Sendable {
    public let text: String
    public let span: TextSpan

    public init(text: String, span: TextSpan) {
        self.text = text
        self.span = span
    }
}

extension SearchExcerpt {
    public static func around(_ text: String, span: TextSpan, limit: Int = 180) -> SearchExcerpt {
        let collapsed = Self.collapseWhitespace(in: text, span: span)
        let collapsedText = collapsed.text
        let trimmedParagraph = collapsedText as NSString
        let clampedRange = NSIntersectionRange(
            NSRange(location: collapsed.span.start, length: max(collapsed.span.length, 0)),
            NSRange(location: 0, length: trimmedParagraph.length)
        )
        guard trimmedParagraph.length > limit else {
            let safeLocation = clampedRange.length > 0 ? clampedRange.location : 0
            return SearchExcerpt(
                text: collapsedText,
                span: TextSpan(start: safeLocation, length: clampedRange.length)
            )
        }

        var windowStart = max(clampedRange.location - 50, 0)
        if windowStart > 0 {
            let leadingSpace = trimmedParagraph.range(
                of: " ",
                options: .backwards,
                range: NSRange(location: 0, length: windowStart)
            )
            windowStart = leadingSpace.location == NSNotFound ? 0 : leadingSpace.location + 1
        }

        var windowEnd = min(windowStart + limit, trimmedParagraph.length)
        if windowEnd < trimmedParagraph.length {
            let trailingSpace = trimmedParagraph.range(
                of: " ",
                options: .backwards,
                range: NSRange(location: windowStart, length: windowEnd - windowStart)
            )
            let candidateEnd = trailingSpace.location == NSNotFound
                ? trimmedParagraph.rangeOfComposedCharacterSequence(at: windowEnd).location
                : trailingSpace.location
            if candidateEnd > clampedRange.location {
                windowEnd = candidateEnd
            }
        }

        let leadingEllipsis = windowStart > 0 ? "…" : ""
        let trailingEllipsis = windowEnd < trimmedParagraph.length ? "…" : ""
        let windowRange = NSRange(location: windowStart, length: max(windowEnd - windowStart, 0))
        let clippedRange = NSIntersectionRange(clampedRange, windowRange)
        let shiftedSpan = clippedRange.length > 0
            ? TextSpan(
                start: clippedRange.location - windowStart + leadingEllipsis.utf16.count,
                length: clippedRange.length
            )
            : TextSpan(start: 0, length: 0)
        return SearchExcerpt(
            text: leadingEllipsis + trimmedParagraph.substring(with: windowRange) + trailingEllipsis,
            span: shiftedSpan
        )
    }

    private static func collapseWhitespace(in text: String, span: TextSpan) -> SearchExcerpt {
        let whitespaceSet = CharacterSet.whitespacesAndNewlines
        if !Self.needsWhitespaceCollapse(text, whitespaceSet: whitespaceSet) {
            return SearchExcerpt(text: text, span: span)
        }
        let spanStart = max(span.start, 0)
        let spanEnd = max(spanStart, spanStart + max(span.length, 0))

        var result = ""
        result.reserveCapacity(text.utf8.count)
        var inputOffset = 0
        var outputOffset = 0
        var pendingSpace = false
        var mappedStart: Int?
        var mappedEnd: Int?

        for scalar in text.unicodeScalars {
            let scalarWidth = scalar.utf16.count
            let isWhitespace = whitespaceSet.contains(scalar)
            if isWhitespace {
                if !result.isEmpty {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    result.append(" ")
                    outputOffset += 1
                    pendingSpace = false
                }
                if mappedStart == nil, inputOffset + scalarWidth > spanStart, inputOffset < spanEnd {
                    mappedStart = outputOffset
                }
                result.unicodeScalars.append(scalar)
                outputOffset += scalarWidth
                if inputOffset < spanEnd {
                    mappedEnd = outputOffset
                }
            }
            inputOffset += scalarWidth
        }

        if let mappedStart, let mappedEnd, mappedEnd > mappedStart {
            return SearchExcerpt(
                text: result,
                span: TextSpan(start: mappedStart, length: mappedEnd - mappedStart)
            )
        }
        return SearchExcerpt(text: result, span: TextSpan(start: 0, length: 0))
    }

    private static func needsWhitespaceCollapse(_ text: String, whitespaceSet: CharacterSet) -> Bool {
        guard let first = text.unicodeScalars.first, let last = text.unicodeScalars.last else {
            return false
        }
        if whitespaceSet.contains(first) || whitespaceSet.contains(last) {
            return true
        }
        var previousWasSpace = false
        for scalar in text.unicodeScalars {
            if whitespaceSet.contains(scalar) {
                if scalar != " " || previousWasSpace {
                    return true
                }
                previousWasSpace = true
            } else {
                previousWasSpace = false
            }
        }
        return false
    }
}
