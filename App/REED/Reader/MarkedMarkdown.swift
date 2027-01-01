import REEDCore
import SwiftUI
import Textual
import REEDDesignSystem

struct MarkedMarkdown: MarkupParser {
    let baseURL: URL?
    let marks: [QuoteMark]
    var width: CGFloat?
    var boldsWordStarts = false
    var finds: [TextSpan] = []
    var activeFind: TextSpan?
    var narrationCursor: NarrationCursor?
    var narrationSegment: NarrationSegment?

    var cacheKey: AnyHashable? {
        MarkedMarkdownCacheKey(
            baseURL: baseURL,
            marks: marks,
            width: width,
            boldsWordStarts: boldsWordStarts,
            finds: finds,
            activeFind: activeFind,
            narrationPiece: narrationCursor?.piece,
            narrationWordIndex: narrationCursor?.wordIndex,
            narrationFraction: narrationCursor?.segmentFraction,
            narrationSegmentPiece: narrationSegment?.piece,
            narrationSegmentStart: narrationSegment?.start,
            narrationSegmentEnd: narrationSegment?.end,
            narrationSegmentText: narrationSegment?.text
        )
    }

    func attributedString(for input: String) throws -> AttributedString {
        var attributedText = try Self.parse(input, baseURL: baseURL)
        Self.placePictures(&attributedText, within: width)
        Self.styleFootnoteLinks(&attributedText)
        Self.markEqualsHighlights(&attributedText)

        for mark in marks {
            Self.apply(mark, to: &attributedText)
        }
        for findSpan in finds {
            Self.paint(findSpan, .find, in: &attributedText)
        }
        if let activeFind {
            Self.paint(activeFind, .findActive, in: &attributedText)
        }
        if boldsWordStarts {
            Self.boldWordStarts(&attributedText)
        }
        if let narrationCursor,
           let narrationSegment,
           let highlight = NarrationAligner.highlight(
               for: narrationCursor,
               in: narrationSegment,
               renderedText: String(attributedText.characters)
           ) {
            Self.applyNarration(highlight, to: &attributedText)
        }

        return attributedText
    }

    private static func applyNarration(_ highlight: NarrationWordHighlight, to attributedText: inout AttributedString) {
        let plainString = String(attributedText.characters)
        let splitIndex = attributedIndex(atUTF16Offset: highlight.spokenEnd, in: plainString, of: attributedText)
        if let splitIndex, splitIndex < attributedText.endIndex {
            attributedText[splitIndex ..< attributedText.endIndex].foregroundColor =
                Color.primary.opacity(REEDColor.narrationDimmedOpacity)
        }
        if attributedText.startIndex < (splitIndex ?? attributedText.endIndex) {
            let spokenEndIndex = splitIndex ?? attributedText.endIndex
            attributedText[attributedText.startIndex ..< spokenEndIndex].foregroundColor = .primary
        }
        if let activeSpan = highlight.activeSpan,
           let activeRange = range(of: activeSpan, in: attributedText) {
            attributedText[activeRange].textual.highlightColor = .highlight
            attributedText[activeRange].foregroundColor = .primary
        }
    }

    private static func attributedIndex(
        atUTF16Offset offset: Int,
        in plainString: String,
        of attributedText: AttributedString
    ) -> AttributedString.Index? {
        let utf16View = plainString.utf16
        let clampedOffset = min(max(offset, 0), utf16View.count)
        guard let utf16Index = utf16View.index(utf16View.startIndex, offsetBy: clampedOffset, limitedBy: utf16View.endIndex) else {
            return nil
        }
        let characterIndex = String.Index(utf16Index, within: plainString) ?? plainString.endIndex
        let characterDistance = plainString.distance(from: plainString.startIndex, to: characterIndex)
        return attributedText.characters.index(attributedText.startIndex, offsetBy: characterDistance)
    }

    private static func paint(_ span: TextSpan, _ color: Color, in attributedText: inout AttributedString) {
        guard let attributedRange = range(of: span, in: attributedText) else {
            return
        }
        attributedText[attributedRange].textual.highlightColor = color
    }

    private static func range(of span: TextSpan, in attributedText: AttributedString) -> Range<AttributedString.Index>? {
        let plainString = String(attributedText.characters)
        guard let characterRange = span.range(in: plainString) else {
            return nil
        }

        let startOffset = plainString.distance(from: plainString.startIndex, to: characterRange.lowerBound)
        let endOffset = plainString.distance(from: plainString.startIndex, to: characterRange.upperBound)
        let startIndex = attributedText.characters.index(attributedText.startIndex, offsetBy: startOffset)
        let endIndex = attributedText.characters.index(attributedText.startIndex, offsetBy: endOffset)
        return startIndex..<endIndex
    }

    private static func boldWordStarts(_ attributedText: inout AttributedString) {
        var cursorIndex = attributedText.startIndex
        var cursorOffset = 0

        for wordRange in WordStarts.ranges(in: String(attributedText.characters)) {
            let startIndex = attributedText.characters.index(cursorIndex, offsetBy: wordRange.lowerBound - cursorOffset)
            let endIndex = attributedText.characters.index(startIndex, offsetBy: wordRange.count)
            cursorIndex = endIndex
            cursorOffset = wordRange.upperBound

            for run in attributedText[startIndex..<endIndex].runs where run.textual.attachment == nil {
                let intent = run.inlinePresentationIntent ?? []
                guard !intent.contains(.code) else {
                    continue
                }
                attributedText[run.range].inlinePresentationIntent = intent.union(.stronglyEmphasized)
            }
        }
    }

    static func plainText(_ markdown: String, baseURL: URL?) -> String {
        guard var attributedText = try? parse(markdown, baseURL: baseURL) else {
            return markdown
        }
        markEqualsHighlights(&attributedText)
        return renderedPlainText(from: attributedText)
    }

    private static func renderedPlainText(from attributedText: AttributedString) -> String {
        var result = ""
        var previousRow: Int?
        var previousColumn: Int?
        var previousBlockIdentity: Int?

        for run in attributedText.runs {
            let intent = run.presentationIntent
            let rowComponent = intent?.components.first { component in
                switch component.kind {
                case .tableRow, .tableHeaderRow:
                    return true
                default:
                    return false
                }
            }
            let cellComponent = intent?.components.first { component in
                if case .tableCell = component.kind {
                    return true
                }
                return false
            }
            let blockComponent = intent?.components.first { component in
                switch component.kind {
                case .paragraph, .header, .codeBlock, .listItem:
                    return true
                default:
                    return false
                }
            }

            if !result.isEmpty,
               let separator = runSeparator(
                   row: rowComponent?.identity,
                   cell: cellComponent?.identity,
                   block: blockComponent?.identity,
                   previousRow: previousRow,
                   previousColumn: previousColumn,
                   previousBlock: previousBlockIdentity
               ) {
                result.append(separator)
            }

            previousRow = rowComponent?.identity
            previousColumn = cellComponent?.identity
            previousBlockIdentity = blockComponent?.identity

            let chunk = String(attributedText[run.range].characters)
                .replacingOccurrences(of: "\u{FFFC}", with: "")
            result.append(chunk)
        }

        return result
            .replacing(/[ \t]{2,}/, with: " ")
            .replacing(/[ ]*\n[ ]*/, with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func runSeparator(
        row: Int?,
        cell: Int?,
        block: Int?,
        previousRow: Int?,
        previousColumn: Int?,
        previousBlock: Int?
    ) -> String? {
        if let row, let cell {
            if let previousRow, previousRow != row {
                return "\n"
            }
            if let previousColumn, previousColumn != cell {
                return " | "
            }
            return nil
        }
        if let block, let previousBlock, previousBlock != block {
            return "\n"
        }
        return nil
    }

    private static func parse(_ markdown: String, baseURL: URL?) throws -> AttributedString {
        try AttributedStringMarkdownParser.markdown(baseURL: baseURL, syntaxExtensions: [.math])
            .attributedString(for: protectingMath(preservingContentsLines(markdown)))
    }

    private static func preservingContentsLines(_ markdown: String) -> String {
        guard markdown.contains("\n") || markdown.first?.isNumber == true, !markdown.contains("```") else {
            return markdown
        }
        var lines = markdown.components(separatedBy: "\n").flatMap { line -> [String] in
            guard line.wholeMatch(of: /^\d+(?:\.\d+)*\s+.+\s+\d+\s*$/) != nil else {
                return [line]
            }
            return line.replacing(/(\d+)[ \t]+(\d+\.\d+(?:\.\d+)*[ \t]+\p{Lu})/) { match in
                "\(match.1)\n\(match.2)"
            }.components(separatedBy: "\n")
        }
        var previousEntry = false
        for index in lines.indices {
            let line = lines[index]
            let entry = line.wholeMatch(of: /^\s*(?:\d+(?:\.\d+)*\.?|\p{Lu}\S*)\s+(?:.*\s+)?(?:\d+|[ivxlcdm]+)\s*$/) != nil
                || line.wholeMatch(of: /^.+\s+\.{2,}\s+\d+\s*$/) != nil
            if previousEntry && entry {
                lines[index - 1] += "  "
            }
            previousEntry = entry
        }
        return lines.joined(separator: "\n")
    }

    static func protectingMath(_ markdown: String) -> String {
        markdown.replacing(/(?s)(```.+?```|`[^`\n]+`|\\\\|\\\$)|\\\[(.+?)\\\]|\\\((.+?)\\\)|[ \t]*\n?[ \t]*\$\$(.+?)\$\$[ \t]*\n?|\$(?!\$)((?:[^$\n]|\n(?![ \t]*\n))+?)\$/) { match in
            if let codeSnippet = match.output.1 {
                return String(codeSnippet)
            }
            if let displayMath = match.output.2 ?? match.output.4 {
                return "\n\n$$" + escaped(flattened(String(displayMath))) + "$$\n\n"
            }
            if let inlineMath = match.output.3 ?? match.output.5 {
                let normalizedLatex = flattened(String(inlineMath))
                if InlineMath.looksLikeProse(normalizedLatex) {
                    return "\\$" + normalizedLatex + "\\$"
                }
                if normalizedLatex.count > Self.longestInline {
                    return "\n\n$$" + escaped(normalizedLatex) + "$$\n\n"
                }
                return "$" + escaped(normalizedLatex) + "$"
            }
            return String(match.output.0)
        }
        .trimmingCharacters(in: .newlines)
    }

    private static let longestInline = 56

    private static func flattened(_ latex: String) -> String {
        latex
            .replacing(/\s*\n\s*/, with: " ")
            .replacing(/(\\\$)|\$/) {
                $0.output.1.map(String.init) ?? ""
            }
    }

    private static func escaped(_ latex: String) -> String {
        var escapedLatex = ""
        for character in latex {
            if character.isASCII, character.isPunctuation || character.isSymbol {
                escapedLatex.append("\\")
            }
            escapedLatex.append(character)
        }
        return escapedLatex
    }

    private static func placePictures(_ attributedText: inout AttributedString, within limit: CGFloat?) {
        for run in attributedText.runs {
            guard let imageURL = run.imageURL,
                  imageURL.isFileURL,
                  let imageSize = ImageFiles.headerSize(of: imageURL) else {
                continue
            }

            let clampedWidth = min(imageSize.width, limit ?? imageSize.width)
            let picture = ParagraphPicture(
                url: imageURL,
                width: clampedWidth,
                height: clampedWidth * imageSize.height / imageSize.width,
                description: String(attributedText[run.range].characters)
            )
            attributedText[run.range].textual.attachment = AnyAttachment(picture)
            attributedText[run.range].imageURL = nil
            attributedText[run.range].link = imageURL
        }
    }

    private static func styleFootnoteLinks(_ attributedText: inout AttributedString) {
        let footnoteRuns = attributedText.runs.compactMap { run -> (Range<AttributedString.Index>, String)? in
            guard let link = run.link,
                  let fragment = link.fragment?.lowercased(),
                  fragment.hasPrefix("fn") || fragment.hasPrefix("footnote") || fragment.hasPrefix("note") || fragment.hasPrefix("ref") else {
                return nil
            }
            let text = String(attributedText[run.range].characters).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.count <= 4, text.allSatisfy(\.isNumber) else {
                return nil
            }
            return (run.range, text)
        }
        for (range, _) in footnoteRuns.reversed() {
            attributedText[range].font = .caption2.weight(.semibold)
            attributedText[range].baselineOffset = 5
            attributedText[range].underlineStyle = nil
        }
    }

    private static func apply(_ mark: QuoteMark, to attributedText: inout AttributedString) {
        var searchStart = attributedText.startIndex

        while searchStart < attributedText.endIndex,
              let matchedRange = attributedText[searchStart...].range(of: mark.quote) {
            switch mark.mark {
            case .highlight:
                attributedText[matchedRange].textual.highlightColor = .highlight
            case .strikethrough:
                attributedText[matchedRange].strikethroughStyle = .single
            }
            searchStart = matchedRange.upperBound
        }
    }

    private static func markEqualsHighlights(_ attributedText: inout AttributedString) {
        var searchStart = attributedText.startIndex

        while searchStart < attributedText.endIndex,
              let openMarker = attributedText[searchStart...].range(of: "=="),
              let closeMarker = attributedText[openMarker.upperBound...].range(of: "==") {
            let highlightedRange = openMarker.upperBound..<closeMarker.lowerBound
            guard !highlightedRange.isEmpty, !isCode(attributedText[openMarker]) else {
                searchStart = openMarker.upperBound
                continue
            }

            attributedText[highlightedRange].textual.highlightColor = .highlight
            let resumeOffset = attributedText.characters.distance(
                from: attributedText.startIndex,
                to: closeMarker.lowerBound
            ) - 2
            attributedText.removeSubrange(closeMarker)
            attributedText.removeSubrange(openMarker)
            searchStart = attributedText.characters.index(attributedText.startIndex, offsetBy: resumeOffset)
        }
    }

    private static func isCode(_ run: AttributedSubstring) -> Bool {
        run.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true }
    }
}

private struct MarkedMarkdownCacheKey: Hashable {
    let baseURL: URL?
    let marks: [QuoteMark]
    let width: CGFloat?
    let boldsWordStarts: Bool
    let finds: [TextSpan]
    let activeFind: TextSpan?
    let narrationPiece: Int?
    let narrationWordIndex: Int?
    let narrationFraction: Double?
    let narrationSegmentPiece: Int?
    let narrationSegmentStart: Double?
    let narrationSegmentEnd: Double?
    let narrationSegmentText: String?
}

private struct ParagraphPicture: Attachment {
    let url: URL
    let width: CGFloat
    let height: CGFloat
    let description: String

    var body: some View {
        FileImage(url: url, contentMode: .fit)
            .clipShape(.rect(cornerRadius: REEDRadius.code, style: .continuous))
            .opensMedia(url)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, in _: TextEnvironmentValues) -> CGSize {
        let fittedWidth = min(proposal.width ?? width, width)
        return CGSize(width: fittedWidth, height: fittedWidth * height / width)
    }
}

extension Color {
    static let highlight = REEDColor.accent.opacity(0.16)
    static let find = REEDColor.accent.opacity(0.18)
    static let findActive = REEDColor.accent.opacity(0.35)
}
