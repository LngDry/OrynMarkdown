import Foundation

/// Display formula boundaries: mismatched and orphaned closers, `\[`/`$$`
/// scanning, and closing an unclosed display before a structural boundary.
extension AssistantMarkdownTransportNormalizer {
    /// Repairs three narrowly defined provider transport failures without
    /// reclassifying ordinary prose:
    ///
    /// 1. `\[` / `\]` occasionally arrive as standalone `[` / `]` lines.
    ///    Promote the group only when its body independently looks like a TeX
    ///    equation.
    /// 2. A complete matrix environment occasionally arrives without any math
    ///    delimiter. Promote only a line/group that contains a matching
    ///    `\begin{…matrix}` / `\end{…matrix}` pair and an equation relation.
    /// 3. A complete standalone equation occasionally arrives without display
    ///    delimiters. Promote only a strict mathematical LHS plus a structural
    ///    TeX/math signal on an otherwise non-prose physical line.
    ///
    /// Code fences, prose brackets, Markdown links, array subscripts, and a
    /// sentence that merely mentions a TeX command are preserved byte-for-byte.
    nonisolated static func repairMalformedDisplayMathBoundaries(
        _ content: String
    ) -> String {
        // A frequent GPT-OSS transport failure keeps the `\[` opener but
        // drops the slash from its closer (`]`). Without repairing the pair,
        // the streaming committer waits at the opener for the remainder of the
        // response and releases several paragraphs at once. Recover the pair
        // before the line-oriented rules below inspect the document.
        let pairedContent = repairMismatchedDisplayMathClosers(content)
        let bracketBoundedContent = repairUnclosedDisplayMathBeforeStructuralBoundary(
            pairedContent
        )
        let boundedContent = repairUnclosedDollarDisplayBeforeStructuralBoundary(
            bracketBoundedContent
        )
        var lines = boundedContent.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var isInsideDelimitedDisplayMath = false
        var index = 0

        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }
            guard !fence.isInsideCodeFence else {
                index += 1
                continue
            }

            // The raw-closer repair above can turn a provider's multiline
            // `\[ ... ]` back into one valid display span. Do not subsequently
            // classify an equation-shaped physical line *inside that span* as
            // another undelimited display formula. Nesting a second `\[...\]`
            // used to terminate the outer formula early and expose the rest as
            // raw TeX. This state machine observes delimiter bytes only; it
            // never rewrites or reflows an ordinary text line.
            let beganInsideDelimitedDisplayMath = isInsideDelimitedDisplayMath
            let scan = displayMathDelimiterScan(
                in: lines[index],
                initiallyInside: isInsideDelimitedDisplayMath
            )
            isInsideDelimitedDisplayMath = scan.isInsideAfterLine
            if beganInsideDelimitedDisplayMath || scan.containsDelimiter {
                index += 1
                continue
            }

            if isStandaloneDisplayBracketOpener(trimmed),
               let closer = standaloneDisplayBracketCloser(
                   in: lines,
                   after: index
               ) {
                let body = lines[(index + 1)..<closer].joined(separator: "\n")
                if isHighConfidenceDisplayMathBody(body) {
                    let indentation = lines[index].prefix { $0 == " " || $0 == "\t" }
                    lines[index] = "\(indentation)\\["
                    lines[closer] = "\(indentation)\\]"
                    index = closer + 1
                    continue
                }
            }

            if let closer = matchingMatrixEnvironmentCloser(
                in: lines,
                startingAt: index
            ) {
                let body = lines[index...closer].joined(separator: "\n")
                if isHighConfidenceUndelimitedMatrix(body) {
                    let indentation = lines[index].prefix { $0 == " " || $0 == "\t" }
                    let first = lines[index].dropFirst(indentation.count)
                    lines[index] = "\(indentation)\\[\(first)"
                    lines[closer].append("\\]")
                    index = closer + 1
                    continue
                }
            }

            // Some compatible providers omit display delimiters around an
            // otherwise complete equation line. Route only a whole,
            // self-contained, high-confidence equation through SwiftMath.
            // Mixed prose and inline math deliberately stay in TextKit so
            // ordinary paragraph wrapping is not changed by this repair.
            if isHighConfidenceUndelimitedDisplayEquation(trimmed) {
                let indentation = lines[index].prefix { $0 == " " || $0 == "\t" }
                lines[index] = "\(indentation)\\[\(trimmed)\\]"
                index += 1
                continue
            }

            index += 1
        }

        return removingOrphanedStandaloneDisplayClosers(
            lines.joined(separator: "\n")
        )
    }

    /// A few compatible providers emit a complete display span and then a
    /// second standalone `]`, or omit the opener while retaining that closer
    /// after an equation line promoted above. Remove only a standalone closer
    /// that is the next nonempty source line after a confirmed display close;
    /// prose brackets, code fences, and unrelated later blocks are untouched.
    nonisolated private static func removingOrphanedStandaloneDisplayClosers(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var isInsideDisplayMath = false
        var followsCompletedDisplayMath = false

        for index in lines.indices {
            let trimmed = lines[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                followsCompletedDisplayMath = false
                continue
            }
            guard !fence.isInsideCodeFence else { continue }
            if trimmed.isEmpty { continue }

            if followsCompletedDisplayMath,
               isStandaloneDisplayBracketCloser(trimmed) {
                lines[index] = ""
                continue
            }

            let beganInside = isInsideDisplayMath
            let scan = displayMathDelimiterScan(
                in: lines[index],
                initiallyInside: isInsideDisplayMath
            )
            isInsideDisplayMath = scan.isInsideAfterLine
            followsCompletedDisplayMath = scan.containsDelimiter
                && !isInsideDisplayMath
                && (beganInside || !trimmed.isEmpty)
            if !scan.containsDelimiter, !beganInside {
                followsCompletedDisplayMath = false
            }
        }
        return lines.joined(separator: "\n")
    }

    struct EscapedDisplayMathDelimiter {
        let range: Range<String.Index>
        let bracket: Character
    }

    /// A compatible endpoint may leave more than one JSON/string escape layer
    /// intact. Treat the complete run of one or more backslashes followed by a
    /// display bracket as one transport delimiter. Ownership begins at the
    /// first slash, so no prefix slash can become visible prose before the
    /// formula is classified.
    nonisolated static func escapedDisplayMathDelimiter(
        in source: String,
        at start: String.Index
    ) -> EscapedDisplayMathDelimiter? {
        guard start < source.endIndex, source[start] == "\\" else {
            return nil
        }
        var cursor = start
        while cursor < source.endIndex, source[cursor] == "\\" {
            cursor = source.index(after: cursor)
        }
        guard cursor < source.endIndex,
              source[cursor] == "[" || source[cursor] == "]" else {
            return nil
        }
        if source[cursor] == "[",
           isTeXRowBreakSpacing(in: source, backslashesStart: start, bracket: cursor) {
            return nil
        }
        return EscapedDisplayMathDelimiter(
            range: start..<source.index(after: cursor),
            bracket: source[cursor]
        )
    }

    /// `\\[4pt]` is a TeX row break with optional vertical spacing, not the
    /// provider-escaped display opener `\\[`. Scanners advance one character
    /// at a time, so the whole backslash run is counted -- including slashes
    /// before `start` -- or the second slash would read as a plain `\[`.
    /// Only an explicit TeX length qualifies; a one-line escaped display such
    /// as `\\[ x^2 ]` still opens a formula.
    nonisolated private static func isTeXRowBreakSpacing(
        in source: String,
        backslashesStart start: String.Index,
        bracket: String.Index
    ) -> Bool {
        var runStart = start
        while runStart > source.startIndex,
              source[source.index(before: runStart)] == "\\" {
            runStart = source.index(before: runStart)
        }
        guard source.distance(from: runStart, to: bracket) >= 2 else {
            return false
        }
        let argument = source[source.index(after: bracket)...]
        return argument.range(
            of: #"^[ \t]*[-+]?(?:\d+(?:\.\d*)?|\.\d+)[ \t]*(?:pt|pc|in|bp|cm|mm|dd|cc|sp|em|ex|mu|px)[ \t]*\]"#,
            options: .regularExpression
        ) != nil
    }

    nonisolated static func nextEscapedDisplayMathDelimiter(
        in source: String,
        from start: String.Index
    ) -> EscapedDisplayMathDelimiter? {
        var index = start
        while index < source.endIndex {
            if let match = escapedDisplayMathDelimiter(in: source, at: index) {
                return match
            }
            index = source.index(after: index)
        }
        return nil
    }

    /// Empty display delimiters carry no model content. They stay pending
    /// during streaming and are removed only for terminal presentation, where
    /// showing literal `\[` / `]` would be less faithful than showing nothing.
    /// Raw provider bytes remain persisted and continue to key the manifest.
    ///
    /// Only an opener can start an empty pair. Without tracking which side of
    /// a formula a line is on, the closer of one `$$` block and the opener of
    /// the next read as an empty pair: three consecutive formulas became one
    /// on reopen, typeset on a single line far wider than the screen, while
    /// the stream had shown three.
    nonisolated static func removingEmptyDisplayMathPairs(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var index = 0
        var isInsideDisplayMath = false

        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }
            guard !fence.isInsideCodeFence else {
                index += 1
                continue
            }

            let usesBracketDelimiter = isEscapedDisplayDelimiterLine(
                trimmed,
                bracket: "["
            )
            let usesDollarDelimiter = trimmed == "$$"
            guard !isInsideDisplayMath,
                  usesBracketDelimiter || usesDollarDelimiter else {
                isInsideDisplayMath = displayMathDelimiterScan(
                    in: trimmed,
                    initiallyInside: isInsideDisplayMath
                ).isInsideAfterLine
                index += 1
                continue
            }

            var closer = index + 1
            while closer < lines.count,
                  lines[closer].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                closer += 1
            }
            guard closer < lines.count else { break }
            let closerText = lines[closer]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let closesPair = usesDollarDelimiter
                ? closerText == "$$"
                : closerText == "]"
                    || isEscapedDisplayDelimiterLine(
                        closerText,
                        bracket: "]"
                    )
            guard closesPair else {
                isInsideDisplayMath = true
                index += 1
                continue
            }
            lines[index] = ""
            lines[closer] = ""
            index = closer + 1
        }
        return lines.joined(separator: "\n")
    }

    nonisolated private static func isEscapedDisplayDelimiterLine(
        _ line: String,
        bracket: Character
    ) -> Bool {
        guard let delimiter = escapedDisplayMathDelimiter(
            in: line,
            at: line.startIndex
        ) else {
            return false
        }
        return delimiter.bracket == bracket
            && delimiter.range.upperBound == line.endIndex
    }

    /// Tracks only explicit display delimiters while the line-oriented repair
    /// pass runs. Backticks are ignored here because code fences are handled by
    /// the caller and inline-code content must not own block display math.
    /// Returns the display-math ownership state after one physical source
    /// line. Snapshotting and semantic segmentation share this scanner with
    /// transport repair so a blank line inside `\[...\]` / `$$...$$` can
    /// never become a Markdown block boundary.
    ///
    /// Protected delimiter markers are accepted as well because the public
    /// pipeline snapshots markerized source while the streaming render ledger
    /// snapshots delimiter-preserving source.
    nonisolated static func displayMathDelimiterScan(
        in line: String,
        initiallyInside: Bool
    ) -> (isInsideAfterLine: Bool, containsDelimiter: Bool) {
        var isInside = initiallyInside
        var containsDelimiter = false
        var index = line.startIndex

        while index < line.endIndex {
            if line[index] == displayMathOpenMarker {
                isInside = true
                containsDelimiter = true
                index = line.index(after: index)
                continue
            }

            if line[index] == displayMathCloseMarker {
                isInside = false
                containsDelimiter = true
                index = line.index(after: index)
                continue
            }

            if let delimiter = escapedDisplayMathDelimiter(
                in: line,
                at: index
            ) {
                isInside = delimiter.bracket == "["
                containsDelimiter = true
                index = delimiter.range.upperBound
                continue
            }

            if line[index] == "$" {
                let next = line.index(after: index)
                if next < line.endIndex, line[next] == "$" {
                    isInside.toggle()
                    containsDelimiter = true
                    index = line.index(after: next)
                    continue
                }
            }

            index = line.index(after: index)
        }

        return (isInside, containsDelimiter)
    }

    /// Repairs `\[ ... ]` only when the body is independently recognizable as
    /// display math and the raw bracket is at a display boundary. This is a
    /// source/transport repair, not a visual heuristic: ordinary brackets,
    /// links, code, array subscripts, and prose remain byte-for-byte unchanged.
    nonisolated private static func repairMismatchedDisplayMathClosers(
        _ content: String
    ) -> String {
        var index = content.startIndex
        var openingBodyStart: String.Index?
        var codeDelimiterLength: Int?
        var repairOffsets: [Int] = []

        while index < content.endIndex {
            if content[index] == "`" {
                let runStart = index
                while index < content.endIndex, content[index] == "`" {
                    index = content.index(after: index)
                }
                let length = content.distance(from: runStart, to: index)
                if let active = codeDelimiterLength {
                    if active == length { codeDelimiterLength = nil }
                } else {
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
                openingBodyStart = delimiter.bracket == "["
                    ? delimiter.range.upperBound
                    : nil
                index = delimiter.range.upperBound
                continue
            }

            if content[index] == "]", let bodyStart = openingBodyStart {
                let body = String(content[bodyStart..<index])
                let suffixStart = content.index(after: index)
                if isRecoverableRawDisplayMathCloser(
                    body: body,
                    suffix: content[suffixStart...]
                ) {
                    repairOffsets.append(content.distance(from: content.startIndex, to: index))
                    openingBodyStart = nil
                }
            }
            index = content.index(after: index)
        }

        guard !repairOffsets.isEmpty else { return content }
        let repairs = Set(repairOffsets)
        var result = ""
        result.reserveCapacity(content.count + repairOffsets.count)
        for (offset, character) in content.enumerated() {
            if repairs.contains(offset) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// Shared with the streaming source committer so the bytes it releases are
    /// exactly the bytes this normalizer can turn into a closed display span.
    nonisolated static func isRecoverableRawDisplayMathCloser(
        body: String,
        suffix: Substring
    ) -> Bool {
        // `\\[<length>]` is TeX's optional vertical spacing after a row
        // break. While a multi-line environment is streaming, its closing
        // square bracket can otherwise look exactly like the provider-specific
        // raw `]` display closer recovered below. Ending the outer formula at
        // `\\[4pt]` exposes the unfinished `cases` tail as prose and strands
        // every following token behind the wrong render owner.
        guard !endsInTeXRowBreakSpacingArgument(body) else { return false }
        guard isHighConfidenceDisplayMathBody(body) else { return false }
        guard let first = suffix.first else { return true }
        if first == "\n" || first == "\r" { return true }
        guard first.isWhitespace else { return false }

        let nextVisible = suffix.drop(while: { $0.isWhitespace }).first
        guard let nextVisible else { return true }
        // A raw bracket followed by another TeX control still belongs to the
        // equation. The common PCA form `[w_1,\ldots,w_d] \in \mathbb{R}^p`
        // previously treated the vector's own `]` as the missing `\]`
        // delimiter because `\` is punctuation. That closed display math in
        // the middle of the formula and exposed the remaining source through
        // a second render path. A genuine provider-dropped closer may still
        // be recovered at end of line or before prose/punctuation below.
        if nextVisible == "\\" { return false }
        if nextVisible.isPunctuation { return true }
        return nextVisible.unicodeScalars.contains(where: isCJKScalar)
    }

    /// The candidate `]` is not part of `body`, so a body ending in two or
    /// more backslashes followed by an unmatched `[` identifies the optional
    /// argument of a TeX row break. Keep this deliberately syntax-based: it
    /// covers `\\[4pt]`, `\\[1ex]`, and provider-escaped variants without
    /// teaching the streaming boundary about any particular environment.
    nonisolated private static func endsInTeXRowBreakSpacingArgument(
        _ body: String
    ) -> Bool {
        guard let bracket = body.lastIndex(of: "[") else { return false }
        let argumentStart = body.index(after: bracket)
        let argument = body[argumentStart...]
        guard !argument.contains("["),
              !argument.contains("]"),
              !argument.contains("\n"),
              !argument.contains("\r") else {
            return false
        }

        var slashStart = bracket
        var slashCount = 0
        while slashStart > body.startIndex {
            let previous = body.index(before: slashStart)
            guard body[previous] == "\\" else { break }
            slashCount += 1
            slashStart = previous
        }
        return slashCount >= 2
    }

    nonisolated private static func standaloneDisplayBracketCloser(
        in lines: [String],
        after opener: Int
    ) -> Int? {
        guard opener + 1 < lines.count else { return nil }
        for index in (opener + 1)..<lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if isCodeFenceLine(trimmed) { return nil }
            if isStandaloneDisplayBracketCloser(trimmed) { return index }
            if isStandaloneDisplayBracketOpener(trimmed) { return nil }
        }
        return nil
    }

    nonisolated private static func matchingMatrixEnvironmentCloser(
        in lines: [String],
        startingAt start: Int
    ) -> Int? {
        let first = lines[start]
        // Every name is looked for as `\begin{name}`; a line without
        // `\begin{`, nearly all of them, holds none. This ran for every line
        // of the answer, each name a new string to search for.
        guard first.contains("\\begin{"),
              let environment = matrixEnvironmentNames.first(where: {
                  first.contains("\\begin{\($0)}")
              }) else {
            return nil
        }
        let closer = "\\end{\(environment)}"
        for index in start..<lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if index > start, isCodeFenceLine(trimmed) { return nil }
            if lines[index].contains(closer) { return index }
        }
        return nil
    }

    nonisolated private static func isStandaloneDisplayBracketOpener(
        _ line: String
    ) -> Bool {
        line == "[" || isEscapedDisplayDelimiterLine(line, bracket: "[")
    }

    nonisolated private static func isStandaloneDisplayBracketCloser(
        _ line: String
    ) -> Bool {
        line == "]" || isEscapedDisplayDelimiterLine(line, bracket: "]")
    }

    nonisolated static func isHighConfidenceDisplayMathBody(
        _ body: String
    ) -> Bool {
        let structuralSignals = [
            #"\frac"#, #"\sum"#, #"\prod"#, #"\begin{"#,
            #"\lambda"#, #"\Sigma"#, #"\mathbb"#, #"\lVert"#,
            #"\rVert"#, #"\operatorname"#, #"\widetilde"#,
            #"\tilde"#, #"\widehat"#, #"\hat"#, #"\bar"#,
            #"\top"#, #"\perp"#, "^", "_", "MSE", "SVD"
        ]
        if containsMathRelation(body) {
            return structuralSignals.contains { body.contains($0) }
        }

        // Optimization statements need not contain a relation at all. Accept
        // only a balanced AMS alignment environment containing an explicit
        // optimization operator plus alignment/row syntax. This covers the
        // observed `\max ... & ... \\` transport while keeping prose that
        // merely mentions `max` or `aligned` out of the math renderer.
        let environments = ["aligned", "split", "eqalign"]
        let hasBalancedEnvironment = environments.contains { environment in
            body.contains("\\begin{\(environment)}")
                && body.contains("\\end{\(environment)}")
        }
        let optimizationOperators = [
            #"\max"#, #"\min"#, #"\sup"#, #"\inf"#,
            #"\argmax"#, #"\argmin"#
        ]
        return hasBalancedEnvironment
            && optimizationOperators.contains { body.contains($0) }
            && body.contains("&")
            && body.contains(#"\\"#)
    }

    /// A missing display closer must not own all later Markdown. Once an
    /// unmistakable formula reaches a new prose/list/heading block, close it
    /// at the last mathematical line. Before this boundary the source
    /// committer keeps the opener pending, so inserting this compatibility
    /// closer never revises a visible glyph.
    nonisolated private static func repairUnclosedDisplayMathBeforeStructuralBoundary(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var openerLine: Int?
        var openerBody = ""
        var insertedCloser = false

        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                continue
            }
            guard !fence.isInsideCodeFence else { continue }

            if let activeOpener = openerLine {
                if lines[index].contains(#"\]"#) {
                    openerLine = nil
                    openerBody = ""
                    continue
                }

                if endsUnclosedDisplayMath(at: trimmed, formulaBody: openerBody),
                   isHighConfidenceDisplayMathBody(openerBody),
                   index > activeOpener {
                    let previous = index - 1
                    lines[previous].append(#" \]"#)
                    openerLine = nil
                    openerBody = ""
                    insertedCloser = true
                    continue
                }

                openerBody += "\n" + lines[index]
                continue
            }

            if insertedCloser,
               trimmed == #"\]"# || trimmed == "]" {
                // A provider may send its lost closer after it has already
                // started a new block. The deterministic earlier recovery owns
                // that formula; suppress only this now-orphaned delimiter.
                lines[index] = ""
                continue
            }

            guard let opening = displayMathOpeningRange(in: lines[index]) else {
                continue
            }
            let tail = String(lines[index][opening.upperBound...])
            if tail.contains(#"\]"#) { continue }
            if hasLaterEscapedDisplayMathCloser(
                in: lines,
                startingAt: index
            ), !hasHardMarkdownBoundaryBeforeEscapedDisplayCloser(
                in: lines,
                startingAt: index
            ) {
                // A real closer owns every intervening line, including blank
                // formatting lines inside `aligned`/matrix environments. The
                // missing-closer recovery must never synthesize an earlier
                // closer and strand the remaining TeX as ordinary prose.
                // A heading or thematic break before that closer is the
                // exception, as it already is for `$$`: a closer that arrives
                // after a new Markdown section is late, and must not pull the
                // section into the formula.
                continue
            }
            openerLine = index
            openerBody = tail
        }

        return lines.joined(separator: "\n")
    }

    /// Shared with the streaming committer: an unclosed display may be
    /// released only after the normalizer has enough structure to close it at
    /// a deterministic earlier line.
    ///
    /// While streaming, the last line is still being written. One led by
    /// `+`, `-` or `*` is judged only once it ends: `+ c` may yet become
    /// `+ c+\frac{b^2}{4a}.`, a row of the formula. Read as a list item, it
    /// closed the display early and the append-only ledger refused every
    /// revision until the answer finished (2026-09-25). Any other boundary
    /// -- a blank line, a heading, CJK prose -- counts at once.
    /// `lastLineIsComplete` is for a finished answer.
    nonisolated static func containsDisplayMathRecoveryBoundary<S: StringProtocol>(
        _ source: S,
        lastLineIsComplete: Bool = false
    ) -> Bool {
        let lines = String(source).components(separatedBy: "\n")
        guard let firstLine = lines.first else { return false }
        var formulaBody = firstLine

        for (offset, line) in lines.dropFirst().enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            // The line still being written: empty (or only the indentation
            // of a list item), it is not yet a blank line. Read as one, the
            // newline after a formula's last row released `\[` before its
            // `\]` arrived, and the opener was painted as `[` for a frame
            // (2026-12-13 comparison scan).
            if !lastLineIsComplete,
               offset == lines.count - 2,
               trimmed.isEmpty || mayStillBecomeOperatorLedFormulaRow(trimmed) {
                return false
            }
            if endsUnclosedDisplayMath(at: trimmed, formulaBody: formulaBody) {
                return isHighConfidenceDisplayMathBody(formulaBody)
            }
            formulaBody += "\n" + line
        }
        return false
    }

    /// A prose-looking line is still owned by display math while it sits
    /// inside an unfinished TeX environment. This is deliberately generic:
    /// `cases`, `aligned`, matrices, and nested environments all follow the
    /// same begin/end ownership rule, so CJK labels or blank row spacing can
    /// never be mistaken for a paragraph boundary.
    nonisolated private static func hasUnclosedTeXEnvironment<S: StringProtocol>(
        in source: S
    ) -> Bool {
        let text = String(source)
        var openCounts: [String: Int] = [:]
        var searchStart = text.startIndex

        while searchStart < text.endIndex,
              let slash = text[searchStart...].firstIndex(of: "\\") {
            let commandStart = text.index(after: slash)
            let command: String
            if text[commandStart...].hasPrefix("begin{") {
                command = "begin"
            } else if text[commandStart...].hasPrefix("end{") {
                command = "end"
            } else {
                searchStart = commandStart
                continue
            }

            let nameStart = text.index(
                commandStart,
                offsetBy: command.count + 1
            )
            guard let nameEnd = text[nameStart...].firstIndex(of: "}") else {
                return command == "begin" || !openCounts.isEmpty
            }
            let name = String(text[nameStart..<nameEnd])
            let isEnvironmentName = !name.isEmpty
                && name.unicodeScalars.allSatisfy { scalar in
                    CharacterSet.alphanumerics.contains(scalar)
                        || scalar == "*"
                }
            guard isEnvironmentName else {
                searchStart = text.index(after: nameEnd)
                continue
            }

            if command == "begin" {
                openCounts[name, default: 0] += 1
            } else if let count = openCounts[name], count > 0 {
                if count == 1 {
                    openCounts.removeValue(forKey: name)
                } else {
                    openCounts[name] = count - 1
                }
            }
            searchStart = text.index(after: nameEnd)
        }

        return !openCounts.isEmpty
    }

    /// Compatible providers sometimes separate a `$$` formula from its
    /// closing delimiter with a blank Markdown line, or omit that closer
    /// entirely. The streaming committer must not release the opener as prose
    /// merely because that blank line arrived: doing so permanently paints
    /// literal dollars and lets CommonMark consume TeX underscores before the
    /// later closer can establish formula ownership.
    ///
    /// Close only an explicit display-dollar span whose accumulated body is a
    /// recognizable equation and which has reached a new Markdown/prose
    /// boundary. A later standalone closer is then an orphan of this exact
    /// repair and is suppressed. Since the committer withholds the opener
    /// until the same predicate succeeds, this insertion never changes a
    /// visible byte.
    nonisolated private static func repairUnclosedDollarDisplayBeforeStructuralBoundary(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var openerLine: Int?
        var openerBody = ""
        var insertedCloser = false
        var pairedCloserLine: Int?

        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                continue
            }
            guard !fence.isInsideCodeFence else { continue }

            if let activeOpener = openerLine {
                if containsUnescapedDollarDisplayDelimiter(lines[index]) {
                    openerLine = nil
                    openerBody = ""
                    continue
                }

                if endsUnclosedDisplayMath(at: trimmed, formulaBody: openerBody),
                   isHighConfidenceDollarDisplayMathBody(openerBody),
                   index > activeOpener {
                    if trimmed.isEmpty {
                        // Keep the synthesized source identical to the real
                        // closer if it arrives as the next streamed line. A
                        // same-line synthetic closer would make normalized
                        // source revise from `body $$` to `body\n$$`, causing
                        // the append-only ledger to reject all later prose.
                        let indentation = lines[activeOpener]
                            .prefix { $0 == " " || $0 == "\t" }
                        // The closer takes the blank line's place, so a
                        // `---` right below it would become a setext
                        // underline and turn the whole formula into a
                        // heading. Keep one blank line in that case; the
                        // earlier `body\n$$\n` stays a prefix, so this is
                        // still append-only while streaming.
                        let next = index + 1 < lines.count
                            ? lines[index + 1].trimmingCharacters(in: .whitespaces)
                            : ""
                        let underlinesCloser = next.range(
                            of: #"^(?:=+|-+)$"#,
                            options: .regularExpression
                        ) != nil
                        lines[index] = underlinesCloser
                            ? "\(indentation)$$\n"
                            : "\(indentation)$$"
                    } else {
                        let previous = index - 1
                        lines[previous].append(" $$")
                    }
                    openerLine = nil
                    openerBody = ""
                    insertedCloser = true
                    continue
                }

                openerBody += "\n" + lines[index]
                continue
            }

            if insertedCloser, trimmed == "$$" {
                lines[index] = ""
                continue
            }

            if index == pairedCloserLine {
                // The real closer of a formula skipped below. Read as an
                // opener, it paired with the next formula's opener across a
                // heading and left that formula without its synthesized
                // closer, so the streaming committer painted it as prose
                // (Qwen, 2026-09-23).
                pairedCloserLine = nil
                continue
            }

            guard let opening = firstUnescapedDollarDisplayDelimiterRange(
                in: lines[index]
            ) else {
                continue
            }
            let tail = String(lines[index][opening.upperBound...])
            if containsUnescapedDollarDisplayDelimiter(tail) { continue }
            if hasLaterUnescapedDollarDisplayCloser(
                in: lines,
                startingAt: index
            ), !hasHardMarkdownBoundaryBeforeDollarDisplayCloser(
                in: lines,
                startingAt: index
            ) {
                pairedCloserLine = lines.indices.dropFirst(index + 1).first {
                    containsUnescapedDollarDisplayDelimiter(lines[$0])
                }
                continue
            }
            openerLine = index
            openerBody = tail
        }

        return lines.joined(separator: "\n")
    }

    /// Shared source-commit predicate for an active `$$` body. Returning true
    /// means normalization can deterministically close the formula before the
    /// boundary without revising any already-visible source.
    nonisolated static func containsDollarDisplayMathRecoveryBoundary<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let lines = String(source).components(separatedBy: "\n")
        guard let firstLine = lines.first else { return false }
        var formulaBody = firstLine

        for (offset, line) in lines.dropFirst().enumerated() {
            if containsUnescapedDollarDisplayDelimiter(line) {
                return false
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            // The streaming committer's only caller: the last line is still
            // being written (see containsDisplayMathRecoveryBoundary).
            if offset == lines.count - 2,
               mayStillBecomeOperatorLedFormulaRow(trimmed) {
                return false
            }
            if endsUnclosedDisplayMath(at: trimmed, formulaBody: formulaBody) {
                return isHighConfidenceDollarDisplayMathBody(formulaBody)
            }
            formulaBody += "\n" + line
        }
        return false
    }

    nonisolated private static func hasLaterEscapedDisplayMathCloser(
        in lines: [String],
        startingAt lineIndex: Int
    ) -> Bool {
        let remaining = lines[lineIndex...].joined(separator: "\n")
        guard let opening = displayMathOpeningRange(in: remaining) else {
            return false
        }
        var cursor = opening.upperBound
        while let delimiter = nextEscapedDisplayMathDelimiter(
            in: remaining,
            from: cursor
        ) {
            if delimiter.bracket == "]" { return true }
            cursor = delimiter.range.upperBound
        }
        return false
    }

    nonisolated private static func hasHardMarkdownBoundaryBeforeEscapedDisplayCloser(
        in lines: [String],
        startingAt lineIndex: Int
    ) -> Bool {
        guard lineIndex + 1 < lines.count else { return false }
        for line in lines[(lineIndex + 1)...] {
            if containsEscapedDisplayMathCloser(line) { return false }
            if isHardMarkdownDisplayBoundaryLine(line) { return true }
        }
        return false
    }

    nonisolated private static func containsEscapedDisplayMathCloser(
        _ line: String
    ) -> Bool {
        var cursor = line.startIndex
        while let delimiter = nextEscapedDisplayMathDelimiter(
            in: line,
            from: cursor
        ) {
            if delimiter.bracket == "]" { return true }
            cursor = delimiter.range.upperBound
        }
        return false
    }

    nonisolated private static func hasHardMarkdownBoundaryBeforeDollarDisplayCloser(
        in lines: [String],
        startingAt lineIndex: Int
    ) -> Bool {
        guard lineIndex + 1 < lines.count else { return false }
        for line in lines[(lineIndex + 1)...] {
            if containsUnescapedDollarDisplayDelimiter(line) { return false }
            if isHardMarkdownDisplayBoundaryLine(line) { return true }
        }
        return false
    }

    nonisolated private static func hasLaterUnescapedDollarDisplayCloser(
        in lines: [String],
        startingAt lineIndex: Int
    ) -> Bool {
        let remaining = lines[lineIndex...].joined(separator: "\n")
        guard let opening = firstUnescapedDollarDisplayDelimiterRange(
            in: remaining
        ) else {
            return false
        }
        let tail = String(remaining[opening.upperBound...])
        return firstUnescapedDollarDisplayDelimiterRange(in: tail) != nil
    }

    nonisolated static func isHighConfidenceDollarDisplayMathBody(
        _ body: String
    ) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: isCJKScalar),
              containsMathRelation(trimmed) else {
            return false
        }
        return true
    }

    nonisolated static func containsUnescapedDollarDisplayDelimiter(
        _ source: String
    ) -> Bool {
        firstUnescapedDollarDisplayDelimiterRange(in: source) != nil
    }

    nonisolated static func firstUnescapedDollarDisplayDelimiterRange(
        in source: String
    ) -> Range<String.Index>? {
        var index = source.startIndex
        while index < source.endIndex {
            guard source[index] == "$" else {
                index = source.index(after: index)
                continue
            }
            let second = source.index(after: index)
            guard second < source.endIndex, source[second] == "$" else {
                index = second
                continue
            }

            var slashCount = 0
            var cursor = index
            while cursor > source.startIndex {
                let previous = source.index(before: cursor)
                guard source[previous] == "\\" else { break }
                slashCount += 1
                cursor = previous
            }
            let upperBound = source.index(after: second)
            if slashCount.isMultiple(of: 2) {
                return index..<upperBound
            }
            index = upperBound
        }
        return nil
    }

    nonisolated static func displayMathOpeningRange(
        in line: String
    ) -> Range<String.Index>? {
        var index = line.startIndex
        while index < line.endIndex {
            if let delimiter = escapedDisplayMathDelimiter(
                in: line,
                at: index
            ), delimiter.bracket == "[" {
                return delimiter.range
            }
            index = line.index(after: index)
        }
        return nil
    }

    /// Whether `trimmed` ends a display formula that lost its closer, given
    /// the formula body received so far. Inside an unfinished TeX environment
    /// a CJK branch label (`收敛, & p > 1`), a blank row or a list-shaped row
    /// still belongs to the formula; only a hard Markdown boundary -- heading
    /// or thematic break -- ends it, so a never-closed `\begin` cannot absorb
    /// the rest of the answer.
    nonisolated private static func endsUnclosedDisplayMath(
        at trimmed: String,
        formulaBody: String
    ) -> Bool {
        if isHardMarkdownDisplayBoundaryLine(trimmed) { return true }
        guard isDisplayMathRecoveryBoundaryLine(trimmed) else { return false }
        return !hasUnclosedTeXEnvironment(in: formulaBody)
    }

    nonisolated private static func isDisplayMathRecoveryBoundaryLine(
        _ trimmed: String
    ) -> Bool {
        if trimmed.isEmpty { return true }
        if isHardMarkdownDisplayBoundaryLine(trimmed) { return true }
        if isOperatorLedFormulaContinuationLine(trimmed) { return false }
        if trimmed.hasPrefix("#")
            || trimmed.hasPrefix(">")
            || trimmed.hasPrefix("- ")
            || trimmed.hasPrefix("* ")
            || trimmed.hasPrefix("+ ")
            || trimmed.range(
                of: #"^\d+[.)]\s+"#,
                options: .regularExpression
            ) != nil {
            return true
        }
        return trimmed.unicodeScalars.contains(where: isCJKScalar)
            && !trimmed.contains(#"\text{"#)
    }

    /// `+ \sum_{i=1}^{m}\lambda_i g_i` inside `\[ … \]` is the next row of
    /// the formula, not a list item: a TeX command follows the marker. Read
    /// as a list, it closed a GPT-OSS display early while streaming and the
    /// append-only ledger kept that shape after the real `\]` arrived.
    ///
    /// A row that opens with a TeX command is formula too, even with CJK in
    /// it: `\frac{\partial L}{\partial \lambda_i}=0\;(即\;g_i=0)` closed
    /// the same display one row early.
    ///
    /// The command need not come first: `+ c+\frac{b^2}{4a}.` is a row as
    /// much as `+ \sum…` is (2026-09-25). A list item written after a
    /// forgotten closer puts its TeX between dollars, so a row with a `$`
    /// stays a list item.
    nonisolated private static func isOperatorLedFormulaContinuationLine(
        _ trimmed: String
    ) -> Bool {
        if startsWithTeXCommand(trimmed) { return true }
        guard let marker = trimmed.first, "+-*".contains(marker) else {
            return false
        }
        let rest = trimmed.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
        // `- \alpha 是学习率` is still a list item; CJK inside `\text{}` is
        // formula text, as in isDisplayMathRecoveryBoundaryLine.
        return (startsWithTeXCommand(rest) || hasLaterTeXFormulaSyntax(rest))
            && (!rest.unicodeScalars.contains(where: isCJKScalar)
                || rest.contains(#"\text{"#))
    }

    /// A control word of two or more letters and a brace or script, with no
    /// dollar or backtick: `c+\frac{b^2}{4a}`, not `用 \n 换行`,
    /// `C:\Users\Name` or a list item whose TeX sits between dollars.
    nonisolated private static func hasLaterTeXFormulaSyntax<S: StringProtocol>(
        _ rest: S
    ) -> Bool {
        let text = String(rest)
        guard !text.contains("$"), !text.contains("`") else { return false }
        return text.range(of: #"\\[A-Za-z]{2,}"#, options: .regularExpression) != nil
            && text.contains(where: { "{^_".contains($0) })
    }

    /// The last streamed line, if it could still turn out to be a row such
    /// as `+ c+\frac{b^2}{4a}.`: led by `+`, `-` or `*` and not yet a row.
    nonisolated private static func mayStillBecomeOperatorLedFormulaRow(
        _ trimmed: String
    ) -> Bool {
        guard let marker = trimmed.first, "+-*".contains(marker) else {
            return false
        }
        return !isHardMarkdownDisplayBoundaryLine(trimmed)
    }

    nonisolated private static func isHardMarkdownDisplayBoundaryLine<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let line = String(source)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line.range(
            of: #"^#{1,6}\s+\S"#,
            options: .regularExpression
        ) != nil
            || line.range(
                of: #"^(?:-{3,}|_{3,}|\*{3,})[ \t]*$"#,
                options: .regularExpression
            ) != nil
    }

    nonisolated private static func isHighConfidenceUndelimitedMatrix(
        _ body: String
    ) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("$"),
              !trimmed.hasPrefix(#"\["#),
              // A matrix already inside `$…$` is delimited; wrapping its line
              // made a list item's words one display formula (answer 1375).
              !containsUnescapedDollar(trimmed),
              containsMathRelation(trimmed) else {
            return false
        }
        return matrixEnvironmentNames.contains { environment in
            trimmed.contains("\\begin{\(environment)}")
                && trimmed.contains("\\end{\(environment)}")
        }
    }

    /// Whether `source` has a `$` that an odd run of backslashes does not
    /// escape.
    nonisolated private static func containsUnescapedDollar(_ source: String) -> Bool {
        var slashCount = 0
        for character in source {
            if character == "$", slashCount.isMultiple(of: 2) { return true }
            slashCount = character == "\\" ? slashCount + 1 : 0
        }
        return false
    }

    /// Promote only a complete physical line. SwiftMath is a typesetter, not
    /// a Markdown/TeX intent detector, so malformed provider source must be
    /// classified before it reaches the dependency.
    nonisolated private static func isHighConfidenceUndelimitedDisplayEquation(
        _ line: String
    ) -> Bool {
        guard !line.isEmpty,
              !line.hasPrefix("$"),
              !line.hasPrefix(#"\["#),
              !line.hasPrefix(#"\]"#),
              !line.hasPrefix("|"),
              !line.hasPrefix("- "),
              !line.hasPrefix("* "),
              !line.hasPrefix("+ "),
              !line.hasPrefix(">"),
              !line.unicodeScalars.contains(where: isCJKScalar),
              let relation = line.firstIndex(of: "=") else {
            return false
        }

        let lhs = line[..<relation].trimmingCharacters(in: .whitespaces)
        guard isStrictStandaloneMathLeftHandSide(lhs) else { return false }

        let rhsStart = line.index(after: relation)
        let rhs = line[rhsStart...].trimmingCharacters(in: .whitespaces)
        guard !rhs.isEmpty else { return false }

        // Requiring a structural TeX/math signal on the RHS avoids changing
        // assignments, headings, tables, prices, and ordinary prose that
        // merely contain an equals sign.
        let structuralSignals = [
            #"\frac"#, #"\dfrac"#, #"\tfrac"#, #"\sum"#, #"\prod"#,
            #"\begin{"#, #"\mathbb"#, #"\lambda"#, #"\Sigma"#,
            #"\widetilde"#, #"\tilde"#, #"\hat"#, #"\bar"#,
            #"\mu"#, #"\sigma"#, "^", "_", "∑", "Σ", "λ", "μ",
            "σ", "∈", "ℝ", "≤", "≥", "‖"
        ]
        return structuralSignals.contains { rhs.contains($0) }
    }

    nonisolated private static func isStrictStandaloneMathLeftHandSide(
        _ lhs: String
    ) -> Bool {
        guard !lhs.isEmpty, lhs.count <= 28 else { return false }
        return lhs.range(
            // Do not accept an arbitrary identifier here. A broad word-like
            // LHS (`Version =`, `Result =`) makes the streaming committer hold
            // an entire ordinary physical line until its newline arrives.
            // Single mathematical symbols plus a small conventional equation
            // vocabulary cover the recovered provider formulas without
            // delaying ordinary prose.
            of: #"^(?:(?:MSE|EVR|PCA|SVD|Explained(?:_?[A-Za-z])?|Cumulative(?:\([A-Za-z]\))?)|[A-Za-zΣ](?:_(?:\{[A-Za-z0-9]+\}|[A-Za-z0-9]+|\([A-Za-z0-9]+\)))?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?|\\(?:bar|hat|tilde|widetilde)\{[A-Za-z](?:_\{?[A-Za-z0-9]+\}?)?\})$"#,
            options: .regularExpression
        ) != nil
    }

    nonisolated static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
             0x20000...0x2FA1F:
            true
        default:
            false
        }
    }

    nonisolated static func containsMathRelation(_ text: String) -> Bool {
        text.contains("=")
            || text.contains(#"\in"#)
            || text.contains("∈")
            || text.contains(#"\ge"#)
            || text.contains(#"\le"#)
    }

    nonisolated private static let matrixEnvironmentNames = [
        "bmatrix", "pmatrix", "vmatrix", "Vmatrix", "matrix"
    ]
}
