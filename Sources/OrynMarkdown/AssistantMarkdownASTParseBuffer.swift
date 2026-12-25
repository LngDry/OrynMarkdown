import Foundation

struct AssistantMarkdownASTParseBuffer {
    private var blocks: [AssistantMarkdownBlock] = []
    private var paragraphLines: [String] = []
    private var codeLines: [String] = []
    private var unorderedListItems: [AssistantMarkdownUnorderedItem] = []
    private var orderedListItems: [AssistantMarkdownOrderedItem] = []
    private var quoteLines: [AssistantMarkdownQuoteLine] = []
    private var quoteParagraph: AssistantMarkdownQuoteParagraphLine?
    private var tableCandidateRows: [AssistantMarkdownTableCandidateRow] = []

    nonisolated init() {}

    nonisolated mutating func appendBlock(_ block: AssistantMarkdownBlock) {
        blocks.append(block)
    }

    nonisolated mutating func beginCodeBlock() {
        flushTextCollections()
        codeLines.removeAll()
    }

    nonisolated mutating func appendCodeLine(_ line: String) {
        codeLines.append(line)
    }

    nonisolated mutating func finishCodeBlock(language: String?) {
        blocks.append(.code(language: language, content: codeLines.joined(separator: "\n")))
        codeLines.removeAll()
    }

    nonisolated mutating func appendTableRow(cells: [String], isDivider: Bool) {
        flushParagraph()
        flushUnorderedList()
        flushOrderedList()
        flushQuote()
        tableCandidateRows.append(
            AssistantMarkdownTableCandidateRow(cells: cells, isDivider: isDivider)
        )
    }

    nonisolated mutating func appendOrderedListItem(_ item: AssistantMarkdownOrderedItem) {
        flushTable()
        flushParagraph()
        flushUnorderedList()
        flushQuote()
        orderedListItems.append(item)
    }

    nonisolated mutating func appendUnorderedListItem(_ item: AssistantMarkdownUnorderedItem) {
        flushTable()
        flushParagraph()
        flushOrderedList()
        flushQuote()
        unorderedListItems.append(item)
    }

    nonisolated mutating func appendQuoteLine(_ line: AssistantMarkdownQuoteLine) {
        flushTable()
        flushParagraph()
        flushUnorderedList()
        flushOrderedList()
        flushQuoteParagraph()
        quoteLines.append(line)
    }

    /// Joins the lines of one quote paragraph the way the GFM route does, so
    /// this route shows the same number of quote lines.
    nonisolated mutating func appendQuoteParagraphLine(
        _ line: AssistantMarkdownQuoteParagraphLine
    ) {
        flushTable()
        flushParagraph()
        flushUnorderedList()
        flushOrderedList()
        if let paragraph = quoteParagraph,
           paragraph.indentationLevel == line.indentationLevel {
            quoteParagraph = AssistantMarkdownQuoteParagraphLine(
                source: paragraph.source
                    + AssistantMarkdownTransportNormalizer.hardLineBreakMarker
                    + line.source,
                indentationLevel: line.indentationLevel
            )
            return
        }
        flushQuoteParagraph()
        quoteParagraph = line
    }

    nonisolated mutating func appendParagraphLine(_ line: String) {
        if appendContinuationLineToOpenList(line) {
            return
        }
        flushTable()
        flushUnorderedList()
        flushOrderedList()
        flushQuote()
        paragraphLines.append(line)
    }

    nonisolated mutating func flushTextCollections() {
        flushTable()
        flushParagraph()
        flushUnorderedList()
        flushOrderedList()
        flushQuote()
    }

    nonisolated mutating func finishDocument() -> AssistantMarkdownDocument {
        flushTextCollections()
        return AssistantMarkdownDocument(blocks: blocks)
    }

    nonisolated private mutating func flushParagraph() {
        let paragraph = paragraphLines
            .joined(separator: AssistantMarkdownTransportNormalizer.hardLineBreakMarker)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        paragraphLines.removeAll()
        guard !paragraph.isEmpty else {
            return
        }
        blocks.append(.paragraph(AssistantMarkdownInlineParser.parse(paragraph)))
    }

    nonisolated private mutating func flushUnorderedList() {
        guard !unorderedListItems.isEmpty else {
            return
        }
        let levels = Self.nestingLevels(unorderedListItems.map(\.indentationLevel))
        blocks.append(.unorderedList(zip(unorderedListItems, levels).map { item, level in
            AssistantMarkdownUnorderedItem(
                content: item.content,
                indentationLevel: level,
                taskState: item.taskState
            )
        }))
        unorderedListItems.removeAll()
    }

    nonisolated private mutating func flushOrderedList() {
        guard !orderedListItems.isEmpty else {
            return
        }
        let levels = Self.nestingLevels(orderedListItems.map(\.indentationLevel))
        blocks.append(.orderedList(zip(orderedListItems, levels).map { item, level in
            AssistantMarkdownOrderedItem(
                number: item.number,
                content: item.content,
                indentationLevel: level
            )
        }))
        orderedListItems.removeAll()
    }

    /// The tokenizer reads a level as every two spaces of indentation, so a
    /// child indented four spaces came out two levels deep where GFM, which
    /// nests by structure, puts it one level deep. A block that streamed on
    /// this route locked the deeper level and settled unlike its reopen.
    /// Nest by structure here too: a deeper line is exactly one
    /// level below the line it follows, and a return to an indentation seen
    /// before returns to that level. The first item keeps its own level, so
    /// a list split out under an ordered parent keeps its depth.
    nonisolated static func nestingLevels(_ rawLevels: [Int]) -> [Int] {
        var stack: [(raw: Int, level: Int)] = []
        return rawLevels.map { raw in
            while let last = stack.last, last.raw > raw {
                stack.removeLast()
            }
            let level: Int
            if let last = stack.last {
                level = last.raw == raw ? last.level : last.level + 1
            } else {
                level = raw
            }
            if stack.last?.raw != raw {
                stack.append((raw, level))
            }
            return level
        }
    }

    nonisolated private mutating func flushQuoteParagraph() {
        guard let paragraph = quoteParagraph else { return }
        quoteParagraph = nil
        quoteLines.append(AssistantMarkdownQuoteLine(
            content: AssistantMarkdownInlineParser.parse(paragraph.source),
            indentationLevel: paragraph.indentationLevel
        ))
    }

    nonisolated private mutating func flushQuote() {
        flushQuoteParagraph()
        guard !quoteLines.isEmpty else {
            return
        }
        blocks.append(.quote(quoteLines))
        quoteLines.removeAll()
    }

    nonisolated private mutating func flushTable() {
        guard !tableCandidateRows.isEmpty else {
            return
        }

        let candidates = tableCandidateRows
        tableCandidateRows.removeAll()

        guard let table = validatedTable(from: candidates) else {
            for candidate in candidates {
                blocks.append(
                    .paragraph(
                        AssistantMarkdownInlineParser.parse(candidate.sourceText)
                    )
                )
            }
            return
        }

        blocks.append(.table(table))
    }

    nonisolated private func validatedTable(
        from candidates: [AssistantMarkdownTableCandidateRow]
    ) -> AssistantMarkdownTable? {
        guard candidates.count >= 3,
              !candidates[0].isDivider,
              candidates[1].isDivider,
              candidates.dropFirst(2).allSatisfy({ !$0.isDivider }) else {
            return nil
        }

        let columnCount = candidates[0].cells.count
        guard candidates[1].cells.count == columnCount else {
            return nil
        }

        let headers = candidates[0].cells.map { AssistantMarkdownInlineParser.parse($0) }
        let rows = candidates.dropFirst(2).map { candidate in
            AssistantMarkdownTableRow(
                cells: normalizedDataCells(
                    candidate.cells,
                    columnCount: columnCount
                ).map { AssistantMarkdownInlineParser.parse($0) }
            )
        }
        return AssistantMarkdownTable(
            headers: headers,
            rows: rows,
            columnAlignments: candidates[1].cells
                .map(AssistantMarkdownTableLineScanner.columnAlignment)
        )
    }

    /// Keep the structural signal (header plus divider) strict, but tolerate
    /// an unescaped `|` in a generated data cell. Extra cells belong to the
    /// final column; missing trailing cells remain intentionally blank.
    nonisolated private func normalizedDataCells(
        _ cells: [String],
        columnCount: Int
    ) -> [String] {
        guard cells.count != columnCount else {
            return cells
        }

        if cells.count > columnCount {
            return Array(cells.prefix(columnCount - 1))
                + [cells.dropFirst(columnCount - 1).joined(separator: " | ")]
        }

        return cells + Array(repeating: "", count: columnCount - cells.count)
    }

    nonisolated private mutating func appendContinuationLineToOpenList(_ line: String) -> Bool {
        if !unorderedListItems.isEmpty {
            let item = unorderedListItems.removeLast()
            let current = AssistantMarkdownInlineParser.renderText(item.content)
            guard shouldContinueUnorderedListItem(current) else {
                unorderedListItems.append(item)
                return false
            }
            unorderedListItems.append(AssistantMarkdownUnorderedItem(
                content: AssistantMarkdownInlineParser.parse(
                    current + AssistantMarkdownTransportNormalizer.hardLineBreakMarker + line
                ),
                indentationLevel: item.indentationLevel,
                taskState: item.taskState
            ))
            return true
        }

        if !orderedListItems.isEmpty {
            let item = orderedListItems.removeLast()
            let current = AssistantMarkdownInlineParser.renderText(item.content)
            orderedListItems.append(AssistantMarkdownOrderedItem(
                number: item.number,
                content: AssistantMarkdownInlineParser.parse(
                    current + AssistantMarkdownTransportNormalizer.hardLineBreakMarker + line
                ),
                indentationLevel: item.indentationLevel
            ))
            return true
        }

        return false
    }

    nonisolated private func shouldContinueUnorderedListItem(_ content: String) -> Bool {
        guard let lastCharacter = content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .last else {
            return false
        }

        return !"。！？.!?".contains(lastCharacter)
    }
}

private struct AssistantMarkdownTableCandidateRow {
    let cells: [String]
    let isDivider: Bool

    nonisolated var sourceText: String {
        "| " + cells.joined(separator: " | ") + " |"
    }
}
