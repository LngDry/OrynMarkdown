import Foundation

enum AssistantMarkdownListItemLineScanner {
    nonisolated static func orderedListItem(from line: String) -> AssistantMarkdownLineToken? {
        guard let item = parseOrderedListItem(line) else {
            return nil
        }
        return .orderedListItem(item)
    }

    nonisolated static func unorderedListItem(from line: String) -> AssistantMarkdownLineToken? {
        guard let item = parseUnorderedListItem(line) else {
            return nil
        }
        return .unorderedListItem(item)
    }

    nonisolated private static func parseOrderedListItem(_ line: String) -> AssistantMarkdownOrderedItem? {
        let numberText = line.prefix { $0.isNumber }
        guard !numberText.isEmpty,
              line.dropFirst(numberText.count).first == ".",
              line.dropFirst(numberText.count + 1).first == " ",
              let number = Int(numberText) else {
            return nil
        }
        let content = String(line.dropFirst(numberText.count + 2))
        return AssistantMarkdownOrderedItem(number: number, content: AssistantMarkdownInlineParser.parse(content))
    }

    nonisolated private static func parseUnorderedListItem(_ line: String) -> AssistantMarkdownUnorderedItem? {
        let markers = ["- ", "• "]
        guard let marker = markers.first(where: { line.hasPrefix($0) }) else {
            return nil
        }
        return AssistantMarkdownUnorderedItem(
            content: AssistantMarkdownInlineParser.parse(String(line.dropFirst(marker.count)))
        )
    }
}
