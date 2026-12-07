import REEDCore
import AppIntents
import UIKit

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Open what you were last reading in Feynman.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let continueURL = URL(string: "reed://continue") else {
            return .result()
        }
        await UIApplication.shared.open(continueURL)
        return .result()
    }
}

struct AddLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Link to Feynman"
    static let description = IntentDescription("Open Feynman’s add sheet with a link ready to import.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @Parameter(title: "Link")
    var link: URL

    init() {
    }

    init(link: URL) {
        self.link = link
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let handoffURL = CaptureHandoff.link(for: link) else {
            return .result()
        }
        await UIApplication.shared.open(handoffURL)
        return .result()
    }
}

struct AskAboutSelectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask About This Passage"
    static let description = IntentDescription("Send the passage last selected in Feynman to ChatGPT.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let storedPrompt = UserDefaults.standard.string(forKey: ChatGPTHandoff.passageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !storedPrompt.isEmpty else {
            throw NoPassageError()
        }

        if let promptParts = Self.splitPrompt(storedPrompt) {
            ChatGPTHandoff.copyAndOpen(title: promptParts.title, passage: promptParts.passage)
        } else {
            UIPasteboard.general.string = storedPrompt
            if let destinationURL = ChatGPTHandoff.destination(for: storedPrompt) {
                await UIApplication.shared.open(destinationURL)
            }
        }

        return .result(dialog: "Opening ChatGPT with your passage.")
    }

    private static func splitPrompt(_ storedPrompt: String) -> (title: String, passage: String)? {
        let instructionPrefix = ChatGPTHandoff.instruction + "\n\n"
        guard storedPrompt.hasPrefix(instructionPrefix) else {
            return nil
        }

        let remainingText = String(storedPrompt.dropFirst(instructionPrefix.count))
        guard let separatorRange = remainingText.range(of: "\n\n") else {
            return nil
        }

        let materialTitle = String(remainingText[..<separatorRange.lowerBound])
        let selectedPassage = String(remainingText[separatorRange.upperBound...])
        guard !materialTitle.isEmpty, !selectedPassage.isEmpty else {
            return nil
        }

        return (materialTitle, selectedPassage)
    }
}

private struct NoPassageError: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "Select a passage in Feynman first, then try again."
    }
}

struct ReadingShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueReadingIntent(),
            phrases: [
                "Continue reading in \(.applicationName)"
            ],
            shortTitle: "Continue Reading",
            systemImageName: "book"
        )

        AppShortcut(
            intent: AddLinkIntent(),
            phrases: [
                "Add this link to \(.applicationName)"
            ],
            shortTitle: "Add Link",
            systemImageName: "link"
        )

        AppShortcut(
            intent: AskAboutSelectionIntent(),
            phrases: [
                "Ask about this passage in \(.applicationName)"
            ],
            shortTitle: "Ask About Passage",
            systemImageName: "text.bubble"
        )
    }
}
