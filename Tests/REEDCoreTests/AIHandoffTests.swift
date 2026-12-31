import Foundation
import REEDCore
import XCTest

final class AIHandoffTests: XCTestCase {
    func testProviderTemplatesStartWithTheSharedPromptAndResetIndependently() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        defaults.set("Translate", forKey: AIHandoff.promptKey)
        for provider in AIProvider.allCases {
            XCTAssertEqual(provider.template(in: defaults), "Translate")
            defaults.set(provider.displayName, forKey: provider.promptKey)
        }
        for provider in AIProvider.allCases {
            XCTAssertEqual(provider.template(in: defaults), provider.displayName)
            defaults.set(AIHandoff.defaultPrompt, forKey: provider.promptKey)
            XCTAssertEqual(provider.template(in: defaults), AIHandoff.defaultPrompt)
        }
    }

    func testContextStaysInTheSelectedSectionAndPreservesMath() {
        let document = ReaderDocument(
            markdown: "# Book\n\nIntro\n\n## Loss\n\nDefine $x$.\n\nMinimize $x^2$.\n\nNext step.\n\n## Appendix\n\nOther.",
            title: "Book"
        )
        let context = document.promptContext(at: 4)
        XCTAssertEqual(context, "Loss\n\nDefine $x$.\n\nMinimize $x^2$.\n\nNext step.")
        XCTAssertFalse(document.promptContext(at: 3).contains("Intro"))
        XCTAssertFalse(document.promptContext(at: 5).contains("Appendix"))
        XCTAssertFalse(AIHandoff.prompt(template: "Translate", title: "Book", passage: "x", context: context).contains("Loss"))
        XCTAssertTrue(AIHandoff.prompt(title: "Book", passage: "x", context: context).contains(context))
    }

    func testEveryProviderBuildsAValidDestinationURLAndDisplayName() throws {
        XCTAssertEqual(AIProvider.allCases.count, 5)

        let prompt = AIHandoff.prompt(
            template: "Summarize key equations.",
            title: "Quantum Mechanics",
            passage: "H|psi> = E|psi> & x+y=z?"
        )

        for provider in AIProvider.allCases {
            XCTAssertFalse(provider.displayName.isEmpty)
            XCTAssertFalse(provider.apiKeyDisplayName.isEmpty)

            let destination = try XCTUnwrap(provider.destinationURL(for: prompt))
            XCTAssertEqual(destination.scheme, "https")

            if provider.supportsQueryParameter {
                let components = try XCTUnwrap(URLComponents(url: destination, resolvingAgainstBaseURL: false))
                let queryValue = components.queryItems?.first { $0.name == "q" }?.value
                XCTAssertEqual(queryValue, prompt)
            } else {
                XCTAssertEqual(destination.absoluteString, provider.baseURLString)
            }
        }
    }

    func testLongPromptPassesFullQueryByDefaultAndRespectsExplicitLimit() throws {
        let longPrompt = String(repeating: "a", count: 2200)

        for provider in AIProvider.allCases {
            let destination = try XCTUnwrap(provider.destinationURL(for: longPrompt))
            if provider.supportsQueryParameter {
                let components = try XCTUnwrap(URLComponents(url: destination, resolvingAgainstBaseURL: false))
                let queryValue = components.queryItems?.first { $0.name == "q" }?.value
                XCTAssertEqual(queryValue, longPrompt)
            } else {
                XCTAssertEqual(destination.absoluteString, provider.baseURLString)
            }

            let capped = try XCTUnwrap(provider.destinationURL(for: longPrompt, maxQueryBytes: 1800))
            XCTAssertEqual(capped.absoluteString, provider.baseURLString)
        }
    }

    func testPromptFormattingUsesCustomTemplateAndFallsBackToDefaultWhenBlank() {
        let custom = AIHandoff.prompt(
            template: "  Translate and explain.  ",
            title: "Paper",
            passage: "Let f(x) = x^2."
        )
        XCTAssertEqual(custom, "Translate and explain.\n\nPaper\n\nLet f(x) = x^2.")

        let blankFallback = AIHandoff.prompt(
            template: "   \n  ",
            title: "Paper",
            passage: "Let f(x) = x^2."
        )
        XCTAssertEqual(
            blankFallback,
            "\(AIHandoff.defaultPrompt)\n\nPaper\n\nLet f(x) = x^2."
        )
    }

    func testCollapsibleHeadingsIncludesEveryLevelHoldingBlocksExcludingRepeatedTitle() {
        let document = ReaderDocument(
            markdown: "# Book\n\nIntro.\n\n## Part One\n\n### Child A\n\nText A.\n\n### Empty Child\n\n## Part Two\n\nText Two.",
            title: "Book"
        )

        XCTAssertEqual(document.repeatedTitle, 0)
        XCTAssertEqual(document.collapsibleHeadings, [2, 3, 6])
        XCTAssertTrue(document.collapsibleHeadings.contains(2))
        XCTAssertTrue(document.collapsibleHeadings.contains(3))
        XCTAssertFalse(document.collapsibleHeadings.contains(5))
        XCTAssertFalse(document.collapsibleHeadings.contains(0))
    }
}
