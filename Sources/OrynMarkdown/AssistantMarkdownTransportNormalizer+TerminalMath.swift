import Foundation

/// The presentation-only closing of a formula still open at the end of the
/// source, and the inline and display rules that decide it.
extension AssistantMarkdownTransportNormalizer {
    /// Produces a readable terminal presentation for transport syntax that
    /// was still pending when the provider stopped. The persisted provider
    /// bytes remain unchanged; this function is used only by the final render
    /// ledger, after the streaming committer has kept the delimiter offscreen.
    ///
    /// A complete high-confidence display body that merely lost its closer is
    /// closed for typesetting. A genuinely unfinished inline body such as
    /// `$X =` cannot be completed without inventing model output, so only its
    /// invisible transport dollar is removed and the received `X =` remains
    /// readable. Both operations append previously hidden glyphs and never
    /// revise an already-painted prefix.
    nonisolated static func repairTerminalPendingMathForPresentation(
        _ content: String
    ) -> String {
        let emptyDisplaysRemoved = removingEmptyDisplayMathPairs(content)
        let displayClosed = repairTerminalPendingDisplayMath(
            emptyDisplaysRemoved
        )
        guard let dollar = terminalUnclosedHighConfidenceInlineDollar(
            in: displayClosed
        ) else {
            return displayClosed
        }
        var result = displayClosed
        switch dollar.presentation {
        case .typesetCompleteBody:
            result.append("$")
        case .releaseReadableBody:
            result.remove(at: dollar.opener)
        }
        return result
    }

    /// Used by the streaming snapshot. This intentionally accepts only a
    /// same-line, single-dollar math tail with independent structural
    /// evidence. Currency, stock symbols, and prose containing `$` stay out of
    /// this path.
    nonisolated static func hasTerminalUnclosedHighConfidenceInlineMath(
        _ content: String
    ) -> Bool {
        terminalUnclosedHighConfidenceInlineDollar(in: content) != nil
    }

    nonisolated private enum TerminalInlineMathPresentation {
        case typesetCompleteBody
        case releaseReadableBody
    }

    nonisolated private static func terminalUnclosedHighConfidenceInlineDollar(
        in content: String
    ) -> (opener: String.Index, presentation: TerminalInlineMathPresentation)? {
        var index = content.startIndex
        var opening: String.Index?
        var codeDelimiterLength: Int?
        var addresses = AssistantMarkdownAddressShield.Walk(content)

        while index < content.endIndex {
            if content[index] == "`" {
                let runStart = index
                while index < content.endIndex, content[index] == "`" {
                    index = content.index(after: index)
                }
                let length = content.distance(from: runStart, to: index)
                if codeDelimiterLength == length {
                    codeDelimiterLength = nil
                } else if codeDelimiterLength == nil {
                    codeDelimiterLength = length
                }
                continue
            }

            guard codeDelimiterLength == nil else {
                index = content.index(after: index)
                continue
            }

            guard content[index] == "$" else {
                index = content.index(after: index)
                continue
            }
            if let addressEnd = addresses.endOfAddress(around: index) {
                index = addressEnd
                continue
            }
            let next = content.index(after: index)
            if next < content.endIndex, content[next] == "$" {
                index = content.index(after: next)
                continue
            }

            if opening != nil {
                opening = nil
            } else if next < content.endIndex, !content[next].isWhitespace {
                opening = index
            }
            index = next
        }

        guard let opening else { return nil }
        let bodyStart = content.index(after: opening)
        let body = String(content[bodyStart...])
        guard !body.contains("\n") else {
            return nil
        }
        if isHighConfidenceCompleteInlineMathBody(body) {
            return (opening, .typesetCompleteBody)
        }
        if isHighConfidenceTerminalIncompleteInlineMathBody(body) {
            return (opening, .releaseReadableBody)
        }
        return nil
    }

    nonisolated static func isHighConfidenceCompleteInlineMathBody(
        _ body: String
    ) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 512,
              !trimmed.unicodeScalars.contains(where: isCJKScalar) else {
            return false
        }

        if trimmed.range(
            of: #"^[A-Za-z](?:(?:_\{?[A-Za-z0-9]+\}?)|(?:\^\{?[A-Za-z0-9]+\}?))+$"#,
            options: .regularExpression
        ) != nil {
            return true
        }

        if isCompleteCompactScalarArithmeticBody(trimmed) {
            return true
        }

        // A dropped closing dollar around a compact symbolic relation is
        // still unambiguous math (`$w=v`, `$C=S`, `$x_1=0`). Requiring an
        // explicit TeX command here left the dollar visible in completed
        // answers. Keep the grammar intentionally narrow: two scalar atoms
        // and one relation, no prose, currency, ticker, URL, or arithmetic
        // expression can enter this branch.
        let scalarAtom = #"(?:[A-Za-zλμσΣ](?:(?:_\{?[A-Za-z0-9]+\}?)|(?:\^\{?[A-Za-z0-9]+\}?))*|[-+]?\d+(?:\.\d+)?)"#
        if trimmed.range(
            of: #"^"# + scalarAtom
                + #"\s*(?:=|≠|≤|≥|\\in|∈)\s*"#
                + scalarAtom + #"$"#,
            options: .regularExpression
        ) != nil {
            return true
        }

        let explicitCommands = [
            #"\mathbb"#, #"\mathbf"#, #"\mathrm"#, #"\operatorname"#,
            #"\frac"#, #"\sum"#, #"\prod"#, #"\sqrt"#,
            #"\lambda"#, #"\Lambda"#, #"\Sigma"#, #"\sigma"#, #"\mu"#,
            #"\dots"#, #"\ldots"#, #"\cdots"#, #"\subset"#,
            #"\subseteq"#, #"\in"#, #"\perp"#, #"\top"#,
            #"\tilde"#, #"\widetilde"#, #"\hat"#, #"\bar"#,
            #"\begin{"#
        ]
        let hasExplicitCommand = explicitCommands.contains {
            trimmed.contains($0)
        }
        let hasMathStructure = trimmed.contains("_")
            || trimmed.contains("^")
            || trimmed.contains("{")
            || trimmed.contains("}")
            || containsMathRelation(trimmed)
        return hasExplicitCommand && hasMathStructure
    }

    nonisolated private static func isHighConfidenceTerminalIncompleteInlineMathBody(
        _ body: String
    ) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: isCJKScalar) else {
            return false
        }

        if trimmed.range(
            of: #"^(?:[A-Za-zΣ](?:_\{?[A-Za-z0-9]+\}?)?)\s*(?:=|\\in|∈|≤|≥)\s*$"#,
            options: .regularExpression
        ) != nil {
            return true
        }

        let structuralSignals = [
            #"\frac"#, #"\sum"#, #"\prod"#, #"\begin{"#,
            #"\mathbb"#, #"\lambda"#, #"\Sigma"#, #"\widetilde"#,
            #"\tilde"#, #"\hat"#, #"\bar"#, "_", "^", "{", "}"
        ]
        return containsMathRelation(trimmed)
            && structuralSignals.contains { trimmed.contains($0) }
    }

    nonisolated private enum TerminalDisplayMathDelimiterKind {
        case bracket
        case dollar
    }

    nonisolated private struct TerminalDisplayMathOpening {
        let delimiterRange: Range<String.Index>
        let bodyStart: String.Index
        let kind: TerminalDisplayMathDelimiterKind
    }

    /// Resolves the one display construct that can still own the terminal
    /// source tail. Streaming has kept that complete tail private, so closing
    /// a complete formula or dropping an empty transport token never changes
    /// an already-painted byte. Bracket and dollar displays deliberately share
    /// this state machine; separate terminal fixes previously disagreed and
    /// leaked a literal `$$`, `\[`, or an empty table card.
    nonisolated private static func repairTerminalPendingDisplayMath(
        _ content: String
    ) -> String {
        var index = content.startIndex
        var opening: TerminalDisplayMathOpening?
        var codeDelimiterLength: Int?

        while index < content.endIndex {
            if content[index] == "`" {
                let runStart = index
                while index < content.endIndex, content[index] == "`" {
                    index = content.index(after: index)
                }
                let length = content.distance(from: runStart, to: index)
                if codeDelimiterLength == length {
                    codeDelimiterLength = nil
                } else if codeDelimiterLength == nil {
                    codeDelimiterLength = length
                }
                continue
            }

            guard codeDelimiterLength == nil else {
                index = content.index(after: index)
                continue
            }

            if let delimiter = escapedDisplayMathDelimiter(
                in: content,
                at: index
            ) {
                if delimiter.bracket == "[" {
                    opening = TerminalDisplayMathOpening(
                        delimiterRange: delimiter.range,
                        bodyStart: delimiter.range.upperBound,
                        kind: .bracket
                    )
                } else if opening?.kind == .bracket {
                    opening = nil
                }
                index = delimiter.range.upperBound
                continue
            }

            if content[index] == "]",
               let activeOpening = opening,
               activeOpening.kind == .bracket {
                let suffixStart = content.index(after: index)
                let body = String(content[activeOpening.bodyStart..<index])
                if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || isRecoverableRawDisplayMathCloser(
                        body: body,
                        suffix: content[suffixStart...]
                    ) {
                    opening = nil
                }
            }

            if content[index] == "$" {
                let next = content.index(after: index)
                if next < content.endIndex, content[next] == "$" {
                    let range = index..<content.index(after: next)
                    if opening?.kind == .dollar {
                        opening = nil
                    } else if opening == nil,
                              isLineLeadingDollarDisplayDelimiter(
                                in: content,
                                at: index
                              ) {
                        opening = TerminalDisplayMathOpening(
                            delimiterRange: range,
                            bodyStart: range.upperBound,
                            kind: .dollar
                        )
                    }
                    index = range.upperBound
                    continue
                }
            }

            index = content.index(after: index)
        }

        guard let opening else {
            return content
        }
        let body = String(content[opening.bodyStart...])
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)

        if isTerminalTableRowOpening(opening, in: content),
           !body.contains("\n") {
            return sourceBeforeLine(containing: opening.delimiterRange.lowerBound, in: content)
        }

        guard !trimmedBody.isEmpty else {
            return removingTerminalDisplayOpener(opening, from: content)
        }

        // The normal transport pass can already close this display at an
        // earlier physical/paragraph boundary and preserve the following
        // prose. Do not append a terminal closer after that prose, which would
        // incorrectly absorb it into the formula.
        // A finished answer: its last line will not grow.
        if containsDisplayMathRecoveryBoundary(body, lastLineIsComplete: true) {
            return content
        }

        guard isHighConfidenceDisplayMathBody(body) else {
            var readable = content
            readable.removeSubrange(opening.delimiterRange)
            return readable
        }

        switch opening.kind {
        case .bracket:
            return content + #" \]"#
        case .dollar:
            return body.last?.isNewline == true
                ? content + "$$"
                : content + "\n$$"
        }
    }

    nonisolated private static func isLineLeadingDollarDisplayDelimiter(
        in content: String,
        at index: String.Index
    ) -> Bool {
        let lineStart = content[..<index].lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        return content[lineStart..<index]
            .allSatisfy(\.isWhitespace)
    }

    nonisolated private static func isTerminalTableRowOpening(
        _ opening: TerminalDisplayMathOpening,
        in content: String
    ) -> Bool {
        let lineStart = content[..<opening.delimiterRange.lowerBound]
            .lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        let prefix = content[lineStart..<opening.delimiterRange.lowerBound]
            .trimmingCharacters(in: .whitespaces)
        return prefix.hasPrefix("|")
            && prefix.filter { $0 == "|" }.count >= 2
    }

    nonisolated private static func sourceBeforeLine(
        containing index: String.Index,
        in content: String
    ) -> String {
        let lineStart = content[..<index].lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        return String(content[..<lineStart])
    }

    nonisolated private static func removingTerminalDisplayOpener(
        _ opening: TerminalDisplayMathOpening,
        from content: String
    ) -> String {
        let lineStart = content[..<opening.delimiterRange.lowerBound]
            .lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        let prefix = content[lineStart..<opening.delimiterRange.lowerBound]
        if prefix.allSatisfy(\.isWhitespace) {
            return String(content[..<lineStart])
        }
        var result = content
        result.removeSubrange(opening.delimiterRange)
        return result
    }
}
