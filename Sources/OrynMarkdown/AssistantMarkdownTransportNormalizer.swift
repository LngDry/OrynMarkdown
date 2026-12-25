import Foundation

/// Markers, the entry points, the order of the transport passes, and the
/// protection of formula delimiters for the parser.
///
/// The passes themselves live in the `+` files beside this one, one
/// concern each.
enum AssistantMarkdownTransportNormalizer {
    nonisolated static let hardLineBreakMarker = "\u{001E}"

    nonisolated static let mathOpenMarker: Character = "\u{001F}"

    nonisolated static let mathCloseMarker: Character = "\u{001D}"

    nonisolated static let displayMathOpenMarker: Character = "\u{001C}"

    nonisolated static let displayMathCloseMarker: Character = "\u{001B}"

    /// Semantic TeX row separator (`\\`) protected from CommonMark's
    /// backslash unescaping while a display formula is parsed.
    nonisolated static let mathRowBreakMarker: Character = "\u{001A}"

    /// TeX subscript marker protected from CommonMark emphasis parsing while
    /// the formula passes through the GFM parser.
    nonisolated static let mathSubscriptMarker: Character = "\u{0019}"

    /// TeX superscript star, protected for the same reason as the subscript
    /// marker and with more urgency: CommonMark requires word boundaries
    /// around `_`, but `*` pairs intra-word, so two optimality stars in one
    /// paragraph — `\(x^*\)` … `\(\lambda_i^*\)` — became one emphasis span
    /// that swallowed both delimiters and the math between them.
    nonisolated static let mathEmphasisMarker: Character = "\u{0018}"

    /// The backslash of a TeX control symbol such as `\{`, `\}` or `\|`.
    /// CommonMark treats backslash + punctuation as an escape and drops the
    /// backslash, so a set `\{x \mid x>0\}` lost its braces and a norm
    /// `\|x\|` became an absolute value.
    nonisolated static let mathEscapedSymbolMarker: Character = "\u{0017}"

    /// An opening bracket inside a formula. CommonMark reads `[2r](\omega)`
    /// as a link whatever surrounds it, so `x[2r](\omega_N^2)^{kr}` in an
    /// FFT derivation split the formula around the link text and
    /// the whole display fell back to prose with `\begin{aligned}` showing.
    nonisolated static let mathOpenBracketMarker: Character = "\u{0016}"

    nonisolated static func normalize(_ content: String) -> String {
        normalize(content, breakReplacement: "\n")
    }

    /// `\r\n` and a lone `\r` as `\n`. Every pass
    /// splits on `.newlines`, which counts the `\r` and the `\n` of one line
    /// ending as two, so a CRLF answer got a blank line after every line:
    /// paragraphs split, lists broke into one-item lists, and a table's
    /// divider row became prose. Applied where content enters the render
    /// session and the ledger, before any of that. A stream that ends on
    /// the `\r` of a pair already reads as the `\n` it becomes, so the
    /// source still only grows.
    nonisolated static func normalizingLineEndings(_ content: String) -> String {
        guard AssistantMarkdownUTF8.contains(content, byte: 0x0D) else {
            return content
        }
        return content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    nonisolated static func normalizeForMarkdownParsing(_ content: String) -> String {
        normalize(content, breakReplacement: hardLineBreakMarker)
    }

    /// Protects explicit Markdown/TeX ownership for parsing without inferring
    /// any new delimiter-free formula ranges. The streaming source committer
    /// is the sole owner of formula inference; running that heuristic again in
    /// the parser can revise an already-painted `w(` prefix into `\(w\)(` and
    /// force the atomic render ledger to reject every subsequent revision.
    nonisolated static func normalizeCommittedPresentationForMarkdownParsing(
        _ content: String
    ) -> String {
        normalize(
            content,
            breakReplacement: hardLineBreakMarker,
            repairsUndelimitedInlineMath: false
        )
    }

    /// Cleans transport-only artifacts while retaining the user's original
    /// Markdown and LaTeX delimiters. Persisted/final source and the streaming
    /// render ledger use this form; the parser applies math protection only at
    /// its own boundary so internal control markers never leak back into the
    /// message model.
    nonisolated static func normalizePreservingMarkdownDelimiters(
        _ content: String
    ) -> String {
        normalizeTransportSyntax(
            content,
            breakReplacement: "\n",
            keepsItemTextIndented: true
        )
    }

    /// Normalizes a transport suffix whose preceding bytes are already on
    /// screen.  Repairs that are locally owned by the suffix (HTML transport
    /// artifacts and explicit/closed math delimiters) remain available, but
    /// delimiter-free formula inference is deliberately disabled: that pass
    /// may extend its range into the already-painted prefix and therefore
    /// cannot be applied append-only.
    nonisolated static func normalizeAppendOnlyTailPreservingMarkdownDelimiters(
        _ content: String
    ) -> String {
        normalizeTransportSyntax(
            content,
            breakReplacement: "\n",
            repairsUndelimitedInlineMath: false,
            keepsItemTextIndented: true
        )
    }

    nonisolated private static func normalize(
        _ content: String,
        breakReplacement: String,
        repairsUndelimitedInlineMath: Bool = true
    ) -> String {
        outsideCodeFences(
            normalizeTransportSyntax(
                content,
                breakReplacement: breakReplacement,
                repairsUndelimitedInlineMath: repairsUndelimitedInlineMath
            )
        ) { prose in
            outsideCodeSpansAndAddresses(prose) { text in
                escapingLoneTildes(
                    protectMarkdownSyntaxInsideMathMarkers(
                        protectDollarInlineMathDelimiters(
                            protectDollarDisplayMathDelimiters(
                                protectDisplayMathDelimiters(
                                    protectMathDelimiters(text)
                                )
                            )
                        )
                    )
                )
            }
        }
    }

    /// One table row with its closed formulas wrapped in the markers the
    /// parser sees, so that a `|` inside `$|x|$` is not taken for a cell
    /// delimiter. No `|` is added or removed.
    nonisolated static func protectingFormulas(inTableRow row: String) -> String {
        outsideCodeSpansAndAddresses(row) { text in
            protectDollarInlineMathDelimiters(
                protectDollarDisplayMathDelimiters(
                    protectDisplayMathDelimiters(
                        protectMathDelimiters(text)
                    )
                )
            )
        }
    }

    /// Runs the formula passes outside addresses with a scheme as well as
    /// code spans: `$filter=a&$select=b` in a query and the escaped
    /// parentheses of `Swift_\(programming_language\)` are no formulas,
    /// whether the address is written out or behind a link's title.
    nonisolated private static func outsideCodeSpansAndAddresses(
        _ prose: String,
        _ transform: (String) -> String
    ) -> String {
        outsideCodeSpans(prose) { text in
            let addresses = AssistantMarkdownAddressShield.ranges(in: text, withSchemeOnly: true)
            guard !addresses.isEmpty,
                  !text.unicodeScalars.contains(where: { addressPlaceholder.contains($0) }) else {
                return transform(text)
            }
            var masked = ""
            var cursor = text.startIndex
            for (index, address) in addresses.enumerated() {
                masked += text[cursor..<address.lowerBound]
                masked += "\(addressPlaceholder.lowerBound)\(index)\(addressPlaceholder.upperBound)"
                cursor = address.upperBound
            }
            masked += text[cursor...]
            // By scalar: a mark that follows an address (`https://a.com/1️⃣`)
            // combines with the end of its placeholder.
            var result = String.UnicodeScalarView()
            var number: Int?
            for scalar in transform(masked).unicodeScalars {
                if scalar == addressPlaceholder.lowerBound {
                    number = 0
                } else if let index = number {
                    if scalar == addressPlaceholder.upperBound {
                        result.append(contentsOf: text.unicodeScalars[addresses[index]])
                        number = nil
                    } else {
                        number = index * 10 + Int(scalar.value - 0x30)
                    }
                } else {
                    result.append(scalar)
                }
            }
            return String(result)
        }
    }

    /// Runs the formula passes outside inline code spans too. They turned
    /// the `$` and `_` of `` `$\omega_N^k$` `` into formula markers, and a
    /// code span shows its text as it is, markers included: the dollars
    /// vanished and `\omega_N` read `\omegaN` (2026-10-09).
    ///
    /// A span that holds exactly one formula is the formula, though. The
    /// format instruction once showed its examples as `` `$…$` `` and models
    /// copied the backticks: 13 of 187 answers in the phone library, 133
    /// spans. Such a span goes to the formula passes without its backticks.
    nonisolated private static func outsideCodeSpans(
        _ prose: String,
        _ transform: (String) -> String
    ) -> String {
        guard prose.contains("`") else { return transform(prose) }
        let ranges = AssistantMarkdownLexicalScanner.codeRanges(in: prose)
        guard !ranges.isEmpty else { return transform(prose) }
        var masked = ""
        var spans: [String] = []
        var cursor = prose.startIndex
        for range in ranges {
            masked += prose[cursor..<range.lowerBound]
            let span = String(prose[range])
            if let formula = codeWrappedFormula(span) {
                masked += formula
            } else {
                masked += codeSpanPlaceholder(spans.count)
                spans.append(span)
            }
            cursor = range.upperBound
        }
        masked += prose[cursor...]
        var result = transform(masked)
        for (index, span) in spans.enumerated() {
            result = result.replacingOccurrences(
                of: codeSpanPlaceholder(index),
                with: span
            )
        }
        return result
    }

    /// A lone `~` is a range in Chinese prose (`4~6核`, `24~40字节`), never
    /// strikethrough; providers write that as `~~…~~`. cmark-gfm also pairs
    /// single tildes, so `4~6核；…32~64核` lost both and struck through
    /// everything between them (2026-10-09 library scan). Escaped, cmark
    /// paints the `~`. Formulas (`a~b` is a TeX space) and runs of two or
    /// more are left alone. Addresses with a scheme do not come here: the `\`
    /// would show in `<https://a.com/~b>`, and
    /// `AssistantMarkdownAddressShield` keeps their tildes.
    nonisolated private static func escapingLoneTildes(_ content: String) -> String {
        guard content.contains("~") else { return content }
        var result = ""
        var isInsideMath = false
        var previous: Character?
        var index = content.startIndex
        while index < content.endIndex {
            let character = content[index]
            let next = content.index(after: index)
            if character == mathOpenMarker || character == displayMathOpenMarker {
                isInsideMath = true
            } else if character == mathCloseMarker || character == displayMathCloseMarker {
                isInsideMath = false
            }
            if character == "~", !isInsideMath, previous != "~", previous != "\\",
               next == content.endIndex || content[next] != "~" {
                result.append("\\")
            }
            result.append(character)
            previous = character
            index = next
        }
        return result
    }

    nonisolated private static func codeSpanPlaceholder(_ index: Int) -> String {
        "\u{E000}\(index)\u{E001}"
    }

    /// What opens and closes the number of an address that is set aside.
    nonisolated private static let addressPlaceholder: ClosedRange<Unicode.Scalar> = "\u{E002}"..."\u{E003}"

    /// `` `$\omega_N^k$` `` as `$\omega_N^k$`: a code span whose content,
    /// after CommonMark's one stripped space on each side, is one complete
    /// single-dollar formula the paired grammar accepts. `` `$5` ``,
    /// `` `$AAPL$` ``, `` `price $5 and $10` `` and `` `$$x$$` `` stay code.
    nonisolated static func codeWrappedFormula(_ span: String) -> String? {
        let fence = span.prefix { $0 == "`" }
        guard !fence.isEmpty,
              span.count > fence.count * 2,
              span.hasSuffix(String(fence)) else {
            return nil
        }
        var inner = String(span.dropFirst(fence.count).dropLast(fence.count))
        if inner.count > 2, inner.first == " ", inner.last == " ",
           inner.contains(where: { $0 != " " }) {
            inner = String(inner.dropFirst().dropLast())
        }
        guard inner.count >= 3,
              inner.first == "$", inner.last == "$",
              !inner.hasPrefix("$$"), !inner.hasSuffix("$$") else {
            return nil
        }
        let body = inner.dropFirst().dropLast()
        guard !body.contains("$"),
              isTightSingleDollarInlineMathBody(body),
              isEligibleSingleDollarInlineMathBody(body) else {
            return nil
        }
        return inner
    }

    /// Runs the formula passes on the prose between fenced code blocks only.
    /// They read every `$` as a delimiter, so R code such as
    /// `scores$condition <- metadata[scores$sample, "condition"]` inside a
    /// ```` ```r ```` fence lost both dollars, and the `_`, `*` and `[`
    /// between them, to formula markers that a code block never decodes.
    /// Fence lines and code pass through byte for byte, as in
    /// the transport passes before these.
    nonisolated private static func outsideCodeFences(
        _ content: String,
        _ transform: (String) -> String
    ) -> String {
        guard content.contains("```") || content.contains("~~~") else {
            return transform(content)
        }
        var result: [String] = []
        var prose: [String] = []
        func flushProse() {
            guard !prose.isEmpty else { return }
            result.append(transform(prose.joined(separator: "\n")))
            prose.removeAll()
        }
        for line in AssistantMarkdownLexicalScanner.lines(of: content) {
            if line.isFence || line.isInsideCodeFence {
                flushProse()
                result.append(line.text)
            } else {
                prose.append(line.text)
            }
        }
        flushProse()
        return result.joined(separator: "\n")
    }

    /// Placeholder delimiters protect formula ownership, but CommonMark still
    /// interprets `_..._` inside that range before the inline adapter sees it.
    /// Replace only formula-owned underscores and restore them when the marker
    /// is decoded; prose and Markdown emphasis remain byte-for-byte untouched.
    nonisolated private static func protectMarkdownSyntaxInsideMathMarkers(
        _ content: String
    ) -> String {
        var result = ""
        var isInsideMath = false
        var isTableRow = false
        var index = content.startIndex

        while index < content.endIndex {
            let character = content[index]
            if index == content.startIndex || content[content.index(before: index)] == "\n" {
                // In a GFM table row, `\|` is the table's own escape for a
                // pipe that does not split the cell; keep it for the table.
                isTableRow = content[index...]
                    .prefix { $0 != "\n" }
                    .drop { $0 == " " || $0 == "\t" }
                    .hasPrefix("|")
            }
            if character == mathOpenMarker || character == displayMathOpenMarker {
                isInsideMath = true
                result.append(character)
            } else if character == mathCloseMarker || character == displayMathCloseMarker {
                isInsideMath = false
                result.append(character)
            } else if isInsideMath, character == "\\" {
                let control = content.index(after: index)
                if control < content.endIndex,
                   ",;:!".contains(content[control]) {
                    // TeX spacing controls are semantically invisible, but
                    // every character after the slash is CommonMark
                    // punctuation. swift-markdown consequently removes the
                    // slash and leaves a visible `!` / `,` in the equation.
                    // Replace the spacing control with a plain space while the
                    // range still has explicit math ownership. Not nothing:
                    // the control also ends a preceding control word, so
                    // dropping it turned `\lambda\,g` into the unknown
                    // `\lambdag` and SwiftMath rejected the whole formula.
                    // Ordinary prose and code never enter this branch.
                    result.append(" ")
                    index = content.index(after: control)
                    continue
                }
                if control < content.endIndex,
                   "{}#%&".contains(content[control])
                    || (content[control] == "|" && !isTableRow) {
                    result.append(mathEscapedSymbolMarker)
                    index = control
                    continue
                }
                // A TeX row break `\\` (in `pmatrix`, `cases`, `aligned`) is
                // a CommonMark escaped backslash: the parser kept one of the
                // two, `\\[2pt]` became `\[2pt]`, and SwiftMath rejected the
                // inline matrix, which fell back to Unicode with `[2pt]` in
                // it. Carry both backslashes as markers.
                if control < content.endIndex, content[control] == "\\" {
                    result.append(mathEscapedSymbolMarker)
                    result.append(mathEscapedSymbolMarker)
                    index = content.index(after: control)
                    continue
                }
                result.append(character)
            } else if isInsideMath, character == "_" {
                result.append(mathSubscriptMarker)
            } else if isInsideMath, character == "*" {
                result.append(mathEmphasisMarker)
            } else if isInsideMath, character == "[" {
                result.append(mathOpenBracketMarker)
            } else {
                result.append(character)
            }
            index = content.index(after: index)
        }
        return result
    }

    /// `<br>` as `replacement`, except where a newline would cut a table
    /// row in two: there the tag stays, and the inline parser makes it a
    /// line break inside its cell (`cleanInlineText`). A cell written
    /// `（实）<br>（复）` split its row, and the rows after it became a
    /// second table headed by the next row (2026-10-15).
    nonisolated private static func replacingBreakTags(
        in content: String,
        with replacement: String
    ) -> String {
        let tag = #"<\s*br\s*/?\s*>"#
        guard content.range(of: tag, options: [.regularExpression, .caseInsensitive]) != nil else {
            return content
        }
        guard replacement.contains("\n") else {
            return content.replacingOccurrences(
                of: tag,
                with: replacement,
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                line.drop(while: { $0 == " " || $0 == "\t" }).first == "|"
                    ? String(line)
                    : line.replacingOccurrences(
                        of: tag,
                        with: replacement,
                        options: [.regularExpression, .caseInsensitive]
                    )
            }
            .joined(separator: "\n")
    }

    nonisolated private static func normalizeTransportSyntax(
        _ content: String,
        breakReplacement: String,
        repairsUndelimitedInlineMath: Bool = true,
        keepsItemTextIndented: Bool = false
    ) -> String {
        let normalized = replacingBreakTags(in: content, with: breakReplacement)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        let blankRunsCollapsed = collapsingBlankLineRuns(
            normalized,
            keepsItemTextIndented: keepsItemTextIndented
        )
        let nestedMathQuotesRepaired = repairNestedMathQuotePayloads(blankRunsCollapsed)
        let emptyOrderedMarkersRemoved =
            removeConfirmedEmptyOrderedListMarkers(
                nestedMathQuotesRepaired,
                keepsItemTextIndented: keepsItemTextIndented
            )
        let compactCrossLineDollarJoined =
            joinCompactCrossLineInlineDollarMath(emptyOrderedMarkersRemoved)
        let lineTrailingDollarRepaired =
            repairLineTrailingSingleDollarFormulaOpeners(
                compactCrossLineDollarJoined
            )
        let inlineDollarRepaired = repairUnclosedHighConfidenceInlineDollarLines(
            lineTrailingDollarRepaired
        )
        let tableDisplayMathFlattened = flattenDisplayMathInsideMarkdownTableCells(
            inlineDollarRepaired
        )
        let dollarDisplaySeparated = separateLineTrailingDollarDisplayOpeners(
            tableDisplayMathFlattened
        )
        let displayRepaired = repairMalformedDisplayMathBoundaries(
            repairMalformedSingleDollarDisplayLines(dollarDisplaySeparated)
        )
        return repairsUndelimitedInlineMath
            ? repairHighConfidenceUndelimitedInlineMath(displayRepaired)
            : displayRepaired
    }

    /// Replace `\(…\)` with placeholder tokens that survive GFM escaping.
    /// GFM treats `\(` as an escaped literal `(` and strips the backslash,
    /// so the inline parser never sees the original delimiter.  The markers
    /// chosen (U+001F / U+001D) are ASCII control characters that are
    /// invisible to CommonMark and never appear in prose.
    nonisolated static func protectMathDelimiters(_ content: String) -> String {
        var result = ""
        var index = content.startIndex

        while index < content.endIndex {
            if content[index] == "\\" {
                let nextIndex = content.index(after: index)
                if nextIndex < content.endIndex, content[nextIndex] == "(" {
                    // Found \( – search for matching \)
                    let searchStart = content.index(after: nextIndex)
                    let lineEnd = content[searchStart...].firstIndex(of: "\n")
                        ?? content.endIndex
                    if let closer = content[searchStart..<lineEnd].range(of: "\\)") {
                        result.append(mathOpenMarker)
                        result.append(contentsOf: content[searchStart..<closer.lowerBound])
                        result.append(mathCloseMarker)
                        index = closer.upperBound
                        continue
                    }
                    // An unmatched delimiter is visible provider text in a
                    // completed/failed response. Preserve it verbatim rather
                    // than truncating everything from the opener onward.
                    result.append("\\")
                    result.append("(")
                    index = searchStart
                    continue
                }
            }
            result.append(content[index])
            index = content.index(after: index)
        }

        return result
    }

    /// Replace `\[…\]` (display math) with placeholder tokens that survive
    /// GFM parsing.  Display math is block-level LaTeX delimited by `\[` and
    /// `\]`, which GFM would otherwise consume as escaped brackets.
    nonisolated static func protectDisplayMathDelimiters(_ content: String) -> String {
        var result = ""
        var index = content.startIndex

        while index < content.endIndex {
            if let opener = escapedDisplayMathDelimiter(
                in: content,
                at: index
            ), opener.bracket == "[" {
                var search = opener.range.upperBound
                var closer: EscapedDisplayMathDelimiter?
                while let candidate = nextEscapedDisplayMathDelimiter(
                    in: content,
                    from: search
                ) {
                    if candidate.bracket == "]" {
                        closer = candidate
                        break
                    }
                    search = candidate.range.upperBound
                }

                if let closer {
                    result.append(displayMathOpenMarker)
                    result.append(contentsOf: normalizedDisplayMathContent(
                        content[opener.range.upperBound..<closer.range.lowerBound]
                    ))
                    result.append(displayMathCloseMarker)
                    index = closer.range.upperBound
                    continue
                }

                result.append(contentsOf: content[opener.range])
                index = opener.range.upperBound
                continue
            }
            result.append(content[index])
            index = content.index(after: index)
        }

        return result
    }

    /// Protect `$$…$$` display math and hold an incomplete streaming tail
    /// until its closing delimiter arrives. This prevents raw TeX from
    /// flashing in the message while a display formula is still streaming.
    nonisolated static func protectDollarDisplayMathDelimiters(_ content: String) -> String {
        var result = ""
        var index = content.startIndex

        while index < content.endIndex {
            if content[index] == "$" {
                let second = content.index(after: index)
                if second < content.endIndex, content[second] == "$" {
                    let contentStart = content.index(after: second)
                    if let closer = content[contentStart...].range(of: "$$") {
                        result.append(displayMathOpenMarker)
                        result.append(contentsOf: normalizedDisplayMathContent(
                            content[contentStart..<closer.lowerBound]
                        ))
                        result.append(displayMathCloseMarker)
                        index = closer.upperBound
                        continue
                    }
                    result.append("$$")
                    index = contentStart
                    continue
                }
            }
            result.append(content[index])
            index = content.index(after: index)
        }

        return result
    }

    /// CommonMark splits a paragraph at source line breaks before inline
    /// adaptation. A display formula spanning those lines would therefore
    /// place its protected opener and closer in different text nodes. Physical
    /// newlines inside TeX are only formatting whitespace; semantic matrix and
    /// aligned rows use `\\`, which remains untouched.
    nonisolated private static func normalizedDisplayMathContent(
        _ content: Substring
    ) -> String {
        protectMathRowSeparators(in: String(content))
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(
                of: #"[ \t]*\n[ \t]*"#,
                with: " ",
                options: .regularExpression
            )
    }

    /// A semantic TeX row break is `\\` followed by whitespace, punctuation,
    /// an alignment marker, or the end of the formula. A doubled provider
    /// command such as `\\frac` is followed by a letter and must remain a
    /// command until the math-only escape repair runs. Treating both forms as
    /// rows was the reason fractions and norms leaked as raw source.
    nonisolated private static func protectMathRowSeparators(in content: String) -> String {
        var result = ""
        result.reserveCapacity(content.count)
        var index = content.startIndex

        while index < content.endIndex {
            guard content[index] == "\\" else {
                result.append(content[index])
                index = content.index(after: index)
                continue
            }

            let secondSlash = content.index(after: index)
            guard secondSlash < content.endIndex, content[secondSlash] == "\\" else {
                result.append("\\")
                index = secondSlash
                continue
            }

            let following = content.index(after: secondSlash)
            if following == content.endIndex {
                result.append(mathRowBreakMarker)
            } else if content[following].isLetter
                        || providerEscapedMathControlSymbols.contains(content[following]) {
                result.append("\\")
                result.append("\\")
            } else {
                result.append(mathRowBreakMarker)
            }
            index = following
        }

        return result
    }

    /// One-character TeX controls that providers may JSON-escape as two
    /// literal slashes. Keep this intentionally narrow; notably `[` remains a
    /// row-spacing suffix and `&` remains a matrix alignment boundary.
    nonisolated private static let providerEscapedMathControlSymbols: Set<Character> = [
        "|", ",", ";", ":", "!", "{", "}", "%", "#", "_", "$"
    ]

    /// Protect complete `$…$` inline formulas before GFM parses emphasis,
    /// underscores, or escaped TeX commands inside them. An unmatched dollar
    /// remains ordinary prose so prices and a still-growing streaming tail do
    /// not disappear. Display `$$…$$` spans have already been replaced by the
    /// caller and therefore cannot be mistaken for inline math here.
    nonisolated static func protectDollarInlineMathDelimiters(_ content: String) -> String {
        var result = ""
        var index = content.startIndex

        while index < content.endIndex {
            guard content[index] == "$" else {
                result.append(content[index])
                index = content.index(after: index)
                continue
            }

            let contentStart = content.index(after: index)
            let lineEnd = content[contentStart...].firstIndex(where: { $0.isNewline })
                ?? content.endIndex
            guard contentStart < content.endIndex,
                  content[contentStart] != "$",
                  let closer = content[contentStart..<lineEnd].firstIndex(of: "$"),
                  closer > contentStart else {
                result.append("$")
                index = contentStart
                continue
            }

            let mathContent = content[contentStart..<closer]
            guard isTightSingleDollarInlineMathBody(mathContent) else {
                // A rejected padded pair keeps its closer free, as before.
                if isEligibleSpacePaddedSingleDollarInlineMathBody(mathContent) {
                    result.append(mathOpenMarker)
                    result.append(contentsOf: mathContent)
                    result.append(mathCloseMarker)
                    index = content.index(after: closer)
                } else {
                    result.append("$")
                    index = contentStart
                }
                continue
            }
            guard isEligibleSingleDollarInlineMathBody(mathContent) else {
                // The candidate closer is part of the rejected literal pair.
                // Consume it here so it can never be reinterpreted as an
                // opener for a later paragraph during final/history parsing.
                result.append("$")
                result.append(contentsOf: mathContent)
                result.append("$")
                index = content.index(after: closer)
                continue
            }

            result.append(mathOpenMarker)
            result.append(contentsOf: mathContent)
            result.append(mathCloseMarker)
            index = content.index(after: closer)
        }

        return result
    }
}
