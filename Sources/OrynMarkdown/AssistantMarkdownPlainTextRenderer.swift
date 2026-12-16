import Foundation

/// Lightweight, marker-free fallback used only for an unfinished streaming tail.
/// It consumes the same AST as the formatted renderer, rather than maintaining
/// a second set of regex-based Markdown stripping rules.
enum AssistantMarkdownPlainTextRenderer {
    nonisolated static func render(from content: String) -> String {
        render(blocks: AssistantMarkdownPipeline.parseBlocks(from: content))
    }

    nonisolated static func render(blocks: [AssistantMarkdownBlock]) -> String {
        blocks
            .compactMap(render)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    nonisolated private static func render(_ block: AssistantMarkdownBlock) -> String? {
        switch block {
        case .heading(_, let text):
            return text
        case .richHeading(_, let content):
            return AssistantMarkdownInlineParser.renderText(content)
        case .paragraph(let inlines):
            return AssistantMarkdownInlineParser.renderText(inlines)
        case .recoveryText(let text):
            return text
        case .displayMath(let latex):
            return AssistantMarkdownMathRenderer.renderUnicode(from: latex)
        case .unorderedList(let items):
            return items
                .map { AssistantMarkdownInlineParser.renderText($0.content) }
                .joined(separator: "\n")
        case .orderedList(let items):
            return items
                .map { AssistantMarkdownInlineParser.renderText($0.content) }
                .joined(separator: "\n")
        case .quote(let lines):
            return lines
                .map { AssistantMarkdownInlineParser.renderText($0.content) }
                .joined(separator: "\n")
        case .divider:
            return nil
        case .code(_, let content):
            return content
        case .table(let table):
            return table.rows
                .map { row in
                    row.cells
                        .map(AssistantMarkdownInlineParser.renderText)
                        .joined(separator: "  ")
                }
                .joined(separator: "\n")
        }
    }
}
