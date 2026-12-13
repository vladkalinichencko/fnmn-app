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

    public func destinationURL(for prompt: String, maxQueryBytes: Int = 1800) -> URL? {
        guard supportsQueryParameter, prompt.utf8.count < maxQueryBytes else {
            return URL(string: baseURLString)
        }
        let allowedQueryCharacters = CharacterSet.urlQueryAllowed.subtracting(
            CharacterSet(charactersIn: "&+=?")
        )
        guard let encodedQuery = prompt.addingPercentEncoding(withAllowedCharacters: allowedQueryCharacters) else {
            return URL(string: baseURLString)
        }
        switch self {
        case .chatgpt:
            return URL(string: "https://chatgpt.com/?q=\(encodedQuery)")
        case .claude:
            return URL(string: "https://claude.ai/new?q=\(encodedQuery)")
        case .grok:
            return URL(string: "https://grok.com/?q=\(encodedQuery)")
        case .gemini, .deepseek:
            return URL(string: baseURLString)
        }
    }
}

public enum AIHandoff {
    public static let defaultPrompt = "Explain this passage. Keep the formulas."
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
        passage: String
    ) -> String {
        let instruction = normalizedTemplate(template)
        return "\(instruction)\n\n\(title)\n\n\(passage)"
    }
}
