import Foundation

/// Single-dollar repairs: a formula split across lines, an opener at the end
/// of a line, an unclosed high-confidence formula, a malformed `$` display line.
extension AssistantMarkdownTransportNormalizer {
    /// Joins one explicitly delimited inline formula that a dirty provider
    /// split across two physical lines, for example `$k-\n1$`. Markdown inline
    /// math cannot own the newline, so preserving it would expose `$k-` and
    /// `1$` as separate immutable text fragments. The repair requires both
    /// delimiters plus a compact scalar expression; prose, prices, tickers,
    /// code fences, and an unclosed formula never enter this path.
    nonisolated static func joinCompactCrossLineInlineDollarMath(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var index = 0

        while index + 1 < lines.count {
            let trimmed = lines[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }
            guard !fence.isInsideCodeFence,
                  let unmatched = unmatchedSingleDollar(in: lines[index]) else {
                index += 1
                continue
            }

            let firstBody = String(lines[index][unmatched.bodyStart...])
                .trimmingCharacters(in: .whitespaces)
            guard isPotentialUnclosedCompactInlineMathBody(firstBody),
                  let closer = firstUnescapedSingleDollar(in: lines[index + 1]) else {
                index += 1
                continue
            }

            let secondBody = String(lines[index + 1][..<closer])
                .trimmingCharacters(in: .whitespaces)
            let combinedBody = firstBody + secondBody
            guard isHighConfidenceCompleteInlineMathBody(combinedBody)
                    || isCompleteCompactScalarArithmeticBody(combinedBody) else {
                index += 1
                continue
            }

            let prefix = String(lines[index][..<unmatched.opener])
            let suffixStart = lines[index + 1].index(after: closer)
            let suffix = String(lines[index + 1][suffixStart...])
            lines[index] = prefix + "$" + combinedBody + "$" + suffix
            lines.remove(at: index + 1)
        }

        return lines.joined(separator: "\n")
    }

    nonisolated private static func firstUnescapedSingleDollar(
        in line: String
    ) -> String.Index? {
        var index = line.startIndex
        while index < line.endIndex {
            guard line[index] == "$", !isEscaped(index, in: line) else {
                index = line.index(after: index)
                continue
            }
            let next = line.index(after: index)
            if next < line.endIndex, line[next] == "$" {
                index = line.index(after: next)
                continue
            }
            return index
        }
        return nil
    }

    /// Shared with the streaming source committer. This recognizes only a
    /// compact prefix inside an explicit single-dollar span. It intentionally
    /// rejects currency and multi-letter stock symbols while retaining
    /// operator-ended mathematical atoms such as `k-`, `w=`, and `v_` until
    /// their closer arrives.
    /// An unclosed single-dollar tail that reads as a formula being written:
    /// it has an operator or a delimiter (`= < > + - * / | : ( ^ _`), starts
    /// like a formula, and has no word of four or more letters, which a
    /// price or a sentence soon shows (`$5 - per month`, `$US:`... are
    /// released by the word). Held until the closer or that word; the cost
    /// of a wrong guess is a short delay, never a retracted glyph.
    nonisolated static func isPotentialOperatorFormulaPrefix<S: StringProtocol>(
        _ source: S
    ) -> Bool {
        let tail = String(source)
        guard !tail.isEmpty, tail.count <= 64,
              !tail.contains("\n"),
              !tail.unicodeScalars.contains(where: isCJKScalar),
              let first = tail.first,
              first.isLetter || first.isNumber || "(|-".contains(first),
              tail.contains(where: { "=<>+-*/|:(^_".contains($0) }) else {
            return false
        }
        var run = 0
        var previous: Character?
        for character in tail {
            if character.isASCII, character.isLetter {
                run = (run == 0 && previous == "\\") ? -64 : run + 1
                if run >= 4 { return false }
            } else {
                run = 0
            }
            previous = character
        }
        return true
    }

    /// One letter and one to three primes, in any of the spellings
    /// providers use: `'`, `’`, `′`, `″` (two primes), `‴` (three).
    nonisolated static func isPrimedLetter(_ body: String) -> Bool {
        body.range(of: #"^[A-Za-z]['’′″‴]{1,3}$"#, options: .regularExpression) != nil
    }

    nonisolated static func isPotentialUnclosedCompactInlineMathBody<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let body = String(source)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              body.count <= 96,
              !body.unicodeScalars.contains(where: isCJKScalar),
              !body.contains(where: { $0.isWhitespace }) else {
            return false
        }

        if body.count == 1,
           body.first?.isLetter == true {
            return true
        }
        // `$y′′` has no operator to hold it by. Released, it was painted as
        // prose with raw primes until its closer arrived, whenever a
        // provider chunk ended there (device recording, 2026-10-09).
        if isPrimedLetter(body) {
            return true
        }
        if body.unicodeScalars.allSatisfy({ scalar in
            scalar.isASCII && CharacterSet.letters.contains(scalar)
        }) {
            // `$AAPL` remains a ticker, not a pending formula; `$cwnd` may
            // still close as the named variable `$cwnd$`.
            return body.count <= 12 && body.contains(where: \.isLowercase)
        }
        guard let first = body.first,
              first.isLetter || "λμσΣ".contains(first) || first == "\\" else {
            return false
        }
        return body.contains(where: { "_-+*/=<>^({[".contains($0) })
            || body.contains("≤")
            || body.contains("≥")
            || body.contains("∈")
    }

    /// Only operator-ended compact spans may continue onto the next physical
    /// line. A sealed single-letter span such as `$C\n` uses the established
    /// line-boundary recovery instead of waiting across the next paragraph.
    nonisolated static func isOperatorEndedCompactInlineMathBody<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let body = String(source)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPotentialUnclosedCompactInlineMathBody(body),
              let last = body.last else {
            return false
        }
        return "_-+*/=<>^({[".contains(last)
    }

    nonisolated static func isCompleteCompactScalarArithmeticBody(
        _ source: String
    ) -> Bool {
        source.range(
            of: #"^[A-Za-zλμσΣ](?:_\{?[A-Za-z0-9]+\}?)?[+\-*/][A-Za-z0-9λμσΣ](?:_\{?[A-Za-z0-9]+\}?)?$"#,
            options: .regularExpression
        ) != nil
    }

    /// Some compatible providers put a single inline-dollar opener after an
    /// explanatory clause, then move the intended formula to the next line:
    ///
    ///     且主成分为 $
    ///     Z = U_k D_k
    ///
    /// Inline math cannot own a physical newline, so preserving that dollar
    /// paints a literal `$` and leaves the next equation to a different parser
    /// path. Reclassify only a trailing, unmatched dollar whose next nonempty
    /// line is independently display-equation shaped. The streaming source
    /// committer holds the dollar and active formula line until that line is
    /// sealed, so this presentation repair only appends previously hidden
    /// glyphs and never revises an already-visible prefix.
    nonisolated static func repairLineTrailingSingleDollarFormulaOpeners(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var index = 0

        while index < lines.count {
            let trimmed = lines[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }
            guard !fence.isInsideCodeFence,
                  let unmatched = unmatchedSingleDollar(in: lines[index]),
                  lines[index][unmatched.bodyStart...]
                    .allSatisfy(\.isWhitespace) else {
                index += 1
                continue
            }
            let prefix = String(lines[index][..<unmatched.opener])
            guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty else {
                index += 1
                continue
            }

            var formulaLine = index + 1
            while formulaLine < lines.count,
                  lines[formulaLine]
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                formulaLine += 1
            }
            guard formulaLine < lines.count else { break }
            let formula = lines[formulaLine]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formula.contains("$"),
                  !formula.contains(#"\["#),
                  isHighConfidenceDisplayMathBody(formula) else {
                index += 1
                continue
            }

            lines[index] = prefix
            lines[formulaLine] = #"\["# + formula + #"\]"#
            index = formulaLine + 1
        }

        return lines.joined(separator: "\n")
    }

    /// Returns true only after the next equation-shaped physical line has a
    /// terminating newline. Until then the source committer keeps the original
    /// single dollar private; after it becomes true the repair above owns the
    /// same bytes deterministically.
    nonisolated static func containsLineTrailingSingleDollarFormulaBoundary<
        S: StringProtocol
    >(_ sourceAfterDollar: S) -> Bool {
        let source = String(sourceAfterDollar)
        guard let firstNewline = source.firstIndex(of: "\n"),
              source[..<firstNewline].allSatisfy(\.isWhitespace) else {
            return false
        }

        // The matching presentation repair deliberately accepts optional
        // blank lines between the abandoned `$` and its equation. Keep this
        // commit predicate byte-for-byte aligned with that repair. Previously
        // it inspected only the immediately following (empty) line, so the
        // committer kept the dollar pending forever while the normalizer was
        // already capable of formatting the equation. Every later heading and
        // divider then accumulated inside the literal formula lane.
        var formulaStart = source.index(after: firstNewline)
        while formulaStart < source.endIndex {
            let lineEnd = source[formulaStart...].firstIndex(of: "\n")
                ?? source.endIndex
            let line = source[formulaStart..<lineEnd]
            if !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard lineEnd < source.endIndex else {
                    // The candidate line is still receiving bytes. Releasing
                    // it now would expose a partial equation as ordinary text.
                    return false
                }
                let formula = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return !formula.contains("$")
                    && isHighConfidenceDisplayMathBody(formula)
            }
            guard lineEnd < source.endIndex else { return false }
            formulaStart = source.index(after: lineEnd)
        }

        return false
    }

    /// While the next physical line is still growing, retain ownership only
    /// for a compact non-prose mathematical prefix. An ordinary paragraph
    /// after a literal trailing dollar is released immediately.
    nonisolated static func isPotentialLineTrailingSingleDollarFormulaBody<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let body = String(source)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              body.count <= 512,
              !body.unicodeScalars.contains(where: isCJKScalar) else {
            return false
        }
        return body.contains("=")
            || body.contains("\\")
            || body.contains("_")
            || body.contains("^")
            || body.contains("∈")
            || body.contains("Σ")
            || body.contains("λ")
    }

    /// Compatible providers sometimes open inline math with one `$`, finish a
    /// complete mathematical span, and start the next physical line without
    /// sending the closing dollar. Once that newline exists the span can no
    /// longer grow as inline math. Close only bodies with independent TeX/math
    /// structure; prices, tickers, and ordinary prose remain unchanged.
    ///
    /// The source committer keeps the unmatched dollar offscreen until this
    /// physical boundary exists, so the synthesized transport closer only
    /// releases previously hidden glyphs. If a provider later sends the lost
    /// dollar as its own line, suppress that orphan to keep normalized source
    /// prefix-monotonic.
    nonisolated static func repairUnclosedHighConfidenceInlineDollarLines(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var previousLineWasRepaired = false

        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                previousLineWasRepaired = false
                continue
            }
            guard !fence.isInsideCodeFence else {
                previousLineWasRepaired = false
                continue
            }

            if previousLineWasRepaired,
               isStandaloneDelayedInlineDollarCloser(trimmed) {
                lines[index] = ""
                previousLineWasRepaired = false
                continue
            }
            if previousLineWasRepaired, trimmed.isEmpty {
                // Providers sometimes flush the missing closer after an empty
                // transport line. Keep the one-line orphan-suppression state
                // across whitespace without changing that visible whitespace.
                continue
            }
            previousLineWasRepaired = false

            guard let unmatched = unmatchedSingleDollar(in: lines[index]) else {
                continue
            }
            let bodyEnd = inlineDollarRepairBodyEnd(
                in: lines[index],
                after: unmatched.bodyStart
            )
            let rawBody = String(lines[index][unmatched.bodyStart..<bodyEnd])
            let suffix = String(lines[index][bodyEnd...])
            let body = rawBody.trimmingCharacters(in: .whitespaces)
            let prefix = String(lines[index][..<unmatched.opener])
            guard isHighConfidenceCompleteInlineMathBody(body)
                    || isContextualSingleVariableMathBody(
                        body,
                        linePrefix: prefix
                    ) else {
                continue
            }

            let leadingWhitespace = rawBody.prefix { $0.isWhitespace }
            let trailingWhitespace = rawBody.reversed().prefix { $0.isWhitespace }.reversed()
            var repaired = String(lines[index][..<unmatched.opener])
            repaired.append(contentsOf: leadingWhitespace)
            repaired.append("$")
            repaired.append(body)
            repaired.append("$")
            repaired.append(contentsOf: trailingWhitespace)
            repaired.append(contentsOf: suffix)
            lines[index] = repaired
            previousLineWasRepaired = true
        }

        return lines.joined(separator: "\n")
    }

    /// A trailing outer table pipe belongs to Markdown, not to the unmatched
    /// dollar body in the preceding cell. Excluding it lets `前 $k |` close as
    /// `前 $k$ |` while keeping the row's column boundary byte-for-byte.
    nonisolated private static func inlineDollarRepairBodyEnd(
        in line: String,
        after bodyStart: String.Index
    ) -> String.Index {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.hasSuffix("|"),
              let lastPipe = line.lastIndex(of: "|"),
              lastPipe >= bodyStart,
              line[line.index(after: lastPipe)...]
                .allSatisfy(\.isWhitespace) else {
            return line.endIndex
        }
        return lastPipe
    }

    /// A delayed inline closer is sometimes emitted as its own Markdown list
    /// row (`- $`). The list marker belongs to the transport accident, not to
    /// the answer's semantics, so remove the entire empty row after repairing
    /// the preceding formula.
    nonisolated private static func isStandaloneDelayedInlineDollarCloser(
        _ line: String
    ) -> Bool {
        line == "$"
            || line.range(
                of: #"^(?:[-+*]|\d+[.)])\s+\$$"#,
                options: .regularExpression
            ) != nil
    }

    /// A line-sealed one-letter `$C` / `$k` is mathematical notation by
    /// default. Requiring nearby prose keywords made correctness depend on an
    /// ever-growing language-specific list (`通常先对 $X` leaked while `矩阵
    /// $C` worked). Only explicit financial/code contexts opt out. The active
    /// stream already keeps this suffix private until newline, so the closer
    /// only releases hidden bytes and never revises visible text.
    nonisolated private static func isContextualSingleVariableMathBody(
        _ body: String,
        linePrefix: String
    ) -> Bool {
        let variable = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard variable.count == 1,
              let scalar = variable.unicodeScalars.first,
              scalar.isASCII,
              CharacterSet.letters.contains(scalar) else {
            return false
        }

        let prefix = linePrefix
            .replacingOccurrences(
                of: #"^\s*(?:[-+*]|\d+[.)])\s+"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = prefix.lowercased()
        let excludedContexts = [
            "价格", "股票", "代码", "预算", "金额", "美元", "报价", "市值",
            "price", "stock", "ticker", "budget", "usd"
        ]
        guard !excludedContexts.contains(where: lowercased.contains) else {
            return false
        }

        return true
    }

    nonisolated private static func unmatchedSingleDollar(
        in line: String
    ) -> (opener: String.Index, bodyStart: String.Index)? {
        var index = line.startIndex
        var opening: (opener: String.Index, bodyStart: String.Index)?
        var codeDelimiterLength: Int?
        var addresses = AssistantMarkdownAddressShield.Walk(line)

        while index < line.endIndex {
            if line[index] == "`" {
                let runStart = index
                while index < line.endIndex, line[index] == "`" {
                    index = line.index(after: index)
                }
                let length = line.distance(from: runStart, to: index)
                if codeDelimiterLength == length {
                    codeDelimiterLength = nil
                } else if codeDelimiterLength == nil {
                    codeDelimiterLength = length
                }
                continue
            }
            guard codeDelimiterLength == nil else {
                index = line.index(after: index)
                continue
            }
            guard line[index] == "$", !isEscaped(index, in: line) else {
                index = line.index(after: index)
                continue
            }
            if let addressEnd = addresses.endOfAddress(around: index) {
                index = addressEnd
                continue
            }

            let next = line.index(after: index)
            if next < line.endIndex, line[next] == "$" {
                index = line.index(after: next)
                continue
            }
            if opening == nil {
                opening = (index, next)
            } else {
                opening = nil
            }
            index = next
        }
        return opening
    }

    nonisolated private static func isEscaped(
        _ index: String.Index,
        in source: String
    ) -> Bool {
        var cursor = index
        var slashCount = 0
        while cursor > source.startIndex {
            let previous = source.index(before: cursor)
            guard source[previous] == "\\" else { break }
            slashCount += 1
            cursor = previous
        }
        return !slashCount.isMultiple(of: 2)
    }

    /// GPT OSS occasionally emits a display formula with one opening dollar
    /// and no closing dollar on that physical line, for example
    /// `$X=\begin{bmatrix}...\end{bmatrix}`. Inline dollar math may not span a
    /// newline, so leaving this form unresolved exposes raw TeX and can make
    /// the streaming committer wait behind an ever-growing malformed tail.
    ///
    /// Repair only an explicit, line-leading dollar whose body contains a
    /// structural TeX command and an equation relation. Prices, stock symbols,
    /// ordinary prose containing `$`, code fences, and correctly paired inline
    /// math never enter this branch.
    nonisolated static func repairMalformedSingleDollarDisplayLines(
        _ content: String
    ) -> String {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        return content
            .components(separatedBy: "\n")
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if fence.isFence(trimmed) {
                    return line
                }
                guard !fence.isInsideCodeFence,
                      isHighConfidenceMalformedSingleDollarMathLine(trimmed) else {
                    return line
                }

                let leadingWhitespace = line.prefix { $0 == " " || $0 == "\t" }
                let formula = trimmed.dropFirst()
                    .trimmingCharacters(in: .whitespaces)
                return "\(leadingWhitespace)$$\(formula)$$"
            }
            .joined(separator: "\n")
    }

    nonisolated private static func isHighConfidenceMalformedSingleDollarMathLine(
        _ line: String
    ) -> Bool {
        guard line.hasPrefix("$"), !line.hasPrefix("$$") else { return false }
        let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty,
              !body.contains("$"),
              body.contains("=") || body.contains(#"\in"#) else {
            return false
        }

        let structuralCommands = [
            #"\begin{"#, #"\end{"#, #"\frac"#, #"\sum"#,
            #"\prod"#, #"\mathbb"#, #"\widetilde"#, #"\tilde"#,
            #"\hat"#, #"\lambda"#, #"\Sigma"#, #"\operatorname"#
        ]
        return structuralCommands.contains { body.contains($0) }
    }

    nonisolated static func isCodeFenceLine(_ line: String) -> Bool {
        AssistantMarkdownLexicalScanner.isCodeFenceLine(line)
    }
}
