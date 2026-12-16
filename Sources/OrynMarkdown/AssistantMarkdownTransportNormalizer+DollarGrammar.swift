import Foundation

/// Which single-dollar spans are formulas: the paired grammar, its
/// conventional prose exceptions (prices, intervals, variable lists), and the
/// prefixes a streaming hold may still turn into one.
extension AssistantMarkdownTransportNormalizer {
    /// A single-dollar inline formula is a line-local Markdown atom, not an
    /// open-ended transport container. Dirty compatible providers sometimes
    /// emit a stray `$` before ordinary Chinese prose and another `$` much
    /// later. Pairing those two bytes makes the streaming ledger hide the
    /// whole prose range and then reveal it in one burst. Keep the limit small
    /// enough that a stray opener is released promptly while still covering
    /// normal inline equations; large equations belong in display math.
    nonisolated private static let maximumSingleDollarInlineMathBodyLength = 192

    /// One shared ownership rule for streaming reveal, final/history parsing,
    /// and the inline adapter. A completed `$...$` pair owns math typography
    /// only when its body is same-line, bounded, contains no raw CJK prose, and
    /// is shaped like a mathematical atom/expression. Callers that reject a
    /// candidate must treat *both* dollars as literal text so a rejected closer
    /// cannot become a new opener and pair with a later paragraph.
    nonisolated static func isEligibleSingleDollarInlineMathBody<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let raw = String(source)
        guard !raw.contains("\n"), !raw.contains("\r") else { return false }
        let body = raw.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty,
              !body.unicodeScalars.contains(where: isCJKScalar),
              !body.contains("`"),
              !body.contains("$") else {
            return false
        }

        // The length budget belongs only to an *unclosed* `$` prefix, where
        // it prevents a missing closer from owning an arbitrarily long prose
        // line. A paired `$…$` span already has an explicit terminal boundary;
        // rejecting it after the body crossed that unrelated budget changed a
        // previously mounted SwiftMath attachment back into raw Markdown.

        if body.count == 1,
           let scalar = body.unicodeScalars.first,
           CharacterSet.letters.contains(scalar)
                || "λΛμσΣπθτ".unicodeScalars.contains(scalar) {
            return true
        }

        if isHighConfidenceCompleteInlineMathBody(body) {
            return true
        }

        // A primed letter, `$f'$`, `$y''$`, `$f’$`, `$y″$`: the prime
        // carries no operator, and `$f’$` showed its dollars (2026-10-09
        // census).
        if isPrimedLetter(body) {
            return true
        }

        // A paired number -- `趋于 $0$`, `值为 $1$`, `$1.5$` -- is math the
        // provider delimited on purpose; it rendered as literal `$0$`.
        // Currency is not reachable here: callers already reject a pair with
        // whitespace inside either dollar, so `$5 and $10` stays literal.
        if isPlainNumber(body) || isPlainNumberList(body)
            || isSpacedIntegerList(body) {
            return true
        }

        // Explicit dollar delimiters are also commonly used for compact
        // interval notation, elementary function application, a bracketed
        // group/subgroup index and a factorial. None of these forms contain
        // the operators used by the stricter heuristic below, which previously
        // left `$[a,b]$`, `$f(x)$`, `$[G:H]$` and `$k!$` visible as literal
        // source. Keep the grammar deliberately narrow so paired
        // tickers/words such as `$AAPL$` do not acquire math ownership.
        if isConventionalDollarInterval(body)
            || isConventionalDollarFunctionApplication(body)
            || isConventionalDollarVariableList(body)
            || isConventionalDollarGroupIndex(body)
            || isConventionalDollarFactorial(body)
            || isConventionalDollarIndexedList(body) {
            return true
        }

        let structuralSignals = [
            "\\", "_", "^", "{", "}", "=", "+", "-", "*", "/",
            "<", ">", "≤", "≥", "≠", "∈", "⊂", "⊆", "⊥", "Σ", "∑",
            "λ", "Λ", "μ", "σ", "√", "‖", "|"
        ]
        let hasStructure = structuralSignals.contains { body.contains($0) }
        if body.contains(where: { $0.isWhitespace }) {
            return hasStructure
        }

        // Preserve compact conventional identifiers such as `x1`, `R`, and
        // `Var`, and a named variable such as `$cwnd$` or `$ssthresh$`
        // (2026-10-01), but do not turn a paired ticker such as
        // `$AAPL$` into mathematics.
        if body.unicodeScalars.allSatisfy({ scalar in
            scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar))
        }) {
            return (body.count <= 3 && body.contains(where: { $0.isLetter }))
                || isConventionalDollarWord(body)
        }
        return hasStructure
    }

    /// A named variable written between dollars: 4 to 12 ASCII letters with
    /// at least one lowercase, `cwnd`, `ssthresh`. All-capital words are
    /// tickers and stay prose.
    nonisolated private static func isConventionalDollarWord<S: StringProtocol>(
        _ body: S
    ) -> Bool {
        (4...12).contains(body.count)
            && body.unicodeScalars.allSatisfy({ scalar in
                scalar.isASCII && CharacterSet.letters.contains(scalar)
            })
            && body.contains(where: \.isLowercase)
    }

    /// Indexed sequence entries: `$E[k]$`, `$X[k+N/2]$` and the list
    /// `$x[0],x[2],x[4],x[6]$` (2026-10-01). Brackets and commas
    /// carry no operator, so the fallback below refused them. A letter
    /// before the bracket keeps prices and intervals out.
    /// The list may be wrapped in brackets, as an FFT's split stages write a
    /// subsequence: `$[x[0]]$`, `$[x[0], x[2], x[1], x[3]]$` (2026-10-15). The streaming prefix
    /// `$[x[0], x[2` is already held by
    /// `isPotentialConventionalDollarIntervalPrefix`.
    nonisolated private static func isConventionalDollarIndexedList(
        _ body: String
    ) -> Bool {
        let entry = #"[A-Za-z](?:_\{?[A-Za-z0-9]+\}?)?\[\s*[A-Za-z0-9+\-*/ ]{1,16}\s*\]"#
        let list = entry + #"(?:\s*,\s*"# + entry + #"){0,15}"#
        return body.range(
            of: #"^(?:"# + list + #"|\[\s*"# + list + #"\s*\])$"#,
            options: .regularExpression
        ) != nil
    }

    /// `$ \int_{0}^{+\infty}|f(t)|dt $`: a pair with a space inside either
    /// dollar. Every caller rejects that shape by default -- it is what keeps
    /// `$5 and $10` prose -- so such a pair qualifies only when its body opens
    /// with a TeX command or is a TeX group, `{`…`}`, which no price or
    /// ticker does:
    /// `组$ {V_1, V_2, ..., V_n}$ 线性无关` showed its dollars (2026-10-15, on
    /// device). The streaming
    /// committer holds the same `$ \` opener
    /// (`AssistantStreamingMarkdownSourceCommitter.unclosedMathBoundary`), so the
    /// closer never replaces glyphs that were painted as prose.
    ///
    /// A body that opens with a variable, `$ x $`, `$ a_n x^n $`,
    /// `$ |x|< R $`, qualifies when it is padded on *both* sides: the local
    /// Qwen3 0.6B/1.7B models write every inline formula that way
    /// (2026-10-01). `$5 and $10` pads only its closer and stays prose; a
    /// body ending in an operator (`$ 5 - $10`) or carrying an English word
    /// (the text between two formulas) is refused as well.
    nonisolated static func isEligibleSpacePaddedSingleDollarInlineMathBody<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let body = source.trimmingCharacters(in: .whitespaces)
        if startsWithTeXCommand(body) || (body.first == "{" && body.last == "}") {
            return isEligibleSingleDollarInlineMathBody(source)
        }
        guard source.first?.isWhitespace == true,
              source.last?.isWhitespace == true,
              let last = body.last,
              !"+-*/=<>≤≥,".contains(last),
              !(body.contains(where: \.isWhitespace)
                  && containsSpacePaddedProseWord(body)) else {
            return false
        }
        return isEligibleSingleDollarInlineMathBody(source)
    }

    /// Prefix counterpart for a padded opener: the bytes after `$ ` on its
    /// line so far. The streaming committer holds the opener while this is
    /// true, so neither the TeX of `$ \int` nor the `x` of `$ x` is painted as
    /// prose and then replaced by the closer's formula. `$ 1` is held for the
    /// same reason as `$1`; `$ 5 美元` and `$ 5 and` release it.
    nonisolated static func isPotentialSpacePaddedSingleDollarInlineMathPrefix<
        S: StringProtocol
    >(_ tail: S) -> Bool {
        let body = tail.trimmingCharacters(in: .whitespaces)
        if !startsWithTeXCommand(body), body.first != "{", body != "\\" {
            if isPlainNumber(body) {
                return !tail.contains(where: \.isNewline)
            }
            if body.contains(where: \.isWhitespace),
               containsSpacePaddedProseWord(body) {
                return false
            }
        }
        return isPotentialSingleDollarInlineMathPrefix(tail)
    }

    /// A run of four or more ASCII letters that is not a TeX control word
    /// or a braced argument: `called`, `when`, not `\infty` or `_{max}`.
    nonisolated private static func containsSpacePaddedProseWord(
        _ body: String
    ) -> Bool {
        var previous: Character?
        var runLength = 0
        var runIsCommand = false
        for character in body {
            if character.isASCII, character.isLetter {
                if runLength == 0 {
                    runIsCommand = previous == "\\" || previous == "{"
                }
                runLength += 1
                if runLength >= 4, !runIsCommand {
                    return true
                }
            } else {
                runLength = 0
            }
            previous = character
        }
        return false
    }

    /// No space just inside either dollar: `x_i`, not ` x_i`.
    nonisolated static func isTightSingleDollarInlineMathBody<S: StringProtocol>(
        _ body: S
    ) -> Bool {
        guard let first = body.first, let last = body.last else { return false }
        return !first.isWhitespace && !last.isWhitespace
    }

    /// A backslash followed by an ASCII letter: `\int`, `\alpha`.
    nonisolated static func startsWithTeXCommand<S: StringProtocol>(
        _ text: S
    ) -> Bool {
        guard text.first == "\\",
              let letter = text.dropFirst().first else {
            return false
        }
        return letter.isASCII && letter.isLetter
    }

    /// An unsigned integer or decimal: `0`, `12`, `1.5`, and `3.` while the
    /// fraction is still streaming.
    nonisolated static func isPlainNumber<S: StringProtocol>(_ body: S) -> Bool {
        body.range(
            of: #"^\d+(?:\.\d*)?$"#,
            options: .regularExpression
        ) != nil
    }

    /// Numbers joined by bare commas: the bit-reversed indices
    /// `$000,100,010,110$` stayed literal. No space is allowed,
    /// so `$5, 10$` keeps its old reading, and a price pair never reaches
    /// here: `$1,000 and $2,000` has a space inside a dollar.
    nonisolated static func isPlainNumberList<S: StringProtocol>(_ body: S) -> Bool {
        body.range(
            of: #"^\d+(?:\.\d+)?(?:,\d+(?:\.\d+)?)+$"#,
            options: .regularExpression
        ) != nil
    }

    /// Integers joined by a comma and one space: `$00, 10, 01, 11$` and
    /// `$0, 1, 2, 3$` (2026-10-15) showed their dollars. At
    /// least three, so `$5, 10$` keeps its reading as prose.
    nonisolated static func isSpacedIntegerList<S: StringProtocol>(_ body: S) -> Bool {
        body.range(
            of: #"^\d+(?:, \d+){2,}$"#,
            options: .regularExpression
        ) != nil
    }

    /// `isSpacedIntegerList` still streaming: `00, `, `00, 1`, `00, 10,`.
    /// Held like `$1`; anything else after a comma releases it.
    nonisolated static func isPotentialSpacedIntegerList<S: StringProtocol>(
        _ body: S
    ) -> Bool {
        body.range(
            of: #"^\d+(?:, \d+)*(?:, ?)?$"#,
            options: .regularExpression
        ) != nil
    }

    /// A number or a number list still streaming: `1`, `1.`, `000,`,
    /// `000,10`. Held like `$1` until the next character decides.
    nonisolated static func isPotentialPlainNumberList<S: StringProtocol>(
        _ body: S
    ) -> Bool {
        body.range(
            of: #"^\d+(?:\.\d+)?(?:,\d+(?:\.\d+)?)*(?:,|\.|,\d+\.)?$"#,
            options: .regularExpression
        ) != nil
    }

    /// `$[a,b]$`, `$(0, 1)$`, and a tuple of up to eight entries:
    /// `$(x,y,z,w)$` showed its dollars (2026-10-03). The
    /// streaming prefix `$(x,y,z,` is already held by
    /// `isPotentialConventionalDollarIntervalPrefix`.
    ///
    /// A list of them as well, an FFT's butterfly pairs: `$(0,1), (2,3),
    /// (4,5), (6,7)$` showed its dollars (2026-10-15). The same
    /// prefix rule holds it while it streams.
    nonisolated private static func isConventionalDollarInterval(
        _ body: String
    ) -> Bool {
        let entry = #"(?:[A-Za-z]|[-+]?\d+(?:\.\d+)?)"#
        let tuple = #"[\[(]\s*"# + entry + #"(?:\s*,\s*"# + entry + #"){1,7}\s*[\])]"#
        return body.range(
            of: "^" + tuple + #"(?:\s*,\s*"# + tuple + "){0,15}$",
            options: .regularExpression
        ) != nil
    }

    /// `$f(x)$`, `$w(t_0)$`, and a numeric argument: `$O(1)$` and `$f(0)$`
    /// were left as literal dollars. So was
    /// a function of several arguments, `$f(x, y)$` and `$g(x_1, x_2)$`. The
    /// streaming prefix is held as a pending formula by
    /// `isPotentialUnclosedCompactInlineMathBody` and, once a space follows a
    /// comma, `isPotentialConventionalDollarArgumentListPrefix`, so accepting
    /// it here only settles the closed pair the same way instead of reverting
    /// to prose.
    /// One application, `$f(x)$`, or a product of a few written side by
    /// side, `$f(x)g(x)$`: the latter carries no operator for the fallback
    /// below to see, and showed its dollars (2026-09-24). The
    /// streaming prefix rule already held `$f(x)g(x` as pending.
    /// A composition, `$f(g(x))$`, showed its dollars too (2026-10-01, on
    /// device): an argument may itself be an application, three deep.
    nonisolated private static func isConventionalDollarFunctionApplication(
        _ body: String
    ) -> Bool {
        body.range(
            of: #"^"# + conventionalDollarApplication
                + #"(?:\s*"# + conventionalDollarApplication + #"){0,3}$"#,
            options: .regularExpression
        ) != nil
    }

    /// The function name may carry primes (`$f'(x)$`, `$f’(\xi)$`). An
    /// argument may also be a product of two or three letters (`$O(LM)$`)
    /// or an interval (`$C([0,1])$`): the 2026-10-09 library census found
    /// both showing their dollars.
    nonisolated private static let conventionalDollarApplication: String = {
        func application(_ argument: String) -> String {
            #"[A-Za-z]['’′″‴]{0,3}\s*\(\s*"# + argument
                + #"(?:\s*,\s*"# + argument + #")*\s*\)"#
        }
        let leaf = "(?:" + conventionalDollarArgument
            + #"|[A-Za-z]{2,3}|[\[(]\s*"# + conventionalDollarArgument
            + #"\s*,\s*"# + conventionalDollarArgument + #"\s*[\])])"#
        var argument = leaf
        for _ in 0..<2 {
            argument = "(?:" + application(argument) + "|" + leaf + ")"
        }
        return application(argument)
    }()

    /// A bare list of variables, `$x, y$` and `$x_1, x_2, x_3$`: at least two
    /// single-letter arguments. Numbers are left out so `$5, 10$` is never
    /// read as mathematics.
    nonisolated private static func isConventionalDollarVariableList(
        _ body: String
    ) -> Bool {
        body.range(
            of: #"^"# + conventionalDollarVariable
                + #"(?:\s*,\s*"# + conventionalDollarVariable + #")+$"#,
            options: .regularExpression
        ) != nil
    }

    nonisolated private static let conventionalDollarVariable =
        #"[A-Za-z](?:_\{?[A-Za-z0-9]+\}?)?"#

    nonisolated private static let conventionalDollarArgument =
        #"(?:[A-Za-z](?:_\{?[A-Za-z0-9]+\}?)?|\d+(?:\.\d+)?)"#

    /// Prefix counterpart of the two argument-list forms above. `$f(x,` is
    /// already a compact pending body; the space in `$f(x, ` and `$x, ` is
    /// what used to release it as prose one byte before the closer made it a
    /// formula. So was the relation after a complete application,
    /// `$g(x, y) =` on its way to `$g(x, y) = 0$`: only math characters may
    /// follow, and CJK, a newline or the length bound still release it.
    nonisolated static func isPotentialConventionalDollarArgumentListPrefix<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let body = String(source)
        guard body.count <= 64 else { return false }
        return body.range(
            of: #"^[A-Za-z]\s*\([A-Za-z0-9_{}.,\s]*$"#,
            options: .regularExpression
        ) != nil
            || body.range(
                of: #"^[A-Za-z]\s*\(\s*"# + conventionalDollarArgument
                    + #"(?:\s*,\s*"# + conventionalDollarArgument
                    + #")*\s*\)[\sA-Za-z0-9_{}()\[\].,=<>+\-*/^\\|≤≥≠∈]*$"#,
                options: .regularExpression
            ) != nil
            || body.range(
                of: #"^"# + conventionalDollarVariable
                    + #"(?:\s*,\s*"# + conventionalDollarVariable
                    + #")*\s*,\s*(?:[A-Za-z](?:_\{?[A-Za-z0-9]*\}?)?)?$"#,
                options: .regularExpression
            ) != nil
    }

    nonisolated private static func isConventionalDollarGroupIndex(
        _ body: String
    ) -> Bool {
        body.range(
            of: #"^\[\s*[A-Za-z]\s*:\s*[A-Za-z]\s*\]$"#,
            options: .regularExpression
        ) != nil
    }

    /// `$k!$`, `$0!$`, `$(n-1)!$`, `$n!!$`: one letter, a number or a short
    /// parenthesized term, then one or two `!`. A word (`$Hello!$`) is not.
    nonisolated static func isConventionalDollarFactorial(
        _ body: String
    ) -> Bool {
        body.range(
            of: #"^(?:[A-Za-z]|[0-9]+|\([A-Za-z0-9+\-\s]{1,16}\))!{1,2}$"#,
            options: .regularExpression
        ) != nil
    }

    /// Prefix counterpart of `isEligibleSingleDollarInlineMathBody`. It may
    /// temporarily retain `$X ` while a following `\\in` is arriving, but it
    /// permanently releases ownership as soon as CJK prose, a newline, or the
    /// hard length bound proves that the dollar cannot be a local formula.
    nonisolated static func isPotentialSingleDollarInlineMathPrefix<
        S: StringProtocol
    >(_ source: S) -> Bool {
        let raw = String(source)
        guard !raw.contains("\n"), !raw.contains("\r"),
              raw.count <= maximumSingleDollarInlineMathBodyLength,
              !raw.unicodeScalars.contains(where: isCJKScalar) else {
            return false
        }
        let body = raw.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return true }
        if isPlainNumber(body) || body.allSatisfy({ $0.isNumber })
            || isPotentialPlainNumberList(body)
            || isPotentialSpacedIntegerList(raw) {
            // `$1` may still become the formula `$1$` or turn out to be the
            // price `$100 美元`. Painting it at once as currency let the
            // closer turn visible glyphs into math. Hold it -- with no
            // formula preview (see pendingMathPresentation) -- until the next
            // character decides; whitespace or prose releases it as currency,
            // except the space of a spaced list, `$00, 10`.
            return !raw.contains(where: \.isWhitespace)
                || isPotentialSpacedIntegerList(raw)
        }
        if isEligibleSingleDollarInlineMathBody(body)
            || isPotentialUnclosedCompactInlineMathBody(body)
            || isPotentialConventionalDollarIntervalPrefix(body)
            || isPotentialConventionalDollarArgumentListPrefix(body) {
            return true
        }

        let structuralSignals = [
            "\\", "_", "^", "{", "}", "=", "+", "-", "*", "/",
            "<", ">", "≤", "≥", "≠", "∈", "⊂", "⊆", "⊥", "Σ", "∑",
            "λ", "Λ", "μ", "σ", "√", "‖", "|"
        ]
        return structuralSignals.contains { body.contains($0) }
    }

    nonisolated static func isPotentialConventionalDollarIntervalPrefix(
        _ body: String
    ) -> Bool {
        guard body.count <= 64,
              body.first == "[" || body.first == "(" else {
            return false
        }
        return body.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (CharacterSet.alphanumerics.contains(scalar)
                    || CharacterSet.whitespaces.contains(scalar)
                    || "[],().,+-:".unicodeScalars.contains(scalar))
        }
    }
}
