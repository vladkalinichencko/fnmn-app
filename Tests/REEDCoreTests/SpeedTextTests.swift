import Foundation
import Testing
@testable import REEDCore

private func words(_ tokens: [SpeedToken]) -> [String] {
    tokens.map(\.text)
}

@Test func proseReadsAsItsWordsWithoutMarkdown() {
    let tokens = SpeedText.tokens(in: .text("A **bold** [link](https://x.org) and `code`, ==marked== _too_."), at: 4)
    #expect(words(tokens) == ["A", "bold", "link", "and", "code,", "marked", "too."])
    #expect(tokens.allSatisfy { $0.block == 4 })
    #expect(tokens.last?.share == 1)
    #expect(tokens.first?.share == 1.0 / 27)
}

@Test func shareIsTheShareOfCharactersInTheBlock() {
    let tokens = SpeedText.tokens(in: .text("a bb ccc"), at: 0)
    #expect(tokens.map(\.share) == [1.0 / 6, 3.0 / 6, 1])
}

@Test func punctuationSetsThePauseAndStartsTheNextSentence() {
    let tokens = SpeedText.tokens(in: .text("One, two. Three e.g. four: five"), at: 0)
    #expect(tokens.map(\.pause) == [.comma, .sentence, .none, .none, .clause, .paragraph])
    #expect(tokens.map(\.startsSentence) == [true, false, true, false, false, false])
}

@Test func aDashStandingAlonePausesTheWordBeforeIt() {
    let tokens = SpeedText.tokens(in: .text("wait — then go"), at: 0)
    #expect(words(tokens) == ["wait", "then", "go"])
    #expect(tokens[0].pause == .clause)
}

@Test func listItemsReadAsParagraphs() {
    let tokens = SpeedText.tokens(in: .text("- first item\n- second item"), at: 0)
    #expect(words(tokens) == ["first", "item", "second", "item"])
    #expect(tokens[1].pause == .paragraph)
    #expect(tokens[2].startsSentence)
}

@Test func codeFormulasTablesAndPicturesLeaveNoTokens() {
    let block = DocumentBlock.text("Before it.\n\n```swift\nlet x = 1\n\nlet y = 2\n```\n\n$$x^2$$\n\nAfter $x_1$ here.\n\nPaid $5 and $10 today.")
    let tokens = SpeedText.tokens(in: block, at: 2)
    #expect(words(tokens) == ["Before", "it.", "Paid", "$5", "and", "$10", "today."])
    #expect(tokens[2].startsSentence)
    #expect(SpeedText.tokens(in: .text("| a | b |\n|---|---|\n| 1 | 2 |"), at: 0).isEmpty)
    #expect(SpeedText.tokens(in: .image(alt: "", path: "a.png"), at: 0).isEmpty)
    #expect(SpeedText.tokens(in: .heading(level: 2, title: "Title"), at: 0).isEmpty)
    #expect(SpeedText.tokens(in: .interactive(url: URL(string: "https://x.org/a")!, selector: "main"), at: 0).isEmpty)
}

@Test func theTextStartsPastWhatTheLineHasRead() {
    let document = ReaderDocument(markdown: "# Doc\n\n## One\n\nOne two three four.\n\nFive six.", title: "Doc")
    let text = SpeedText(document: document)
    let midIndex = text.startIndex(for: ReadingLine(piece: 2, fraction: 0.5))
    #expect(words(Array(text.tokens[midIndex...])) == ["three", "four.", "Five", "six."])
    #expect(words(Array(text.tokens[..<midIndex])) == ["One", "two"])
    #expect(text.tokens.map(\.block) == [2, 2, 2, 2, 3, 3])
    let fromHeading = text.startIndex(for: ReadingLine(piece: 1, fraction: 0))
    #expect(fromHeading == 0)
    #expect(text.tokens.count == 6)
}

@Test func aFrameHoldsUpToTwoWordsOfOneSentence() {
    let text = SpeedText(tokens: SpeedText.tokens(in: .text("One two three, four. Five"), at: 0))
    #expect(text.frame(at: 0, words: 2) == 0..<2)
    #expect(text.frame(at: 2, words: 2) == 2..<3)
    #expect(text.frame(at: 3, words: 2) == 3..<4)
    #expect(text.frame(at: 0, words: 1) == 0..<1)
    #expect(text.frame(at: 9, words: 1) == 9..<9)
}

@Test func longWordsAndPunctuationTakeLongerUnlessPausesAreOff() {
    let text = SpeedText(tokens: SpeedText.tokens(in: .text("cat extraordinarily, dog"), at: 0))
    let regular = SpeedPauseProfile(.regular)
    let off = SpeedPauseProfile(.off)
    #expect(text.duration(of: 0..<1, wordsPerMinute: 240, pauses: regular) == 0.25)
    #expect(text.duration(of: 1..<2, wordsPerMinute: 240, pauses: off) == 0.25)
    #expect(text.duration(of: 1..<2, wordsPerMinute: 240, pauses: regular) > 0.25 * 2)
    #expect(text.duration(of: 2..<3, wordsPerMinute: 240, pauses: regular) > text.duration(of: 0..<1, wordsPerMinute: 240, pauses: regular))
}

@Test func eachPauseSettingHoldsBackOnlyItsOwnKind() {
    let tokens = SpeedText.tokens(in: .text("one, two"), at: 0) + SpeedText.tokens(in: .text("three: four"), at: 1)
        + SpeedText.tokens(in: .text("five. Six"), at: 2) + SpeedText.tokens(in: .text("seven 42"), at: 3)
    let text = SpeedText(tokens: tokens)
    for kind in SpeedPauseKind.allCases {
        var quiet = SpeedPauseProfile(.regular)
        quiet.set(.off, for: kind)
        #expect(text.duration(of: 0..<1, wordsPerMinute: 240, pauses: quiet) <= text.duration(of: 0..<1, wordsPerMinute: 240, pauses: SpeedPauseProfile(.regular)))
        #expect(text.duration(of: 1..<2, wordsPerMinute: 240, pauses: quiet) <= text.duration(of: 1..<2, wordsPerMinute: 240, pauses: SpeedPauseProfile(.regular)))
    }
    var commas = SpeedPauseProfile(.off)
    commas.set(.regular, for: .comma)
    #expect(text.duration(of: 0..<1, wordsPerMinute: 240, pauses: commas) > 0.25)
    #expect(text.duration(of: 1..<2, wordsPerMinute: 240, pauses: commas) == 0.25)
    #expect(text.duration(of: 2..<3, wordsPerMinute: 240, pauses: commas) == 0.25)
}

@Test func aColonPausesLongerThanACommaAndShorterThanAFullStop() {
    let colon = SpeedText(tokens: SpeedText.tokens(in: .text("one: two"), at: 0))
    let comma = SpeedText(tokens: SpeedText.tokens(in: .text("one, two"), at: 0))
    let stop = SpeedText(tokens: SpeedText.tokens(in: .text("one. Two"), at: 0))
    let regular = SpeedPauseProfile(.regular)
    let colonBeats = colon.duration(of: 0..<1, wordsPerMinute: 60, pauses: regular)
    let commaBeats = comma.duration(of: 0..<1, wordsPerMinute: 60, pauses: regular)
    let stopBeats = stop.duration(of: 0..<1, wordsPerMinute: 60, pauses: regular)
    #expect(commaBeats < colonBeats)
    #expect(colonBeats < stopBeats)
}

@Test func aProfileIsWrittenAndReadBackWhole() {
    var profile = SpeedPauseProfile(.slight)
    profile.set(.off, for: .numbers)
    profile.set(.regular, for: .longWords)
    let read = SpeedPauseProfile(json: profile.json)
    #expect(read == profile)
    #expect(SpeedPauseProfile(json: "nonsense") == SpeedPauseProfile(.regular))
}

@Test func sentencesStepBackAndForward() {
    let text = SpeedText(tokens: SpeedText.tokens(in: .text("One two. Three four. Five six."), at: 0))
    #expect(text.sentenceStart(before: 3) == 2)
    #expect(text.sentenceStart(before: 2) == 0)
    #expect(text.sentenceStart(before: 0) == 0)
    #expect(text.sentenceStart(after: 0) == 2)
    #expect(text.sentenceStart(after: 2) == 4)
    #expect(text.sentenceStart(after: 4) == nil)
}

@Test func thePivotStandsLeftOfTheMiddle() {
    #expect(SpeedText.pivot(of: "a") == 0)
    #expect(SpeedText.pivot(of: "word") == 1)
    #expect(SpeedText.pivot(of: "reading") == 2)
    #expect(SpeedText.pivot(of: "«reading»") == 3)
    #expect(SpeedText.pivot(of: "comprehension") == 3)
    #expect(SpeedText.pivot(of: "") == 0)
}

@Test func rampEasesByFixedDeltaFromTargetSpeed() {
    let start = SpeedText.effectiveWordsPerMinute(target: 500, elapsed: 0)
    let midpoint = SpeedText.effectiveWordsPerMinute(target: 500, elapsed: SpeedText.rampDuration / 2)
    let full = SpeedText.effectiveWordsPerMinute(target: 500, elapsed: SpeedText.rampDuration)
    let pastFull = SpeedText.effectiveWordsPerMinute(target: 500, elapsed: SpeedText.rampDuration * 2)
    #expect(start == 500 - SpeedText.rampDeltaWPM)
    #expect(midpoint > start && midpoint < 500)
    #expect(full == 500)
    #expect(pastFull == 500)

    let text = SpeedText(tokens: SpeedText.tokens(in: .text("word"), at: 0))
    let pauses = SpeedPauseProfile(.off)
    let startDuration = text.duration(of: 0..<1, wordsPerMinute: 300, pauses: pauses, rampElapsed: 0)
    let steadyDuration = text.duration(of: 0..<1, wordsPerMinute: 300, pauses: pauses)
    #expect(startDuration > steadyDuration)
}

@Test func clampedIndexStaysInsideTokenBounds() {
    let text = SpeedText(tokens: SpeedText.tokens(in: .text("One two three"), at: 0))
    #expect(text.clampedIndex(-5) == 0)
    #expect(text.clampedIndex(1) == 1)
    #expect(text.clampedIndex(99) == 2)

    let empty = SpeedText(tokens: [])
    #expect(empty.clampedIndex(0) == 0)
    #expect(empty.clampedIndex(5) == 0)
}

@Test func chapterProgressTracksEachSectionIndependently() {
    let markdown = """
    # Book

    ## One

    First paragraph.

    Second paragraph.

    $$x^2$$

    ## Two

    Only paragraph.
    """
    let document = ReaderDocument(markdown: markdown, title: "Book")
    #expect(SpeedText.chapterProgress(at: 2, share: 0, in: document) == 0)
    #expect(SpeedText.chapterProgress(at: 2, share: 0.5, in: document) == 0.25)
    #expect(SpeedText.chapterProgress(at: 2, share: 1, in: document) == 0.5)
    #expect(SpeedText.chapterProgress(at: 3, share: 0.5, in: document) == 0.75)
    #expect(SpeedText.chapterProgress(at: 3, share: 1, in: document) == 1)
    #expect(SpeedText.chapterProgress(at: 6, share: 0.5, in: document) == 0.5)
    #expect(SpeedText.chapterProgress(at: 6, share: 1, in: document) == 1)
}

@Test func chapterProgressHandlesDocumentsWithoutHeadings() {
    let document = ReaderDocument(markdown: "Alpha.\n\nBeta.", title: "Note")
    #expect(SpeedText.chapterProgress(at: 0, share: 0.5, in: document) == 0.25)
    #expect(SpeedText.chapterProgress(at: 1, share: 1, in: document) == 1)
}


