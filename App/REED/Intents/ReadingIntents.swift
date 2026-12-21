import REEDCore
import AppIntents
import UIKit

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static let description = IntentDescription("Open what you were last reading in REED.")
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
    static let title: LocalizedStringResource = "Add Link to REED"
    static let description = IntentDescription("Open REED’s add sheet with a link ready to import.")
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
    static let description = IntentDescription("Send the passage last selected in REED to your selected AI provider.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let defaults = UserDefaults.standard
        if let selection = defaults.dictionary(forKey: ChatGPTHandoff.passageKey),
           let title = selection["title"] as? String,
           let passage = selection["passage"] as? String, !passage.isEmpty {
            ChatGPTHandoff.copyAndOpen(title: title, passage: passage, context: selection["context"] as? String ?? "")
        } else if let legacy = defaults.string(forKey: ChatGPTHandoff.passageKey), !legacy.isEmpty {
            UIPasteboard.general.string = legacy
            if let destination = ChatGPTHandoff.currentProvider.destinationURL(for: legacy) {
                await UIApplication.shared.open(destination)
            }
        } else {
            throw NoPassageError()
        }
        return .result(dialog: "Opening \(ChatGPTHandoff.currentProvider.displayName) with your passage.")
    }
}

private struct NoPassageError: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "Select a passage in REED first, then try again."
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
