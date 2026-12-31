import Foundation

public enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case chatgpt
    case claude
    case gemini
    case grok
    case deepseek

    public var id: String {
        rawValue
    }

    public var promptKey: String {
        "\(AIHandoff.promptKey).\(rawValue)"
    }

    public func template(in defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: promptKey) ?? defaults.string(forKey: AIHandoff.promptKey) ?? AIHandoff.defaultPrompt
    }

    public var displayName: String {
        switch self {
        case .chatgpt:
            return "ChatGPT"
        case .claude:
            return "Claude"
        case .gemini:
            return "Gemini"
        case .grok:
            return "Grok"
        case .deepseek:
            return "DeepSeek"
        }
    }

    public var apiKeyDisplayName: String {
        switch self {
        case .chatgpt:
            return "OpenAI"
        case .claude:
            return "Anthropic"
        case .gemini:
            return "Google Gemini"
        case .grok:
            return "xAI Grok"
        case .deepseek:
            return "DeepSeek"
        }
    }

    public var baseURLString: String {
        switch self {
        case .chatgpt:
            return "https://chatgpt.com/"
        case .claude:
            return "https://claude.ai/new"
        case .gemini:
            return "https://gemini.google.com/app"
        case .grok:
            return "https://grok.com/"
        case .deepseek:
            return "https://chat.deepseek.com/"
        }
    }

    public var supportsQueryParameter: Bool {
        switch self {
        case .chatgpt, .claude, .grok:
            return true
        case .gemini, .deepseek:
            return false
        }
    }

    public func destinationURL(for prompt: String, maxQueryBytes: Int? = nil) -> URL? {
        guard supportsQueryParameter else {
            return URL(string: baseURLString)
        }
        if let maxQueryBytes, prompt.utf8.count >= maxQueryBytes {
            return URL(string: baseURLString)
        }
        let allowedQueryCharacters = CharacterSet.urlQueryAllowed.subtracting(
            CharacterSet(charactersIn: "&+=?")
        )
        guard let encodedQuery = prompt.addingPercentEncoding(withAllowedCharacters: allowedQueryCharacters) else {
            return URL(string: baseURLString)
        }
        return URL(string: "\(baseURLString)?q=\(encodedQuery)")
    }
}

public enum AIHandoff {
    public static let defaultPrompt = "Explain this passage clearly and concisely in plain language. Unpack non-obvious terms and implicit steps using the author's definitions, preserve all formulas, and explain why each formula or operation is used here and when it applies."
    public static let providerKey = "reed.aiProvider"
    public static let promptKey = "reed.aiPromptTemplate"

    public static func normalizedTemplate(_ template: String?) -> String {
        let trimmed = (template ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return defaultPrompt
        }
        return trimmed
    }

    public static func prompt(
        template: String? = nil,
        title: String,
        passage: String,
        context: String = ""
    ) -> String {
        let instruction = normalizedTemplate(template)
        if instruction == defaultPrompt, !context.isEmpty {
            return """
            \(instruction)

            \(title)

            Selected passage:
            \(passage)

            Context:
            \(context)
            """
        }
        return "\(instruction)\n\n\(title)\n\n\(passage)"
    }
}

extension ReaderDocument {
    public func promptContext(at piece: Int) -> String {
        let section = headings(holding: piece).sorted().compactMap { index -> String? in
            guard index != repeatedTitle, case let .heading(_, title) = blocks[index] else {
                return nil
            }
            return title
        }
        let paragraphs = (piece - 1 ... piece + 1).compactMap { index -> String? in
            guard blocks.indices.contains(index), case let .text(text) = blocks[index] else {
                return nil
            }
            return text
        }
        return (section + paragraphs).joined(separator: "\n\n")
    }
}
