import Foundation

/// An answer as text without markup, for a copy that is read as it is: in a
/// message, a note, a form. For a copy that keeps the markup, use the
/// Markdown source itself.
public nonisolated enum AssistantMarkdownPlainText {
    /// The text of a complete Markdown document, its marks removed.
    ///
    /// - Blocks are separated by a blank line.
    /// - List items keep their bullet, number or checkbox, and their depth.
    /// - A table is one line per row, its cells separated by tabs.
    /// - A web link is its text followed by its address in parentheses; an
    ///   address written out as its own text is not repeated. Any other link
    ///   is only its text, as in the view.
    /// - A formula one line can say exactly is written in Unicode (`x²`,
    ///   `90°`, `(a+b)/c`), any other as its LaTeX in `$…$` or `$$…$$`.
    /// - Quotation marks and dashes are the typographic ones the view draws;
    ///   those in a web address stay as written.
    ///
    /// Parses `markdown` on the calling thread.
    public static func string(from markdown: String) -> String {
        var result = ""
        var followsList = false
        for (block, listDepth) in drawnBlocks(of: markdown) {
            let text = text(of: block, listDepth: listDepth)
            guard !text.isEmpty else { continue }
            let isList = block.isList
            if !result.isEmpty {
                // One list with mixed markers is parsed as several lists.
                result += followsList && isList ? "\n" : "\n\n"
            }
            result += text
            followsList = isList
        }
        return result
    }

    /// The blocks a finished answer is drawn from. The whole text parsed at
    /// once is not the same: a list nested after a blank line is a block of
    /// its own, and only the ledger knows how deep it sits.
    private static func drawnBlocks(
        of markdown: String
    ) -> [(block: AssistantMarkdownBlock, listDepth: Int)] {
        let items = AssistantCompletedMarkdownPreRenderPlanCache.shared.plan(for: markdown)?.items
            ?? AssistantStreamingMarkdownRenderLedger().renderItems(for: markdown, isFinal: true)
        return items.flatMap { item in
            AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
                from: item.markdown,
                parseEngine: item.parseEngine
            )
            .map { ($0, item.listDepth) }
        }
    }

    private static func text(of block: AssistantMarkdownBlock, listDepth: Int) -> String {
        switch block {
        case .heading(_, let text), .recoveryText(let text):
            return text
        case .richHeading(_, let content), .paragraph(let content):
            return text(of: content)
        case .displayMath(let latex):
            return AssistantMarkdownFormulaText.readable(latex, isDisplay: true)
        case .unorderedList(let items):
            return items.map { item in
                let marker = switch item.taskState {
                case .checked: "☑"
                case .unchecked: "☐"
                case nil: "•"
                }
                return listItem(marker, item.content, depth: item.indentationLevel + listDepth)
            }
            .joined(separator: "\n")
        case .orderedList(let items):
            return items
                .map {
                    listItem("\($0.number).", $0.content, depth: $0.indentationLevel + listDepth)
                }
                .joined(separator: "\n")
        case .quote(let lines):
            // Only a quote inside the quote is marked, by its indentation.
            return lines
                .map { line in
                    let indentation = String(repeating: "    ", count: max(0, line.indentationLevel))
                    return indentation + text(of: line.content)
                        .replacingOccurrences(of: "\n", with: "\n" + indentation)
                }
                .joined(separator: "\n")
        case .divider:
            return ""
        case .code(_, let content):
            return content
        case .table(let table):
            return table.copiedRows
                .map { row in
                    row.map(singleLine).joined(separator: "\t")
                }
                .joined(separator: "\n")
        }
    }

    /// A line broken inside the item starts under the item's text.
    private static func listItem(
        _ marker: String,
        _ content: [AssistantMarkdownInline],
        depth: Int
    ) -> String {
        let indentation = String(repeating: "    ", count: max(0, depth))
        let hanging = "\n" + indentation + String(repeating: " ", count: marker.count + 1)
        return indentation + marker + " "
            + text(of: content).replacingOccurrences(of: "\n", with: hanging)
    }

    /// A tab or a line break inside a cell would read as the next cell or
    /// the next row.
    private static func singleLine(_ cell: String) -> String {
        cell.components(separatedBy: CharacterSet(charactersIn: "\t\r\n"))
            .joined(separator: " ")
    }

    static func text(of inlines: [AssistantMarkdownInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text), .strong(let text), .emphasis(let text),
                 .strikethrough(let text), .inlineCode(let text):
                return text
            case .strongChildren(let children), .emphasisChildren(let children),
                 .strikethroughChildren(let children):
                return text(of: children)
            case .link(let text, let url):
                return link(text, url)
            case .linkChildren(let children, let url):
                return link(text(of: children), url)
            case .inlineMath(let latex):
                return AssistantMarkdownFormulaText.readable(latex, isDisplay: false)
            case .displayMath(let latex):
                return AssistantMarkdownFormulaText.readable(latex, isDisplay: true)
            }
        }
        .joined()
    }

    private static func link(_ text: String, _ url: String) -> String {
        if text.allSatisfy(\.isWhitespace) { return url }
        return address(text) == address(url) ? text : "\(text) (\(url))"
    }

    /// `https://www.example.com/` and `example.com` are one address, and so
    /// are its letters and their percent codes.
    private static func address(_ text: String) -> String {
        var address = text.trimmingCharacters(in: .whitespaces)
        address = address.removingPercentEncoding ?? address
        for prefix in ["https://", "http://", "www."] where address.lowercased().hasPrefix(prefix) {
            address.removeFirst(prefix.count)
        }
        while address.last == "/" { address.removeLast() }
        return address
    }
}

private extension AssistantMarkdownBlock {
    nonisolated var isList: Bool {
        switch self {
        case .unorderedList, .orderedList: true
        default: false
        }
    }
}

extension AssistantMarkdownTable {
    /// The header and the rows as text, every row as wide as the table. A
    /// header with nothing in it is left out.
    nonisolated var copiedRows: [[String]] {
        let columnCount = max(headers.count, rows.map(\.cells.count).max() ?? 0)
        func filled(_ cells: [[AssistantMarkdownInline]]) -> [String] {
            let texts = cells.map(AssistantMarkdownPlainText.text(of:))
            return texts + Array(repeating: "", count: columnCount - texts.count)
        }
        let header = filled(headers)
        return (header.allSatisfy(\.isEmpty) ? [] : [header])
            + rows.map { filled($0.cells) }
    }

    /// The table as comma-separated values (RFC 4180, with `\n` between the
    /// rows): a value holding a comma, a quotation mark or a line break is
    /// quoted.
    nonisolated var csv: String {
        copiedRows
            .map { row in
                row.map { value in
                    guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else {
                        return value
                    }
                    return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                .joined(separator: ",")
            }
            .joined(separator: "\n")
    }
}
