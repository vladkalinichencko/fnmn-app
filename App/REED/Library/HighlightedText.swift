import REEDCore
import SwiftUI

extension AttributedString {
    static func highlighted(_ text: String, spans: [TextSpan], color: Color = .find) -> AttributedString {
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
        return highlightedText
    }
}
