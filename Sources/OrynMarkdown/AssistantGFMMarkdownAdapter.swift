import Foundation
import Markdown

struct AssistantGFMMarkdownAdaptation {
    let blocks: [AssistantMarkdownBlock]
    let containsUnsupportedVisibleNodes: Bool
    /// Strong spans this route recognized: cmark's own nodes (including ones
    /// the adapter later unwraps around math or flattens), or the spans the
    /// adapter's inline parser recovers from literal `**` in text runs,
    /// whichever is larger. The fallback compares it with the `**` pairs the
    /// provider wrote to detect a flanking failure neither of them repaired.
    let recognizedStrongCount: Int
}

enum AssistantGFMMarkdownAdapter {
    nonisolated static func parse(_ source: String) -> [AssistantMarkdownBlock] {
        adapt(source).blocks
    }

    nonisolated static func adapt(_ source: String) -> AssistantGFMMarkdownAdaptation {
        let shielded = AssistantMarkdownAddressShield.apply(source)
        return AssistantMarkdownAddressShield.$isInUse.withValue(shielded != source) {
            adaptShielded(shielded)
        }
    }

    nonisolated private static func adaptShielded(
        _ source: String
    ) -> AssistantGFMMarkdownAdaptation {
        let shimmed = AssistantCJKStrongFlankingShim.apply(source)
        // `restoringTransportBreaks` removes the sentinels again, and only
        // when this parse inserted them: a real U+1805 in Mongolian text
        // must survive (the shim skips a source that already has one).
        return AssistantCJKStrongFlankingShim.$removesSentinels.withValue(
            shimmed != source
        ) {
            adaptParsed(Markdown.Document(parsing: shimmed))
        }
    }

    nonisolated private static func adaptParsed(
        _ document: Markdown.Document
    ) -> AssistantGFMMarkdownAdaptation {
        var blocks: [AssistantMarkdownBlock] = []
        var containsUnsupportedVisibleNodes = false

        for child in document.children {
            if let list = child as? Markdown.UnorderedList {
                blocks.append(contentsOf: listBlocks(from: list, depth: 0))
            } else if let list = child as? Markdown.OrderedList {
                blocks.append(contentsOf: listBlocks(from: list, depth: 0))
            } else if let paragraph = child as? Markdown.Paragraph {
                blocks.append(contentsOf: paragraphBlocks(from: paragraph))
            } else if let quote = child as? Markdown.BlockQuote {
                blocks.append(contentsOf: quoteBlocks(from: quote))
            } else if let block = block(from: child) {
                blocks.append(block)
            } else if !visibleText(from: child).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                containsUnsupportedVisibleNodes = true
            }
        }

        return .init(
            blocks: blocks,
            containsUnsupportedVisibleNodes: containsUnsupportedVisibleNodes,
            recognizedStrongCount: max(
                strongNodeCount(in: document),
                blocks.reduce(0) { $0 + strongSpanCount(in: $1) }
            )
        )
    }

    nonisolated private static func strongNodeCount(in markup: Markdown.Markup) -> Int {
        markup.children.reduce(markup is Markdown.Strong ? 1 : 0) { count, child in
            count + strongNodeCount(in: child)
        }
    }

    nonisolated private static func strongSpanCount(in block: AssistantMarkdownBlock) -> Int {
        switch block {
        case .richHeading(_, let content), .paragraph(let content):
            return strongSpanCount(in: content)
        case .unorderedList(let items):
            return items.reduce(0) { $0 + strongSpanCount(in: $1.content) }
        case .orderedList(let items):
            return items.reduce(0) { $0 + strongSpanCount(in: $1.content) }
        case .quote(let lines):
            return lines.reduce(0) { $0 + strongSpanCount(in: $1.content) }
        case .table(let table):
            let cells = table.headers + table.rows.flatMap(\.cells)
            return cells.reduce(0) { $0 + strongSpanCount(in: $1) }
        case .heading, .recoveryText, .displayMath, .divider, .code:
            return 0
        }
    }

    nonisolated private static func strongSpanCount(
        in inlines: [AssistantMarkdownInline]
    ) -> Int {
        inlines.reduce(0) { count, inline in
            switch inline {
            case .strong:
                return count + 1
            case .strongChildren(let children):
                return count + 1 + strongSpanCount(in: children)
            case .emphasisChildren(let children),
                 .strikethroughChildren(let children),
                 .linkChildren(let children, _):
                return count + strongSpanCount(in: children)
            case .text, .emphasis, .strikethrough, .inlineCode, .link,
                 .inlineMath, .displayMath:
                return count
            }
        }
    }

    nonisolated private static func codeBlock(from code: Markdown.CodeBlock) -> AssistantMarkdownBlock {
        .code(
            language: normalizedLanguage(code.language),
            content: restoringTransportBreaks(in: code.code)
                .trimmingCharacters(in: .newlines)
        )
    }

    nonisolated private static func block(from markup: Markdown.Markup) -> AssistantMarkdownBlock? {
        switch markup {
        case let heading as Markdown.Heading:
            let content = inlines(from: heading)
            if content.count == 1,
               case .text(let text) = content[0] {
                return .heading(level: min(heading.level, 3), text: text)
            }
            return .richHeading(level: min(heading.level, 3), content: content)
        case let code as Markdown.CodeBlock:
            return codeBlock(from: code)
        case is Markdown.ThematicBreak:
            return .divider
        case let table as Markdown.Table:
            return .table(makeTable(from: table))
        default:
            return nil
        }
    }

    /// Display math is a block-level presentation even when a provider puts it
    /// next to prose in the same Markdown paragraph. Splitting here keeps the
    /// formula centered without flattening or losing the surrounding inline
    /// emphasis, links, or code spans.
    nonisolated private static func paragraphBlocks(
        from paragraph: Markdown.Paragraph
    ) -> [AssistantMarkdownBlock] {
        var blocks: [AssistantMarkdownBlock] = []
        var pendingInlineContent: [AssistantMarkdownInline] = []

        func flushInlineContent() {
            guard !pendingInlineContent.isEmpty else { return }
            blocks.append(.paragraph(pendingInlineContent))
            pendingInlineContent.removeAll(keepingCapacity: true)
        }

        for segment in inlines(from: paragraph) {
            if case .displayMath(let latex) = segment {
                flushInlineContent()
                blocks.append(.displayMath(latex))
            } else {
                pendingInlineContent.append(segment)
            }
        }

        flushInlineContent()
        return blocks
    }

    nonisolated private static func inlines(from markup: Markdown.Markup) -> [AssistantMarkdownInline] {
        markup.children.flatMap(inline(from:))
    }

    nonisolated private static func inline(from markup: Markdown.Markup) -> [AssistantMarkdownInline] {
        switch markup {
        case let text as Markdown.Text:
            // swift-markdown deliberately leaves bare URLs as text. Reuse the
            // app's URL tokenizer for text runs so GFM links and bare HTTPS
            // links have the same interaction behavior.
            return AssistantMarkdownInlineParser.parse(
                restoringTransportBreaks(in: text.string),
                resolvesMarkdownSyntax: false
            )
        case let strong as Markdown.Strong:
            let children = inlines(from: strong)
            if children.allSatisfy({ child in
                switch child {
                case .inlineMath, .displayMath:
                    return true
                case .text(let text):
                    return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case .strong, .emphasis, .strikethrough, .inlineCode, .link,
                     .strongChildren, .emphasisChildren, .strikethroughChildren,
                     .linkChildren:
                    return false
                }
            }) {
                // The transport normalizer may already have inserted protected
                // math delimiters inside a provider-authored `**...**` span.
                // Do not pass that math back through a bold container: its
                // font metrics and weight belong exclusively to SwiftMath.
                return children
            }
            if children.count == 1,
               case .text(let text) = children[0] {
                return [.strong(text)]
            }
            return [.strongChildren(children)]
        case let emphasis as Markdown.Emphasis:
            let text = visibleText(from: emphasis)
            // A delimiter-free provider formula such as
            // `\bar{x}_j = \frac{1}{n}\sum_{i=1}^{n} X_{ij}` can make
            // CommonMark pair the script underscores as `_..._`. Flattening
            // that accidental node to ordinary emphasis bypasses the math
            // renderer and exposes `\frac` / `\sum` verbatim. Recover only
            // nodes that independently contain a complete allow-listed TeX
            // command. Genuine Markdown emphasis and every ordinary text node
            // retain their existing AST, metrics, and streaming layout.
            if AssistantMarkdownInlineParser.containsRecognizedBareMathCommand(in: text) {
                // Re-tokenize instead of promoting the entire accidental
                // emphasis node to math. This keeps any adjacent Chinese
                // explanation in the ordinary body font and limits metric
                // changes to the recognized TeX command itself.
                return AssistantMarkdownInlineParser.parse(text)
            }
            let children = inlines(from: emphasis)
            if children.count == 1,
               case .text(let plain) = children[0] {
                return [.emphasis(plain)]
            }
            return [.emphasisChildren(children)]
        case let strikethrough as Markdown.Strikethrough:
            let children = inlines(from: strikethrough)
            if children.count == 1,
               case .text(let text) = children[0] {
                return [.strikethrough(text)]
            }
            return [.strikethroughChildren(children)]
        case let inlineCode as Markdown.InlineCode:
            return [.inlineCode(AssistantMarkdownInlineParser.restoringLineBreaks(
                in: AssistantMarkdownAddressShield.restore(inlineCode.code),
                with: " "
            ))]
        case let link as Markdown.Link:
            let children = inlines(from: link)
            let text = AssistantMarkdownInlineParser.renderText(children)
            guard let destination = link.destination.map(AssistantMarkdownAddressShield.restore),
                  let scheme = URL(string: destination)?.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return [.text(text)]
            }
            if children.count == 1,
               case .text(let plain) = children[0] {
                return [.link(text: plain, url: destination)]
            }
            return [.linkChildren(children, url: destination)]
        case is Markdown.SoftBreak, is Markdown.LineBreak:
            // CommonMark lets a renderer draw a soft break as a space or as a
            // line break. Models do not wrap their prose: a single newline is
            // a line they want, most often the text under a bold title.
            return [.text("\n")]
        default:
            return markup.children.flatMap(inline(from:))
        }
    }

    nonisolated private static func visibleText(from markup: Markdown.Markup) -> String {
        switch markup {
        case let text as Markdown.Text:
            return restoringTransportBreaks(in: text.string)
        case let inlineCode as Markdown.InlineCode:
            return AssistantMarkdownAddressShield.restore(inlineCode.code)
        case is Markdown.SoftBreak, is Markdown.LineBreak:
            return "\n"
        default:
            return markup.children.map(visibleText(from:)).joined()
        }
    }

    nonisolated private static func unorderedItems(
        from list: Markdown.UnorderedList,
        depth: Int
    ) -> [AssistantMarkdownUnorderedItem] {
        list.listItems.flatMap { item in
            var items: [AssistantMarkdownUnorderedItem] = []
            let paragraph = item.children.compactMap { $0 as? Markdown.Paragraph }.first
            let content = paragraph.map(inlines(from:)) ?? [.text(visibleText(from: item))]
            items.append(
                .init(
                    content: content,
                    indentationLevel: depth,
                    taskState: taskState(from: item.checkbox)
                )
            )

            for child in item.children {
                if let nestedList = child as? Markdown.UnorderedList {
                    items.append(contentsOf: unorderedItems(from: nestedList, depth: depth + 1))
                }
            }

            return items
        }
    }

    /// The local render AST stores homogeneous lists. Swift Markdown, however,
    /// allows an unordered list inside an ordered item (and vice versa). The
    /// previous adapter returned only the parent list and silently discarded
    /// that mixed child. Split only mixed hierarchies into adjacent blocks and
    /// retain their depth so every visible child survives with its indentation.
    nonisolated private static func listBlocks(
        from list: Markdown.UnorderedList,
        depth: Int
    ) -> [AssistantMarkdownBlock] {
        guard containsOrderedDescendant(in: list) else {
            return [.unorderedList(unorderedItems(from: list, depth: depth))]
        }

        var blocks: [AssistantMarkdownBlock] = []
        for item in list.listItems {
            let paragraph = item.children.compactMap { $0 as? Markdown.Paragraph }.first
            let content = paragraph.map(inlines(from:)) ?? [.text(visibleText(from: item))]
            blocks.append(.unorderedList([
                .init(
                    content: content,
                    indentationLevel: depth,
                    taskState: taskState(from: item.checkbox)
                )
            ]))

            for child in item.children {
                if let nested = child as? Markdown.UnorderedList {
                    blocks.append(contentsOf: listBlocks(from: nested, depth: depth + 1))
                } else if let nested = child as? Markdown.OrderedList {
                    blocks.append(contentsOf: listBlocks(from: nested, depth: depth + 1))
                }
            }
        }
        return blocks
    }

    nonisolated private static func containsOrderedDescendant(
        in list: Markdown.UnorderedList
    ) -> Bool {
        list.listItems.contains { item in
            item.children.contains { child in
                if child is Markdown.OrderedList { return true }
                if let nested = child as? Markdown.UnorderedList {
                    return containsOrderedDescendant(in: nested)
                }
                return false
            }
        }
    }

    nonisolated private static func makeTable(from table: Markdown.Table) -> AssistantMarkdownTable {
        let headers = table.head.children.compactMap { cell -> [AssistantMarkdownInline]? in
            guard let cell = cell as? Markdown.Table.Cell else { return nil }
            return inlines(from: cell)
        }

        let rows = table.body.children.compactMap { markup -> AssistantMarkdownTableRow? in
            guard let row = markup as? Markdown.Table.Row else { return nil }
            let cells = row.children.compactMap { cell -> [AssistantMarkdownInline]? in
                guard let cell = cell as? Markdown.Table.Cell else { return nil }
                return inlines(from: cell)
            }
            return .init(cells: cells)
        }

        return .init(
            headers: headers,
            rows: rows,
            columnAlignments: table.columnAlignments.map { alignment in
                switch alignment {
                case .left: .left
                case .center: .center
                case .right: .right
                case nil: nil
                }
            }
        )
    }

    nonisolated private static func orderedItems(
        from list: Markdown.OrderedList,
        depth: Int
    ) -> [AssistantMarkdownOrderedItem] {
        list.listItems.enumerated().flatMap { offset, item in
            let paragraph = item.children.compactMap { $0 as? Markdown.Paragraph }.first
            let content = paragraph.map(inlines(from:)) ?? [.text(visibleText(from: item))]
            var items = [AssistantMarkdownOrderedItem(
                number: Int(list.startIndex) + offset,
                content: content,
                indentationLevel: depth
            )]

            for child in item.children {
                if let nestedList = child as? Markdown.OrderedList {
                    items.append(contentsOf: orderedItems(from: nestedList, depth: depth + 1))
                }
            }
            return items
        }
    }

    nonisolated private static func listBlocks(
        from list: Markdown.OrderedList,
        depth: Int
    ) -> [AssistantMarkdownBlock] {
        guard containsUnorderedDescendant(in: list) else {
            return [.orderedList(orderedItems(from: list, depth: depth))]
        }

        var blocks: [AssistantMarkdownBlock] = []
        for (offset, item) in list.listItems.enumerated() {
            let paragraph = item.children.compactMap { $0 as? Markdown.Paragraph }.first
            let content = paragraph.map(inlines(from:)) ?? [.text(visibleText(from: item))]
            blocks.append(.orderedList([
                .init(
                    number: Int(list.startIndex) + offset,
                    content: content,
                    indentationLevel: depth
                )
            ]))

            for child in item.children {
                if let nested = child as? Markdown.OrderedList {
                    blocks.append(contentsOf: listBlocks(from: nested, depth: depth + 1))
                } else if let nested = child as? Markdown.UnorderedList {
                    blocks.append(contentsOf: listBlocks(from: nested, depth: depth + 1))
                }
            }
        }
        return blocks
    }

    nonisolated private static func containsUnorderedDescendant(
        in list: Markdown.OrderedList
    ) -> Bool {
        list.listItems.contains { item in
            item.children.contains { child in
                if child is Markdown.UnorderedList { return true }
                if let nested = child as? Markdown.OrderedList {
                    return containsUnorderedDescendant(in: nested)
                }
                return false
            }
        }
    }

    /// What a quote holds, in order. The quote model is lines of inline
    /// content, so fenced code inside a quote cannot be one of its lines; it
    /// becomes a code block between the quote's parts. It used to be read as
    /// visible text, which a code block has none of, so the code vanished
    /// (2026-10-17).
    private enum QuoteSegment {
        case line(AssistantMarkdownQuoteLine)
        case code(AssistantMarkdownBlock)
    }

    nonisolated private static func quoteBlocks(
        from quote: Markdown.BlockQuote
    ) -> [AssistantMarkdownBlock] {
        var blocks: [AssistantMarkdownBlock] = []
        var lines: [AssistantMarkdownQuoteLine] = []
        for segment in quoteSegments(from: quote, depth: 0) {
            switch segment {
            case .line(let line):
                lines.append(line)
            case .code(let block):
                if !lines.isEmpty { blocks.append(.quote(lines)) }
                lines.removeAll()
                blocks.append(block)
            }
        }
        if !lines.isEmpty || blocks.isEmpty { blocks.append(.quote(lines)) }
        return blocks
    }

    nonisolated private static func quoteSegments(
        from quote: Markdown.BlockQuote,
        depth: Int
    ) -> [QuoteSegment] {
        quote.children.flatMap { child -> [QuoteSegment] in
            if let paragraph = child as? Markdown.Paragraph {
                return [.line(AssistantMarkdownQuoteLine(
                    content: withoutQuoteMarkersInDisplayMath(
                        inlines(from: paragraph)
                    ),
                    indentationLevel: depth
                ))]
            }
            if let nestedQuote = child as? Markdown.BlockQuote {
                return quoteSegments(from: nestedQuote, depth: depth + 1)
            }
            if let list = child as? Markdown.UnorderedList {
                return quoteSegments(
                    fromListItems: Array(list.listItems),
                    firstNumber: nil,
                    depth: depth,
                    nesting: 0
                )
            }
            if let list = child as? Markdown.OrderedList {
                return quoteSegments(
                    fromListItems: Array(list.listItems),
                    firstNumber: Int(list.startIndex),
                    depth: depth,
                    nesting: 0
                )
            }
            if let code = child as? Markdown.CodeBlock {
                return [.code(codeBlock(from: code))]
            }
            let text = visibleText(from: child).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [.line(AssistantMarkdownQuoteLine(
                content: [.text(text)],
                indentationLevel: depth
            ))]
        }
    }

    /// A list inside a quote. The quote model holds lines of inline content,
    /// so each item becomes its own line behind its marker, and a nested
    /// list indents one step further. Every item used to be flattened into
    /// one run of plain text with nothing between them: bullets, line breaks,
    /// bold and inline code all lost. An item's later
    /// paragraphs follow on their own lines under its text, and its code
    /// becomes a code block; both used to be dropped (2026-10-17).
    nonisolated private static func quoteSegments(
        fromListItems items: [Markdown.ListItem],
        firstNumber: Int?,
        depth: Int,
        nesting: Int
    ) -> [QuoteSegment] {
        items.enumerated().flatMap { offset, item -> [QuoteSegment] in
            let indent = String(repeating: "    ", count: nesting)
            let marker = firstNumber.map { "\($0 + offset). " } ?? "• "
            let paragraph = item.children.compactMap { $0 as? Markdown.Paragraph }.first
            let content = paragraph.map(inlines(from:)) ?? [.text(visibleText(from: item))]
            var segments: [QuoteSegment] = [.line(AssistantMarkdownQuoteLine(
                content: [.text(indent + marker)]
                    + withoutQuoteMarkersInDisplayMath(content),
                indentationLevel: depth
            ))]
            var passedFirstParagraph = false
            for child in item.children {
                if let nested = child as? Markdown.UnorderedList {
                    segments += quoteSegments(
                        fromListItems: Array(nested.listItems),
                        firstNumber: nil,
                        depth: depth,
                        nesting: nesting + 1
                    )
                } else if let nested = child as? Markdown.OrderedList {
                    segments += quoteSegments(
                        fromListItems: Array(nested.listItems),
                        firstNumber: Int(nested.startIndex),
                        depth: depth,
                        nesting: nesting + 1
                    )
                } else if let later = child as? Markdown.Paragraph {
                    // The first paragraph is the item's own line above.
                    guard passedFirstParagraph else {
                        passedFirstParagraph = true
                        continue
                    }
                    segments.append(.line(AssistantMarkdownQuoteLine(
                        content: [.text(indent + String(repeating: " ", count: marker.count))]
                            + withoutQuoteMarkersInDisplayMath(inlines(from: later)),
                        indentationLevel: depth
                    )))
                } else if let code = child as? Markdown.CodeBlock {
                    segments.append(.code(codeBlock(from: code)))
                }
            }
            return segments
        }
    }

    /// `> \[` … `> \]` is one formula, but its source keeps the `>` that
    /// continues the quote on every line, and those were drawn as part of
    /// the formula.
    nonisolated private static func withoutQuoteMarkersInDisplayMath(
        _ inlines: [AssistantMarkdownInline]
    ) -> [AssistantMarkdownInline] {
        inlines.map { inline in
            guard case .displayMath(let latex) = inline else { return inline }
            let lines = latex.components(separatedBy: "\n").map { line in
                line.replacingOccurrences(
                    of: #"^[ \t]*(?:>[ \t]?)+"#,
                    with: "",
                    options: .regularExpression
                )
            }
            return .displayMath(
                lines.joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ">"))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    nonisolated private static func taskState(
        from checkbox: Markdown.Checkbox?
    ) -> AssistantMarkdownTaskState? {
        switch checkbox {
        case .checked:
            return .checked
        case .unchecked:
            return .unchecked
        case nil:
            return nil
        }
    }

    nonisolated private static func restoringTransportBreaks(in text: String) -> String {
        AssistantCJKStrongFlankingShim.removingInsertedSentinels(
            from: AssistantMarkdownAddressShield.restore(text)
        ).replacingOccurrences(
            of: AssistantMarkdownTransportNormalizer.hardLineBreakMarker,
            with: "\n"
        )
    }

    nonisolated private static func normalizedLanguage(_ language: String?) -> String? {
        guard let language = language.map(AssistantMarkdownAddressShield.restore) else { return nil }
        let identifier = language
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? language
        switch identifier.lowercased() {
        case "py", "python3":
            return "python"
        default:
            return identifier
        }
    }
}
