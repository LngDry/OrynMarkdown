import Foundation
import OrynSwiftMath

/// LaTeX that SwiftMath 1.7.3 rejects, rewritten into what it can draw.
///
/// One unknown command rejects the whole formula, which then falls back to
/// Unicode text with its commands spelled out (`\ce2H2 + O2 -> 2H2O`,
/// `\stackrel?=`). A stress-test answer (2026-09-23) lost 20 of its
/// 81 formulas this way. Each rewrite below targets a construct SwiftMath
/// rejects outright, so no formula that renders today changes.
///
/// Characters written into the source are not an option for the missing
/// symbols: SwiftMath's parser drops every character outside its small
/// Latin/Cyrillic set (`∬ ∯ ∴ ∵ ∄ ∁`) without an error, although Latin
/// Modern Math has the glyphs. Replacements are built from registered
/// commands: SwiftMath's own, some of them approximations noted where they
/// are made, or the relations in `AssistantSwiftMathSymbols`.
///
/// Presentation-only: the provider source and the Unicode fallback keep the
/// original spelling.
nonisolated enum AssistantSwiftMathCompatibility {
    static func rewrite(_ source: String) -> String {
        guard source.contains("\\") else { return source }
        var result = rewritingTabularEnvironments(in: source)
        for (regex, template) in renames {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..<result.endIndex, in: result),
                withTemplate: template
            )
        }
        result = rewritingArgumentCommands(in: result)
        return AssistantSwiftMathSymbols.replacingNegations(in: result) {
            AssistantSwiftMathSymbols.negatedCommand[$0].map { "\\" + $0 + " " }
        }
    }

    private static let renames: [(NSRegularExpression, String)] = [
        (#"\\[dt]binom(?![A-Za-z])"#, #"\\binom"#),
        // Repeated integral signs are the usual stand-in for the dedicated
        // glyphs, which the font lacks.
        (#"\\iiint(?![A-Za-z])"#, #"\\int\\int\\int"#),
        (#"\\iint(?![A-Za-z])"#, #"\\int\\int"#),
        (#"\\oiint(?![A-Za-z])"#, #"\\oint\\oint"#),
        (#"\\nexists(?![A-Za-z])"#, #"\\neg\\exists"#),
        // ∁ is drawn as a sans-serif C.
        (#"\\complement(?![A-Za-z])"#, #"\\mathsf{C}"#),
        (#"\\varnothing(?![A-Za-z])"#, #"\\emptyset"#),
        (#"\\longmapsto(?![A-Za-z])"#, #"\\mapsto"#),
        (#"\\[lr]vert(?![A-Za-z])"#, #"\\vert"#),
        // Rules between rows and columns have no equivalent; the cells stay.
        (#"\\hline(?![A-Za-z])"#, ""),
        (#"\\begin\s*\{smallmatrix\}"#, #"\\begin{matrix}"#),
        (#"\\end\s*\{smallmatrix\}"#, #"\\end{matrix}"#),
    ].map { pattern, template in
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            fatalError("AssistantSwiftMathCompatibility: invalid pattern \(pattern)")
        }
        return (regex, template)
    }

    // MARK: - Tabular environments

    /// `array` and `gathered` say how their columns align, and SwiftMath has
    /// neither. They used to become `matrix`, which centres every column,
    /// puts an 18mu gap between columns and sets the cells in text style: a
    /// derivation written `\begin{array}{rl} T &= … \\ &= …` lost its
    /// aligned equals signs, its right-hand sides centred under each other
    /// (2026-10-01). Each is now spelled with the SwiftMath
    /// environment that aligns the same way; only real tables and matrices
    /// stay `matrix`. An `aligned` with more than two columns, which
    /// SwiftMath rejects, becomes side-by-side pairs.
    private static func rewritingTabularEnvironments(in source: String) -> String {
        guard source.contains("\\begin") else { return source }
        var result = environmentSpellingRegex.stringByReplacingMatches(
            in: source,
            range: NSRange(source.startIndex..<source.endIndex, in: source),
            withTemplate: #"\\$1{$2}"#
        )
        result = rewritingEnvironments(named: "array", in: result, rewritingArray)
        result = rewritingEnvironments(named: "gathered", in: result) { environment in
            let rows = tabularRows(environment.body)
            let body = environment.body
            if rows.contains(where: { $0.cells.count > 1 }) {
                return #"\begin{matrix}"# + body + #"\end{matrix}"#
            }
            return #"\begin{gather}"# + body + #"\end{gather}"#
        }
        result = rewritingEnvironments(named: "aligned", in: result) { environment in
            let written = tabularRows(environment.body)
            let rows = movingTrailingSpace(written)
            let columns = rows.map(\.cells.count).max() ?? 0
            if columns == 1 {
                // No `&` at all: LaTeX sets the rows in the first column,
                // which is right-aligned. SwiftMath wants its two columns.
                return #"\begin{aligned}"#
                    + rows.map { $0.cells[0] + "&" + $0.separator }.joined()
                    + #"\end{aligned}"#
            }
            guard columns > 2 else {
                guard rows != written else { return nil }
                return alignedEnvironment(rows)
            }
            let pairs = (columns + 1) / 2
            return (0..<pairs).map { pair in
                #"\begin{aligned}"#
                    + rows.map { row in
                        let left = row.cells.indices.contains(2 * pair) ? row.cells[2 * pair] : ""
                        let right = row.cells.indices.contains(2 * pair + 1) ? row.cells[2 * pair + 1] : ""
                        return left + "&" + right + row.separator
                    }.joined()
                    + #"\end{aligned}"#
            }.joined(separator: #"\qquad "#)
        }
        return result
    }

    private struct TabularEnvironment {
        /// The column specification of an `array`, `nil` for the others.
        var columns: [Character]?
        var body: String
        /// `\left\{` just before and `\right.` just after: a piecewise
        /// definition written with `array`.
        var isBraceOpened: Bool
    }

    private struct TabularRow: Equatable {
        var cells: [String]
        /// The `\\` (with any `[4pt]`) that ended the row; empty for the last.
        var separator: String
    }

    private static func rewritingArray(_ environment: TabularEnvironment) -> String? {
        guard let columns = environment.columns else { return nil }
        let body = environment.body
        let rows = tabularRows(body)
        func aligned(_ rows: [TabularRow]) -> String {
            alignedEnvironment(movingTrailingSpace(rows))
        }
        if environment.isBraceOpened, columns.count == 2, columns[0] == "l" {
            return #"\begin{cases}"# + body + #"\end{cases}"#
        }
        switch String(columns) {
        case "rl":
            return aligned(rows)
        case "rcl", "lcl", "rcr":
            // `a &=& b`: the middle column holds the relation, so it joins
            // the right-hand side as in `aligned`, where TeX spaces it.
            let isRelationColumn = rows.allSatisfy { row in
                row.cells.count < 2
                    || row.cells[1].trimmingCharacters(in: .whitespacesAndNewlines)
                        .range(of: #"^(?:|[=<>]|:=|\\[A-Za-z]+)$"#, options: .regularExpression) != nil
            }
            guard isRelationColumn, rows.allSatisfy({ $0.cells.count <= 3 }) else { break }
            return aligned(rows.map { row in
                var merged = row
                if row.cells.count == 3 {
                    merged.cells = [row.cells[0], row.cells[1] + " " + row.cells[2]]
                }
                return merged
            })
        case "l" where rows.allSatisfy({ $0.cells.count == 1 }):
            return aligned(rows.map { TabularRow(cells: ["", $0.cells[0]], separator: $0.separator) })
        case "r" where rows.allSatisfy({ $0.cells.count == 1 }):
            return aligned(rows.map { TabularRow(cells: [$0.cells[0], ""], separator: $0.separator) })
        case "c" where rows.allSatisfy({ $0.cells.count == 1 }):
            return #"\begin{gather}"# + body + #"\end{gather}"#
        default:
            break
        }
        return #"\begin{matrix}"# + body + #"\end{matrix}"#
    }

    private static func alignedEnvironment(_ rows: [TabularRow]) -> String {
        #"\begin{aligned}"#
            + rows.map { $0.cells.joined(separator: "&") + $0.separator }.joined()
            + #"\end{aligned}"#
    }

    /// SwiftMath drops the spacing that ends a cell, so `\max_{w} \quad & w^T S
    /// w` drew `\max_{w}` against `w^T S w` (2026-10-01). The same space at the
    /// start of the next cell is drawn, which is where TeX puts it too.
    private static func movingTrailingSpace(_ rows: [TabularRow]) -> [TabularRow] {
        rows.map { row in
            var row = row
            for column in row.cells.indices.dropLast() {
                let cell = row.cells[column]
                guard let space = cell.range(of: trailingSpaceRegex, options: .regularExpression),
                      !space.isEmpty else { continue }
                row.cells[column] = String(cell[..<space.lowerBound])
                row.cells[column + 1] = cell[space].trimmingCharacters(in: .whitespacesAndNewlines)
                    + " " + row.cells[column + 1]
            }
            return row
        }
    }

    private static let trailingSpaceRegex = #"(?:\s*(?:\\(?:qquad|quad)(?![A-Za-z])|\\[,;:! ]|~))+\s*$"#

    /// Replaces each `\begin{name}…\end{name}`, innermost first, with what
    /// `transform` returns (`nil` keeps it). An unbalanced environment is
    /// left for SwiftMath to reject as before.
    private static func rewritingEnvironments(
        named name: String,
        in source: String,
        _ transform: (TabularEnvironment) -> String?
    ) -> String {
        let open = "\\begin{" + name + "}"
        let close = "\\end{" + name + "}"
        var result = source
        // A UTF-16 offset, not an index: indices do not survive a mutation.
        var searchEnd = result.utf16.count
        // The last opener is innermost or stands alone, so its closer is the
        // first one after it; rewriting from the back leaves the text before
        // it, where the search continues, unchanged.
        while let start = result.range(
            of: open,
            options: .backwards,
            range: result.startIndex..<String.Index(utf16Offset: searchEnd, in: result)
        ) {
            searchEnd = start.lowerBound.utf16Offset(in: result)
            guard let end = result.range(of: close, range: start.upperBound..<result.endIndex) else {
                continue
            }
            var bodyStart = start.upperBound
            var columns: [Character]?
            if name == "array" {
                guard let (specification, afterSpecification) = group(in: result, at: bodyStart),
                      let parsed = columnLetters(specification) else { continue }
                columns = parsed
                bodyStart = afterSpecification
            }
            var replaced = start.lowerBound..<end.upperBound
            let before = result[..<start.lowerBound]
            let after = result[end.upperBound...]
            let leftBrace = before.range(of: #"\\left\s*\\(?:\{|lbrace)\s*$"#, options: .regularExpression)
            let rightDot = after.range(of: #"^\s*\\right\s*\."#, options: .regularExpression)
            let environment = TabularEnvironment(
                columns: columns,
                body: String(result[bodyStart..<end.lowerBound]),
                isBraceOpened: leftBrace != nil && rightDot != nil
            )
            guard let rewritten = transform(environment) else { continue }
            if rewritten.hasPrefix(#"\begin{cases}"#), let leftBrace, let rightDot {
                replaced = leftBrace.lowerBound..<rightDot.upperBound
                searchEnd = leftBrace.lowerBound.utf16Offset(in: result)
            }
            result.replaceSubrange(replaced, with: rewritten)
        }
        return result
    }

    /// `{r@{}l|c}` as `r l c`; `p{3cm}` counts as `l`, `*{2}{c}` expands.
    /// `nil` for anything else, which keeps the `matrix` fallback.
    private static func columnLetters(_ specification: String) -> [Character]? {
        var letters: [Character] = []
        var index = specification.startIndex
        while index < specification.endIndex {
            let character = specification[index]
            index = specification.index(after: index)
            switch character {
            case "l", "c", "r":
                letters.append(character)
            case " ", "|":
                continue
            case "@", "!", ">", "<", "p", "m", "b":
                guard let (_, next) = group(in: specification, at: index) else { return nil }
                index = next
                if "pmb".contains(character) { letters.append("l") }
            case "*":
                guard let (count, afterCount) = group(in: specification, at: index),
                      let times = Int(count.trimmingCharacters(in: .whitespaces)),
                      (1...16).contains(times),
                      let (repeated, next) = group(in: specification, at: afterCount),
                      let inner = columnLetters(repeated) else { return nil }
                letters += Array(repeating: inner, count: times).flatMap { $0 }
                index = next
            default:
                return nil
            }
        }
        return letters.isEmpty ? nil : letters
    }

    /// The braced group starting at `index` (after spaces): its content and
    /// the index after its `}`.
    private static func group(in text: String, at index: String.Index) -> (String, String.Index)? {
        var index = index
        while index < text.endIndex, text[index] == " " { index = text.index(after: index) }
        guard index < text.endIndex, text[index] == "{" else { return nil }
        var depth = 0
        var cursor = index
        while cursor < text.endIndex {
            if text[cursor] == "\\" {
                cursor = text.index(after: cursor)
                if cursor < text.endIndex { cursor = text.index(after: cursor) }
                continue
            }
            if text[cursor] == "{" { depth += 1 }
            if text[cursor] == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(text[text.index(after: index)..<cursor]), text.index(after: cursor))
                }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    /// Rows and cells of a tabular body, split only at its own `\\` and `&`:
    /// not inside braces or a nested environment, and not at `\&`.
    private static func tabularRows(_ body: String) -> [TabularRow] {
        var rows: [TabularRow] = []
        var cells: [String] = []
        var cell = ""
        var depth = 0
        let characters = Array(body)
        var index = 0
        func startsWith(_ word: String, at position: Int) -> Bool {
            let word = Array(word)
            return position + word.count <= characters.count
                && Array(characters[position..<position + word.count]) == word
        }
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "\\", depth == 0 {
                    var end = index + 2
                    var probe = end
                    while probe < characters.count, characters[probe] == " " { probe += 1 }
                    if probe < characters.count, characters[probe] == "[",
                       let close = characters[probe...].firstIndex(of: "]") {
                        end = close + 1
                    }
                    cells.append(cell)
                    rows.append(TabularRow(cells: cells, separator: String(characters[index..<end])))
                    cells = []
                    cell = ""
                    index = end
                    continue
                }
                if startsWith(#"\begin{"#, at: index) { depth += 1 }
                if startsWith(#"\end{"#, at: index) { depth -= 1 }
                cell.append(character)
                cell.append(next)
                index += 2
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth -= 1 }
            if character == "&", depth == 0 {
                cells.append(cell)
                cell = ""
            } else {
                cell.append(character)
            }
            index += 1
        }
        cells.append(cell)
        if !(cells.count == 1 && cells[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            rows.append(TabularRow(cells: cells, separator: ""))
        }
        return rows
    }

    private static let environmentSpellingRegex: NSRegularExpression = {
        let pattern = #"\\(begin|end)\s*\{\s*(array|gathered|aligned)\s*\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            fatalError("AssistantSwiftMathCompatibility: invalid pattern \(pattern)")
        }
        return regex
    }()

    // MARK: - Commands with arguments

    private static let argumentCommands = [
        "stackrel", "overset", "underset", "overbrace", "ce", "cfrac",
        "xrightarrow", "xleftarrow",
    ]

    private static func rewritingArgumentCommands(in source: String) -> String {
        let characters = Array(source)
        var result = ""
        var index = 0
        while index < characters.count {
            guard characters[index] == "\\",
                  let (name, afterName) = controlWord(in: characters, at: index),
                  argumentCommands.contains(name),
                  let rewritten = rewrite(name, in: characters, from: afterName) else {
                result.append(characters[index])
                index += 1
                continue
            }
            result += rewritten.text
            index = rewritten.end
        }
        return result
    }

    private static func rewrite(
        _ name: String,
        in characters: [Character],
        from start: Int
    ) -> (text: String, end: Int)? {
        switch name {
        case "stackrel", "overset", "underset":
            // Nothing can sit above or below an arbitrary symbol, so the
            // annotation becomes a script beside it: `=^{?}`. A big operator
            // such as `\lim` still takes it underneath in display style.
            guard let annotation = argument(in: characters, at: start),
                  let base = argument(in: characters, at: annotation.end) else {
                return nil
            }
            let script = name == "underset" ? "_" : "^"
            return (
                rewritingArgumentCommands(in: base.asBase)
                    + script + "{" + rewritingArgumentCommands(in: annotation.content) + "}",
                base.end
            )
        case "overbrace":
            // Like `\underbrace`: SwiftMath has no brace, so the body is
            // overlined and a label is kept as its superscript.
            guard let body = argument(in: characters, at: start) else { return nil }
            let content = rewritingArgumentCommands(in: body.content)
            let cursor = skippingSpaces(in: characters, from: body.end)
            if cursor < characters.count, characters[cursor] == "^",
               let label = argument(in: characters, at: cursor + 1) {
                return (
                    #"\overline{"# + content + "}^{"
                        + rewritingArgumentCommands(in: label.content) + "}",
                    label.end
                )
            }
            return ("{" + content + "}", body.end)
        case "cfrac":
            // A continued fraction keeps every level at full size, which is
            // the difference from nested `\frac`.
            guard let numerator = argument(in: characters, at: start),
                  let denominator = argument(in: characters, at: numerator.end) else {
                return nil
            }
            return (
                #"\frac{\displaystyle "# + rewritingArgumentCommands(in: numerator.content)
                    + #"}{\displaystyle "# + rewritingArgumentCommands(in: denominator.content) + "}",
                denominator.end
            )
        case "ce":
            guard let formula = argument(in: characters, at: start) else { return nil }
            return (chemistry(formula.content), formula.end)
        case "xrightarrow", "xleftarrow":
            // `\xrightarrow[below]{above}`: a long arrow that takes its
            // labels above and below in display style, beside it inline. The
            // arrow keeps its length; TeX would stretch it under a wide label.
            // The thick spaces are a relation's, which the operator class the
            // limits need does not get.
            var cursor = skippingSpaces(in: characters, from: start)
            var below: String?
            if cursor < characters.count, characters[cursor] == "[" {
                guard let close = closingBracket(in: characters, from: cursor) else { return nil }
                below = String(characters[(cursor + 1)..<close])
                cursor = close + 1
            }
            guard let above = argument(in: characters, at: cursor), above.wasBraced else {
                return nil
            }
            var text = #"\;\oryn"# + name
            if !above.content.trimmingCharacters(in: .whitespaces).isEmpty {
                text += "^{" + rewritingArgumentCommands(in: above.content) + "}"
            }
            if let below, !below.trimmingCharacters(in: .whitespaces).isEmpty {
                text += "_{" + rewritingArgumentCommands(in: below) + "}"
            }
            return (text + #"\;"#, above.end)
        default:
            return nil
        }
    }

    // MARK: - mhchem subset

    /// `\ce{2H2 + O2 -> 2H2O}`: upright element symbols, subscript counts,
    /// leading coefficients, charges, states and the common arrows. Enough
    /// for equations; anything else passes through as math.
    static func chemistry(_ formula: String) -> String {
        let arrows: [(String, String)] = [
            ("<=>", #"\leftrightarrow"#), ("<->", #"\leftrightarrow"#),
            ("->", #"\rightarrow"#), ("<-", #"\leftarrow"#),
        ]
        let characters = Array(formula)
        var output = ""
        var index = 0
        var startsSpecies = true
        var letters = ""
        func flushLetters() {
            guard !letters.isEmpty else { return }
            output += #"\mathrm{"# + letters + "}"
            letters = ""
        }
        while index < characters.count {
            let rest = String(characters[index...])
            if let arrow = arrows.first(where: { rest.hasPrefix($0.0) }) {
                flushLetters()
                output += " " + arrow.1 + " "
                index += arrow.0.count
                startsSpecies = true
                continue
            }
            let character = characters[index]
            if character.isLetter {
                letters.append(character)
                startsSpecies = false
                index += 1
                continue
            }
            flushLetters()
            if character.isNumber {
                var digits = ""
                while index < characters.count, characters[index].isNumber {
                    digits.append(characters[index])
                    index += 1
                }
                output += startsSpecies ? digits : "_{" + digits + "}"
                startsSpecies = false
                continue
            }
            if character == "^" {
                index += 1
                if let charge = argument(in: characters, at: index) {
                    output += "^{" + charge.content + "}"
                    index = charge.end
                } else {
                    var charge = ""
                    while index < characters.count,
                          characters[index].isNumber || "+-".contains(characters[index]) {
                        charge.append(characters[index])
                        index += 1
                    }
                    output += "^{" + charge + "}"
                }
                continue
            }
            if character.isWhitespace || character == "+" {
                startsSpecies = true
            }
            output.append(character)
            index += 1
        }
        flushLetters()
        return output
    }

    // MARK: - Reading TeX

    private struct Argument {
        let content: String
        let end: Int
        let wasBraced: Bool

        /// A single token keeps its own spacing class (`=` stays a
        /// relation); a longer base is grouped so the script attaches to it.
        var asBase: String {
            wasBraced && content.count > 1 && !isSingleControlWord
                ? "{" + content + "}"
                : content
        }

        private var isSingleControlWord: Bool {
            content.range(of: #"^\\[A-Za-z]+$"#, options: .regularExpression) != nil
        }
    }

    private static func controlWord(
        in characters: [Character],
        at index: Int
    ) -> (String, Int)? {
        var end = index + 1
        while end < characters.count, characters[end].isASCII, characters[end].isLetter {
            end += 1
        }
        guard end > index + 1 else { return nil }
        return (String(characters[(index + 1)..<end]), end)
    }

    /// The `]` that closes the optional argument opened at `index`, past
    /// any nested group.
    private static func closingBracket(in characters: [Character], from index: Int) -> Int? {
        var depth = 0
        var cursor = index + 1
        while cursor < characters.count {
            switch characters[cursor] {
            case "\\":
                cursor += 1
            case "{":
                depth += 1
            case "}":
                depth -= 1
            case "]" where depth == 0:
                return cursor
            default:
                break
            }
            cursor += 1
        }
        return nil
    }

    private static func skippingSpaces(in characters: [Character], from index: Int) -> Int {
        var cursor = index
        while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
        return cursor
    }

    /// One TeX argument: a balanced `{…}` group, a control word, or one
    /// character.
    private static func argument(in characters: [Character], at index: Int) -> Argument? {
        let start = skippingSpaces(in: characters, from: index)
        guard start < characters.count else { return nil }
        if characters[start] == "{" {
            var depth = 0
            var cursor = start
            while cursor < characters.count {
                switch characters[cursor] {
                case "\\":
                    cursor += 1
                case "{":
                    depth += 1
                case "}":
                    depth -= 1
                    if depth == 0 {
                        return Argument(
                            content: String(characters[(start + 1)..<cursor]),
                            end: cursor + 1,
                            wasBraced: true
                        )
                    }
                default:
                    break
                }
                cursor += 1
            }
            return nil
        }
        if characters[start] == "\\",
           let (name, end) = controlWord(in: characters, at: start) {
            return Argument(content: "\\" + name, end: end, wasBraced: false)
        }
        guard characters[start] != "}" else { return nil }
        return Argument(content: String(characters[start]), end: start + 1, wasBraced: false)
    }
}

/// Relations SwiftMath 1.7.3 does not define, registered as commands whose
/// atom is the Unicode relation: `\preceq` (2026-10-01), `\therefore`
/// (formerly drawn as ⇒), and the negations `\not X` is rewritten to.
/// Latin Modern Math has every glyph here; each was rendered to an image and
/// spaced like SwiftMath's own `\prec` before it was listed.
nonisolated enum AssistantSwiftMathSymbols {
    /// AMS names SwiftMath lacks, plus `oryn…` names for negations that have
    /// no standard command.
    static let relations: [String: String] = [
        "preceq": "≼", "succeq": "≽", "therefore": "∴", "because": "∵",
        "nless": "≮", "ngtr": "≯", "nleq": "≰", "ngeq": "≱",
        "nsim": "≁", "ncong": "≇", "nmid": "∤", "nparallel": "∦",
        "nsubseteq": "⊈", "nsupseteq": "⊉",
        "nprec": "⊀", "nsucc": "⊁", "npreceq": "⋠", "nsucceq": "⋡",
        "orynnotequiv": "≢", "orynnotapprox": "≉",
        "orynnotsubset": "⊄", "orynnotsupset": "⊅", "orynnotni": "∌",
    ]

    /// Circled and boxed operators SwiftMath lacks: `x_n \circledast y_n`
    /// fell back to Unicode text, which read it as `\circ` and `ledast`
    /// (2026-10-15).
    static let binaryOperators: [String: String] = [
        "circledast": "⊛", "circledcirc": "⊚", "circleddash": "⊝",
        "boxplus": "⊞", "boxminus": "⊟", "boxtimes": "⊠", "boxdot": "⊡",
    ]

    /// The arrows `\xrightarrow` and `\xleftarrow` become: operators with
    /// limits, so a label sits above the arrow in display style.
    static let labeledArrows: [String: String] = [
        "orynxrightarrow": "⟶", "orynxleftarrow": "⟵",
    ]

    /// The operand of `\not` and the command that replaces the pair.
    static let negatedCommand: [String: String] = [
        "=": "neq", "<": "nless", ">": "ngtr",
        #"\in"#: "notin", #"\ni"#: "orynnotni",
        #"\equiv"#: "orynnotequiv", #"\approx"#: "orynnotapprox",
        #"\sim"#: "nsim", #"\cong"#: "ncong",
        #"\le"#: "nleq", #"\leq"#: "nleq", #"\ge"#: "ngeq", #"\geq"#: "ngeq",
        #"\subset"#: "orynnotsubset", #"\supset"#: "orynnotsupset",
        #"\subseteq"#: "nsubseteq", #"\supseteq"#: "nsupseteq",
        #"\mid"#: "nmid", #"\parallel"#: "nparallel",
        #"\prec"#: "nprec", #"\succ"#: "nsucc",
        #"\preceq"#: "npreceq", #"\succeq"#: "nsucceq",
    ]

    /// The same negations as characters, for the Unicode fallback.
    static let negatedCharacter: [String: String] = negatedCommand.compactMapValues { command in
        command == "neq" ? "≠" : command == "notin" ? "∉" : relations[command]
    }

    /// `\not\equiv`, `\not=`, `\not\in`: SwiftMath has no `\not`, and one
    /// `\not` rejected the whole formula (an orthogonality `cases`,
    /// 2026-10-01). Each pair `replacement` knows is replaced; an unknown one
    /// is left for the parser to reject rather than silently lose its
    /// negation.
    static func replacingNegations(
        in source: String,
        with replacement: (String) -> String?
    ) -> String {
        guard source.contains(#"\not"#) else { return source }
        var result = source
        let range = NSRange(result.startIndex..<result.endIndex, in: result)
        for match in negationRegex.matches(in: result, range: range).reversed() {
            guard let whole = Range(match.range, in: result),
                  let operand = Range(match.range(at: 1), in: result),
                  let replaced = replacement(String(result[operand]))
            else { continue }
            result.replaceSubrange(whole, with: replaced)
        }
        return result
    }

    private static let negationRegex: NSRegularExpression = {
        let pattern = #"\\not(?![A-Za-z])\s*(\\[A-Za-z]+(?![A-Za-z])|[=<>])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            fatalError("AssistantSwiftMathSymbols: invalid pattern \(pattern)")
        }
        return regex
    }()
}

/// Chinese, Japanese and Korean text inside a formula, made to reach
/// SwiftMath's typesetter.
///
/// SwiftMath 1.7.3's parser keeps only ASCII, Cyrillic and a few accented
/// Latin letters (`MTMathAtomFactory.atom(forCharacter:)`); anything else is
/// dropped without an error, so `= \text{常数}` drew as `= .` and
/// `\text{收敛,}` in a `cases` row as a lone comma. The typesetter itself
/// draws such characters: they go into a Core Text line in the math font,
/// which falls back to the system font for glyphs it lacks. So each one is
/// spelled as a command registered with SwiftMath whose atom is that
/// character (`常`, U+5E38, becomes `\orynufodi`).
///
/// Applied after `AssistantSwiftMathSourceNormalizer`, only to the string
/// handed to SwiftMath: cache keys, copied text and the accessibility
/// label keep the original characters. A formula without these characters
/// is returned unchanged.
nonisolated enum AssistantSwiftMathCJKText {
    static func prepare(_ latex: String) -> String {
        guard latex.unicodeScalars.contains(where: isEncoded) else { return latex }
        register(Set(latex.unicodeScalars.filter(isEncoded).map(\.value)))
        var result = ""
        let scalars = Array(latex.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            guard isEncoded(scalar) else {
                result.unicodeScalars.append(scalar)
                continue
            }
            result += "\\" + commandName(scalar.value)
            // A command name runs to the first non-letter, and SwiftMath
            // skips the spaces after it: an empty group ends it instead.
            if index + 1 < scalars.count,
               scalars[index + 1].isASCII,
               scalars[index + 1].properties.isAlphabetic
                   || scalars[index + 1].properties.isWhitespace {
                result += "{}"
            }
        }
        return result
    }

    /// Runs a SwiftMath parse. The symbol table `register` writes to is
    /// read by every parse without SwiftMath's lock, so parses share this
    /// lock and a registration waits for them.
    static func parsing<Result>(_ body: () -> Result) -> Result {
        _ = registeredSymbols
        pthread_rwlock_rdlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        return body()
    }

    /// Han (with extension A), kana, Hangul syllables, CJK punctuation and
    /// full-width forms: text, never math, and dropped by the parser.
    static func isEncoded(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xFF00...0xFFEF:
            true
        default:
            false
        }
    }

    /// `orynu` and the code point in hex written with the letters a–p.
    static func commandName(_ value: UInt32) -> String {
        "orynu" + String(value, radix: 16).unicodeScalars.map { digit in
            let nibble = digit.value < 0x61 ? digit.value - 0x30 : digit.value - 0x61 + 10
            return String(Character(Unicode.Scalar(0x61 + nibble)!))
        }.joined()
    }

    private nonisolated(unsafe) static let lock: UnsafeMutablePointer<pthread_rwlock_t> = {
        let lock = UnsafeMutablePointer<pthread_rwlock_t>.allocate(capacity: 1)
        pthread_rwlock_init(lock, nil)
        return lock
    }()

    /// `AssistantSwiftMathSymbols.relations`, registered once before the
    /// first parse, under the same write lock as the CJK commands.
    private static let registeredSymbols: Void = {
        pthread_rwlock_wrlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        for (name, relation) in AssistantSwiftMathSymbols.relations {
            guard let atom = MTMathAtomFactory.atom(forCharacter: "=") else { continue }
            atom.type = .relation
            atom.nucleus = relation
            MTMathAtomFactory.add(latexSymbol: name, value: atom)
        }
        for (name, symbol) in AssistantSwiftMathSymbols.binaryOperators {
            guard let atom = MTMathAtomFactory.atom(forCharacter: "+") else { continue }
            atom.type = .binaryOperator
            atom.nucleus = symbol
            MTMathAtomFactory.add(latexSymbol: name, value: atom)
        }
        for (name, arrow) in AssistantSwiftMathSymbols.labeledArrows {
            MTMathAtomFactory.add(
                latexSymbol: name,
                value: MTMathAtomFactory.operatorWithName(arrow, limits: true)
            )
        }
    }()

    private static let registeredLock = NSLock()
    private nonisolated(unsafe) static var registered: Set<UInt32> = []

    private static func register(_ values: Set<UInt32>) {
        registeredLock.lock()
        defer { registeredLock.unlock() }
        let missing = values.subtracting(registered)
        guard !missing.isEmpty else { return }
        pthread_rwlock_wrlock(lock)
        defer { pthread_rwlock_unlock(lock) }
        for value in missing {
            // `MTMathAtom`'s initializer is internal; an ordinary atom from
            // the factory is the same object with another nucleus.
            guard let scalar = Unicode.Scalar(value),
                  let atom = MTMathAtomFactory.atom(forCharacter: "/") else { continue }
            atom.type = .ordinary
            atom.nucleus = String(scalar)
            MTMathAtomFactory.add(latexSymbol: commandName(value), value: atom)
        }
        registered.formUnion(missing)
    }
}
