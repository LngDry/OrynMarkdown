import Accelerate
import OrynSwiftMath
import SwiftUI
import UIKit

// Formula source rewritten into what SwiftMath parses (AMS spellings,
// row spacing, provider escapes).

enum AssistantSwiftMathSourceNormalizer {
    private nonisolated static let operatorNameRegex: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"\\operatorname\*?\s*\{([^{}\n]{1,48})\}"#
        ) else {
            fatalError("operatorNameRegex: invalid static pattern")
        }
        return regex
    }()
    private nonisolated static let markdownEscapedStarRegex: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?<!\\)\\\*"#
        ) else {
            fatalError("markdownEscapedStarRegex: invalid static pattern")
        }
        return regex
    }()
    private nonisolated static let rowSpacingArgumentRegex: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"\\\\\s*\[\s*[-+]?(?:\d+\.?\d*|\.\d+)\s*(?:pt|em|ex|mm|cm|in|bp|mu|pc|dd|sp)\s*\]"#
        ) else {
            fatalError("rowSpacingArgumentRegex: invalid static pattern")
        }
        return regex
    }()
    private nonisolated static let dotsRegex: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"\\dots(?![A-Za-z])"#
        ) else {
            fatalError("dotsRegex: invalid static pattern")
        }
        return regex
    }()

    /// AMS spellings SwiftMath 1.7.3 does not register, each mapped to a
    /// registered command with the same drawing. Any one of them used to
    /// reject the whole formula into the Unicode fallback, e.g.
    /// `\boldsymbol{\Lambda} = \operatorname{diag}(…)` drawn as slanted text
    /// with `λ₍d₎`. None of them renders
    /// today, so no formula that already renders changes.
    private nonisolated static let amsCompatibilityRewrites: [(NSRegularExpression, String)] = [
        // LaTeX sets uppercase Greek upright, so `\boldsymbol` of one is
        // upright bold; `\bm` would slant it.
        (#"\\boldsymbol\s*\{\s*(\\(?:Gamma|Delta|Theta|Lambda|Xi|Pi|Sigma|Upsilon|Phi|Psi|Omega))\s*\}"#, #"\\mathbf{$1}"#),
        (#"\\boldsymbol(?![A-Za-z])"#, #"\\bm"#),
        (#"\\implies(?![A-Za-z])"#, #"\\Longrightarrow"#),
        // Manual delimiter sizing that `pairingSizedDelimiters` could not
        // pair; the delimiter that follows stays. `\bigcup`, `\bigoplus`
        // and friends never match.
        (#"\\(?:Bigg|bigg|Big|big)[lrm]?(?![A-Za-z])"#, ""),
        (#"\\pmod\s*\{([^{}]*)\}"#, #"\\ (\\mathrm{mod}\\ $1)"#),
        (#"\\pmod\s+([A-Za-z0-9]+)"#, #"\\ (\\mathrm{mod}\\ $1)"#),
        (#"\\bmod(?![A-Za-z])"#, #"\\ \\mathrm{mod}\\ "#)
    ].map { pattern, template in
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            fatalError("amsCompatibilityRewrites: invalid static pattern \(pattern)")
        }
        return (regex, template)
    }

    /// Normalize provider escapes only after the parser has classified the
    /// source as display math. No ordinary Markdown text calls this function.
    /// A pure function of `source`, remembered (`AssistantMarkdownStringMemo`):
    /// every inline formula of a streamed paragraph asks again per revision.
    nonisolated static func normalize(_ source: String) -> String {
        memo.value(for: source, normalizing)
    }

    private nonisolated static let memo = AssistantMarkdownStringMemo(countLimit: 2_048)

    private nonisolated static func normalizing(_ source: String) -> String {
        var normalized = source.trimmingCharacters(in: .whitespacesAndNewlines)

        if normalized.hasPrefix("\\\\[") && normalized.hasSuffix("\\\\]") {
            normalized.removeFirst(3)
            normalized.removeLast(3)
        } else if normalized.hasPrefix("\\[") && normalized.hasSuffix("\\]") {
            normalized.removeFirst(2)
            normalized.removeLast(2)
        } else if normalized.hasPrefix("$$") && normalized.hasSuffix("$$") {
            normalized.removeFirst(2)
            normalized.removeLast(2)
        }

        let providerNormalized = AssistantMarkdownMathRenderer
            .normalizedProviderEscapes(in: normalized)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var result = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(providerNormalized)
            // SwiftMath 1.7 renders the negative thin-space control `\!` as
            // a visible exclamation mark in a few script positions. Spacing
            // controls carry no mathematical content, so drop this one at
            // the math-only boundary rather than leaking `!T` in transposes.
            // A space, not nothing: it still ends a preceding control word
            // (`\lambda\!g` must not become the unknown `\lambdag`).
            .replacingOccurrences(of: #"\!"#, with: " ")
            // A typographic apostrophe or a prime sign is a prime. SwiftMath
            // drops both without a word, so `f’(\xi)` drew as `f(\xi)`: 15
            // formulas in the 2026-10-09 library census.
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "′", with: "'")
            .replacingOccurrences(of: "″", with: "''")
            .replacingOccurrences(of: "‴", with: "'''")
            // Markdown's smart punctuation turns a formula's `...` into `…`
            // before it gets here, and SwiftMath drops `…` the same way, so
            // `0, 1,..., N-1` drew as `0, 1,, N-1` (2026-10-11 census). The
            // space ends the command before a following letter.
            .replacingOccurrences(of: "…", with: #"\ldots "#)
            .replacingOccurrences(of: "⋯", with: #"\cdots "#)
        // Providers escape a star for Markdown even inside math: `x^\*`.
        // SwiftMath has no `\*` command and rejected the whole formula, so an
        // inline one fell back to Unicode text and a display one stopped
        // drawing at `∇f(x`. A doubled `\\*` is a row break and stays.
        result = markdownEscapedStarRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..<result.endIndex, in: result),
            withTemplate: "*"
        )
        // SwiftMath has no row spacing: `\\[4pt]` broke the row and then
        // painted `[4pt]` at the start of the next one. Keep the break, drop
        // the length. Only a TeX length matches, so a row that starts with
        // an interval (`\\ [a, b]`) is left alone.
        result = rowSpacingArgumentRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..<result.endIndex, in: result),
            withTemplate: #"\\\\"#
        )
        // Constructs SwiftMath rejects outright (`\ce`, `\cfrac`, `\overset`,
        // `array`, …), rewritten into ones it draws.
        result = AssistantSwiftMathCompatibility.rewrite(result)
        // The shared math canonicalizer deliberately uses the standard AMS
        // `\operatorname{...}` spelling. Use precompiled expressions here:
        // this path runs for every display preview, but its output is exactly
        // the same renderer input as the former String replacements.
        result = operatorNameRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..<result.endIndex, in: result),
            withTemplate: #"\\mathrm{$1}"#
        )
        result = dotsRegex.stringByReplacingMatches(
            in: result,
            range: NSRange(result.startIndex..<result.endIndex, in: result),
            withTemplate: #"\\ldots"#
        )
        result = pairingSizedDelimiters(in: result)
        for (regex, template) in amsCompatibilityRewrites {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..<result.endIndex, in: result),
                withTemplate: template
            )
        }
        return paddingSingleColumnCasesRows(in: result)
    }

    /// `\Bigl( … \Bigr)` sizes a pair of delimiters by hand. SwiftMath has
    /// none of `\big`, `\Big`, `\bigg`, `\Bigg`, so they were dropped and
    /// the delimiters came out at text size: around a sum with limits,
    /// `\Biggl(\Biggl(\sum … \Biggr) … \Biggr)` showed two small parentheses
    /// that no longer enclosed anything visibly (an FFT answer, 2026-10-01).
    /// A pair whose `l` and `r` halves sit in the same group, row and cell
    /// becomes `\left … \right`, which SwiftMath sizes to what it encloses;
    /// for ordinary contents that is text size, as before. Anything else --
    /// a half without its partner, `\bigm`, a bare `\Big|` evaluation bar --
    /// is left for the plain removal after this.
    nonisolated static func pairingSizedDelimiters(in source: String) -> String {
        guard source.contains(#"\big"#) || source.contains(#"\Big"#) else {
            return source
        }
        let characters = Array(source)
        struct Sized {
            let start: Int
            let commandEnd: Int
            let isLeft: Bool
        }
        // `nil` marks a barrier: an existing `\left`, which a new pair must
        // not cross.
        var open: [(sized: Sized?, depth: Int)] = []
        var pairs: [(Sized, Sized)] = []
        var depth = 0
        var index = 0
        func dropOpen(atOrBelow level: Int) {
            while let last = open.last, last.depth >= level, last.sized != nil {
                open.removeLast()
            }
        }
        while index < characters.count {
            let character = characters[index]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                dropOpen(atOrBelow: depth)
                depth = max(0, depth - 1)
            } else if character == "&" {
                dropOpen(atOrBelow: depth)
            } else if character == "\\" {
                let next = index + 1
                guard next < characters.count else { break }
                if characters[next] == "\\" {
                    dropOpen(atOrBelow: depth)
                    index += 2
                    continue
                }
                var end = next
                while end < characters.count, characters[end].isLetter { end += 1 }
                let name = String(characters[next..<end])
                if end == next {
                    // A control symbol such as `\{` or `\|`.
                    index += 2
                    continue
                }
                switch name {
                case "begin", "end":
                    open.removeAll { $0.sized != nil }
                case "left":
                    open.append((nil, depth))
                case "right":
                    dropOpen(atOrBelow: depth)
                    if let last = open.last, last.sized == nil { open.removeLast() }
                case "bigl", "Bigl", "biggl", "Biggl", "bigr", "Bigr", "biggr", "Biggr":
                    if sizedDelimiterEnd(in: characters, from: end) != nil {
                        let sized = Sized(start: index, commandEnd: end, isLeft: name.hasSuffix("l"))
                        if sized.isLeft {
                            open.append((sized, depth))
                        } else if let last = open.last, last.depth == depth,
                                  let left = last.sized {
                            open.removeLast()
                            pairs.append((left, sized))
                        }
                    }
                default:
                    break
                }
                index = end
                continue
            }
            index += 1
        }
        guard !pairs.isEmpty else { return source }
        var replacements: [(start: Int, end: Int, text: String)] = []
        for (left, right) in pairs {
            replacements.append((left.start, left.commandEnd, #"\left"#))
            replacements.append((right.start, right.commandEnd, #"\right"#))
        }
        var result = characters
        for replacement in replacements.sorted(by: { $0.start > $1.start }) {
            result.replaceSubrange(
                replacement.start..<replacement.end,
                with: Array(replacement.text)
            )
        }
        return String(result)
    }

    /// The end of the delimiter after a sizing command, or nil when what
    /// follows is not one `\left`/`\right` accepts.
    nonisolated private static func sizedDelimiterEnd(
        in characters: [Character],
        from start: Int
    ) -> Int? {
        var index = start
        while index < characters.count, characters[index] == " " { index += 1 }
        guard index < characters.count else { return nil }
        if "()[]|./<>".contains(characters[index]) { return index + 1 }
        guard characters[index] == "\\", index + 1 < characters.count else { return nil }
        if "{}|".contains(characters[index + 1]) { return index + 2 }
        var end = index + 1
        while end < characters.count, characters[end].isLetter { end += 1 }
        let name = String(characters[(index + 1)..<end])
        let names: Set<String> = [
            "langle", "rangle", "vert", "Vert", "lvert", "rvert", "lVert", "rVert",
            "lfloor", "rfloor", "lceil", "rceil", "lbrace", "rbrace", "lbrack", "rbrack",
        ]
        return names.contains(name) ? end : nil
    }

    /// LaTeX's `cases` takes one or two columns per row; SwiftMath 1.7.3
    /// requires exactly two and rejects the whole formula with "cases
    /// environment can only have 2 columns" when a row has none. A system of
    /// equations — the common shape, `\begin{cases} eq \\ eq \end{cases}` with
    /// no conditions — therefore fell back to Unicode text, which also drops
    /// the braces, so it reached the screen as literal `\begincases …`.
    ///
    /// Giving a column-less row an empty second column is the smallest change
    /// that makes SwiftMath accept it: the environment, the brace and the
    /// left-aligned rows all stay. Converting to `\left\{\begin{matrix}` also
    /// renders, but `matrix` centres its rows, which is visibly wrong for a
    /// system whose lines differ in length.
    ///
    /// Rows that already carry a separator are left exactly as they were, so
    /// this cannot change a formula that renders today — the same property the
    /// AMS table above relies on. A row separator may carry LaTeX's optional
    /// spacing argument (`\\[4pt]`), which SwiftMath accepts once the column
    /// count is right; it is not part of the row and must survive untouched.
    nonisolated private static func paddingSingleColumnCasesRows(
        in source: String
    ) -> String {
        guard source.contains("\\begin{cases}") else { return source }
        var result = ""
        var rest = Substring(source)

        while let open = rest.range(of: "\\begin{cases}") {
            guard let close = rest.range(
                of: "\\end{cases}",
                range: open.upperBound..<rest.endIndex
            ) else { break }

            result += rest[rest.startIndex..<open.upperBound]
            let body = rest[open.upperBound..<close.lowerBound]
            result += paddedCasesBody(String(body))
            result += rest[close.lowerBound..<close.upperBound]
            rest = rest[close.upperBound...]
        }
        return result + rest
    }

    private nonisolated static func paddedCasesBody(_ body: String) -> String {
        // Split on `\\`, keeping each separator with its optional `[...]`
        // argument so the rebuilt body is byte-identical apart from the
        // columns this adds.
        let separator = try? NSRegularExpression(
            pattern: #"\\\\(\s*\[[^\]]*\])?"#
        )
        guard let separator else { return body }

        var rows: [String] = []
        var separators: [String] = []
        var cursor = body.startIndex
        let full = NSRange(body.startIndex..<body.endIndex, in: body)
        for match in separator.matches(in: body, range: full) {
            guard let range = Range(match.range, in: body) else { continue }
            rows.append(String(body[cursor..<range.lowerBound]))
            separators.append(String(body[range]))
            cursor = range.upperBound
        }
        rows.append(String(body[cursor...]))

        let padded = rows.map { row -> String in
            guard !containsColumnSeparator(row),
                  !row.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return row }
            // Append inside the row's trailing whitespace so the separator
            // that follows keeps its original spacing.
            let trimmed = row.reversed().drop { $0 == " " }.reversed()
            let trailing = row.dropFirst(trimmed.count)
            return String(trimmed) + " &" + trailing
        }

        var rebuilt = ""
        for (index, row) in padded.enumerated() {
            rebuilt += row
            if index < separators.count { rebuilt += separators[index] }
        }
        return rebuilt
    }

    /// `&` opens a column only when it is not escaped as `\&` (a literal
    /// ampersand) — and `\\&` is a row break followed by a real separator.
    private nonisolated static func containsColumnSeparator(
        _ row: String
    ) -> Bool {
        var backslashes = 0
        for character in row {
            if character == "\\" {
                backslashes += 1
            } else {
                if character == "&", backslashes % 2 == 0 { return true }
                backslashes = 0
            }
        }
        return false
    }
}
