import REEDCore
import UIKit

enum ChatGPTHandoff {
    static let passageKey = "reed.lastPrompt"

    static var currentProvider: AIProvider {
        guard let rawValue = PreferenceStore.string(forKey: AIHandoff.providerKey),
              let provider = AIProvider(rawValue: rawValue) else {
            return .chatgpt
        }
        return provider
    }

    @MainActor
    @discardableResult
    static func remember(
        title: String,
        passage: String,
        context: String,
        showsToast: Bool = true
    ) -> String {
        let prompt = AIHandoff.prompt(
            template: PreferenceStore.template(for: currentProvider),
            title: title,
            passage: passage,
            context: context
        )
        UIPasteboard.general.string = prompt
        PreferenceStore.set(["title": title, "passage": passage, "context": context], forKey: passageKey)
        if showsToast {
            AppToast.shared.show("Prompt copied", systemImage: "doc.on.clipboard")
        }
        return prompt
    }

    @MainActor
    static func copyAndOpen(title: String, passage: String, context: String) {
        let provider = currentProvider
        let prompt = remember(
            title: title,
            passage: passage,
            context: context,
            showsToast: false
        )
        guard let destination = provider.destinationURL(for: prompt) else {
            return
        }
        if provider.supportsQueryParameter {
            UIApplication.shared.open(destination)
        } else {
            AppToast.shared.show(
                "Prompt copied. Paste in \(provider.displayName)",
                systemImage: "doc.on.clipboard",
                duration: .seconds(3.0)
            )
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                await UIApplication.shared.open(destination)
            }
        }
    }
}
