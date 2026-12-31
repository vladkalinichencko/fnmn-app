import Foundation

public enum SpeedOrientation: String, CaseIterable, Sendable {
    case horizontal
    case vertical
}

public struct SpeedRow: Equatable, Sendable {
    public let range: Range<Int>
    public let text: String
    public let block: Int
    public let pause: SpeedPause
    public let startsSentence: Bool

    public init(
        range: Range<Int>,
        text: String,
        block: Int,
        pause: SpeedPause,
        startsSentence: Bool
    ) {
        self.range = range
        self.text = text
        self.block = block
        self.pause = pause
        self.startsSentence = startsSentence
    }
}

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
        case .comma: 0.15
        case .clause: 0.25
        case .sentence: 0.40
        case .paragraph: 1.00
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
        let longWordDelay = min(Double(max(alphanumericCount - 7, 0)) * 0.03, 0.25) * profile.share(.longWords)
        let numberDelay = (text.contains(where: \.isNumber) ? 0.15 : 0) * profile.share(.numbers)
        let punctuationDelay = pause.kind.map { pause.beats * profile.share($0) } ?? 0
        return longWordDelay + numberDelay + punctuationDelay
    }
}

public struct SpeedText: Sendable {
    public let tokens: [SpeedToken]

    public init(document: ReaderDocument) {
        var collectedTokens: [SpeedToken] = []
        for blockIndex in document.plates {
            collectedTokens += Self.tokens(in: document.blocks[blockIndex], at: blockIndex)
        }
        self.init(tokens: collectedTokens)
    }

    public init(tokens: [SpeedToken]) {
        self.tokens = tokens
    }

    public func startIndex(for start: ReadingLine) -> Int {
        guard !tokens.isEmpty else {
            return 0
        }
        return tokens.firstIndex { token in
            if token.block > start.piece {
                return true
            }
            return token.block == start.piece && token.share > start.fraction
        } ?? (tokens.count - 1)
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

    public func rows(for orientation: SpeedOrientation, wordsPerFrame: Int = 1) -> [SpeedRow] {
        guard !tokens.isEmpty else {
            return []
        }
        var resultRows: [SpeedRow] = []
        var cursor = 0
        while cursor < tokens.count {
            let current = tokens[cursor]
            let canAttachNext: Bool
            if cursor + 1 < tokens.count
                && current.pause == .none
                && !tokens[cursor + 1].startsSentence
                && tokens[cursor + 1].block == current.block {
                let combinedLength = current.text.count + 1 + tokens[cursor + 1].text.count
                if wordsPerFrame >= 2 {
                    canAttachNext = combinedLength <= Self.maxTwoWordCharacters
                } else {
                    canAttachNext = Self.isShortGlueWord(current.text)
                        && combinedLength <= Self.maxChunkCharacters
                }
            } else {
                canAttachNext = false
            }
            if canAttachNext {
                let next = tokens[cursor + 1]
                resultRows.append(
                    SpeedRow(
                        range: cursor..<(cursor + 2),
                        text: current.text + " " + next.text,
                        block: current.block,
                        pause: next.pause,
                        startsSentence: current.startsSentence
                    )
                )
                cursor += 2
            } else {
                resultRows.append(
                    SpeedRow(
                        range: cursor..<(cursor + 1),
                        text: current.text,
                        block: current.block,
                        pause: current.pause,
                        startsSentence: current.startsSentence
                    )
                )
                cursor += 1
            }
        }
        return resultRows
    }

    public static func rowIndex(forToken tokenIndex: Int, in rows: [SpeedRow]) -> Int {
        guard !rows.isEmpty else {
            return 0
        }
        if let exactIndex = rows.firstIndex(where: { $0.range.contains(tokenIndex) }) {
            return exactIndex
        }
        if tokenIndex < rows[0].range.lowerBound {
            return 0
        }
        return rows.count - 1
    }

    private static let maxVerticalGlueLength = 3
    public static let maxChunkCharacters = 15
    public static let maxTwoWordCharacters = 22

    static func isShortGlueWord(_ word: String) -> Bool {
        let stripped = word
            .trimmingCharacters(in: closing)
            .filter { $0.isLetter || $0.isNumber }
        guard !stripped.isEmpty,
              !stripped.contains(where: \.isNumber) else {
            return false
        }
        return stripped.count <= maxVerticalGlueLength
    }

    public static let rampDeltaWPM = 50.0
    public static let rampDuration = 0.25
    public static let minimumEffectiveWPM = 60.0

    public static func effectiveWordsPerMinute(target: Int, elapsed: Double) -> Double {
        let base = Double(max(target, 1))
        guard elapsed < rampDuration else {
            return base
        }
        let progress = min(max(elapsed / rampDuration, 0), 1)
        let eased = 1 - pow(1 - progress, 2)
        let startSpeed = max(base - rampDeltaWPM, min(base, minimumEffectiveWPM))
        return startSpeed + (base - startSpeed) * eased
    }

    public struct ChapterSegment: Equatable, Sendable {
        public let weight: Double
        public let fill: Double

        public init(weight: Double, fill: Double) {
            self.weight = weight
            self.fill = fill
        }
    }

    public static func chapterSegments(
        at block: Int,
        share: Double,
        in document: ReaderDocument,
        maxSegments: Int = 24
    ) -> [ChapterSegment] {
        let clampedShare = min(max(share, 0), 1)
        let sectionStart = document.headings.last { $0.piece <= block }.map { $0.piece + 1 } ?? 0
        let sectionEnd = document.headings.first { $0.piece > block }?.piece ?? document.blocks.count
        let chapterPlates = document.plates.filter { plateIndex in
            plateIndex >= sectionStart
                && plateIndex < sectionEnd
                && isReadablePlate(document.blocks[plateIndex])
        }
        guard !chapterPlates.isEmpty else {
            return []
        }
        let activePosition = chapterPlates.firstIndex(of: block)
        let rawSegments: [ChapterSegment] = chapterPlates.enumerated().map { index, plateIndex in
            let weight = max(Double(tokens(in: document.blocks[plateIndex], at: plateIndex).count), 1)
            let fill: Double = if let activePosition {
                if index < activePosition {
                    1
                } else if index == activePosition {
                    clampedShare
                } else {
                    0
                }
            } else {
                0
            }
            return ChapterSegment(weight: weight, fill: fill)
        }
        let limit = max(maxSegments, 1)
        guard rawSegments.count > limit else {
            return rawSegments
        }
        var grouped: [ChapterSegment] = []
        grouped.reserveCapacity(limit)
        for bucket in 0..<limit {
            let start = (bucket * rawSegments.count) / limit
            let end = ((bucket + 1) * rawSegments.count) / limit
            let slice = rawSegments[start..<max(end, start + 1)]
            let totalWeight = slice.reduce(0) { $0 + $1.weight }
            let completedWeight = slice.reduce(0) { $0 + $1.weight * $1.fill }
            grouped.append(
                ChapterSegment(
                    weight: totalWeight,
                    fill: totalWeight > 0 ? min(max(completedWeight / totalWeight, 0), 1) : 0
                )
            )
        }
        return grouped
    }

    public static func chapterProgress(
        at block: Int,
        share: Double,
        in document: ReaderDocument
    ) -> Double {
        let clampedShare = min(max(share, 0), 1)
        let sectionStart = document.headings.last { $0.piece <= block }.map { $0.piece + 1 } ?? 0
        let sectionEnd = document.headings.first { $0.piece > block }?.piece ?? document.blocks.count
        let chapterPlates = document.plates.filter { plateIndex in
            plateIndex >= sectionStart
                && plateIndex < sectionEnd
                && isReadablePlate(document.blocks[plateIndex])
        }
        guard !chapterPlates.isEmpty else {
            return 0
        }
        guard let position = chapterPlates.firstIndex(of: block) else {
            return 0
        }
        return min(max((Double(position) + clampedShare) / Double(chapterPlates.count), 0), 1)
    }

    public func clampedIndex(_ index: Int) -> Int {
        guard !tokens.isEmpty else {
            return 0
        }
        return min(max(index, 0), tokens.count - 1)
    }

    public func duration(
        of frame: Range<Int>,
        wordsPerMinute: Int,
        pauses: SpeedPauseProfile,
        rampElapsed: Double? = nil
    ) -> Double {
        let beats = tokens[frame].reduce(0) { $0 + 1 + $1.extraBeats(pauses) }
        let effectiveWPM = rampElapsed.map {
            Self.effectiveWordsPerMinute(target: wordsPerMinute, elapsed: $0)
        } ?? Double(max(wordsPerMinute, 1))
        return beats * 60 / max(effectiveWPM, 1)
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

    private static func isReadablePlate(_ block: DocumentBlock) -> Bool {
        switch block {
        case let .text(markdown):
            return segments(of: markdown).contains { segment in
                !isRich(segment) && segment.contains { $0.isLetter || $0.isNumber }
            }
        case .heading, .image, .video, .interactive:
            return false
        }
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
