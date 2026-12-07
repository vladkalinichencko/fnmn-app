import Foundation

public enum WordStarts {
    public static func ranges(in text: String) -> [Range<Int>] {
        var boldRanges: [Range<Int>] = []
        var characterOffset = 0
        var wordStartOffset: Int?
        var characters = Array(text)
        characters.append(" ")

        for (index, character) in characters.enumerated() {
            let isInsideWord = character.isLetter
                || character.isNumber
                || (wordStartOffset != nil
                    && "'’-".contains(character)
                    && index + 1 < characters.count
                    && characters[index + 1].isLetter)

            if isInsideWord, wordStartOffset == nil {
                wordStartOffset = characterOffset
            } else if !isInsideWord, let startOffset = wordStartOffset {
                let wordLength = characterOffset - startOffset
                boldRanges.append(startOffset..<(startOffset + boldLength(of: wordLength)))
                wordStartOffset = nil
            }
            characterOffset += 1
        }
        return boldRanges
    }

    public static func boldLength(of length: Int) -> Int {
        length <= 3 ? min(length, 1) : Int((Double(length) * 0.45).rounded())
    }
}
