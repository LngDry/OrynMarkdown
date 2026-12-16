import Foundation

enum AssistantMarkdownQuoteLineScanner {
    nonisolated static func quote(from line: String) -> AssistantMarkdownLineToken? {
        guard line.hasPrefix(">") else {
            return nil
        }
        let markerCount = line.prefix { $0 == ">" }.count
        let rawContent = line.dropFirst(markerCount)
            .trimmingCharacters(in: .whitespaces)
        let content = normalizedQuoteContent(rawContent)
        guard !content.isEmpty else {
            return nil
        }
        return .quote(AssistantMarkdownQuoteLine(
            content: AssistantMarkdownInlineParser.parse(content),
            indentationLevel: markerCount - 1
        ))
    }

    /// A quote line that continues a paragraph, as its unparsed source.
    ///
    /// cmark-gfm makes a whole paragraph one quote line (a soft break becomes
    /// a space, a hard break a newline); this parser made every `>` line its
    /// own. A streamed frame that took this route -- an odd `**` is enough --
    /// showed more lines than the next GFM frame, and the quote model never
    /// drops a line it has shown, so half a line stayed after the answer
    /// settled. Returns nil for a line that starts a block of its own,
    /// which keeps its own line as before.
    nonisolated static func paragraphLine(
        from rawLine: String
    ) -> AssistantMarkdownQuoteParagraphLine? {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix(">") else { return nil }
        let markerCount = line.prefix { $0 == ">" }.count
        let content = line.dropFirst(markerCount)
            .trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty,
              normalizedQuoteContent(content) == content,
              !startsOwnBlock(content) else {
            return nil
        }
        let trailingSpaces = rawLine.reversed().prefix { $0 == " " }.count
        let endsWithHardBreak = trailingSpaces >= 2
            || (content.hasSuffix("\\") && !content.hasSuffix("\\\\"))
        return AssistantMarkdownQuoteParagraphLine(
            source: endsWithHardBreak && trailingSpaces < 2
                ? String(content.dropLast())
                : content,
            indentationLevel: markerCount - 1,
            endsWithHardBreak: endsWithHardBreak
        )
    }

    /// List items, headings, nested quote markers, fences, table rows,
    /// display-math delimiters and thematic or setext rules each start a
    /// block, so none continues the paragraph above it.
    nonisolated private static func startsOwnBlock(_ content: String) -> Bool {
        if content.hasPrefix("#")
            || content.hasPrefix(">")
            || content.hasPrefix("```")
            || content.hasPrefix("~~~")
            || content.hasPrefix("|")
            || content.hasPrefix("$$")
            || content.hasPrefix("\\[")
            || content.hasPrefix("\\]") {
            return true
        }
        if let first = content.first, "-*+".contains(first) {
            let rest = content.dropFirst()
            if rest.isEmpty || rest.first == " " { return true }
        }
        let digits = content.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 9 {
            let rest = content.dropFirst(digits.count)
            if let delimiter = rest.first, delimiter == "." || delimiter == ")" {
                let after = rest.dropFirst()
                if after.isEmpty || after.first == " " { return true }
            }
        }
        let ruleCharacters = Set("-=*_ ")
        return content.allSatisfy { ruleCharacters.contains($0) }
    }

    /// Some compatible providers serialize a quoted formula as
    /// `> > formula >`. The first marker belongs to Markdown; the remaining
    /// pair is transport noise, not mathematical comparison operators. Strip
    /// that pair only when the enclosed content has an explicit math signal so
    /// ordinary quoted prose containing `>` is left untouched.
    nonisolated static func normalizedQuoteContent(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        guard trimmed.first == ">",
              trimmed.last == ">",
              trimmed.count > 2 else {
            return trimmed
        }

        let inner = String(trimmed.dropFirst().dropLast())
            .trimmingCharacters(in: .whitespaces)
        let mathSignals = CharacterSet(charactersIn: "∑∫√λσΣΛ≤≥∈")
        guard !inner.isEmpty,
              inner.contains("\\")
                || inner.contains("$")
                || inner.rangeOfCharacter(from: mathSignals) != nil else {
            return trimmed
        }
        return inner
    }
}

/// One `>` line of a quote paragraph, kept as source until the paragraph
/// ends so it is parsed as a whole, as cmark-gfm parses it.
struct AssistantMarkdownQuoteParagraphLine: Equatable {
    let source: String
    let indentationLevel: Int
    let endsWithHardBreak: Bool

    nonisolated init(
        source: String,
        indentationLevel: Int,
        endsWithHardBreak: Bool
    ) {
        self.source = source
        self.indentationLevel = indentationLevel
        self.endsWithHardBreak = endsWithHardBreak
    }
}
