import Foundation

public enum SpeedPause: Int, Comparable, Sendable {
    case none, comma, clause, sentence, paragraph

    public static func < (lhs: SpeedPause, rhs: SpeedPause) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var kind: SpeedPauseKind? {
        switch self {
        case .none: nil
        case .comma: .comma
        case .clause: .clause
        case .sentence: .sentence
        case .paragraph: .paragraph
        }
    }

    var beats: Double {
        switch self {
        case .none: 0
        case .comma: 0.75
        case .clause: 1.1
        case .sentence: 1.5
        case .paragraph: 2.5
        }
    }
}

public struct SpeedToken: Equatable, Sendable {
    public let block: Int
    public let text: String
    public let share: Double
    public let pause: SpeedPause
    public let startsSentence: Bool

    public init(
        block: Int,
        text: String,
        share: Double,
        pause: SpeedPause,
        startsSentence: Bool
    ) {
        self.block = block
        self.text = text
        self.share = share
        self.pause = pause
        self.startsSentence = startsSentence
    }

    public func extraBeats(_ profile: SpeedPauseProfile) -> Double {
        let alphanumericCount = text.filter { $0.isLetter || $0.isNumber }.count
        let longWordDelay = min(Double(max(alphanumericCount - 7, 0)) * 0.08, 0.6) * profile.share(.longWords)
        let numberDelay = (text.contains(where: \.isNumber) ? 0.3 : 0) * profile.share(.numbers)
        let punctuationDelay = pause.kind.map { pause.beats * profile.share($0) } ?? 0
        return longWordDelay + numberDelay + punctuationDelay
    }
}

public struct SpeedText: Sendable {
    public let tokens: [SpeedToken]

    public init(document: ReaderDocument, from start: ReadingLine) {
        var collectedTokens: [SpeedToken] = []
        for blockIndex in document.plates where blockIndex >= start.piece {
            let blockTokens = Self.tokens(in: document.blocks[blockIndex], at: blockIndex)
            collectedTokens += blockIndex == start.piece
                ? blockTokens.filter { $0.share > start.fraction }
                : blockTokens
        }
        self.init(tokens: collectedTokens)
    }

    public init(tokens: [SpeedToken]) {
        self.tokens = tokens
    }

    public func frame(at index: Int, words: Int) -> Range<Int> {
        guard tokens.indices.contains(index) else {
            return index..<index
        }
        var frameEnd = index + 1
        while frameEnd - index < words,
              frameEnd < tokens.count,
              tokens[frameEnd - 1].pause == .none,
              !tokens[frameEnd].startsSentence,
              tokens[frameEnd].block == tokens[index].block {
            frameEnd += 1
        }
        return index..<frameEnd
    }

    public func duration(of frame: Range<Int>, wordsPerMinute: Int, pauses: SpeedPauseProfile) -> Double {
        let beats = tokens[frame].reduce(0) { $0 + 1 + $1.extraBeats(pauses) }
        return beats * 60 / Double(max(wordsPerMinute, 1))
    }

    public func sentenceStart(before index: Int) -> Int {
        tokens.indices.prefix(min(max(index, 0), tokens.count)).last { tokens[$0].startsSentence } ?? 0
    }

    public func sentenceStart(after index: Int) -> Int? {
        tokens.indices.dropFirst(index + 1).first { tokens[$0].startsSentence }
    }

    public static func pivot(of text: String) -> Int {
        let characters = Array(text)
        let leadIndex = characters.firstIndex { $0.isLetter || $0.isNumber } ?? 0
        let letterCount = characters[leadIndex...]
            .prefix { !$0.isWhitespace }
            .filter { $0.isLetter || $0.isNumber }
            .count
        let pivotOffset = switch letterCount {
        case ...1: 0
        case 2...5: 1
        case 6...9: 2
        case 10...13: 3
        default: 4
        }
        return min(leadIndex + pivotOffset, max(characters.count - 1, 0))
    }

    public static func tokens(in block: DocumentBlock, at index: Int) -> [SpeedToken] {
        let paragraphGroups: [[String]?] = switch block {
        case .heading, .interactive:
            []
        case .image, .video:
            [nil]
        case let .text(markdown):
            segments(of: markdown).map { isRich($0) ? nil : paragraphs(of: $0) }
        }

        var wordItems: [(text: String, pause: SpeedPause)?] = []
        for group in paragraphGroups {
            guard let group else {
                if wordItems.last.map({ $0 != nil }) ?? true {
                    wordItems.append(nil)
                }
                continue
            }
            for paragraph in group {
                wordItems += words(of: paragraph).map(Optional.some)
            }
        }

        let totalCharacterCount = wordItems.reduce(0.0) { $0 + Double($1?.text.count ?? 0) }
        var consumedCharacterCount = 0.0
        var resultTokens: [SpeedToken] = []
        var startsSentence = true

        for item in wordItems {
            guard let item else {
                startsSentence = true
                continue
            }
            consumedCharacterCount += Double(item.text.count)
            let progressShare = totalCharacterCount > 0 ? consumedCharacterCount / totalCharacterCount : 1
            resultTokens.append(
                SpeedToken(
                    block: index,
                    text: item.text,
                    share: progressShare,
                    pause: item.pause,
                    startsSentence: startsSentence
                )
            )
            startsSentence = item.pause >= .sentence
        }
        return resultTokens
    }

    static func segments(of markdown: String) -> [String] {
        MarkdownParts.split(markdown)
    }

    static func isRich(_ segment: String) -> Bool {
        let trimmedSegment = segment.trimmingCharacters(in: .whitespaces)
        if trimmedSegment.hasPrefix("```") || trimmedSegment.hasPrefix("~~~") {
            return true
        }
        if ["$$", "\\[", "\\(", "![", "<img", "<table", "<iframe", "<video"].contains(where: segment.contains) {
            return true
        }
        if segment.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("|") }) {
            return true
        }
        return segment.replacing("\\$", with: "").matches(of: /\$([^$\n]+?)\$/).contains { match in
            !InlineMath.looksLikeProse(String(match.1))
        }
    }

    static func paragraphs(of segment: String) -> [String] {
        let cleanedSegment = segment
            .replacing(/<[^>\n]+>/, with: " ")
            .replacing("==", with: "")
        let hasMarkdownSyntax = cleanedSegment.contains { "*_[`\\&".contains($0) }
            || cleanedSegment.split(separator: "\n").contains {
                $0.first.map { "-+>#".contains($0) || $0.isNumber } ?? false
            }
        guard hasMarkdownSyntax else {
            return [cleanedSegment]
        }

        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let attributedText = try? AttributedString(markdown: cleanedSegment, options: options) else {
            return [cleanedSegment]
        }

        var resultParagraphs: [String] = []
        var currentBlockIdentity: Int?
        for run in attributedText.runs {
            let runText = String(attributedText[run.range].characters)
            let runBlockIdentity = run.presentationIntent?.components.first?.identity
            if runBlockIdentity != currentBlockIdentity || resultParagraphs.isEmpty {
                resultParagraphs.append(runText)
                currentBlockIdentity = runBlockIdentity
            } else {
                resultParagraphs[resultParagraphs.count - 1] += runText
            }
        }
        return resultParagraphs
    }

    static func words(of paragraph: String) -> [(text: String, pause: SpeedPause)] {
        var extractedWords: [(text: String, pause: SpeedPause)] = []
        for rawWord in paragraph.split(whereSeparator: \.isWhitespace).map(String.init) {
            guard rawWord.contains(where: { $0.isLetter || $0.isNumber }) else {
                if let lastIndex = extractedWords.indices.last,
                   rawWord.contains(where: { "—–-:;".contains($0) }) {
                    extractedWords[lastIndex].pause = max(extractedWords[lastIndex].pause, .clause)
                }
                continue
            }
            extractedWords.append((rawWord, pause(after: rawWord)))
        }

        for index in extractedWords.indices.dropLast() where extractedWords[index].pause == .sentence {
            let nextLetter = extractedWords[index + 1].text.first { $0.isLetter || $0.isNumber }
            let trimmedEnding = extractedWords[index].text.trimmingCharacters(in: Self.closing)
            if trimmedEnding.hasSuffix("."), !trimmedEnding.hasSuffix("..."), let nextLetter, nextLetter.isLowercase {
                extractedWords[index].pause = .none
            }
        }
        if let lastIndex = extractedWords.indices.last {
            extractedWords[lastIndex].pause = .paragraph
        }
        return extractedWords
    }

    private static let closing = CharacterSet(charactersIn: "\"'”’»)]*_")

    private static func pause(after word: String) -> SpeedPause {
        let trimmedWord = word.trimmingCharacters(in: closing)
        guard let lastCharacter = trimmedWord.last else {
            return .none
        }
        if ".!?…".contains(lastCharacter) {
            return .sentence
        }
        if "—–:;".contains(lastCharacter) {
            return .clause
        }
        if ",".contains(lastCharacter) {
            return .comma
        }
        return .none
    }
}
