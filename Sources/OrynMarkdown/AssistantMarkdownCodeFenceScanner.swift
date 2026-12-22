import Foundation

enum AssistantMarkdownCodeFenceScanner {
    /// Whether the code block `markdown` ends with is still open.
    nonisolated static func endsInsideFence(_ markdown: String) -> Bool {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            fence.isFence(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return fence.isInsideCodeFence
    }

    nonisolated static func language(from line: String) -> String? {
        guard let fence = AssistantMarkdownLexicalScanner.openingFence(line) else {
            return nil
        }

        // The whole run, not three: a four-backtick fence's info string
        // starts after its fourth backtick.
        let rawLanguage = line.dropFirst(fence.length)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let language = rawLanguage.split(whereSeparator: { $0.isWhitespace }).first else {
            return nil
        }

        switch language.lowercased() {
        case "c++":
            return "cpp"
        case "c#":
            return "csharp"
        case "py":
            return "python"
        case "js":
            return "javascript"
        case "ts":
            return "typescript"
        case "sh", "shell":
            return "bash"
        default:
            return String(language)
        }
    }
}
