import REEDCore
import UIKit

enum ChatGPTHandoff {
    static let instruction = "Explain this passage. Keep the formulas."
    static let passageKey = "reed.lastPrompt"

    static func prompt(title: String, passage: String) -> String {
        "\(instruction)\n\n\(title)\n\n\(passage)"
    }

    @MainActor
    static func remember(title: String, passage: String) -> String {
        let promptText = prompt(title: title, passage: passage)
        UIPasteboard.general.string = promptText
        UserDefaults.standard.set(promptText, forKey: passageKey)
        return promptText
    }

    @MainActor
    static func copyAndOpen(title: String, passage: String) {
        let promptText = remember(title: title, passage: passage)
        guard let handoffURL = destination(for: promptText) else {
            return
        }
        UIApplication.shared.open(handoffURL)
    }

    static func destination(for prompt: String) -> URL? {
        guard prompt.utf8.count < 1800 else {
            return URL(string: "chatgpt://")
        }

        let allowedQueryCharacters = CharacterSet.urlQueryAllowed.subtracting(
            CharacterSet(charactersIn: "&+=?")
        )
        guard let encodedQuery = prompt.addingPercentEncoding(withAllowedCharacters: allowedQueryCharacters) else {
            return URL(string: "chatgpt://")
        }

        return URL(string: "https://chatgpt.com/?q=\(encodedQuery)")
    }
}
