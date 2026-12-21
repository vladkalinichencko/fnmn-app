import REEDCore
import UIKit

enum ChatGPTHandoff {
    static let passageKey = "reed.lastPrompt"

    static var currentProvider: AIProvider {
        guard let rawValue = UserDefaults.standard.string(forKey: AIHandoff.providerKey),
              let provider = AIProvider(rawValue: rawValue) else {
            return .chatgpt
        }
        return provider
    }

    @MainActor
    @discardableResult
    static func remember(title: String, passage: String, context: String) -> String {
        let prompt = AIHandoff.prompt(
            template: currentProvider.template(),
            title: title,
            passage: passage,
            context: context
        )
        UIPasteboard.general.string = prompt
        UserDefaults.standard.set(["title": title, "passage": passage, "context": context], forKey: passageKey)
        return prompt
    }

    @MainActor
    static func copyAndOpen(title: String, passage: String, context: String) {
        let prompt = remember(title: title, passage: passage, context: context)
        if let destination = currentProvider.destinationURL(for: prompt) {
            UIApplication.shared.open(destination)
        }
    }
}
