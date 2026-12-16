import Foundation

/// Rewrites of a source already classified as math into what SwiftMath
/// draws: unsupported environments, `\boxed`, `\underbrace`, `\substack`,
/// Unicode symbols.
extension AssistantMarkdownTransportNormalizer {
    /// Normalize only bytes already proven to be a math candidate. These
    /// compatibility repairs never run on ordinary prose or code.
    /// Canonicalizes bytes only after the caller has independently classified
    /// them as math. Keeping this entry point separate from document transport
    /// normalization is important: prose, Markdown, paths, and code never pass
    /// through these repairs and therefore retain their exact line metrics.
    /// A pure function of `source`, remembered (`AssistantMarkdownStringMemo`).
    nonisolated static func normalizeClassifiedMathSource(
        _ source: String
    ) -> String {
        classifiedMathSourceMemo.value(for: source, normalizingClassifiedMathSource)
    }

    nonisolated private static let classifiedMathSourceMemo =
        AssistantMarkdownStringMemo(countLimit: 2_048)

    nonisolated private static func normalizingClassifiedMathSource(
        _ source: String
    ) -> String {
        terminatingUnicodeMathCommands(
            in: replacingUnsupportedArrayAndVerticalMatrices(
                in: replacingUnsupportedAlignmentEnvironments(
                    in: replacingUnsupportedSubstack(
                        in: replacingUnsupportedUnderbrace(
                            in: replacingUnsupportedBoxed(in: source)
                        )
                    )
                )
            )
        )
            // Canonicalize Unicode math only after formula ownership is
            // proven. SwiftMath accepts TeX controls consistently across
            // fonts, while several compatible endpoints mix Unicode glyphs
            // and TeX in one expression and otherwise force the much less
            // precise attributed-text fallback.
            .replacingOccurrences(of: "Σ", with: #"\Sigma"#)
            .replacingOccurrences(of: "Λ", with: #"\Lambda"#)
            .replacingOccurrences(of: "λ", with: #"\lambda"#)
            .replacingOccurrences(of: "σ", with: #"\sigma"#)
            .replacingOccurrences(of: "μ", with: #"\mu"#)
            .replacingOccurrences(of: "τ", with: #"\tau"#)
            .replacingOccurrences(of: "∑", with: #"\sum"#)
            .replacingOccurrences(of: "∈", with: #"\in"#)
            .replacingOccurrences(of: "≤", with: #"\le"#)
            .replacingOccurrences(of: "≥", with: #"\ge"#)
            .replacingOccurrences(of: "≠", with: #"\ne"#)
            .replacingOccurrences(of: "×", with: #"\times"#)
            .replacingOccurrences(of: "⊥", with: #"\perp"#)
            .replacingOccurrences(of: "†", with: #"\dag"#)
            // SwiftMath accepts the display/text-style fraction aliases on
            // some paths, but compatible providers frequently mix them with
            // incomplete streaming delimiters. Canonicalizing the control
            // word after math ownership is proven keeps one parser path and
            // prevents a valid fraction from falling through as raw
            // `\dfrac` / `\tfrac` text.
            .replacingOccurrences(
                of: #"\\(?:dfrac|tfrac)(?![A-Za-z])"#,
                with: #"\\frac"#,
                options: .regularExpression
            )
            // SwiftMath 1.7.3 registers `\dagger`, while providers also emit
            // the literal dagger or the shorter `\dag` alias. Canonicalizing
            // only after math ownership prevents `c^\dagger` from leaking as
            // the partially rendered `c†ger` seen during streaming.
            .replacingOccurrences(
                of: #"\\dag(?!ger)"#,
                with: #"\dagger"#,
                options: .regularExpression
            )
            .replacingOccurrences(of: "ℝ", with: #"\mathbb{R}"#)
            // A recurrent provider typo uses the digit `1` where TeX expects
            // the left-delimiter suffix in `\bigl(` / `\Bigl[`. Repair only
            // the complete sized-delimiter command and an immediately
            // following opening delimiter; an ordinary numeric `1` is never
            // touched.
            .replacingOccurrences(
                of: #"\\(Bigg|bigg|Big|big)1(?=\s*[\(\[\{])"#,
                with: #"\\$1l"#,
                options: .regularExpression
            )
            // Common provider output writes trace with TeX spacing rather
            // than an operator command (`tr\!(...)`). The spacing control is
            // removed at the protected-math boundary; keep the function name
            // upright and correctly spaced in the final formula.
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])tr\s*\\!\s*(?=\\(?:Bigg|bigg|Big|big)[lr]?\s*[\(\[])"#,
                with: #"\\operatorname{tr}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])tr\s*!\s*(?=\\(?:Bigg|bigg|Big|big)[lr]?\s*[\(\[])"#,
                with: #"\\operatorname{tr}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])tr(?=\s*\\(?:Bigg|bigg|Big|big)[lr]?\s*[\(\[])"#,
                with: #"\\operatorname{tr}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])tr\s*\("#,
                with: #"\\operatorname{tr}("#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])Var\s*\("#,
                with: #"\\operatorname{Var}("#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])Cov\s*\("#,
                with: #"\\operatorname{Cov}("#,
                options: .regularExpression
            )
            // Compatible providers also spell named functions as bare TeX
            // controls (`\Var`, `\Cov`, `\tr`, `\diag`). Those aliases are
            // not consistently registered by SwiftMath. Convert the complete
            // control word while the formula is still pending; otherwise one
            // unsupported command rejects the whole display and exposes raw
            // environment text through the readable fallback.
            .replacingOccurrences(
                of: #"\\(Var|Cov|tr|diag)\s*(?=\()"#,
                with: #"\\operatorname{$1}"#,
                options: .regularExpression
            )
            // SwiftMath does not implement AMS equation-number commands.
            // Providers frequently append `\tag1` / `\tag{1}` to an
            // otherwise valid display, and leaving the control in rejects
            // the whole formula into the readable fallback. The number used
            // to be dropped, which broke prose that cites "(3)" (a PCA
            // answer numbers seven displays, 2026-10-01); it is now set a
            // quad after the formula. LaTeX would push it to the margin.
            .replacingOccurrences(
                of: #"\\tag\s*(?:\{([^{}\n]{0,32})\}|([A-Za-z0-9]+))"#,
                with: #"\\qquad ($1$2)"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"1\s*/\s*\(\s*n\s*-\s*1\s*\)"#,
                with: #"\\frac{1}{n-1}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"_\{\s*svd\s*\}"#,
                with: #"_{\\mathrm{svd}}"#,
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"_\s*(?!\{)svd\b"#,
                with: #"_{\\mathrm{svd}}"#,
                options: [.regularExpression, .caseInsensitive]
            )
            // Function names are operators, not products of italic variables.
            // Dirty compatible-provider output commonly emits `diag(...)`
            // without `\operatorname`, producing the cramped appearance in
            // SVD/PCA explanations.
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])diag\s*\("#,
                with: #"\\operatorname{diag}("#,
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])min\s*\("#,
                with: #"\\operatorname{min}("#,
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])max\s*\("#,
                with: #"\\operatorname{max}("#,
                options: [.regularExpression, .caseInsensitive]
            )
            // A literal three-dot run inside an already-classified formula is
            // mathematical ellipsis, never prose punctuation.
            .replacingOccurrences(
                of: #"(?<!\.)\.\.\.(?!\.)"#,
                with: #"\\ldots"#,
                options: .regularExpression
            )
            // SwiftMath 1.7.3 does not register the AMS operator aliases
            // `\argmax` / `\argmin`. Preserve the mathematical word and its
            // script attachment using commands the installed parser supports.
            .replacingOccurrences(
                of: #"\argmax"#,
                with: #"\mathrm{arg\,max}"#
            )
            .replacingOccurrences(
                of: #"\argmin"#,
                with: #"\mathrm{arg\,min}"#
            )
            // SwiftMath exposes `\Vert` but not the amsmath directional
            // aliases. Direction is already conveyed by the surrounding
            // position, so both aliases normalize to the same norm glyph.
            .replacingOccurrences(of: #"\lVert"#, with: #"\Vert"#)
            .replacingOccurrences(of: #"\rVert"#, with: #"\Vert"#)
            // `\|` is another common provider spelling for a double norm
            // delimiter. SwiftMath does not parse it consistently and may
            // leave a lone backslash visible in an otherwise valid formula.
            // This runs only after math ownership is established, so Markdown
            // table pipes and ordinary prose are never affected.
            // A TeX control word consumes immediately following letters.
            // Insert a separator only when the opening norm delimiter is
            // followed directly by a symbol (`\|Vc`); closing delimiters
            // before a script (`\|_2`) remain compact.
            .replacingOccurrences(
                of: #"\\\|(?=[A-Za-z\\])"#,
                with: #"\\Vert "#,
                options: .regularExpression
            )
            .replacingOccurrences(of: #"\|"#, with: #"\Vert"#)
            // A Frobenius norm is occasionally serialized with determinant
            // bars (`|X|_F^2`). The `_F` suffix makes the intended ownership
            // unambiguous. Repair only that math-classified shape; genuine
            // determinants and Markdown/table pipes never enter this pass.
            .replacingOccurrences(
                of: #"(?<!\\)\|([^|\n]{1,256}?)(?<!\\)\|(\s*_\{?F\}?\s*(?:\^\{?2\}?)?)"#,
                with: #"\\Vert $1\\Vert$2"#,
                options: .regularExpression
            )
            // Dirty `\boxedG` (the braced form is unwrapped by
            // replacingUnsupportedBoxed) is one unknown control word to
            // SwiftMath; keep the payload.
            .replacingOccurrences(
                of: #"\\boxed\s*([A-Za-z0-9])(?![A-Za-z0-9])"#,
                with: #"$1"#,
                options: .regularExpression
            )
            // Index declarations are scalar even when a provider inherits
            // `\mathbf` / `\boldsymbol` from a preceding vector expression.
            // Canonicalize both a whole wrapped declaration and the common
            // per-token form. Vector symbols such as `\mathbf{w}` and indexed
            // families such as `\mathbf{v}_j` keep their emphasis.
            .replacingOccurrences(
                of: #"\\(?:mathbf|boldsymbol)\s*\{\s*([ijk])\s*=\s*([^{}]+?)\s*\}"#,
                with: #"$1=$2"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\\(?:mathbf|boldsymbol)\s*\{\s*([ijk])\s*\}(?=\s*=)"#,
                with: #"$1"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"([ijk]\s*=\s*[^{}\n]*?(?:\\ldots|\\dots|\.\.\.|…)\s*[,，]\s*)\\(?:mathbf|boldsymbol)\s*\{\s*([a-z])\s*\}"#,
                with: #"$1$2"#,
                options: .regularExpression
            )
            // Some compatible providers serialize a one-token TeX script as
            // `u_(d)` / `lambda^(2)`. TeX applies that script to the opening
            // parenthesis only, leaving the operand and closer on the baseline.
            // This repair runs exclusively after math classification and only
            // accepts one atomic operand: an alphanumeric token, one TeX
            // symbol command, or one font-wrapped alphanumeric token. Prose
            // parentheses and real grouped expressions remain untouched.
            .replacingOccurrences(
                of: #"([_^])[（(]\s*((?:[A-Za-z0-9]+|\\[A-Za-z]+|\\(?:mathbf|mathrm|mathit|mathsf|mathtt|boldsymbol)\s*\{\s*[A-Za-z0-9]+\s*\}))\s*[）)]"#,
                with: #"$1{$2}"#,
                options: .regularExpression
            )
            // Some endpoints add both TeX braces and prose parentheses to a
            // one-token script (`w_{(d)}`). The braces already establish the
            // script group, so the parentheses carry no mathematical meaning
            // and would otherwise be typeset below the baseline.
            .replacingOccurrences(
                of: #"([_^])\{\s*[（(]\s*((?:[A-Za-z0-9]+|\\[A-Za-z]+|\\(?:mathbf|mathrm|mathit|mathsf|mathtt|boldsymbol)\s*\{\s*[A-Za-z0-9]+\s*\}))\s*[）)]\s*\}"#,
                with: #"$1{$2}"#,
                options: .regularExpression
            )
            // Plain-text math serializers commonly write an optimization
            // limit as `max_(constraint)` / `min_(constraint)`. After the
            // atomic scripts inside the constraint have been repaired above,
            // promote the remaining compound parenthesis to one TeX group so
            // the full condition sits under the limit operator instead of
            // leaving only `(` as a subscript and the condition on baseline.
            .replacingOccurrences(
                of: #"(?<![A-Za-z])\\?(max|min)_\(\s*([^()\n]{1,256}?)\s*\)"#,
                with: #"\\$1_{$2}"#,
                options: .regularExpression
            )
            // `sigma_min(n,p)` otherwise applies TeX's one-token subscript
            // rule and leaves `(n,p)` on the baseline. The named extrema
            // operator and its balanced arguments are one compound index.
            .replacingOccurrences(
                of: #"([_^])\s*((?:\\operatorname\{(?:min|max)\}|\\(?:min|max))\s*\([^()\n]*\))"#,
                with: #"$1{$2}"#,
                options: .regularExpression
            )
            // Preserve real compound scripts such as `x_(i,j)` and
            // `f_(n+1)`, but repair the high-confidence operator form emitted
            // for extrema indices: `sigma_(min(d,n))`. The inner function
            // parentheses remain; only the redundant outer script wrapper is
            // removed.
            .replacingOccurrences(
                of: #"([_^])\(\s*((?:\\operatorname\{(?:min|max)\}|\\(?:min|max))\s*\([^()\n]*\))\s*\)"#,
                with: #"$1{$2}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"([_^])\{\s*\(\s*((?:\\operatorname\{(?:min|max)\}|\\(?:min|max))\s*\([^()\n]*\))\s*\)\s*\}"#,
                with: #"$1{$2}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<!\\)mathbb\s*\{\s*([A-Za-z])\s*\}"#,
                with: #"\\mathbb{$1}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\\mathbb\s+([A-Za-z])"#,
                with: #"\\mathbb{$1}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<!\\)mathbb\s+([A-Za-z])"#,
                with: #"\\mathbb{$1}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"ℝ\s*\(\s*([A-Za-z0-9]+)\s*(?:[×x]|\\times)\s*([A-Za-z0-9]+)\s*\)?"#,
                with: #"\\mathbb{R}^{$1\\times $2}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])R\s*\(\s*([A-Za-z0-9]+)\s*(?:[×x]|\\times)\s*([A-Za-z0-9]+)\s*\)"#,
                with: #"\\mathbb{R}^{$1\\times $2}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\\mathbb\{R\}\s*\(\s*([A-Za-z0-9]+)\s*(?:[×x]|\\times)\s*([A-Za-z0-9]+)\s*\)?"#,
                with: #"\\mathbb{R}^{$1\\times $2}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?<![A-Za-z\\])([A-Z])\{([A-Za-z0-9]+)\}"#,
                with: #"$1_{$2}"#,
                options: .regularExpression
            )
            // A bare italic T is a variable, not the transpose operator.
            // Provider prose overwhelmingly uses `^T` for transpose; turn it
            // into the supported semantic operator after math classification.
            .replacingOccurrences(
                of: #"\^T\b"#,
                with: #"^{\\top}"#,
                options: .regularExpression
            )
    }

    /// TeX control words consume following ASCII letters. A literal Unicode
    /// product such as `λw`, `WΛW`, or `p×k` must therefore gain a separating
    /// space before the general symbol-to-command conversion below; otherwise
    /// it becomes the invalid commands `\lambdaw`, `\LambdaW`, or `\timesk`
    /// and SwiftMath falls back to prose typography.
    private nonisolated static let unterminatedUnicodeMathCommandRegex: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"([ΣΛλσμ∑∈≤≥≠×⊥])(?=[A-Za-z])"#
        ) else {
            fatalError("unterminatedUnicodeMathCommandRegex: invalid static pattern")
        }
        return regex
    }()

    nonisolated private static func terminatingUnicodeMathCommands(
        in source: String
    ) -> String {
        unterminatedUnicodeMathCommandRegex.stringByReplacingMatches(
            in: source,
            range: NSRange(source.startIndex..<source.endIndex, in: source),
            // Insert only the TeX control-word boundary here. The literal
            // replacement chain below owns symbol-to-command conversion.
            withTemplate: "$1 "
        )
    }

    /// SwiftMath does not reliably accept the display-oriented `array`
    /// wrappers and bare `\left[ row \\ row \right]` matrices emitted by a
    /// number of OpenAI-compatible models. Convert only already-classified
    /// math with explicit multi-row structure to `bmatrix`, which is supported
    /// by both SwiftMath and the native fallback. Ordinary vector brackets and
    /// Markdown never enter this function.
    nonisolated private static func replacingUnsupportedArrayAndVerticalMatrices(
        in source: String
    ) -> String {
        var result = source
            .replacingOccurrences(
                of: #"\\left\s*\[\s*\\begin\{array\}\{[clr]+\}"#,
                with: #"\\begin{bmatrix}"#,
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\\end\{array\}\s*\\right\s*\]"#,
                with: #"\\end{bmatrix}"#,
                options: .regularExpression
            )

        var searchStart = result.startIndex
        while let opening = result[searchStart...].range(
            of: #"\left["#
        ), let closing = result[opening.upperBound...].range(
            of: #"\right]"#
        ) {
            let body = String(result[opening.upperBound..<closing.lowerBound])
            guard !body.contains(#"\begin{"#),
                  body.components(separatedBy: #"\\"#).count >= 3 else {
                searchStart = closing.upperBound
                continue
            }
            result.replaceSubrange(
                opening.lowerBound..<closing.upperBound,
                with: #"\begin{bmatrix}"# + body + #"\end{bmatrix}"#
            )
            searchStart = result.startIndex
        }
        return result
    }

    /// SwiftMath 1.7.3 does not implement `\substack`, and its fallback keeps
    /// the unknown control word visible (`\substackw:`). Inside an already
    /// classified formula, translate only a balanced `\substack{...}` into
    /// SwiftMath's supported delimiter-free matrix environment. Nested script
    /// braces are preserved byte-for-byte; malformed/unbalanced commands stay
    /// untouched so this compatibility layer never guesses missing content.
    ///
    /// Each row starts with `\scriptstyle`, as amsmath's `subarray` does.
    /// SwiftMath sets every matrix cell in text style, so the rows under a
    /// sum were drawn at body size; `n\ \text{奇数}` then stood taller than
    /// the row spacing (worked out at script size) and ran into `n=1` above
    /// it (2026-10-04). The style command goes after the text
    /// style SwiftMath inserts, so it wins.
    nonisolated private static func replacingUnsupportedSubstack(
        in source: String
    ) -> String {
        let command = #"\substack"#
        var result = ""
        var cursor = source.startIndex

        while cursor < source.endIndex,
              let range = source[cursor...].range(of: command) {
            result.append(contentsOf: source[cursor..<range.lowerBound])
            var groupStart = range.upperBound
            while groupStart < source.endIndex, source[groupStart].isWhitespace {
                groupStart = source.index(after: groupStart)
            }
            guard groupStart < source.endIndex, source[groupStart] == "{" else {
                result.append(contentsOf: source[range])
                cursor = range.upperBound
                continue
            }

            var index = source.index(after: groupStart)
            var depth = 1
            var groupEnd: String.Index?
            while index < source.endIndex {
                if source[index] == "\\" {
                    let escaped = source.index(after: index)
                    if escaped < source.endIndex,
                       source[escaped] == "{" || source[escaped] == "}" {
                        index = source.index(after: escaped)
                        continue
                    }
                }
                if source[index] == "{" {
                    depth += 1
                } else if source[index] == "}" {
                    depth -= 1
                    if depth == 0 {
                        groupEnd = index
                        break
                    }
                }
                index = source.index(after: index)
            }

            guard let groupEnd else {
                result.append(contentsOf: source[range.lowerBound...])
                return result
            }
            let bodyStart = source.index(after: groupStart)
            result.append(#"\begin{matrix}"#)
            result.append(scriptStyledSubstackRows(source[bodyStart..<groupEnd]))
            result.append(#"\end{matrix}"#)
            cursor = source.index(after: groupEnd)
        }

        result.append(contentsOf: source[cursor...])
        return result
    }

    /// `body` with `\scriptstyle ` at the start of each row: before its first
    /// byte and after every `\\` outside a brace group.
    nonisolated private static func scriptStyledSubstackRows(
        _ body: Substring
    ) -> String {
        let style = #"\scriptstyle "#
        var result = style
        var depth = 0
        var index = body.startIndex
        while index < body.endIndex {
            let character = body[index]
            if character == "\\" {
                let next = body.index(after: index)
                guard next < body.endIndex else {
                    result.append(character)
                    break
                }
                result.append(character)
                result.append(body[next])
                if body[next] == "\\", depth == 0 {
                    result.append(style)
                }
                index = body.index(after: next)
                continue
            }
            if character == "{" { depth += 1 }
            if character == "}" { depth = max(0, depth - 1) }
            result.append(character)
            index = body.index(after: index)
        }
        return result
    }

    /// SwiftMath 1.7.3 does not implement `\boxed`; keeping it rejects the
    /// whole display, which then falls back to Unicode text with a literal
    /// `\boxed`. Unwrap the box and keep its body. The body is found by
    /// brace depth, so nested groups -- `\boxed{\int \frac{dx}{1+\cos^2 x}}`,
    /// the usual shape of a boxed final answer -- are handled; a regex
    /// limited to brace-free bodies missed exactly those. Unbalanced input
    /// is left untouched.
    nonisolated private static func replacingUnsupportedBoxed(
        in source: String
    ) -> String {
        let command = #"\boxed"#
        var result = ""
        var cursor = source.startIndex

        while cursor < source.endIndex,
              let range = source[cursor...].range(of: command) {
            result.append(contentsOf: source[cursor..<range.lowerBound])
            var bodyStart = range.upperBound
            while bodyStart < source.endIndex, source[bodyStart].isWhitespace {
                bodyStart = source.index(after: bodyStart)
            }
            guard bodyStart < source.endIndex, source[bodyStart] == "{" else {
                result.append(contentsOf: source[range])
                cursor = range.upperBound
                continue
            }

            var index = source.index(after: bodyStart)
            var depth = 1
            var bodyEnd: String.Index?
            while index < source.endIndex {
                if source[index] == "\\" {
                    let escaped = source.index(after: index)
                    if escaped < source.endIndex,
                       source[escaped] == "{" || source[escaped] == "}" {
                        index = source.index(after: escaped)
                        continue
                    }
                }
                if source[index] == "{" {
                    depth += 1
                } else if source[index] == "}" {
                    depth -= 1
                    if depth == 0 {
                        bodyEnd = index
                        break
                    }
                }
                index = source.index(after: index)
            }
            guard let bodyEnd else {
                result.append(contentsOf: source[range.lowerBound...])
                return result
            }
            result.append(contentsOf: source[source.index(after: bodyStart)..<bodyEnd])
            cursor = source.index(after: bodyEnd)
        }
        result.append(contentsOf: source[cursor...])
        return result
    }

    /// SwiftMath 1.7.3 does not implement `\underbrace`. Compatible models
    /// also frequently emit the malformed but recoverable
    /// `\underbrace(expression)` form. Preserve the mathematical body rather
    /// than rejecting the complete display and leaking the raw control word.
    /// A label is kept: the body is underlined and the label set as its
    /// subscript, so `E[k]` and `O[k]` still name the two halves of an FFT
    /// split (they used to vanish with the brace, 2026-10-01). The line
    /// shows which span the label names. Unbalanced input is left untouched
    /// for the readable terminal fallback.
    nonisolated private static func replacingUnsupportedUnderbrace(
        in source: String
    ) -> String {
        let command = #"\underbrace"#
        var result = ""
        var cursor = source.startIndex

        while cursor < source.endIndex,
              let range = source[cursor...].range(of: command) {
            result.append(contentsOf: source[cursor..<range.lowerBound])
            var bodyStart = range.upperBound
            while bodyStart < source.endIndex, source[bodyStart].isWhitespace {
                bodyStart = source.index(after: bodyStart)
            }
            guard bodyStart < source.endIndex,
                  source[bodyStart] == "{" || source[bodyStart] == "(" else {
                result.append(contentsOf: source[range])
                cursor = range.upperBound
                continue
            }

            let opener = source[bodyStart]
            let closer: Character = opener == "{" ? "}" : ")"
            var index = source.index(after: bodyStart)
            var depth = 1
            var bodyEnd: String.Index?
            while index < source.endIndex {
                if source[index] == "\\" {
                    let escaped = source.index(after: index)
                    if escaped < source.endIndex,
                       source[escaped] == opener || source[escaped] == closer {
                        index = source.index(after: escaped)
                        continue
                    }
                }
                if source[index] == opener {
                    depth += 1
                } else if source[index] == closer {
                    depth -= 1
                    if depth == 0 {
                        bodyEnd = index
                        break
                    }
                }
                index = source.index(after: index)
            }

            guard let bodyEnd else {
                result.append(contentsOf: source[range.lowerBound...])
                return result
            }

            var body = String(source[source.index(after: bodyStart)..<bodyEnd])
            if opener == "(" { body = "(" + body + ")" }

            var next = source.index(after: bodyEnd)
            while next < source.endIndex, source[next].isWhitespace {
                next = source.index(after: next)
            }
            var label: Substring?
            if next < source.endIndex, source[next] == "_" {
                let annotationStart = source.index(after: next)
                if annotationStart < source.endIndex,
                   source[annotationStart] == "{",
                   let annotationEnd = completeBalancedGroupEnd(
                       in: source,
                       from: annotationStart
                   ) {
                    label = source[annotationStart...annotationEnd]
                    next = source.index(after: annotationEnd)
                }
            }
            if let label {
                result.append(#"\underline{"# + body + "}_" + label)
            } else {
                result.append(contentsOf: body)
            }
            cursor = next
        }

        result.append(contentsOf: source[cursor...])
        return result
    }

    nonisolated private static func completeBalancedGroupEnd(
        in source: String,
        from start: String.Index
    ) -> String.Index? {
        guard start < source.endIndex, source[start] == "{" else { return nil }
        var index = source.index(after: start)
        var depth = 1
        while index < source.endIndex {
            if source[index] == "\\" {
                let escaped = source.index(after: index)
                if escaped < source.endIndex,
                   source[escaped] == "{" || source[escaped] == "}" {
                    index = source.index(after: escaped)
                    continue
                }
            }
            if source[index] == "{" {
                depth += 1
            } else if source[index] == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = source.index(after: index)
        }
        return nil
    }

    /// Compatible providers emit the AMS alignment wrappers without braces
    /// (`\beginaligned ... \endaligned`), which SwiftMath cannot read. Spell
    /// them `\begin{aligned}`; `align`, `align*`, `split` and `eqalign`,
    /// which SwiftMath lays out the same way, become `aligned` too. The
    /// environment itself stays: this used to turn every one into `matrix`,
    /// which centred the right-hand sides and lost the aligned relations of
    /// every derivation (2026-10-01). Column counts SwiftMath's `aligned` refuses
    /// are handled by `AssistantSwiftMathCompatibility`. A display formula is
    /// held entirely in pending until its closing delimiter, so this spelling
    /// is settled before any glyph becomes visible.
    nonisolated private static func replacingUnsupportedAlignmentEnvironments(
        in source: String
    ) -> String {
        // `align*` before `align`, and neither may match the start of
        // `aligned` or of the other: Grok writes whole derivations in
        // `\begin{align*}`, which SwiftMath rejects, so they fell back to
        // Unicode with their braces lost (2026-10-09).
        ["align*", "align", "aligned", "split", "eqalign"].reduce(source) { result, environment in
            let escaped = NSRegularExpression.escapedPattern(for: environment)
            let opener = #"\\begin\s*\{?\s*"#
                + escaped
                + #"\s*\}?(?![A-Za-z*])"#
            let closer = #"\\end\s*\{?\s*"#
                + escaped
                + #"\s*\}?(?![A-Za-z*])"#
            return result
                .replacingOccurrences(
                    of: opener,
                    with: #"\\begin{aligned}"#,
                    options: .regularExpression
                )
                .replacingOccurrences(
                    of: closer,
                    with: #"\\end{aligned}"#,
                    options: .regularExpression
                )
        }
    }
}
