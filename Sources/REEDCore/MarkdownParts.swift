import Foundation

enum MarkdownParts {
    static func heading(_ line: String) -> (level: Int, title: String)? {
        guard let match = line.prefixMatch(of: /(#{1,6})[ \t]+(.+)/) else {
            return nil
        }
        let title = String(match.2).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : (match.1.count, title)
    }

    static func isThematicBreak(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else {
            return false
        }
        return marks.allSatisfy { $0 == first }
    }

    static func split(_ markdown: String) -> [String] {
        var sections: [String] = []
        var currentLines: [Substring] = []
        var isInsideCodeFence = false
        var isInsideMathBlock = false

        func flush() {
            let flushedText = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            currentLines = []
            guard !flushedText.isEmpty else {
                return
            }
            sections.append(flushedText)
        }

        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if isInsideCodeFence {
                currentLines.append(line)
                if trimmedLine.hasPrefix("```"), currentLines.count > 1 {
                    flush()
                    isInsideCodeFence = false
                }
                continue
            }
            if isInsideMathBlock {
                currentLines.append(line)
                if trimmedLine.components(separatedBy: "$$").count.isMultiple(of: 2) {
                    isInsideMathBlock = false
                }
                continue
            }
            if trimmedLine.hasPrefix("```") {
                flush()
                isInsideCodeFence = true
                currentLines = [line]
                continue
            }
            if trimmedLine.isEmpty {
                flush()
                continue
            }
            if heading(trimmedLine) != nil {
                flush()
                sections.append(trimmedLine)
                continue
            }
            if currentLines.isEmpty, isThematicBreak(trimmedLine) {
                continue
            }
            currentLines.append(line)
            if trimmedLine.components(separatedBy: "$$").count.isMultiple(of: 2) {
                isInsideMathBlock = true
            }
        }
        flush()
        return sections
    }
}
