import Foundation

enum AssistantMarkdownInlineParser {
    /// `resolvesMarkdownSyntax: false` is for a text run cmark-gfm has
    /// already parsed: its backticks, link brackets, `*`, `_` and `~` are
    /// literal by cmark's rules and are not paired again. This parser's
    /// rules are looser -- any two `_` made emphasis -- so a second pass
    /// turned `unique_ptr、shared_ptr` into `unique` *ptr、shared* `ptr`
    /// (2026-10-09 library scan). Formulas and bare links are still found.
    nonisolated static func parse(
        _ source: String,
        resolvesMarkdownSyntax: Bool = true
    ) -> [AssistantMarkdownInline] {
        // A line break that came through the transport as a marker ends what
        // any line break ends: a bare link, or a `$` that is a price.
        let text = restoringLineBreaks(in: source)
        var segments: [AssistantMarkdownInline] = []
        var plain = ""
        var index = text.startIndex
        let containsRecognizedBareMath = containsRecognizedBareMathCommand(in: text)

        func flushPlain() {
            appendPlain(plain, to: &segments)
            plain.removeAll()
        }

        while index < text.endIndex {
            // \( LaTeX \) – protected inline math markers
            if text[index] == AssistantMarkdownTransportNormalizer.mathOpenMarker {
                let contentStart = text.index(after: index)
                if let mathEnd = text[contentStart...].firstIndex(
                    of: AssistantMarkdownTransportNormalizer.mathCloseMarker
                ) {
                    flushPlain()
                    let mathContent = String(text[contentStart..<mathEnd])
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathSubscriptMarker),
                            with: "_"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathEmphasisMarker),
                            with: "*"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathEscapedSymbolMarker),
                            with: "\\"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathOpenBracketMarker),
                            with: "["
                        )
                        .trimmingCharacters(in: .whitespaces)
                    if !mathContent.isEmpty {
                        segments.append(.inlineMath(mathContent))
                    }
                    index = text.index(after: mathEnd)
                    continue
                }
                plain.append(text[index])
                index = contentStart
                continue
            }

            // \[ LaTeX \] – protected display math markers
            if text[index] == AssistantMarkdownTransportNormalizer.displayMathOpenMarker {
                let contentStart = text.index(after: index)
                if let mathEnd = text[contentStart...].firstIndex(
                    of: AssistantMarkdownTransportNormalizer.displayMathCloseMarker
                ) {
                    flushPlain()
                    let mathContent = String(text[contentStart..<mathEnd])
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathRowBreakMarker),
                            with: "\\\\"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathSubscriptMarker),
                            with: "_"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathEmphasisMarker),
                            with: "*"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathEscapedSymbolMarker),
                            with: "\\"
                        )
                        .replacingOccurrences(
                            of: String(AssistantMarkdownTransportNormalizer.mathOpenBracketMarker),
                            with: "["
                        )
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !mathContent.isEmpty {
                        segments.append(.displayMath(mathContent))
                    }
                    index = text.index(after: mathEnd)
                    continue
                }
                plain.append(text[index])
                index = contentStart
                continue
            }

            // $ LaTeX $ – inline math. Complete paired delimiters are enough:
            // short variables such as `$n$` and `$k$` are the most common
            // inline formulas. Unpaired currency (`$100`, `$AAPL`) remains
            // prose because it has no closing delimiter.
            if text[index] == "$" {
                let nextIndex = text.index(after: index)
                let lineEnd = text[nextIndex...].firstIndex(where: { $0.isNewline })
                    ?? text.endIndex
                if nextIndex < text.endIndex,
                   text[nextIndex] != "$",
                   let mathEnd = text[nextIndex..<lineEnd].firstIndex(of: "$"),
                   mathEnd > nextIndex,
                   !AssistantMarkdownTransportNormalizer
                    .isTightSingleDollarInlineMathBody(text[nextIndex..<mathEnd]),
                   AssistantMarkdownTransportNormalizer
                    .isEligibleSpacePaddedSingleDollarInlineMathBody(
                        text[nextIndex..<mathEnd]
                    ) {
                    // `$ \int … $`; a rejected padded pair falls through
                    // below and keeps its closer free, as before.
                    flushPlain()
                    segments.append(.inlineMath(
                        String(text[nextIndex..<mathEnd])
                            .trimmingCharacters(in: .whitespaces)
                    ))
                    index = text.index(after: mathEnd)
                    continue
                }
                if nextIndex < text.endIndex,
                   !text[nextIndex].isWhitespace,
                   text[nextIndex] != "$",
                   let mathEnd = text[nextIndex..<lineEnd].firstIndex(of: "$"),
                   mathEnd > nextIndex,
                   !text[text.index(before: mathEnd)].isWhitespace {
                    let mathContent = String(text[nextIndex..<mathEnd])
                        .trimmingCharacters(in: .whitespaces)
                    if AssistantMarkdownTransportNormalizer
                        .isEligibleSingleDollarInlineMathBody(mathContent) {
                        flushPlain()
                        segments.append(.inlineMath(mathContent))
                        index = text.index(after: mathEnd)
                        continue
                    } else {
                        // Preserve the rejected pair literally and skip its
                        // closer. Otherwise that closer can pair with a later
                        // dollar and make final/history rendering disagree
                        // with the append-only streaming decision.
                        plain.append(contentsOf: text[index...mathEnd])
                        index = text.index(after: mathEnd)
                        continue
                    }
                }

                // Some compatible providers begin a math span with `$` but
                // omit its closing delimiter. Repair only a one-letter math
                // variable on a line that already contains an independently
                // recognized TeX command. Prices, stock symbols, and ordinary
                // prose do not satisfy that guard and remain untouched.
                if containsRecognizedBareMath,
                   let orphanVariable = orphanMathVariable(in: text, after: index) {
                    flushPlain()
                    segments.append(.inlineMath(orphanVariable.variable))
                    index = orphanVariable.endIndex
                    continue
                }

                // Likewise, suppress only an unmatched `$` immediately before
                // a strict bare TeX command. This is a delimiter repair inside
                // already-mathematical prose, never a global dollar cleanup.
                if containsRecognizedBareMath,
                   nextIndex < text.endIndex,
                   text[nextIndex] == "\\",
                   parseBareMath(in: text, at: nextIndex) != nil {
                    index = nextIndex
                    continue
                }
                plain.append(text[index])
                index = nextIndex
                continue
            }

            // Models occasionally emit isolated TeX commands without math
            // delimiters inside explanatory prose. Promote only a strict
            // allow-list of complete commands so paths and escaped Markdown
            // remain ordinary text while `\lambda_j`, `\mathbf{u}_j`, and
            // `\mathbbR^{d \times n}` receive the same math typography as a
            // properly delimited formula.
            if let bareMath = parseBareMath(in: text, at: index) {
                flushPlain()
                segments.append(.inlineMath(bareMath.latex))
                index = bareMath.endIndex
                continue
            }

            if !resolvesMarkdownSyntax {
                if let link = parseBareLink(in: text, at: index) {
                    flushPlain()
                    segments.append(.link(text: link.text, url: link.url))
                    appendPlain(link.trailingText, to: &segments)
                    index = link.endIndex
                } else {
                    plain.append(text[index])
                    index = text.index(after: index)
                }
                continue
            }

            if text[index] == "`" {
                let contentStart = text.index(after: index)
                if let codeEnd = text[contentStart...].firstIndex(of: "`") {
                    flushPlain()
                    // Inside a code span a line break is a space, as in GFM.
                    let codeText = String(text[contentStart..<codeEnd])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: "\n", with: " ")
                    if !codeText.isEmpty {
                        segments.append(.inlineCode(codeText))
                    }
                    index = text.index(after: codeEnd)
                } else {
                    plain.append(text[index])
                    index = contentStart
                }
                continue
            }

            if isIncompleteMarkdownLink(in: text, at: index) {
                plain.append(contentsOf: text[index...])
                index = text.endIndex
                continue
            }

            if let link = parseMarkdownLink(in: text, at: index) {
                flushPlain()
                segments.append(.link(text: link.text, url: link.url))
                index = link.endIndex
                continue
            }

            if let link = parseBareLink(in: text, at: index) {
                flushPlain()
                segments.append(.link(text: link.text, url: link.url))
                appendPlain(link.trailingText, to: &segments)
                index = link.endIndex
                continue
            }

            if text[index] == "*" {
                let nextIndex = text.index(after: index)
                if nextIndex < text.endIndex, text[nextIndex] == "*" {
                    let contentStart = text.index(after: nextIndex)
                    if let strongEnd = text[contentStart...].range(of: "**") {
                        flushPlain()
                        let strongText = visibleNestedInlineText(
                            String(text[contentStart..<strongEnd.lowerBound])
                        )
                        if !strongText.isEmpty {
                            segments.append(.strong(strongText))
                        }
                        index = strongEnd.upperBound
                    } else {
                        flushPlain()
                        // An opening marker does not establish a stable style
                        // until its closing marker arrives. Keep the visible
                        // unfinished span plain: the streaming TextKit bridge
                        // preserves those already-painted attributes when the
                        // closing marker later completes the Markdown span.
                        let strongText = cleanBlockText(String(text[contentStart...]))
                        appendPlain(strongText, to: &segments)
                        index = text.endIndex
                    }
                } else {
                    if let emphasisEnd = text[nextIndex...].firstIndex(of: "*") {
                        flushPlain()
                        let emphasisText = visibleNestedInlineText(
                            String(text[nextIndex..<emphasisEnd])
                        )
                        if !emphasisText.isEmpty {
                            segments.append(.emphasis(emphasisText))
                        }
                        index = text.index(after: emphasisEnd)
                    } else {
                        plain.append(text[index])
                        index = nextIndex
                    }
                }
                continue
            }

            if text[index] == "_" {
                let markerEnd = text[index...].firstIndex(where: { $0 != "_" }) ?? text.endIndex
                let markerLength = text.distance(from: index, to: markerEnd)
                // Providers use `____` as a fill-in-the-blank placeholder.
                // It is not emphasis and must survive the compatibility path.
                if markerLength >= 3 {
                    plain.append(contentsOf: text[index..<markerEnd])
                    index = markerEnd
                    continue
                }

                let nextIndex = text.index(after: index)
                if let emphasisEnd = text[nextIndex...].firstIndex(of: "_") {
                    flushPlain()
                    let emphasisText = visibleNestedInlineText(
                        String(text[nextIndex..<emphasisEnd])
                    )
                    if !emphasisText.isEmpty {
                        segments.append(.emphasis(emphasisText))
                    } else {
                        plain.append("_")
                    }
                    index = text.index(after: emphasisEnd)
                } else {
                    plain.append(text[index])
                    index = nextIndex
                }
                continue
            }

            if text[index] == "~" {
                let nextIndex = text.index(after: index)
                if nextIndex < text.endIndex,
                   text[nextIndex] == "~" {
                    let contentStart = text.index(after: nextIndex)
                    if let strikethroughEnd = text[contentStart...].range(of: "~~") {
                        flushPlain()
                        let strikethroughText = visibleNestedInlineText(
                            String(text[contentStart..<strikethroughEnd.lowerBound])
                        )
                        if !strikethroughText.isEmpty {
                            segments.append(.strikethrough(strikethroughText))
                        }
                        index = strikethroughEnd.upperBound
                    } else {
                        plain.append(text[index])
                        index = nextIndex
                    }
                    continue
                }
            }

            plain.append(text[index])
            index = text.index(after: index)
        }

        flushPlain()
        return classifyBareCode(in: removeOrphanMathTransportMarkers(from: segments))
    }

    /// `text` with a line break for each transport marker. The marker is one
    /// byte that nothing else contains.
    nonisolated static func restoringLineBreaks(
        in text: String,
        with lineBreak: String = "\n"
    ) -> String {
        guard text.utf8.contains(0x1E) else { return text }
        return text.replacingOccurrences(
            of: AssistantMarkdownTransportNormalizer.hardLineBreakMarker,
            with: lineBreak
        )
    }

    nonisolated static func renderText(_ segments: [AssistantMarkdownInline]) -> String {
        segments.map { segment in
            switch segment {
            case .text(let text), .strong(let text), .emphasis(let text), .strikethrough(let text), .inlineCode(let text):
                return text
            case .link(let text, _):
                return text
            case .strongChildren(let children),
                 .emphasisChildren(let children),
                 .strikethroughChildren(let children),
                 .linkChildren(let children, _):
                return renderText(children)
            case .inlineMath(let latex):
                return latex
            case .displayMath(let latex):
                return latex
            }
        }
        .joined()
    }

    nonisolated private static func removeOrphanMathTransportMarkers(
        from segments: [AssistantMarkdownInline]
    ) -> [AssistantMarkdownInline] {
        segments.compactMap { segment in
            guard case .text(let text) = segment,
                  text.trimmingCharacters(in: .whitespacesAndNewlines) == "\\" else {
                return segment
            }
            let whitespace = text.filter(\.isWhitespace)
            return whitespace.isEmpty ? nil : .text(whitespace)
        }
    }

    nonisolated static func cleanBlockText(_ text: String) -> String {
        cleanInlineText(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The compatibility parser stores emphasis as a leaf string. Flatten
    /// nested inline syntax to visible text before creating that leaf so
    /// backticks or link controls inside bold/emphasized provider output never
    /// leak after a GFM -> legacy fallback.
    nonisolated private static func visibleNestedInlineText(_ text: String) -> String {
        renderText(parse(text))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct BareMathMatch {
        let latex: String
        let endIndex: String.Index
    }

    private struct OrphanMathVariableMatch {
        let variable: String
        let endIndex: String.Index
    }

    /// True only when `text` contains a complete command from the renderer's
    /// strict TeX allow-list. The GFM adapter also uses this signal to recover
    /// provider formulas whose `_..._` script fragments CommonMark mistook for
    /// emphasis. Paths, prose underscores, and unfinished commands stay false.
    nonisolated static func containsRecognizedBareMathCommand(in text: String) -> Bool {
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "\\", parseBareMath(in: text, at: index) != nil {
                return true
            }
            index = text.index(after: index)
        }
        return false
    }

    nonisolated private static func orphanMathVariable(
        in text: String,
        after dollarIndex: String.Index
    ) -> OrphanMathVariableMatch? {
        let variableIndex = text.index(after: dollarIndex)
        guard variableIndex < text.endIndex,
              let scalar = text[variableIndex].unicodeScalars.first,
              text[variableIndex].unicodeScalars.count == 1,
              scalar.isASCII else {
            return nil
        }
        let scalarValue = scalar.value
        guard (scalarValue >= 65 && scalarValue <= 90)
            || (scalarValue >= 97 && scalarValue <= 122) else {
            return nil
        }

        let end = text.index(after: variableIndex)
        if end < text.endIndex {
            let next = text[end]
            guard next.isWhitespace || next.isPunctuation else { return nil }
        }
        return OrphanMathVariableMatch(
            variable: String(text[variableIndex]),
            endIndex: end
        )
    }

    nonisolated private static func parseBareMath(
        in text: String,
        at start: String.Index
    ) -> BareMathMatch? {
        guard text[start] == "\\" else { return nil }
        if start > text.startIndex {
            let previous = text[text.index(before: start)]
            if previous == "\\" || previous == ":" || previous == "/" {
                return nil
            }
        }

        var commandEnd = text.index(after: start)
        while commandEnd < text.endIndex, text[commandEnd].isLetter {
            commandEnd = text.index(after: commandEnd)
        }
        guard commandEnd > text.index(after: start) else { return nil }

        let command = String(text[text.index(after: start)..<commandEnd])
        guard AssistantMarkdownMathRenderer.isRecognizedBareCommand(command) else {
            return nil
        }

        var end = commandEnd
        var normalizedHead: String?
        var normalizedHeadSourceEnd = commandEnd
        if command == "frac" {
            guard let numeratorEnd = balancedGroupEnd(in: text, from: end) else { return nil }
            end = numeratorEnd
            guard let denominatorEnd = balancedGroupEnd(in: text, from: end) else { return nil }
            end = denominatorEnd
        } else if AssistantMarkdownMathRenderer.bareCommandRequiresBracedArgument(command) {
            // `\mathbbR` is a common malformed but unambiguous shorthand for
            // `\mathbb{R}` and already contains its argument in the command.
            if command != "mathbb" && command.hasPrefix("mathbb") {
                // No trailing group required.
            } else {
                if let groupEnd = balancedGroupEnd(in: text, from: end) {
                    end = groupEnd
                } else if let argument = AssistantMarkdownMathRenderer.unbracedBareArgument(
                    in: text,
                    from: end,
                    command: command
                ) {
                    normalizedHead = "\\\(command){\(argument.latex)}"
                    normalizedHeadSourceEnd = argument.endIndex
                    end = argument.endIndex
                } else {
                    return nil
                }
            }
        }

        while end < text.endIndex, text[end] == "_" || text[end] == "^" {
            let operandStart = text.index(after: end)
            guard operandStart < text.endIndex else { return nil }

            if text[operandStart] == "{" {
                guard let operandEnd = balancedGroupEnd(in: text, from: operandStart) else {
                    return nil
                }
                end = operandEnd
            } else if text[operandStart] == "\\" {
                var operandEnd = text.index(after: operandStart)
                while operandEnd < text.endIndex, text[operandEnd].isLetter {
                    operandEnd = text.index(after: operandEnd)
                }
                guard operandEnd > text.index(after: operandStart) else { return nil }
                end = operandEnd
            } else {
                end = text.index(after: operandStart)
            }
        }

        let latex: String
        if let normalizedHead {
            latex = normalizedHead + String(text[normalizedHeadSourceEnd..<end])
        } else {
            latex = String(text[start..<end])
        }
        return BareMathMatch(latex: latex, endIndex: end)
    }

    nonisolated private static func balancedGroupEnd(
        in text: String,
        from start: String.Index
    ) -> String.Index? {
        guard start < text.endIndex, text[start] == "{" else { return nil }
        var index = text.index(after: start)
        var depth = 1

        while index < text.endIndex {
            if text[index] == "\\" {
                let escaped = text.index(after: index)
                if escaped < text.endIndex, text[escaped] == "{" || text[escaped] == "}" {
                    index = text.index(after: escaped)
                    continue
                }
            }
            if text[index] == "{" {
                depth += 1
            } else if text[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return text.index(after: index)
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    nonisolated private static func parseMarkdownLink(
        in text: String,
        at index: String.Index
    ) -> (text: String, url: String, endIndex: String.Index)? {
        guard text[index] == "[" else {
            return nil
        }

        let labelStart = text.index(after: index)
        guard let labelEnd = text[labelStart...].firstIndex(of: "]") else {
            return nil
        }

        let openParenIndex = text.index(after: labelEnd)
        guard openParenIndex < text.endIndex,
              text[openParenIndex] == "(" else {
            return nil
        }

        let urlStart = text.index(after: openParenIndex)
        guard let urlEnd = text[urlStart...].firstIndex(of: ")") else {
            return nil
        }

        let label = cleanBlockText(String(text[labelStart..<labelEnd]))
        let url = String(text[urlStart..<urlEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, isSupportedURL(url) else {
            return nil
        }

        return (label, url, text.index(after: urlEnd))
    }

    nonisolated private static func isIncompleteMarkdownLink(in text: String, at index: String.Index) -> Bool {
        guard text[index] == "[" else {
            return false
        }

        let labelStart = text.index(after: index)
        guard let labelEnd = text[labelStart...].firstIndex(of: "]") else {
            return false
        }

        let openParenIndex = text.index(after: labelEnd)
        guard openParenIndex < text.endIndex,
              text[openParenIndex] == "(" else {
            return false
        }

        let urlStart = text.index(after: openParenIndex)
        return text[urlStart...].firstIndex(of: ")") == nil
    }

    nonisolated private static func parseBareLink(
        in text: String,
        at index: String.Index
    ) -> (text: String, url: String, trailingText: String, endIndex: String.Index)? {
        let remaining = text[index...]
        guard remaining.hasPrefix("https://") || remaining.hasPrefix("http://") else {
            return nil
        }

        var endIndex = index
        var openParentheses = 0
        while endIndex < text.endIndex,
              !text[endIndex].isWhitespace,
              !bareLinkTerminators.contains(text[endIndex]),
              !isProse(in: text, at: endIndex, ofLinkFrom: index) {
            // A closing parenthesis belongs to the link when it closes one
            // the link opened, as in a Wikipedia title.
            if text[endIndex] == "(" { openParentheses += 1 }
            if text[endIndex] == ")" { openParentheses -= 1 }
            if openParentheses < 0 { break }
            endIndex = text.index(after: endIndex)
        }

        var linkText = String(text[index..<endIndex])
        var trailingText = ""
        while let last = linkText.last, ".,;:'".contains(last) {
            trailingText.insert(last, at: trailingText.startIndex)
            linkText.removeLast()
        }

        guard isSupportedURL(linkText) else {
            return nil
        }

        return (linkText, linkText, trailingText, endIndex)
    }

    /// A `...` or `'` after the host, or with Chinese text right behind it,
    /// belongs to the sentence: `https://a.com's page`, `https://a.com/b'后面`.
    /// Inside a path either may be part of the address (`v1...v2`,
    /// `Ohm's_law`).
    nonisolated private static func isProse(
        in text: String,
        at index: String.Index,
        ofLinkFrom start: String.Index
    ) -> Bool {
        let mark: Character = text[index]
        guard mark == "'" || (mark == "." && text[index...].hasPrefix("...")) else { return false }
        if let next = text[index...].first(where: { $0 != mark }), !next.isASCII, next.isLetter {
            return true
        }
        return !text[start..<index].dropFirst("https://".count).contains(where: "/?#".contains)
    }

    /// Full-width punctuation does not appear unescaped in a URL, while
    /// Chinese or Japanese text runs straight on after one without a space,
    /// so a bare link ends at the first of these, or at a formula.
    nonisolated private static let bareLinkTerminators: Set<Character> = [
        AssistantMarkdownTransportNormalizer.mathOpenMarker,
        AssistantMarkdownTransportNormalizer.displayMathOpenMarker,
        "。", "，", "、", "；", "：", "！", "？", "…",
        "（", "）", "【", "】", "「", "」", "『", "』", "《", "》", "〈", "〉",
        "“", "”", "‘", "’",
    ]

    nonisolated private static func isSupportedURL(_ text: String) -> Bool {
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased() else {
            return false
        }
        return scheme == "https" || scheme == "http"
    }

    nonisolated private static func appendPlain(_ text: String, to segments: inout [AssistantMarkdownInline]) {
        let cleaned = cleanInlineText(text)
        guard !cleaned.isEmpty else {
            return
        }

        if case .text(let previous)? = segments.last {
            segments[segments.count - 1] = .text(previous + cleaned)
            return
        }

        segments.append(.text(cleaned))
    }

    /// Explicit backticks remain the primary code signal. This pass covers a
    /// deliberately small set of unambiguous identifiers commonly emitted by
    /// technical models without backticks, while ordinary names and prose
    /// remain body text.
    nonisolated private static func classifyBareCode(
        in segments: [AssistantMarkdownInline]
    ) -> [AssistantMarkdownInline] {
        var result: [AssistantMarkdownInline] = []

        for segment in segments {
            guard case .text(let text) = segment else {
                result.append(segment)
                continue
            }
            appendClassifiedPlainText(text, to: &result)
        }
        return result
    }

    nonisolated private static func appendClassifiedPlainText(
        _ text: String,
        to segments: inout [AssistantMarkdownInline]
    ) {
        var plain = ""
        var index = text.startIndex

        func flushPlain() {
            guard !plain.isEmpty else { return }
            if case .text(let previous)? = segments.last {
                segments[segments.count - 1] = .text(previous + plain)
            } else {
                segments.append(.text(plain))
            }
            plain.removeAll(keepingCapacity: true)
        }

        while index < text.endIndex {
            if let match = standardHeaderMatch(in: text, at: index)
                ?? identifierCodeMatch(in: text, at: index) {
                flushPlain()
                segments.append(.inlineCode(String(text[index..<match])))
                index = match
                continue
            }

            plain.append(text[index])
            index = text.index(after: index)
        }
        flushPlain()
    }

    nonisolated private static func standardHeaderMatch(
        in text: String,
        at index: String.Index
    ) -> String.Index? {
        guard text[index] == "<",
              let closing = text[index...].firstIndex(of: ">") else {
            return nil
        }

        let end = text.index(after: closing)
        let candidate = String(text[index..<end])
        return standardLibraryHeaders.contains(candidate) ? end : nil
    }

    nonisolated private static func identifierCodeMatch(
        in text: String,
        at index: String.Index
    ) -> String.Index? {
        guard isASCIIIdentifierHead(text[index]) else { return nil }
        // Only a whole word: `knew`, `renew` and `anew` drew their `new`
        // in the code face (2026-10-09 library scan).
        if index > text.startIndex,
           isASCIIIdentifierBody(text[text.index(before: index)]) {
            return nil
        }

        var end = consumeIdentifier(in: text, from: index)
        var hasNamespaceQualifier = false

        while end < text.endIndex, text[end...].hasPrefix("::") {
            let componentStart = text.index(end, offsetBy: 2)
            guard componentStart < text.endIndex,
                  isASCIIIdentifierHead(text[componentStart]) else {
                break
            }
            end = consumeIdentifier(in: text, from: componentStart)
            hasNamespaceQualifier = true
        }

        let token = String(text[index..<end])
        if hasNamespaceQualifier {
            return end
        }
        if codeKeywords.contains(token),
           !contextualCodeKeywords.contains(token)
            || contextualKeywordIsCode(before: text[..<index], after: text[end...]) {
            return end
        }

        // A directly invoked ASCII identifier is a strong code signal while
        // a capitalized name in prose (for example Bjarne Stroustrup) is not.
        guard end < text.endIndex, text[end] == "(" else { return nil }
        // Except a single letter with an argument: that is math notation in
        // prose -- `O(n²)`, `n(n-1)/2`, `f(x)` -- and setting the letter in
        // the code face made `O` read as a zero and split it out of bold.
        // An empty call `f()` stays code.
        if token.count == 1 {
            let afterParen = text.index(after: end)
            guard afterParen < text.endIndex, text[afterParen] == ")" else {
                return nil
            }
        }
        return end
    }

    nonisolated private static func consumeIdentifier(
        in text: String,
        from start: String.Index
    ) -> String.Index {
        var end = text.index(after: start)
        while end < text.endIndex, isASCIIIdentifierBody(text[end]) {
            end = text.index(after: end)
        }
        return end
    }

    nonisolated private static func isASCIIIdentifierHead(_ character: Character) -> Bool {
        character == "_" || asciiValue(character).map {
            (65...90).contains($0) || (97...122).contains($0)
        } == true
    }

    nonisolated private static func isASCIIIdentifierBody(_ character: Character) -> Bool {
        isASCIIIdentifierHead(character) || asciiValue(character).map {
            (48...57).contains($0)
        } == true
    }

    nonisolated private static func asciiValue(_ character: Character) -> UInt32? {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first,
              scalar.isASCII else {
            return nil
        }
        return scalar.value
    }

    nonisolated private static let standardLibraryHeaders: Set<String> = [
        "<algorithm>", "<array>", "<atomic>", "<chrono>", "<cmath>",
        "<deque>", "<filesystem>", "<fstream>", "<future>", "<iostream>",
        "<list>", "<map>", "<memory>", "<mutex>", "<optional>",
        "<queue>", "<regex>", "<set>", "<sstream>", "<string>",
        "<thread>", "<tuple>", "<unordered_map>", "<unordered_set>",
        "<utility>", "<variant>", "<vector>"
    ]

    /// Words set in the code face without backticks; the streaming
    /// committer holds a word that may still become one. The
    /// `contextualCodeKeywords` among them are English words too.
    nonisolated static let codeKeywords: Set<String> = [
        "alignas", "alignof", "auto", "co_await", "co_return", "co_yield",
        "concept", "consteval", "constexpr", "constinit", "decltype",
        "delete", "dynamic_cast", "new", "noexcept", "nullptr", "requires",
        "static_cast", "template", "typename"
    ]

    /// `new`, `delete`, `auto`, `requires`, `concept` and `template` are
    /// English words as well as C++. In the phone library (2026-10-09) they
    /// were code in a Chinese sentence -- `引入 auto、`, `（new/delete、`,
    /// `模板（template）` -- and prose in an English one, where `It requires`,
    /// `a new feature` and `core concept` were set in the code face 50
    /// times. So they are code only next to CJK text, looking past spaces and
    /// ASCII brackets, quotes and emphasis marks, or joined by `/` to a code
    /// word (`new/delete`).
    nonisolated static let contextualCodeKeywords: Set<String> = [
        "auto", "concept", "delete", "new", "requires", "template"
    ]

    nonisolated static func contextualKeywordIsCode(
        before: Substring,
        after: Substring
    ) -> Bool {
        if let last = before.last(where: { !isContextFiller($0) }) {
            if isCJKContext(last) { return true }
            if last == "/", let slash = before.lastIndex(of: "/") {
                let rest = before[..<slash]
                var start = rest.endIndex
                while start > rest.startIndex, isASCIIIdentifierBody(rest[rest.index(before: start)]) {
                    start = rest.index(before: start)
                }
                let word = String(rest[start...])
                if codeKeywords.contains(word),
                   !contextualCodeKeywords.contains(word)
                    || contextualKeywordIsCode(before: rest[..<start], after: "") {
                    return true
                }
            }
        }
        if let first = after.first(where: { !isContextFiller($0) }) {
            if isCJKContext(first) { return true }
            if first == "/", let slash = after.firstIndex(of: "/") {
                let rest = after[after.index(after: slash)...]
                let end = rest.firstIndex { !isASCIIIdentifierBody($0) } ?? rest.endIndex
                let word = String(rest[..<end])
                if codeKeywords.contains(word),
                   !contextualCodeKeywords.contains(word)
                    || contextualKeywordIsCode(before: "", after: rest[end...]) {
                    return true
                }
            }
        }
        return false
    }

    nonisolated static func isContextFiller(_ character: Character) -> Bool {
        character.isWhitespace || "()[]\"'*_~".contains(character)
    }

    /// CJK text and its punctuation, not every non-ASCII character: `“new”`
    /// in an English sentence stays prose.
    nonisolated static func isCJKContext(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
            || (0xF900...0xFAFF).contains(value)
            || (0xFF00...0xFFEF).contains(value)
    }

    nonisolated private static func cleanInlineText(_ text: String) -> String {
        text
            .replacingOccurrences(
                of: #"<\s*br\s*/?\s*>"#,
                with: "\n",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: AssistantMarkdownTransportNormalizer.hardLineBreakMarker,
                with: "\n"
            )
    }
}
