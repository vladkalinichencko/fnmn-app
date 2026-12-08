@testable import REEDCore
import Foundation
import XCTest

final class HotPathGuardTests: XCTestCase {
    private static let allowed = "LibraryModel.swift"

    func testViewBodiesDoNotBuildTheCatalog() throws {
        let files = try AppSources.files()
            .filter { $0.lastPathComponent != Self.allowed }

        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("LibraryQueries(") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(hits.isEmpty, "The catalog is built in view code:\n\(hits.joined(separator: "\n"))")
    }

    func testViewsDoNotScanSnapshotArticlesDirectly() throws {
        let files = try AppSources.files()
            .filter { $0.lastPathComponent != Self.allowed }

        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where line.contains("snapshot.articles.first") || line.contains("snapshot.articles.contains") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(
            hits.isEmpty,
            "View code scans snapshot.articles instead of reading library.queries:\n\(hits.joined(separator: "\n"))"
        )
    }

    func testDigestViewsDoNotScanPostsOrRebuildSections() throws {
        let files = try AppSources.files()
            .filter { $0.lastPathComponent != "DigestModel.swift" }

        var hits: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where line.contains(".package.sections(") || line.contains(".package.posts.first") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(
            hits.isEmpty,
            "View code rebuilds digest sections or scans package posts instead of reading DigestModel indexes:\n\(hits.joined(separator: "\n"))"
        )
    }

    func testAppDoesNotGroupDictionariesInViewCode() throws {
        var hits: [String] = []
        for file in try AppSources.files() {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("Dictionary(grouping:") {
                hits.append("\(file.lastPathComponent):\(index + 1) — \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertTrue(hits.isEmpty, "Dictionary(grouping:) belongs in REEDCore or state transitions, not in App/REED:\n\(hits.joined(separator: "\n"))")
    }

    func testPlateViewMountsMarginNoteConditionallyAndParsesPlainTextLazily() throws {
        let source = try String(contentsOf: AppSources.file(named: "BlockView.swift"), encoding: .utf8)
        let plateView = try XCTUnwrap(declarationBody("struct PlateView:", in: source))
        let body = try XCTUnwrap(declarationBody("var body: some View", in: plateView))

        XCTAssertTrue(body.contains("MarginNote("), "PlateView.body no longer mounts MarginNote")
        XCTAssertTrue(
            allOccurrencesGuardedByIf("MarginNote(", in: body),
            "MarginNote( in PlateView.body must be mounted conditionally inside an if block"
        )

        let selectionMenu = try XCTUnwrap(declarationBody("private var selectionMenu: TextSelectionMenu", in: plateView))
        let closureHeader = try XCTUnwrap(selectionMenu.range(of: "{ selected in"))
        let beforeClosure = String(selectionMenu[..<closureHeader.lowerBound])
        let insideClosure = String(selectionMenu[closureHeader.upperBound...])

        XCTAssertFalse(
            beforeClosure.contains("plainText"),
            "selectionMenu evaluates plainText eagerly before the TextSelectionMenu closure"
        )
        XCTAssertTrue(
            insideClosure.contains("MarkedMarkdown.plainText("),
            "selectionMenu should parse plainText lazily inside the TextSelectionMenu closure"
        )
    }

    func testReadingSessionAttachesTextLinesObserverConditionally() throws {
        let source = try String(contentsOf: AppSources.file(named: "ReadingSession.swift"), encoding: .utf8)
        let session = try XCTUnwrap(declarationBody("struct ReadingSession:", in: source))
        let sessionBody = try XCTUnwrap(declarationBody("var body: some View", in: session))

        XCTAssertFalse(
            sessionBody.contains(".textual.onTextLinesChange"),
            "ReadingSession.body must not attach .textual.onTextLinesChange unconditionally"
        )
        XCTAssertTrue(
            source.contains(".textual.onTextLinesChange"),
            "ReadingSession.swift no longer attaches .textual.onTextLinesChange"
        )
        XCTAssertTrue(
            allOccurrencesGuardedByIf(".textual.onTextLinesChange", in: source, requiredCondition: "if active"),
            ".textual.onTextLinesChange in ReadingSession.swift must be guarded by `if active`"
        )
    }

    private func declarationBody(_ declaration: String, in source: String) -> String? {
        guard let start = source.range(of: declaration),
              let open = source[start.upperBound...].firstIndex(of: "{") else {
            return nil
        }
        var depth = 0
        var index = open
        while index < source.endIndex {
            let character = source[index]
            if character == "{" {
                depth += 1
            }
            if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(source[open...index])
                }
            }
            index = source.index(after: index)
        }
        return nil
    }

    private func allOccurrencesGuardedByIf(_ needle: String, in source: String, requiredCondition: String = "if ") -> Bool {
        var braceContexts: [String] = []
        var sawNeedle = false
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(needle) {
                sawNeedle = true
                let guarded = braceContexts.contains { $0.contains(requiredCondition) }
                if !guarded {
                    return false
                }
            }
            let opens = trimmed.filter { $0 == "{" }.count
            let closes = trimmed.filter { $0 == "}" }.count
            if closes > 0 {
                let drop = min(closes, braceContexts.count)
                braceContexts.removeLast(drop)
            }
            if opens > 0 {
                for offset in 0..<opens {
                    braceContexts.append(offset == 0 ? trimmed : "")
                }
            }
        }
        return sawNeedle
    }
}
