import Foundation

enum AssistantMarkdownDividerLineScanner {
    nonisolated static func divider(from line: String) -> AssistantMarkdownLineToken? {
        isDivider(line) ? .divider : nil
    }

    nonisolated private static func isDivider(_ line: String) -> Bool {
        guard line.count >= 3,
              let first = line.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        return line.allSatisfy { $0 == first }
    }
}
