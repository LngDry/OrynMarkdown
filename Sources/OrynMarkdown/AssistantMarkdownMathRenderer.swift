import Foundation
import UIKit

@_spi(OrynHost) public enum AssistantMarkdownMathRenderer {
    /// Produces a native TextKit representation with conventional mathematical
    /// typography. The visible glyph sequence stays deterministic so an active
    /// streaming paragraph can append without replacing its painted prefix.
    nonisolated static func renderAttributed(
        from latex: String,
        baseFont: UIFont,
        color: UIColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let rendered = renderUnicode(from: latex)
        let uprightFont = mathFont(matching: baseFont, traits: [])
        let italicFont = mathFont(matching: baseFont, traits: [.traitItalic])
        let result = NSMutableAttributedString(
            string: rendered,
            attributes: [
                .font: uprightFont,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle,
                .kern: 0.08
            ]
        )

        var utf16Location = 0
        for character in rendered {
            let length = (String(character) as NSString).length
            let range = NSRange(location: utf16Location, length: length)

            if isMathVariable(character) {
                result.addAttribute(.font, value: italicFont, range: range)
            } else if largeOperators.contains(character) {
                result.addAttribute(
                    .font,
                    value: mathFont(matching: baseFont, scale: 1.10, traits: []),
                    range: range
                )
            } else if scriptCharacters.contains(character) {
                result.addAttribute(
                    .font,
                    value: mathFont(matching: baseFont, scale: 0.90, traits: []),
                    range: range
                )
            }

            if relationAndBinaryOperators.contains(character) {
                result.addAttribute(.kern, value: 0.45, range: range)
            }
            utf16Location += length
        }

        // Named functions are upright in mathematical typesetting, even
        // though ordinary Latin variables around them remain italic.
        let renderedNSString = rendered as NSString
        for functionName in uprightFunctionNames {
            var searchRange = NSRange(location: 0, length: renderedNSString.length)
            while searchRange.length > 0 {
                let match = renderedNSString.range(of: functionName, options: [], range: searchRange)
                guard match.location != NSNotFound else { break }
                result.addAttribute(.font, value: uprightFont, range: match)
                let nextLocation = NSMaxRange(match)
                searchRange = NSRange(
                    location: nextLocation,
                    length: renderedNSString.length - nextLocation
                )
            }
        }

        let boldItalicFont = mathFont(
            matching: baseFont,
            traits: [.traitBold, .traitItalic]
        )
        for fragment in boldMathFragments(in: latex) {
            let range = renderedNSString.range(of: fragment)
            if range.location != NSNotFound {
                result.addAttribute(.font, value: boldItalicFont, range: range)
            }
        }
        return result
    }

    /// Converts a raw LaTeX string (without delimiters) into its best-effort
    /// Unicode representation.  Commands that lack a mapping are left as-is.
    /// A pure function of `latex`, remembered (`AssistantMarkdownStringMemo`):
    /// every inline formula of a streamed paragraph asks again per revision.
    public nonisolated static func renderUnicode(from latex: String) -> String {
        unicodeMemo.value(for: latex, renderingUnicode)
    }

    nonisolated private static let unicodeMemo =
        AssistantMarkdownStringMemo(countLimit: 2_048)

    nonisolated private static func renderingUnicode(from latex: String) -> String {
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(normalizedProviderEscapes(in: latex))
        // `q\not\equiv 0` read as `q\not≡ 0`: the negation is one relation.
        let negated = AssistantSwiftMathSymbols.replacingNegations(in: normalized) {
            AssistantSwiftMathSymbols.negatedCharacter[$0]
        }
        return renderUnicodeBody(from: replacingMatrixEnvironments(in: negated))
    }

    /// Some provider streams preserve the JSON escape layer inside an
    /// otherwise valid math span, producing `\\frac`, `\\lambda`, and
    /// `\\sum` as two literal backslashes. TeX interprets the first pair as
    /// a control symbol, so the command following it used to leak verbatim.
    ///
    /// Keep this repair deliberately inside the math renderer. Ordinary prose
    /// (paths, Markdown escapes, and code) never calls it. Only recognized TeX
    /// commands are collapsed; an empty/unknown command remains doubled, which
    /// preserves legitimate matrix and aligned-environment row separators.
    nonisolated static func normalizedProviderEscapes(in latex: String) -> String {
        guard latex.contains("\\\\") else {
            return latex
        }

        var result = ""
        result.reserveCapacity(latex.count)
        var index = latex.startIndex

        while index < latex.endIndex {
            guard latex[index] == "\\" else {
                result.append(latex[index])
                index = latex.index(after: index)
                continue
            }

            let secondSlash = latex.index(after: index)
            guard secondSlash < latex.endIndex, latex[secondSlash] == "\\" else {
                result.append("\\")
                index = secondSlash
                continue
            }

            let commandStart = latex.index(after: secondSlash)
            var commandEnd = commandStart
            while commandEnd < latex.endIndex, latex[commandEnd].isLetter {
                commandEnd = latex.index(after: commandEnd)
            }
            let command = String(latex[commandStart..<commandEnd])

            if isRecognizedProviderEscapedCommand(command) {
                result.append("\\")
                index = commandStart
            } else if commandStart < latex.endIndex,
                      providerEscapedControlSymbols.contains(latex[commandStart]) {
                result.append("\\")
                index = commandStart
            } else {
                // Preserve unknown doubled controls byte-for-byte. They may be
                // deliberate TeX row breaks or ordinary escaped content.
                result.append("\\")
                result.append("\\")
                index = commandStart
            }
        }

        return result
    }

    private nonisolated static let providerEscapedControlSymbols: Set<Character> = [
        "|", ",", ";", ":", "!", "{", "}", "%", "#", "_", "$"
    ]

    private nonisolated static func isRecognizedProviderEscapedCommand(
        _ command: String
    ) -> Bool {
        guard !command.isEmpty else { return false }
        if isRecognizedBareCommand(command) {
            return true
        }
        return [
            "dfrac", "tfrac", "sqrt",
            "widetilde", "widehat", "overline", "underline"
        ].contains(command)
    }

    private nonisolated static func renderUnicodeBody(from latex: String) -> String {
        var result = ""
        var index = latex.startIndex

        while index < latex.endIndex {
            if latex[index] == "\\" {
                let commandStart = index
                index = latex.index(after: index)

                // Collect consecutive letters as the command name candidate.
                var rawCommand = ""
                while index < latex.endIndex, latex[index].isLetter {
                    rawCommand.append(latex[index])
                    index = latex.index(after: index)
                }

                if rawCommand.isEmpty {
                    // TeX also has one-character control symbols such as `\,`
                    // and escaped braces. Do not leak their transport
                    // backslash into visible output.
                    if index < latex.endIndex {
                        let symbol = latex[index]
                        result.append(latexCommandMap[String(symbol)] ?? String(symbol))
                        index = latex.index(after: index)
                    }
                    continue
                }

                // \frac{a}{b} → a⁄b using the mathematical fraction slash.
                if rawCommand == "frac",
                   let fraction = resolveFraction(latex: latex, after: index) {
                    result.append(fraction.text)
                    index = fraction.endIndex
                    continue
                }

                if rawCommand == "mathbb",
                   let blackboard = resolveBlackboardGroup(latex: latex, after: index) {
                    result.append(blackboard.text)
                    index = blackboard.endIndex
                    continue
                }

                if rawCommand.hasPrefix("mathbb"), rawCommand.count > "mathbb".count {
                    let suffix = String(rawCommand.dropFirst("mathbb".count))
                    result.append(blackboardUnicode(suffix))
                    continue
                }

                if let unicode = resolveCommand(rawCommand) {
                    result.append(unicode)
                    // A space after a delimiter control word is only a TeX
                    // lexical separator. Keep the established visible spaces
                    // around operators such as `\in` and `\times`; consuming
                    // whitespace globally would collapse ordinary equations.
                    if delimiterCommandsConsumingTrailingWhitespace.contains(rawCommand) {
                        while index < latex.endIndex, latex[index].isWhitespace {
                            index = latex.index(after: index)
                        }
                    }
                } else {
                    // Unknown command — keep the raw LaTeX.
                    result.append(contentsOf: latex[commandStart..<index])
                }
                continue
            }

            if latex[index] == "{" {
                if let group = readGroup(in: latex, from: index) {
                    result.append(renderUnicode(from: group.content))
                    index = group.endIndex
                } else {
                    result.append("{")
                    index = latex.index(after: index)
                }
                continue
            }

            if latex[index] == "}" {
                result.append("}")
                index = latex.index(after: index)
                continue
            }

            if latex[index] == "_" {
                index = latex.index(after: index)
                guard let operand = readScriptOperand(in: latex, from: index) else {
                    result.append("_")
                    continue
                }
                index = operand.endIndex
                if let subbed = unicodeSubscript(operand.rendered) {
                    result.append(subbed)
                } else if isNamedLimitOperator(result) {
                    // Unicode has no reliable multi-glyph subscript run. For
                    // max/min/lim, an artificial pair of low parentheses is
                    // visually misleading (for example max₍…₎). Keep the
                    // conventional limit adjacent and readable instead.
                    if !result.hasSuffix(" ") {
                        result.append(" ")
                    }
                    result.append(operand.rendered)
                } else {
                    result.append("₍")
                    result.append(operand.rendered)
                    result.append("₎")
                }
                continue
            }

            if latex[index] == "^" {
                index = latex.index(after: index)
                guard let operand = readScriptOperand(in: latex, from: index) else {
                    result.append("^")
                    continue
                }
                index = operand.endIndex
                if let suped = unicodeSuperscript(operand.rendered) {
                    result.append(suped)
                } else {
                    result.append("⁽")
                    result.append(operand.rendered)
                    result.append("⁾")
                }
                continue
            }

            result.append(latex[index])
            index = latex.index(after: index)
        }

        return result
    }

    // MARK: - Matrix environments

    /// Render the matrix environments commonly produced by chat models before
    /// the ordinary command scanner runs. Treating `\begin` as an unknown
    /// command used to leak both environment controls while rendering only the
    /// individual cells. Unicode matrix brackets keep the result native,
    /// selectable, stable during streaming, and readable without a WebView.
    private nonisolated static func replacingMatrixEnvironments(in latex: String) -> String {
        // `aligned` and `gather` reach here as themselves since the
        // transport normalizer stopped turning them into `matrix`; their rows
        // flatten the same way.
        let environments = ["bmatrix", "pmatrix", "vmatrix", "matrix", "aligned", "gather"]
        var result = latex

        while true {
            let opening = environments.compactMap { environment -> (String, Range<String.Index>)? in
                let marker = "\\begin{\(environment)}"
                guard let range = result.range(of: marker) else { return nil }
                return (environment, range)
            }
            .min { $0.1.lowerBound < $1.1.lowerBound }

            guard let (environment, openRange) = opening else { break }
            let closeMarker = "\\end{\(environment)}"
            guard let closeRange = result.range(
                of: closeMarker,
                range: openRange.upperBound..<result.endIndex
            ) else {
                break
            }

            let body = String(result[openRange.upperBound..<closeRange.lowerBound])
            let replacement = renderMatrix(body, environment: environment)
            result.replaceSubrange(openRange.lowerBound..<closeRange.upperBound, with: replacement)
        }

        return result
    }

    private nonisolated static func renderMatrix(
        _ body: String,
        environment: String
    ) -> String {
        let rows = splitMatrixRows(body).map { row in
            splitMatrixColumns(row).map {
                renderUnicode(from: $0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        .filter { !$0.allSatisfy(\.isEmpty) }

        guard !rows.isEmpty else { return "" }
        let columnCount = rows.map(\.count).max() ?? 1
        let columnWidths = (0..<columnCount).map { column in
            rows.map { row in
                column < row.count ? row[column].count : 0
            }.max() ?? 0
        }

        let renderedRows = rows.map { row in
            (0..<columnCount).map { column in
                let value = column < row.count ? row[column] : ""
                let padding = max(0, columnWidths[column] - value.count)
                return value + String(repeating: " ", count: padding)
            }
            .joined(separator: "  ")
            .trimmingCharacters(in: .whitespaces)
        }

        guard renderedRows.count > 1 else {
            return matrixDelimiters(environment: environment, position: .single)
                .wrapping(renderedRows[0])
        }

        return renderedRows.enumerated().map { offset, row in
            let position: MatrixRowPosition = if offset == 0 {
                .top
            } else if offset == renderedRows.count - 1 {
                .bottom
            } else {
                .middle
            }
            return matrixDelimiters(environment: environment, position: position)
                .wrapping(row)
        }
        .joined(separator: "\n")
    }

    private nonisolated static func splitMatrixRows(_ body: String) -> [String] {
        var rows: [String] = []
        var current = ""
        var index = body.startIndex

        while index < body.endIndex {
            if body[index] == "\\" {
                let next = body.index(after: index)
                if next < body.endIndex, body[next] == "\\" {
                    rows.append(current)
                    current.removeAll(keepingCapacity: true)
                    index = body.index(after: next)

                    // Ignore optional TeX row spacing such as `\\[4pt]`.
                    if index < body.endIndex, body[index] == "[",
                       let spacingEnd = body[index...].firstIndex(of: "]") {
                        index = body.index(after: spacingEnd)
                    }
                    continue
                }
            }

            current.append(body[index])
            index = body.index(after: index)
        }

        rows.append(current)
        return rows
    }

    private nonisolated static func splitMatrixColumns(_ row: String) -> [String] {
        var columns: [String] = []
        var current = ""
        var braceDepth = 0

        for character in row {
            if character == "{" {
                braceDepth += 1
            } else if character == "}" {
                braceDepth = max(0, braceDepth - 1)
            }

            if character == "&", braceDepth == 0 {
                columns.append(current)
                current.removeAll(keepingCapacity: true)
            } else {
                current.append(character)
            }
        }

        columns.append(current)
        return columns
    }

    private enum MatrixRowPosition {
        case single
        case top
        case middle
        case bottom
    }

    private struct MatrixDelimiters {
        let left: String
        let right: String

        nonisolated func wrapping(_ content: String) -> String {
            "\(left) \(content) \(right)"
        }
    }

    private nonisolated static func matrixDelimiters(
        environment: String,
        position: MatrixRowPosition
    ) -> MatrixDelimiters {
        switch environment {
        case "pmatrix":
            switch position {
            case .single: return .init(left: "(", right: ")")
            case .top: return .init(left: "⎛", right: "⎞")
            case .middle: return .init(left: "⎜", right: "⎟")
            case .bottom: return .init(left: "⎝", right: "⎠")
            }
        case "vmatrix":
            return .init(left: "│", right: "│")
        case "matrix", "aligned", "gather":
            return .init(left: "", right: "")
        default:
            switch position {
            case .single: return .init(left: "[", right: "]")
            case .top: return .init(left: "⎡", right: "⎤")
            case .middle: return .init(left: "⎢", right: "⎥")
            case .bottom: return .init(left: "⎣", right: "⎦")
            }
        }
    }

    // MARK: - Command resolution

    nonisolated static func isRecognizedBareCommand(_ command: String) -> Bool {
        command == "frac"
            || command == "mathbb"
            || latexCommandMap[command] != nil
            || (command.hasPrefix("mathbb") && command.count > "mathbb".count)
    }

    nonisolated static func isBareCommandPrefix(_ command: String) -> Bool {
        guard !command.isEmpty else { return true }
        if "frac".hasPrefix(command) || "mathbb".hasPrefix(command) {
            return true
        }
        return latexCommandMap.keys.contains { $0.hasPrefix(command) }
    }

    nonisolated static func bareCommandRequiresBracedArgument(_ command: String) -> Bool {
        argumentCommands.contains(command)
    }

    /// TeX applies most styling commands to the next single token when the
    /// provider omits braces (`\mathbb R`, `\mathbf X`, `\hat x`).  Both the
    /// inline parser and the streaming source committer must agree on that
    /// boundary.  If the parser rejects the token while the committer keeps
    /// waiting for a `{`, every later paragraph is buffered and then appears
    /// in one large batch at completion.
    ///
    /// Keep the recovery deliberately narrow: only commands that normally
    /// take a braced argument get here, `\mathbb` accepts its conventional
    /// one-letter domains, and all other commands accept exactly one ASCII or
    /// mathematical letter/digit (or one recognized TeX control word). CJK
    /// prose can therefore never be swallowed as a math argument.
    nonisolated static func unbracedBareArgument(
        in text: String,
        from start: String.Index,
        command: String
    ) -> (latex: String, endIndex: String.Index)? {
        guard bareCommandRequiresBracedArgument(command) else { return nil }

        var index = start
        while index < text.endIndex, text[index].isWhitespace {
            index = text.index(after: index)
        }
        guard index < text.endIndex, text[index] != "{" else { return nil }

        if text[index] == "\\" {
            let commandStart = index
            var commandEnd = text.index(after: index)
            while commandEnd < text.endIndex, text[commandEnd].isLetter {
                commandEnd = text.index(after: commandEnd)
            }
            let nested = String(text[text.index(after: commandStart)..<commandEnd])
            guard !nested.isEmpty,
                  isRecognizedBareCommand(nested),
                  !bareCommandRequiresBracedArgument(nested) else {
                return nil
            }
            return (String(text[commandStart..<commandEnd]), commandEnd)
        }

        let atom = text[index]
        guard isSafeUnbracedMathAtom(atom, command: command) else { return nil }
        return (String(atom), text.index(after: index))
    }

    nonisolated private static func isSafeUnbracedMathAtom(
        _ character: Character,
        command: String
    ) -> Bool {
        if command == "mathbb" {
            return blackboardMap[character] != nil
        }

        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        if scalar.isASCII {
            return character.isLetter || character.isNumber
        }
        let value = scalar.value
        let isGreek = (0x0370...0x03FF).contains(value)
            || (0x1F00...0x1FFF).contains(value)
        let isMathAlphanumeric = (0x1D400...0x1D7FF).contains(value)
        return isGreek || isMathAlphanumeric
    }

    /// The Unicode of exactly this command, unlike `resolveCommand`.
    nonisolated static func symbol(ofCommand command: String) -> String? {
        latexCommandMap[command]
    }

    nonisolated static func blackboard(_ letter: String) -> String? {
        letter.first.flatMap { blackboardMap[$0] }
    }

    /// Match the longest known command prefix in `rawCommand`, emit its
    /// Unicode, and return any leftover suffix as part of the caller's result.
    private nonisolated static func resolveCommand(_ rawCommand: String) -> String? {
        // Try exact match first.
        if let unicode = latexCommandMap[rawCommand] {
            return unicode
        }

        // Longest-prefix match — e.g. "lambdai" → longest known "lambda" → "λi".
        var prefix = rawCommand
        while !prefix.isEmpty {
            prefix.removeLast()
            if let unicode = latexCommandMap[prefix] {
                let suffix = rawCommand.dropFirst(prefix.count)
                return unicode + suffix
            }
        }

        return nil
    }

    // MARK: - Two-argument commands

    private struct FractionResult {
        let text: String
        let endIndex: String.Index
    }

    private nonisolated static func resolveBlackboardGroup(
        latex: String,
        after start: String.Index
    ) -> FractionResult? {
        var index = start
        while index < latex.endIndex, latex[index].isWhitespace {
            index = latex.index(after: index)
        }
        guard let group = readGroup(in: latex, from: index) else { return nil }
        return FractionResult(
            text: blackboardUnicode(renderUnicode(from: group.content)),
            endIndex: group.endIndex
        )
    }

    private nonisolated static func blackboardUnicode(_ text: String) -> String {
        text.map { blackboardMap[$0] ?? String($0) }.joined()
    }

    private struct GroupResult {
        let content: String
        let endIndex: String.Index
    }

    private struct ScriptOperand {
        let rendered: String
        let endIndex: String.Index
    }

    private nonisolated static func resolveFraction(
        latex: String,
        after start: String.Index
    ) -> FractionResult? {
        var idx = start
        // Skip optional whitespace.
        while idx < latex.endIndex, latex[idx].isWhitespace { idx = latex.index(after: idx) }

        guard let numeratorGroup = readGroup(in: latex, from: idx) else { return nil }
        let numerator = renderUnicode(from: numeratorGroup.content)
        idx = numeratorGroup.endIndex

        // Skip optional whitespace.
        while idx < latex.endIndex, latex[idx].isWhitespace { idx = latex.index(after: idx) }

        guard let denominatorGroup = readGroup(in: latex, from: idx) else { return nil }
        let denominator = renderUnicode(from: denominatorGroup.content)
        let endIdx = denominatorGroup.endIndex

        if numerator == "1", denominator == "2" {
            return FractionResult(text: "½", endIndex: endIdx)
        }
        let visibleDenominator = denominator.count > 1 ? "(\(denominator))" : denominator
        return FractionResult(text: "\(numerator)⁄\(visibleDenominator)", endIndex: endIdx)
    }

    /// Reads a balanced TeX brace group. A first-`}` search truncates valid
    /// expressions such as `\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}` at
    /// the sum's subscript, leaving the rest as raw braces and underscores.
    private nonisolated static func readGroup(
        in latex: String,
        from start: String.Index
    ) -> GroupResult? {
        guard start < latex.endIndex, latex[start] == "{" else { return nil }

        let contentStart = latex.index(after: start)
        var index = contentStart
        var depth = 1

        while index < latex.endIndex {
            if latex[index] == "\\" {
                let next = latex.index(after: index)
                if next < latex.endIndex, latex[next] == "{" || latex[next] == "}" {
                    index = latex.index(after: next)
                    continue
                }
            }

            if latex[index] == "{" {
                depth += 1
            } else if latex[index] == "}" {
                depth -= 1
                if depth == 0 {
                    return GroupResult(
                        content: String(latex[contentStart..<index]),
                        endIndex: latex.index(after: index)
                    )
                }
            }
            index = latex.index(after: index)
        }

        return nil
    }

    /// TeX applies an unbraced subscript or superscript to one token, not to
    /// the remainder of the line. Keeping that boundary avoids `_i/\sum`
    /// being swallowed as one unstable script operand while streaming.
    private nonisolated static func readScriptOperand(
        in latex: String,
        from start: String.Index
    ) -> ScriptOperand? {
        guard start < latex.endIndex else { return nil }

        if let group = readGroup(in: latex, from: start) {
            return ScriptOperand(
                rendered: renderUnicode(from: group.content),
                endIndex: group.endIndex
            )
        }

        if latex[start] == "\\" {
            var end = latex.index(after: start)
            while end < latex.endIndex, latex[end].isLetter {
                end = latex.index(after: end)
            }
            if end == latex.index(after: start), end < latex.endIndex {
                end = latex.index(after: end)
            }
            return ScriptOperand(
                rendered: renderUnicode(from: String(latex[start..<end])),
                endIndex: end
            )
        }

        let end = latex.index(after: start)
        return ScriptOperand(
            rendered: renderUnicode(from: String(latex[start..<end])),
            endIndex: end
        )
    }

    // MARK: - Subscript / superscript helpers

    private nonisolated static func unicodeSubscript(_ text: String) -> String? {
        mappedScript(text, using: subscriptMap)
    }

    private nonisolated static func unicodeSuperscript(_ text: String) -> String? {
        mappedScript(text, using: superscriptMap)
    }

    private nonisolated static func mappedScript(
        _ text: String,
        using map: [Character: Character]
    ) -> String? {
        var result = ""
        for character in text {
            guard let mapped = map[character] else { return nil }
            result.append(mapped)
        }
        return result
    }

    private nonisolated static func isNamedLimitOperator(_ prefix: String) -> Bool {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["max", "min", "lim", "sup", "inf"].contains {
            trimmed.hasSuffix($0)
        }
    }

    // MARK: - Unicode maps

    private nonisolated static let latexCommandMap: [String: String] = {
        var map: [String: String] = [:]

        // Greek uppercase
        map["Alpha"] = "Α"; map["Beta"] = "Β"; map["Gamma"] = "Γ"
        map["Delta"] = "Δ"; map["Epsilon"] = "Ε"; map["Zeta"] = "Ζ"
        map["Eta"] = "Η"; map["Theta"] = "Θ"; map["Iota"] = "Ι"
        map["Kappa"] = "Κ"; map["Lambda"] = "Λ"; map["Mu"] = "Μ"
        map["Nu"] = "Ν"; map["Xi"] = "Ξ"; map["Omicron"] = "Ο"
        map["Pi"] = "Π"; map["Rho"] = "Ρ"; map["Sigma"] = "Σ"
        map["Tau"] = "Τ"; map["Upsilon"] = "Υ"; map["Phi"] = "Φ"
        map["Chi"] = "Χ"; map["Psi"] = "Ψ"; map["Omega"] = "Ω"

        // Greek lowercase
        map["alpha"] = "α"; map["beta"] = "β"; map["gamma"] = "γ"
        map["delta"] = "δ"; map["epsilon"] = "ε"; map["zeta"] = "ζ"
        map["eta"] = "η"; map["theta"] = "θ"; map["iota"] = "ι"
        map["kappa"] = "κ"; map["lambda"] = "λ"; map["mu"] = "μ"
        map["nu"] = "ν"; map["xi"] = "ξ"; map["omicron"] = "ο"
        map["pi"] = "π"; map["rho"] = "ρ"; map["sigma"] = "σ"
        map["tau"] = "τ"; map["upsilon"] = "υ"; map["phi"] = "φ"
        map["chi"] = "χ"; map["psi"] = "ψ"; map["omega"] = "ω"

        // Variant Greek
        map["varepsilon"] = "ε"; map["vartheta"] = "ϑ"
        map["varpi"] = "ϖ"; map["varrho"] = "ϱ"
        map["varsigma"] = "ς"; map["varphi"] = "ϕ"
        map["digamma"] = "ϝ"

        // Binary operators
        map["pm"] = "±"; map["mp"] = "∓"
        map["times"] = "×"; map["div"] = "÷"
        map["cdot"] = "·"; map["ast"] = "∗"
        map["star"] = "⋆"; map["circ"] = "∘"
        map["bullet"] = "•"; map["oplus"] = "⊕"
        map["ominus"] = "⊖"; map["otimes"] = "⊗"
        map["oslash"] = "⊘"; map["odot"] = "⊙"
        map["wedge"] = "∧"; map["land"] = "∧"
        map["vee"] = "∨"; map["lor"] = "∨"
        map["cap"] = "∩"; map["cup"] = "∪"
        map["sqcap"] = "⊓"; map["sqcup"] = "⊔"
        map["setminus"] = "∖"
        // The operators SwiftMath gets from `AssistantSwiftMathSymbols`;
        // without them the longest-prefix match read `\circledast` as
        // `\circ` and `ledast`.
        for (name, symbol) in AssistantSwiftMathSymbols.binaryOperators {
            map[name] = symbol
        }

        // Relations
        map["le"] = "≤"; map["leq"] = "≤"
        map["ge"] = "≥"; map["geq"] = "≥"
        map["ne"] = "≠"; map["neq"] = "≠"
        map["approx"] = "≈"; map["equiv"] = "≡"
        map["cong"] = "≅"; map["sim"] = "∼"
        map["simeq"] = "≃"; map["propto"] = "∝"
        map["ll"] = "≪"; map["gg"] = "≫"
        map["prec"] = "≺"; map["succ"] = "≻"
        map["preceq"] = "≼"; map["succeq"] = "≽"
        map["subset"] = "⊂"; map["supset"] = "⊃"
        map["subseteq"] = "⊆"; map["supseteq"] = "⊇"
        map["sqsubseteq"] = "⊑"; map["sqsupseteq"] = "⊒"
        map["in"] = "∈"; map["ni"] = "∋"
        map["notin"] = "∉"; map["perp"] = "⊥"
        map["models"] = "⊧"; map["mid"] = "∣"
        map["parallel"] = "∥"; map["nmid"] = "∤"

        // Arrows
        map["to"] = "→"; map["rightarrow"] = "→"
        map["leftarrow"] = "←"; map["Leftarrow"] = "⇐"
        map["Rightarrow"] = "⇒"; map["leftrightarrow"] = "↔"
        map["Leftrightarrow"] = "⇔"; map["mapsto"] = "↦"
        map["uparrow"] = "↑"; map["downarrow"] = "↓"
        map["updownarrow"] = "↕"; map["nearrow"] = "↗"
        map["searrow"] = "↘"; map["swarrow"] = "↙"
        map["nwarrow"] = "↖"; map["longleftarrow"] = "⟵"
        map["longrightarrow"] = "⟶"; map["longleftrightarrow"] = "⟷"
        map["xrightarrow"] = "⟶"; map["xleftarrow"] = "⟵"
        map["implies"] = "⇒"; map["impliedby"] = "⇐"
        map["iff"] = "⇔"

        // Delimiters
        map["langle"] = "⟨"; map["rangle"] = "⟩"
        map["lceil"] = "⌈"; map["rceil"] = "⌉"
        map["lfloor"] = "⌊"; map["rfloor"] = "⌋"
        map["lVert"] = "‖"; map["rVert"] = "‖"
        map["Vert"] = "‖"; map["|"] = "‖"

        // Dots
        map["ldots"] = "…"; map["cdots"] = "⋯"
        map["vdots"] = "⋮"; map["ddots"] = "⋱"
        map["dots"] = "…"

        // Misc symbols
        map["infty"] = "∞"
        map["partial"] = "∂"; map["nabla"] = "∇"
        map["forall"] = "∀"; map["exists"] = "∃"
        map["nexists"] = "∄"; map["emptyset"] = "∅"
        map["empty"] = "∅"; map["varnothing"] = "∅"
        map["Re"] = "ℜ"; map["Im"] = "ℑ"
        map["aleph"] = "ℵ"; map["hbar"] = "ℏ"
        map["ell"] = "ℓ"; map["wp"] = "℘"
        map["top"] = "⊤"; map["bot"] = "⊥"
        map["angle"] = "∠"; map["measuredangle"] = "∡"
        map["triangle"] = "△"; map["triangledown"] = "▽"
        map["square"] = "□"; map["diamond"] = "◇"
        map["clubsuit"] = "♣"; map["diamondsuit"] = "♢"
        map["heartsuit"] = "♡"; map["spadesuit"] = "♠"
        map["copyright"] = "©"; map["registered"] = "®"
        map["dag"] = "†"; map["dagger"] = "†"
        map["ddag"] = "‡"; map["ddagger"] = "‡"
        map["P"] = "¶"; map["S"] = "§"

        // Accents / font commands (strip the command, keep argument)
        map["hat"] = ""; map["tilde"] = ""
        map["bar"] = ""; map["vec"] = ""
        map["dot"] = ""; map["ddot"] = ""
        map["mathbf"] = ""; map["mathrm"] = ""
        map["mathcal"] = ""; map["mathit"] = ""; map["mathsf"] = ""
        map["mathtt"] = ""; map["boldsymbol"] = ""
        map["bm"] = ""
        map["text"] = ""; map["operatorname"] = ""
        map["left"] = ""; map["right"] = ""
        map["big"] = ""; map["Big"] = ""
        map["bigg"] = ""; map["Bigg"] = ""
        map["displaystyle"] = ""; map["textstyle"] = ""
        map["scriptstyle"] = ""; map["scriptscriptstyle"] = ""
        map["limits"] = ""; map["nolimits"] = ""
        map["overline"] = ""; map["underline"] = ""

        // Spacing
        map["quad"] = " "; map["qquad"] = "  "
        map[","] = " "; map[";"] = " "
        map["!"] = ""

        // Fractions — inline a/b (handled specially, not via map)

        // Large operators
        map["sum"] = "∑"; map["prod"] = "∏"
        map["coprod"] = "∐"; map["bigoplus"] = "⊕"
        map["bigotimes"] = "⊗"; map["bigodot"] = "⊙"
        map["bigcup"] = "⋃"; map["bigcap"] = "⋂"
        map["bigsqcup"] = "⊔"; map["bigvee"] = "⋁"
        map["bigwedge"] = "⋀"
        map["int"] = "∫"; map["iint"] = "∬"
        map["iiint"] = "∭"; map["oint"] = "∮"
        map["oiint"] = "∯"; map["oiiint"] = "∰"
        map["lim"] = "lim"; map["limsup"] = "limsup"; map["liminf"] = "liminf"
        map["sup"] = "sup"; map["inf"] = "inf"
        map["min"] = "min"; map["max"] = "max"
        map["sin"] = "sin"; map["cos"] = "cos"
        map["tan"] = "tan"; map["cot"] = "cot"
        map["sec"] = "sec"; map["csc"] = "csc"
        map["arcsin"] = "arcsin"; map["arccos"] = "arccos"
        map["arctan"] = "arctan"
        map["sinh"] = "sinh"; map["cosh"] = "cosh"
        map["tanh"] = "tanh"
        map["log"] = "log"; map["ln"] = "ln"; map["lg"] = "lg"
        map["exp"] = "exp"
        map["gcd"] = "gcd"; map["lcm"] = "lcm"
        map["det"] = "det"; map["Pr"] = "Pr"
        map["dim"] = "dim"; map["ker"] = "ker"
        map["deg"] = "deg"; map["hom"] = "hom"
        map["arg"] = "arg"; map["mod"] = "mod"
        // Whole names, or the longest-prefix match reads `\pmod` as `\pm`
        // + `od` and draws `±od N` (2026-10-01).
        map["pmod"] = "mod"; map["bmod"] = "mod"
        map["sqrt"] = "√"

        return map
    }()

    private nonisolated static let argumentCommands: Set<String> = [
        "bar", "bm", "boldsymbol", "ddot", "dot", "hat", "mathbf",
        "mathbb", "mathcal", "mathit", "mathrm", "mathsf", "mathtt", "operatorname",
        "overline", "sqrt", "text", "tilde", "underline", "vec"
    ]

    private nonisolated static let delimiterCommandsConsumingTrailingWhitespace: Set<String> = [
        "lVert", "rVert", "Vert"
    ]

    private nonisolated static let blackboardMap: [Character: String] = [
        "C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ",
        "R": "ℝ", "Z": "ℤ"
    ]

    private nonisolated static let uprightFunctionNames = [
        "arccos", "arcsin", "arctan", "liminf", "limsup", "operatorname",
        "cosh", "sinh", "tanh", "arctan", "det", "dim", "exp", "gcd",
        "hom", "ker", "lcm", "lim", "log", "max", "min", "mod", "sin",
        "cos", "tan", "cot", "sec", "csc", "sup", "inf", "ln", "lg", "Pr"
    ]

    private nonisolated static let largeOperators: Set<Character> = [
        "∑", "∏", "∐", "⋃", "⋂", "⋁", "⋀", "∫", "∬", "∭", "∮", "∯", "∰"
    ]

    private nonisolated static let relationAndBinaryOperators: Set<Character> = [
        "=", "+", "-", "−", "±", "∓", "×", "÷", "·", "∗", "⋆", "∘",
        "≤", "≥", "≠", "≈", "≡", "≅", "∼", "∝", "∈", "∉", "⊂", "⊃",
        "⊆", "⊇", "→", "←", "⇒", "⇐", "↔", "⇔", "/", "⁄"
    ]

    private nonisolated static let scriptCharacters: Set<Character> =
        Set(subscriptMap.values).union(superscriptMap.values)

    private nonisolated static func mathFont(
        matching baseFont: UIFont,
        scale: CGFloat = 1.03,
        traits: UIFontDescriptor.SymbolicTraits
    ) -> UIFont {
        let sizedDescriptor = baseFont.fontDescriptor.withSize(baseFont.pointSize * scale)
        let serifDescriptor = sizedDescriptor.withDesign(.serif) ?? sizedDescriptor
        let combinedTraits = serifDescriptor.symbolicTraits.union(traits)
        let finalDescriptor = serifDescriptor.withSymbolicTraits(combinedTraits) ?? serifDescriptor
        return UIFont(descriptor: finalDescriptor, size: baseFont.pointSize * scale)
    }

    private nonisolated static func isMathVariable(_ character: Character) -> Bool {
        guard !scriptCharacters.contains(character),
              character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        return (65...90).contains(scalar.value)
            || (97...122).contains(scalar.value)
            || (0x0370...0x03FF).contains(scalar.value)
    }

    private nonisolated static func boldMathFragments(in latex: String) -> [String] {
        let pattern = #"\\(?:mathbf|boldsymbol|bm)\{([^{}]+)\}"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = latex as NSString
        return expression.matches(
            in: latex,
            range: NSRange(location: 0, length: source.length)
        ).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            return renderUnicode(from: source.substring(with: match.range(at: 1)))
        }
    }

    // MARK: - Subscript / superscript character maps

    nonisolated static let subscriptMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ",
        "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ",
        "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ",
        "v": "ᵥ", "x": "ₓ",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        "Σ": "Σ", "λ": "λ", "⊤": "⊤", "σ": "σ",
        "₁": "₁", "₂": "₂", "₃": "₃",
    ]

    nonisolated static let superscriptMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ",
        "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "i": "ⁱ", "j": "ʲ",
        "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ", "o": "ᵒ",
        "p": "ᵖ", "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ",
        "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "A": "ᴬ", "B": "ᴮ", "D": "ᴰ", "E": "ᴱ",
        "G": "ᴳ", "H": "ᴴ", "I": "ᴵ", "J": "ᴶ",
        "K": "ᴷ", "L": "ᴸ", "M": "ᴹ", "N": "ᴺ",
        "O": "ᴼ", "P": "ᴾ", "R": "ᴿ", "T": "ᵀ",
        "U": "ᵁ", "V": "ⱽ", "W": "ᵂ",
        "Σ": "Σ", "λ": "λ", "⊤": "ᵀ", "σ": "σ",
    ]
}
