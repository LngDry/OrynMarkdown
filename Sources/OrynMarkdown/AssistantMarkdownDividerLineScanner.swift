import Foundation

enum AssistantMarkdownDividerLineScanner {
    nonisolated static func divider(from line: String) -> AssistantMarkdownLineToken? {
        isDivider(line) ? .divider : nil
    }

    /// Three or more of one mark, with or without blanks between them:
    /// `* * *` is a divider and not a list item.
    nonisolated static func isDivider(_ line: some StringProtocol) -> Bool {
        guard let first = line.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        var marks = 0
        for character in line {
            if character == first {
                marks += 1
            } else if character != " ", character != "\t" {
                return false
            }
        }
        return marks >= 3
    }
}
