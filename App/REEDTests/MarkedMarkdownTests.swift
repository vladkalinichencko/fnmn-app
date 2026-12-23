import REEDCore
import SwiftUI
import SwiftUIMath
import XCTest
@testable import REED

final class MarkedMarkdownTests: XCTestCase {
    @MainActor
    func testFormulaInkFitsInsideItsCanvas() throws {
        let expressions = [
            "x^2", "\\sqrt{x}", "\\frac{a}{b}", "\\sum_{i=1}^n i", "\\hat{A}",
            #"\Omega(\theta) = \|w - w^{(o)}\|_{1} = \sum_{i} |w_{i} - w_{i}^{(o)}|"#
        ]
        for size in [CGFloat(14), 23, 38] {
            try checkFormulaEdges(expressions, size: size)
        }
    }

    @MainActor
    private func checkFormulaEdges(_ expressions: [String], size: CGFloat) throws {
        for expression in expressions {
            let renderer = ImageRenderer(content: Math(expression).mathFont(.init(name: .latinModern, size: size)))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let mask = try XCTUnwrap(CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            mask.setFillColor(gray: 1, alpha: 1)
            mask.fill(bounds)
            mask.draw(image, in: bounds)
            let pixels = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
            let bytes = UnsafeBufferPointer(start: pixels, count: image.width * image.height)
            XCTAssertTrue(bytes.contains { $0 < 200 }, expression)
            XCTAssertTrue(bytes.prefix(image.width).allSatisfy { $0 == 255 }, expression)
            XCTAssertTrue(bytes.suffix(image.width).allSatisfy { $0 == 255 }, expression)
        }
    }

    @MainActor
    func testRejectedFootnoteOpensItsLocalCrop() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let path = "assets/page-249-footnote-2.png"
        let crop = folder.appending(path: path)
        try FileManager.default.createDirectory(at: crop.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 128))
        try image.pngData { _ in }.write(to: crop)
        let document = ReaderDocument(markdown: "Text\n\n![Footnote 2](\(path))\n\nNext", title: "Book")
        let parser = MarkedMarkdown(baseURL: folder, marks: [], width: 320)
        guard case let .text(text) = document.blocks.first else {
            return XCTFail("Expected an illustrated paragraph")
        }
        let paragraph = try parser.attributedString(for: text)
        XCTAssertTrue(paragraph.runs.contains { $0.link?.path == crop.path })
    }

    func testContentsEntriesKeepTheirLinesWithoutSplittingProse() {
        for contents in [
            "1 Mathematical Preliminaries 3\n1.1 Linear Algebra 5\n1.2 Concentration 12",
            "2.1 Probability .... 15\n2.2 Variance .... 20\n2.3 Entropy .... 30",
            "Notation xi\n1 Introduction 1\n1.1 Historical Trends 11",
            "3.1 Why Probability? 54 3.2 Random Variables ..... 56\n3.3 Distributions 60",
            "8.5 Extensions 243 8.6 Conclusion 245 8.7 References 247",
            "A Notation 598\nB Some Physics 601\nBibliography 613",
            "15.2 Optimization 442\nConclusion ..... 451\nReferences ..... 453",
            "16.1 A long title\nthat wraps ..... 448\nBibliography 721\nIndex 777",
            "1 Introduction ..... 3\nI Data Compression ..... 65\n4 Source Coding ..... 67"
        ] {
            let text = MarkedMarkdown.plainText(contents, baseURL: nil)
            XCTAssertEqual(text.split(separator: "\n").count, 3)
        }
        XCTAssertEqual(MarkedMarkdown.plainText("A long\nparagraph.", baseURL: nil), "A long paragraph.")
        XCTAssertEqual(MarkedMarkdown.plainText("One word\nAnother word", baseURL: nil), "One word Another word")
    }

    func testPlainTextIsSafeOffMain() {
        let plain: @Sendable (String, URL?) -> String = MarkedMarkdown.plainText
        XCTAssertEqual(plain("A **bold** move", nil), "A bold move")
    }

    func testPlainTextStripsObjectReplacementsAndSeparatesTableCells() {
        let inlineMathText = MarkedMarkdown.plainText("Litmaps $^{10}$ is a tool.", baseURL: nil)
        XCTAssertFalse(inlineMathText.contains("\u{FFFC}"), inlineMathText)
        XCTAssertTrue(inlineMathText.contains("Litmaps"), inlineMathText)

        let tableMarkdown = """
        | Stage | Goal |
        | --- | --- |
        | Content | Check logic |
        | Style | Keep clarity |
        """
        let tableText = MarkedMarkdown.plainText(tableMarkdown, baseURL: nil)
        XCTAssertEqual(tableText, "Stage | Goal\nContent | Check logic\nStyle | Keep clarity")

        let russianTableMarkdown = """
        | Этап | Цель |
        | --- | --- |
        | Содержательный (макроуровень) | Проверить научную логику, аргументацию, структуру |
        | Структурно-логический | Проверить логику переходов между разделами |
        """
        let russianTableText = MarkedMarkdown.plainText(russianTableMarkdown, baseURL: nil)
        XCTAssertEqual(
            russianTableText,
            "Этап | Цель\nСодержательный (макроуровень) | Проверить научную логику, аргументацию, структуру\nСтруктурно-логический | Проверить логику переходов между разделами"
        )

        let annotation = Annotation(
            materialID: "article:test",
            piece: 1,
            text: "Elicit \u{FFFC}  searches papers.",
            marks: [QuoteMark(quote: "Elicit \u{FFFC}  searches", mark: .highlight)]
        )
        let excerpt = annotation.excerpt()
        XCTAssertEqual(excerpt.text, "Elicit searches papers.")
        XCTAssertEqual(excerpt.runs.count, 1)
    }
}
