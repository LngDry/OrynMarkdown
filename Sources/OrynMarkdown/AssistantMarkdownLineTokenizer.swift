import Foundation

enum AssistantMarkdownLineToken: Equatable {
    case blank
    case codeFence(language: String?)
    case tableRow(cells: [String], isDivider: Bool)
    case divider
    case heading(AssistantMarkdownBlock)
    case orderedListItem(AssistantMarkdownOrderedItem)
    case unorderedListItem(AssistantMarkdownUnorderedItem)
    case quote(AssistantMarkdownQuoteLine)
    case paragraph(String)
}

enum AssistantMarkdownLineTokenizer {
    nonisolated static func token(for rawLine: String) -> AssistantMarkdownLineToken {
        let indentationLevel = indentationLevel(for: rawLine)
        let line = rawLine.trimmingCharacters(in: .whitespaces)

        guard !line.isEmpty else {
            return .blank
        }

        if AssistantMarkdownTextScanner.isCodeFence(line) {
            return .codeFence(language: AssistantMarkdownCodeFenceScanner.language(from: line))
        }

        if let tableLine = AssistantMarkdownTableLineScanner.tableLine(from: line) {
            return .tableRow(cells: tableLine.cells, isDivider: tableLine.isDivider)
        }

        if let token = AssistantMarkdownBlockLineScanner.divider(from: line)
            ?? AssistantMarkdownBlockLineScanner.heading(from: line)
            ?? AssistantMarkdownBlockLineScanner.orderedListItem(from: line)
            ?? AssistantMarkdownBlockLineScanner.unorderedListItem(from: line)
            ?? AssistantMarkdownQuoteLineScanner.quote(from: line) {
            return decorateListToken(token, indentationLevel: indentationLevel)
        }

        return .paragraph(line)
    }

    nonisolated private static func decorateListToken(
        _ token: AssistantMarkdownLineToken,
        indentationLevel: Int
    ) -> AssistantMarkdownLineToken {
        switch token {
        case .unorderedListItem(let item):
            let visibleText = AssistantMarkdownInlineParser.renderText(item.content)
            let task = taskStateAndContent(from: visibleText)
            guard indentationLevel > 0 || task.state != nil else {
                return token
            }
            return .unorderedListItem(AssistantMarkdownUnorderedItem(
                content: AssistantMarkdownInlineParser.parse(task.content),
                indentationLevel: indentationLevel,
                taskState: task.state
            ))
        case .orderedListItem(let item):
            guard indentationLevel > 0 else {
                return token
            }
            return .orderedListItem(
                AssistantMarkdownOrderedItem(
                    number: item.number,
                    content: item.content,
                    indentationLevel: indentationLevel
                )
            )
        default:
            return token
        }
    }

    nonisolated private static func indentationLevel(for rawLine: String) -> Int {
        let spaces = rawLine.prefix { $0 == " " || $0 == "\t" }
            .reduce(0) { total, character in total + (character == "\t" ? 2 : 1) }
        return spaces / 2
    }

    nonisolated private static func taskStateAndContent(
        from text: String
    ) -> (state: AssistantMarkdownTaskState?, content: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[ ] ") {
            return (.unchecked, String(trimmed.dropFirst(4)))
        }
        if trimmed.lowercased().hasPrefix("[x] ") {
            return (.checked, String(trimmed.dropFirst(4)))
        }
        return (nil, text)
    }
}
