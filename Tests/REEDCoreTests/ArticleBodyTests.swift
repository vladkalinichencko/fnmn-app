import Foundation
import Testing
@testable import REEDCore

@Test func blocksKeepTextImagesVideoAndLiveFigures() throws {
    let markdown = """
    # Momentum

    A **ball** on a hill.

    ![slope](assets/slope.gif)

    ```reed-video
    assets/roll.mp4
    ```

    ```reed-interactive
    https://example.com/post/
    #mount
    ```

    ```swift

    let x = 1
    ```
    """
    #expect(ArticleBody.blocks(in: markdown) == [
        .heading(level: 1, title: "Momentum"),
        .text("A **ball** on a hill.\n\n![slope](assets/slope.gif)"),
        .video(path: "assets/roll.mp4"),
        .interactive(url: URL(string: "https://example.com/post/")!, selector: "#mount"),
        .text("```swift\n\nlet x = 1\n```"),
    ])
}

@Test func rulesBetweenParagraphsAreDroppedAndAnArticlesOwnPageIsInteractive() {
    #expect(ArticleBody.blocks(in: "One.\n\n---\n\n* * *\n\nTwo.\n\n```reed-interactive\nassets/app.html\n```") == [
        .text("One."),
        .text("Two."),
        .interactive(url: URL(string: "assets/app.html")!, selector: nil),
    ])
}

@Test func aHeadingEndsTheParagraphBeforeItWithoutABlankLine() {
    #expect(ArticleBody.blocks(in: "Text\n## Heading\nMore") == [
        .text("Text"),
        .heading(level: 2, title: "Heading"),
        .text("More"),
    ])
}

@Test func aFenceAndADisplayFormulaKeepTheirBlankLines() {
    let fenced = ArticleBody.blocks(in: "Intro\n\n```swift\nlet a = 1\n\nlet b = 2\n```")
    #expect(fenced.count == 1)
    #expect(fenced.first?.text?.contains("let a = 1\n\nlet b = 2") == true)
    let formula = ArticleBody.blocks(in: "Intro\n\n$$\nE = mc^2\n\nmore\n$$")
    #expect(formula.count == 2)
    #expect(formula.last?.text?.contains("$$\nE = mc^2\n\nmore\n$$") == true)
}

@Test func excerptSkipsBareURLsAndStandaloneLinks() {
    let markdown = """
    https://x.com/i/article/2089772224790319104

    The actual opening paragraph of the saved essay goes right here.

    [article on X](https://x.com/i/article/2089772224790319104)
    """
    #expect(
        ArticleBody.excerpt(markdown)
            == "The actual opening paragraph of the saved essay goes right here."
    )
}

@Test func aRuleUnderALineOfTextIsThatLinesMark() {
    #expect(ArticleBody.blocks(in: "Title\n---\n\nNext") == [.text("Title\n---"), .text("Next")])
}

@Test func picturesAndCodeJoinTheirParagraphAndOnlyTheOpeningPictureStandsAlone() {
    let blocks = ArticleBody.blocks(in: """
    ![cover](assets/cover.png)

    # Title

    First paragraph.

    ```python
    print(1)
    ```

    ## Section

    ![chart](assets/chart.png)

    Explained here.
    """)
    #expect(blocks == [
        .image(alt: "cover", path: "assets/cover.png"),
        .heading(level: 1, title: "Title"),
        .text("First paragraph.\n\n```python\nprint(1)\n```"),
        .heading(level: 2, title: "Section"),
        .text("![chart](assets/chart.png)\n\nExplained here."),
    ])
}

@Test func aFormulaOrPictureOnItsOwnLineStaysInsideTheParagraph() {
    let blocks = ArticleBody.blocks(in: """
    A function
    $$
    f(x)

    = 1
    $$
    where x is the input, drawn as
    ![curve](assets/c.png)
    ## Next
    Text
    """)
    #expect(blocks == [
        .text("A function\n$$\nf(x)\n\n= 1\n$$\nwhere x is the input, drawn as\n![curve](assets/c.png)"),
        .heading(level: 2, title: "Next"),
        .text("Text"),
    ])
}

@Test func missingBodyBecomesPlainMarkdown() {
    let block = Block(id: "b", sectionID: nil, kind: .heading, html: "<h2>Proof</h2>")
    #expect(ArticleBody.readingMarkdown(body: nil, blocks: [block]) == "## Proof")
    #expect(ArticleBody.readingMarkdown(body: "kept", blocks: [block]) == "kept")
}

@Test func articleFilesStayInsideTheMaterialFolder() throws {
    let root = URL(fileURLWithPath: "/tmp/reed-library")
    let file = try #require(LibraryFile.articleFile(root: root, materialID: "article:1", path: "assets/slope.gif"))
    #expect(file.path.hasSuffix("/articles/\(Data("article:1".utf8).base64EncodedString())/assets/slope.gif"))
    #expect(LibraryFile.articleFile(root: root, materialID: "article:1", path: "../state.json") == nil)
}

@Test func readerDocumentFindsTheRepeatedTitleTheCoverAndWhatEachHeadingHolds() {
    let document = ReaderDocument(
        markdown: "# Paper\n\n![](assets/cover.png)\n\n## One\n\nFirst\n\n### Deeper\n\nSecond\n\n## Two\n\nThird",
        title: "Paper"
    )
    #expect(document.repeatedTitle == 0)
    #expect(document.lead == 1)
    #expect(document.sections[2] == HeadingSection(size: 2, end: 6))
    #expect(document.sections[4] == HeadingSection(size: 1, end: 6))
    #expect(document.sections[6] == HeadingSection(size: 1, end: 8))
    #expect(document.heading(before: 0) == nil)
    #expect(document.heading(before: 2)?.index == 0)
    #expect(document.heading(before: 5)?.title == "Deeper")
    #expect(document.heading(before: 7)?.title == "Two")
    #expect(document.heading(before: 6)?.title == "Deeper")
    #expect(document.headings == [
        ArticleHeading(level: 2, title: "One", piece: 2),
        ArticleHeading(level: 3, title: "Deeper", piece: 4),
        ArticleHeading(level: 2, title: "Two", piece: 6)
    ])
}

@Test func packageWithoutBodyStillDecodes() throws {
    let json = """
    {"version":1,"material":{"id":"a","kind":"article","title":"T","sourceURL":"https://example.com"},"sections":[],"blocks":[{"id":"b","sectionID":null,"kind":"paragraph","html":"x","sourceFragment":null,"mediaURL":null,"startSeconds":null}],"folders":[]}
    """
    let package = try JSONDecoder().decode(ImportPackage.self, from: Data(json.utf8))
    #expect(package.body == nil)
    #expect(package.blocks.count == 1)
}

@Test func videoBlocksSupportRemoteStreamsPostersAndLegacyVideoLinks() {
    let hls = "https://video.twimg.com/amplify_video/1/pl/stream.m3u8?v=c99"
    let mp4 = "https://video.twimg.com/ext_tw_video/2/pu/vid/clip.mp4?tag=12"
    let page = "https://x.com/user/status/1/video/1"
    let markdown = [
        "Intro paragraph.",
        "```reed-video\n\(hls)\nassets/poster.jpg\n```",
        "[video](\(mp4))",
        "[video](\(page))"
    ].joined(separator: "\n\n")
    let blocks = ArticleBody.blocks(in: markdown)
    #expect(blocks == [
        .text("Intro paragraph."),
        .video(path: hls, poster: "assets/poster.jpg"),
        .video(path: mp4, poster: nil),
        .text("[video](\(page))")
    ])
    #expect(ArticleBody.firstImagePath(markdown) == "assets/poster.jpg")
    #expect(ArticleBody.imagePaths(in: markdown) == ["assets/poster.jpg"])
}

private extension DocumentBlock {
    var text: String? {
        if case let .text(text) = self {
            return text
        }
        return nil
    }
}
