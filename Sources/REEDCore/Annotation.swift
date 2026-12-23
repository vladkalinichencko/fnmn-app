import CryptoKit
import Foundation

public enum TextMark: String, Codable, CaseIterable, Sendable {
    case highlight, strikethrough
}

public struct QuoteMark: Codable, Hashable, Sendable {
    public var quote: String
    public var mark: TextMark

    public init(quote: String, mark: TextMark) {
        self.quote = quote
        self.mark = mark
    }
}

public struct Annotation: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var materialID: String
    public var piece: Int
    public var seconds: Double?
    public var text: String
    public var marks: [QuoteMark]
    public var note: String
    public var updatedAt: Date?

    public init(
        id: UUID? = nil,
        materialID: String,
        piece: Int,
        text: String,
        marks: [QuoteMark] = [],
        note: String = "",
        updatedAt: Date? = nil
    ) {
        self.id = id ?? Self.id(materialID: materialID, piece: piece)
        self.materialID = materialID
        self.piece = piece
        self.text = text
        self.marks = marks
        self.note = note
        self.updatedAt = updatedAt
    }

    static func id(materialID: String, piece: Int) -> UUID {
        let hashBytes = Array(SHA256.hash(data: Data("\(materialID)#\(piece)".utf8)).prefix(16))
        return hashBytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    public var openingPiece: Int? {
        seconds == nil ? piece : nil
    }

    public var quoted: String {
        marks.isEmpty ? text : marks.map(\.quote).joined(separator: "\n")
    }
}

public struct TextSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Int
    public var length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }

    var end: Int {
        start + length
    }

    public func range(in text: String) -> Range<String.Index>? {
        guard start >= 0, length >= 0 else {
            return nil
        }

        let utf16View = text.utf16
        guard let lowerUTF16 = utf16View.index(utf16View.startIndex, offsetBy: start, limitedBy: utf16View.endIndex),
              let upperUTF16 = utf16View.index(lowerUTF16, offsetBy: length, limitedBy: utf16View.endIndex),
              let lowerCharacter = String.Index(lowerUTF16, within: text),
              let upperCharacter = String.Index(upperUTF16, within: text) else {
            return nil
        }

        return lowerCharacter..<upperCharacter
    }

    func touches(_ other: TextSpan) -> Bool {
        start <= other.end && other.start <= end
    }

    func union(_ other: TextSpan) -> TextSpan {
        let lower = min(start, other.start)
        return TextSpan(start: lower, length: max(end, other.end) - lower)
    }
}

public struct AnnotationTarget: Codable, Equatable, Sendable {
    public let materialID: String
    public let piece: Int
    public let seconds: Double?
    public let text: String
    public let span: TextSpan?

    public init(
        materialID: String,
        piece: Int,
        text: String,
        span: TextSpan? = nil,
        seconds: Double? = nil
    ) {
        self.materialID = materialID
        self.piece = piece
        self.text = text
        self.span = span
        self.seconds = seconds
    }

    var resolvedSpan: TextSpan {
        span ?? TextSpan(start: 0, length: (text as NSString).length)
    }

    func quote(_ span: TextSpan) -> String {
        (text as NSString).substring(with: NSRange(location: span.start, length: span.length))
    }

    func span(of quote: String) -> TextSpan? {
        let found = (text as NSString).range(of: quote)
        return found.location == NSNotFound ? nil : TextSpan(start: found.location, length: found.length)
    }

    func holds(_ annotation: Annotation) -> Bool {
        annotation.materialID == materialID && annotation.piece == piece
    }

    func touchesMark(_ mark: TextMark, in annotation: Annotation) -> Bool {
        holds(annotation) && annotation.marks.contains {
            $0.mark == mark && span(of: $0.quote)?.touches(resolvedSpan) == true
        }
    }
}

public enum AnnotationCommand: Equatable, Sendable {
    case mark(TextMark)
    case unmark(TextMark)
}

public func annotationCommands(_ annotations: [Annotation], at target: AnnotationTarget) -> [AnnotationCommand] {
    TextMark.allCases.map { mark in
        annotations.contains { target.touchesMark(mark, in: $0) } ? .unmark(mark) : .mark(mark)
    }
}

extension Array where Element == Annotation {
    func marking(_ mark: TextMark, at target: AnnotationTarget, date: Date) -> [Annotation] {
        editing(target, date: date) { annotation in
            var mergedSpan = target.resolvedSpan
            annotation.marks.removeAll { existingMark in
                guard existingMark.mark == mark,
                      let existingSpan = target.span(of: existingMark.quote),
                      existingSpan.touches(mergedSpan) else {
                    return false
                }
                mergedSpan = mergedSpan.union(existingSpan)
                return true
            }
            annotation.marks.append(QuoteMark(quote: target.quote(mergedSpan), mark: mark))
        }
    }

    func unmarking(_ mark: TextMark, at target: AnnotationTarget, date: Date) -> [Annotation] {
        guard contains(where: { target.touchesMark(mark, in: $0) }) else {
            return self
        }
        return editing(target, date: date) { annotation in
            annotation.marks.removeAll {
                $0.mark == mark && target.span(of: $0.quote)?.touches(target.resolvedSpan) == true
            }
        }
    }

    func noting(_ note: String, at target: AnnotationTarget, date: Date) -> [Annotation] {
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return editing(target, date: date) { $0.note = trimmedNote }
    }

    private func editing(_ target: AnnotationTarget, date: Date, _ change: (inout Annotation) -> Void) -> [Annotation] {
        var updatedAnnotations = self
        let existingIndex = updatedAnnotations.firstIndex { target.holds($0) }
        var annotation = existingIndex.map { updatedAnnotations[$0] } ?? Annotation(
            materialID: target.materialID,
            piece: target.piece,
            text: target.text
        )

        change(&annotation)
        annotation.seconds = target.seconds
        annotation.text = target.text
        annotation.updatedAt = date

        let hasContent = !annotation.marks.isEmpty || !annotation.note.isEmpty
        switch (existingIndex, hasContent) {
        case let (index?, true):
            updatedAnnotations[index] = annotation
        case let (index?, false):
            updatedAnnotations.remove(at: index)
        case (nil, true):
            updatedAnnotations.append(annotation)
        case (nil, false):
            break
        }
        return updatedAnnotations
    }
}

public struct AnnotationExcerpt: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public var range: NSRange
        public var mark: TextMark
    }

    public var text: String
    public var runs: [Run]
}

extension Annotation {
    public func excerpt(limit: Int = 260) -> AnnotationExcerpt {
        let rawText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = Self.strippingObjectReplacements(rawText)
        let trimmedParagraph = cleaned.text as NSString
        let markRuns = marks.compactMap { quoteMark -> AnnotationExcerpt.Run? in
            let quote = Self.strippingObjectReplacements(quoteMark.quote).text
            let quoteRange = trimmedParagraph.range(of: quote)
            return quoteRange.location == NSNotFound
                ? nil
                : AnnotationExcerpt.Run(range: quoteRange, mark: quoteMark.mark)
        }
        guard trimmedParagraph.length > limit else {
            return AnnotationExcerpt(text: trimmedParagraph as String, runs: markRuns)
        }

        var windowStart = max((markRuns.map(\.range.location).min() ?? 0) - 40, 0)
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
            windowEnd = trailingSpace.location == NSNotFound
                ? trimmedParagraph.rangeOfComposedCharacterSequence(at: windowEnd).location
                : trailingSpace.location
        }

        let leadingEllipsis = windowStart > 0 ? "…" : ""
        let trailingEllipsis = windowEnd < trimmedParagraph.length ? "…" : ""
        let windowRange = NSRange(location: windowStart, length: windowEnd - windowStart)
        let shiftedRuns = markRuns.compactMap { run -> AnnotationExcerpt.Run? in
            let clippedRange = NSIntersectionRange(run.range, windowRange)
            guard clippedRange.length > 0 else {
                return nil
            }
            let shiftedLocation = clippedRange.location - windowStart + leadingEllipsis.utf16.count
            return AnnotationExcerpt.Run(
                range: NSRange(location: shiftedLocation, length: clippedRange.length),
                mark: run.mark
            )
        }

        return AnnotationExcerpt(
            text: leadingEllipsis + trimmedParagraph.substring(with: windowRange) + trailingEllipsis,
            runs: shiftedRuns
        )
    }

    private static func strippingObjectReplacements(_ input: String) -> (text: String, removed: Int) {
        guard input.contains("\u{FFFC}") else {
            return (input, 0)
        }
        var output = ""
        output.reserveCapacity(input.count)
        var removed = 0
        var previousWasSpace = false
        for character in input {
            if character == "\u{FFFC}" {
                removed += 1
                continue
            }
            if character == " " && previousWasSpace {
                removed += 1
                continue
            }
            output.append(character)
            previousWasSpace = character == " "
        }
        return (output.trimmingCharacters(in: .whitespaces), removed)
    }
}
