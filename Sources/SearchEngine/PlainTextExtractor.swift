import Foundation

public enum PlainTextExtractor {
    private struct ReplacementRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String

        init?(_ pattern: String, _ template: String) {
            guard let compiled = try? NSRegularExpression(pattern: pattern) else {
                return nil
            }
            self.regex = compiled
            self.template = template
        }
    }

    private static let markdownRules: [ReplacementRule] = [
        ReplacementRule(#"!\[([^\]]*)\]\([^)]*\)"#, "$1"),
        ReplacementRule(#"\[([^\]]*)\]\([^)]*\)"#, "$1"),
        ReplacementRule(#"\\(?:text|mathrm|mathbf|mathit|mathcal|operatorname)\{([^}]*)\}"#, "$1"),
        ReplacementRule(#"\\(?:l?dots|cdots|vdots|ddots)\b"#, "…"),
        ReplacementRule(#"\\(?:left|right|big|Big|bigg|Bigg)\b"#, ""),
        ReplacementRule(#"\\[,;:! ]"#, " "),
        ReplacementRule(#"\\[a-zA-Z]+\*?"#, " "),
        ReplacementRule(#"\$\$([^$]*)\$\$"#, "$1"),
        ReplacementRule(#"\$([^$]*)\$"#, "$1"),
        ReplacementRule(#"\\\[|\\\]|\\\(|\\\)"#, " "),
        ReplacementRule(#"[*_~`#{}^]"#, ""),
        ReplacementRule(#"\s+"#, " "),
        ReplacementRule(#"[ ]+([,;:.!?\)\]])"#, "$1"),
        ReplacementRule(#"([\(\[])[ ]+"#, "$1")
    ].compactMap { $0 }

    public static func extract(_ markdown: String) -> String {
        let buffer = NSMutableString(string: markdown)
        for rule in markdownRules {
            rule.regex.replaceMatches(
                in: buffer,
                range: NSRange(location: 0, length: buffer.length),
                withTemplate: rule.template
            )
        }
        return (buffer as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
