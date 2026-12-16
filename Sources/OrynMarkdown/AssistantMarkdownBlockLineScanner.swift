import Foundation

enum AssistantMarkdownBlockLineScanner {
    nonisolated static func divider(from line: String) -> AssistantMarkdownLineToken? {
        AssistantMarkdownDividerLineScanner.divider(from: line)
    }

    nonisolated static func heading(from line: String) -> AssistantMarkdownLineToken? {
        AssistantMarkdownHeadingLineScanner.heading(from: line)
    }

    nonisolated static func orderedListItem(from line: String) -> AssistantMarkdownLineToken? {
        AssistantMarkdownListItemLineScanner.orderedListItem(from: line)
    }

    nonisolated static func unorderedListItem(from line: String) -> AssistantMarkdownLineToken? {
        AssistantMarkdownListItemLineScanner.unorderedListItem(from: line)
    }
}
