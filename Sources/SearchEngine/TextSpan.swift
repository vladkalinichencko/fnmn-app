import Foundation

public struct TextSpan: Codable, Equatable, Hashable, Sendable {
    public var start: Int
    public var length: Int

    public init(start: Int, length: Int) {
        self.start = start
        self.length = length
    }

    public var end: Int {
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

    public func touches(_ other: TextSpan) -> Bool {
        start <= other.end && other.start <= end
    }

    public func union(_ other: TextSpan) -> TextSpan {
        let lower = min(start, other.start)
        return TextSpan(start: lower, length: max(end, other.end) - lower)
    }
}
