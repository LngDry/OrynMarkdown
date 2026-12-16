import Foundation

enum AssistantMarkdownASTParser {
    nonisolated static func parse(_ content: String) -> AssistantMarkdownDocument {
        let content = AssistantMarkdownPipeline.normalizeForParsing(content)
        return parseNormalized(content)
    }

    nonisolated static func parseNormalized(_ content: String) -> AssistantMarkdownDocument {
        var buffer = AssistantMarkdownASTParseBuffer()
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var codeLanguage: String?

        for rawLine in content.components(separatedBy: .newlines) {
            let wasInCodeBlock = fence.isInsideCodeFence
            if fence.isFence(rawLine.trimmingCharacters(in: .whitespaces)) {
                if wasInCodeBlock {
                    buffer.finishCodeBlock(language: codeLanguage)
                    codeLanguage = nil
                } else {
                    buffer.beginCodeBlock()
                    codeLanguage = AssistantMarkdownCodeFenceScanner
                        .language(from: rawLine.trimmingCharacters(in: .whitespaces))
                }
                continue
            }

            if fence.isInsideCodeFence {
                buffer.appendCodeLine(
                    rawLine.replacingOccurrences(
                        of: AssistantMarkdownTransportNormalizer.hardLineBreakMarker,
                        with: "\n"
                    )
                )
                continue
            }

            switch AssistantMarkdownLineTokenizer.token(for: rawLine) {
            case .blank:
                buffer.flushTextCollections()
                continue
            case .tableRow(let tableCells, let isDividerRow):
                buffer.appendTableRow(cells: tableCells, isDivider: isDividerRow)
                continue
            case .divider:
                buffer.flushTextCollections()
                buffer.appendBlock(.divider)
                continue
            case .heading(let heading):
                buffer.flushTextCollections()
                buffer.appendBlock(heading)
                continue
            case .orderedListItem(let orderedListItem):
                buffer.appendOrderedListItem(orderedListItem)
                continue
            case .unorderedListItem(let listItem):
                buffer.appendUnorderedListItem(listItem)
                continue
            case .quote(let quoteLine):
                if let paragraphLine = AssistantMarkdownQuoteLineScanner
                    .paragraphLine(from: rawLine) {
                    buffer.appendQuoteParagraphLine(paragraphLine)
                } else {
                    buffer.appendQuoteLine(quoteLine)
                }
                continue
            case .paragraph(let line):
                buffer.appendParagraphLine(line)
            case .codeFence:
                continue
            }
        }

        if fence.isInsideCodeFence {
            buffer.finishCodeBlock(language: codeLanguage)
        }

        return buffer.finishDocument()
    }
}
