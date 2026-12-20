import REEDCore
import SwiftUI
import SwiftUIMath
import XCTest
@testable import REED

final class MarkedMarkdownTests: XCTestCase {
    @MainActor
    func testFormulaInkFitsInsideItsCanvas() throws {
        for expression in ["x^2", "\\sqrt{x}", "\\frac{a}{b}", "\\sum_{i=1}^n i", "\\hat{A}"] {
            let renderer = ImageRenderer(content: Math(expression).mathFont(.init(name: .latinModern, size: 23)))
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

    func testContentsEntriesKeepTheirLinesWithoutSplittingProse() {
        for contents in [
            "1 Mathematical Preliminaries 3\n1.1 Linear Algebra 5\n1.2 Concentration 12",
            "2.1 Probability .... 15\n2.2 Variance .... 20\n2.3 Entropy .... 30",
            "Notation xi\n1 Introduction 1\n1.1 Historical Trends 11",
            "1 Introduction ..... 3\nI Data Compression ..... 65\n4 Source Coding ..... 67"
        ] {
            let text = MarkedMarkdown.plainText(contents, baseURL: nil)
            XCTAssertEqual(text.split(separator: "\n").count, 3)
        }
        XCTAssertEqual(MarkedMarkdown.plainText("A long\nparagraph.", baseURL: nil), "A long paragraph.")
    }

    func testPlainTextIsSafeOffMain() {
        let plain: @Sendable (String, URL?) -> String = MarkedMarkdown.plainText
        XCTAssertEqual(plain("A **bold** move", nil), "A bold move")
    }
}
