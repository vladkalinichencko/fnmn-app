import REEDCore
import UIKit

enum ChatGPTHandoff {
    static let instruction = AIHandoff.defaultPrompt
    static let passageKey = "reed.lastPrompt"

    static var currentProvider: AIProvider {
        guard let rawValue = UserDefaults.standard.string(forKey: AIHandoff.providerKey),
              let provider = AIProvider(rawValue: rawValue) else {
            return .chatgpt
        }
        return provider
    }

    static var currentTemplate: String {
        AIHandoff.normalizedTemplate(UserDefaults.standard.string(forKey: AIHandoff.promptKey))
    }

    static func prompt(title: String, passage: String, template: String? = nil) -> String {
        AIHandoff.prompt(
            template: template ?? currentTemplate,
            title: title,
            passage: passage
        )
    }

    @MainActor
    static func remember(title: String, passage: String) -> String {
        let promptText = prompt(title: title, passage: passage)
        UIPasteboard.general.string = promptText
        UserDefaults.standard.set(["title": title, "passage": passage], forKey: passageKey)
        return promptText
    }

    @MainActor
    static func copyAndOpen(title: String, passage: String, provider: AIProvider? = nil) {
        let promptText = remember(title: title, passage: passage)
        let activeProvider = provider ?? currentProvider
        guard let handoffURL = destination(for: promptText, provider: activeProvider) else {
            return
        }
        UIApplication.shared.open(handoffURL)
    }

    static func destination(for prompt: String, provider: AIProvider? = nil) -> URL? {
        let activeProvider = provider ?? currentProvider
        return activeProvider.destinationURL(for: prompt)
    }
}
