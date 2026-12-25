import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownParseEngineTests {
    @Test
    func defaultRouteUsesGFMEngineForHeading() {
        let result = AssistantMarkdownParseRouter.parseNormalized("# Title")

        #expect(result.engine == .gfm)
        #expect(result.blocks == [.heading(level: 1, text: "Title")])
    }

    @Test
    func fallsBackForTableContainingUnescapedPipeInsideInlineCode() {
        let result = AssistantMarkdownParseRouter.parseNormalized(
            """
            | Name | Example |
            | --- | --- |
            | A | `x|y` |
            """
        )

        #expect(result.engine == .legacy)
    }

    @Test
    func fallsBackWhenProviderTableHasMoreCellsThanItsHeader() {
        let result = AssistantMarkdownParseRouter.parseNormalized(
            """
            | Area | Description |
            | --- | --- |
            | Web | Fast backend services | and APIs |
            """
        )

        #expect(result.engine == .legacy)
    }

    @Test
    func streamingTailDefersProvisionalStrongStyle() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "**已经完成一行\n正在生成 **未闭合",
            presentationMode: .streaming
        )

        #expect(blocks == [
            .paragraph([
                .strong("已经完成一行"),
                .text("\n正在生成 未闭合")
            ])
        ])
    }

    @Test
    func streamingGFMDoesNotApplyCompletionBoundaryRecovery() {
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "正文已经显示。 - **资源管理：** 使用 RAII 管理生命周期。",
            using: .gfm,
            usesDiskCache: false
        )

        #expect(result.engine == .gfm)
        #expect(result.blocks == [
            .paragraph([
                .text("正文已经显示。 - "),
                .strong("资源管理："),
                .text(" 使用 RAII 管理生命周期。")
            ])
        ])
    }

    @Test
    func legacyFallbackPreservesStrongTextInRecoveredCompactLists() {
        let result = AssistantMarkdownParseRouter.parse(
            "主要特点- **简洁易读**：语法清晰。 - **解释型**：无需预先编译。"
        )

        #expect(result.engine == .legacy)
        #expect(result.blocks == [
            .paragraph([.text("主要特点")]),
            .unorderedList([
                .init(content: [.strong("简洁易读"), .text("：语法清晰。")]),
                .init(content: [.strong("解释型"), .text("：无需预先编译。")])
            ])
        ])
    }

    @Test
    func recoversTablePlacedImmediatelyAfterAPlainTitle() {
        let result = AssistantMarkdownParseRouter.parse(
            """
            与其他语言的对比
            | 语言 | 执行速度 | 抽象层级 |
            | --- | --- | --- |
            | C | 极快 | 低 |
            | Python | 较慢 | 极高 |
            """
        )

        #expect(result.blocks.contains { block in
            if case .table = block { return true }
            return false
        })
    }

    // MARK: - CJK strong routing

    /// CommonMark drops the backslash of `\{`, `\}` and `\|`, so a set
    /// lost its braces and a norm became an absolute value (2026-09-23).
    @Test
    func escapedTeXSymbolsInsideFormulasKeepTheirBackslash() {
        let inline = AssistantMarkdownParseRouter.parseCommittedPresentation(
            ##"集合：$\{x\in\mathbb{R}\mid x>0\}$，范数 $\|x\|$，注释 $\#$。"##
        )
        guard case .paragraph(let inlines) = inline.blocks.first else {
            Issue.record("expected one paragraph, got \(inline.blocks)")
            return
        }
        #expect(inlines.contains(.inlineMath(#"\{x\in\mathbb{R}\mid x>0\}"#)), "\(inlines)")
        #expect(inlines.contains(.inlineMath(#"\|x\|"#)), "\(inlines)")
        #expect(inlines.contains(.inlineMath(##"\#"##)), "\(inlines)")

        let display = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "$$\n|x|,\\quad \\|x\\|,\\quad \\left\\{\\frac{a}{b}\\right\\}\n$$"
        )
        #expect(display.blocks.contains(
            .displayMath(#"|x|,\quad \|x\|,\quad \left\{\frac{a}{b}\right\}"#)
        ), "\(display.blocks)")
    }

    @Test
    func bracketInsideAFormulaIsNotAnUnclosedLink() {
        // The interval `[a,+\infty)` has no `]`, and the block
        // went to the legacy parser as an "unclosed link".
        let interval = AssistantMarkdownParseRouter.parseCommittedPresentation(
            #"设函数 \(f(x)\) 在 \([a,+\infty)\) 上连续（或可积），则定义"#
        )
        #expect(interval.engine == .gfm)
        #expect(!containsProtectionMarker(interval.blocks))
        guard case .paragraph(let inlines) = interval.blocks.first else {
            Issue.record("expected one paragraph, got \(interval.blocks)")
            return
        }
        #expect(inlines.contains(.inlineMath(#"[a,+\infty)"#)))

        // Nor is one left open in prose (2026-10-09): cmark draws it as
        // text, and the legacy parser, reached on every `[` still being
        // streamed, turned the paragraph's earlier links back into source.
        let open = AssistantMarkdownParseRouter.parseCommittedPresentation(
            #"见 [[4]](https://x.com/4) 与 [文档，其中 \(x\) 为变量"#
        )
        #expect(open.engine == .gfm)
        #expect(open.blocks == [.paragraph([
            .text("见 "),
            .link(text: "[4]", url: "https://x.com/4"),
            .text(" 与 [文档，其中 "),
            .inlineMath("x"),
            .text(" 为变量"),
        ])], "\(open.blocks)")
    }

    @Test
    func midSentenceCJKStrongStaysOnGFMAndKeepsItsFormulas() {
        // Boundary rule 4 used to send this block to legacy
        // recovery, which normalized the protected math a second time and
        // painted `λ1`, `z1 = X w1` with a space before the bold phrase.
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            #"由于目标就是最大化该方差，故 \(\lambda\) 应取最大的特征值，记为 \(\lambda_1\)，\(w_1\) 为对应的特征向量。称 \(w_1\) 为**第一主成分方向**，投影 \(z_1 = X w_1 \in \mathbb{R}^n\) 为第一主成分得分向量。"#
        )

        #expect(result.engine == .gfm)
        #expect(!containsProtectionMarker(result.blocks))
        guard case .paragraph(let inlines) = result.blocks.first else {
            Issue.record("expected one paragraph, got \(result.blocks)")
            return
        }
        #expect(inlines.contains(.inlineMath(#"\lambda_1"#)))
        #expect(inlines.contains { inline in
            guard case .inlineMath(let latex) = inline else { return false }
            return latex.contains("z_1") && latex.contains("w_1")
        })
        let strongIndex = inlines.firstIndex(of: .strong("第一主成分方向"))
        #expect(strongIndex != nil)
        if let strongIndex, strongIndex > 0,
           case .text(let preceding) = inlines[strongIndex - 1] {
            #expect(preceding.hasSuffix("为"))
        }
    }

    @Test
    func strongLabelFollowedByCJKTextKeepsItsListFormula() {
        // Rendered as raw `\sigmai = \sqrt{(n-1) \lambdai}`.
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            #"""
            - **右奇异向量 \( V \) 就是协方差矩阵的特征向量**（即主成分的载荷向量 \( W \)）。
            - **奇异值与特征值的关系**为 \( \sigma_i = \sqrt{(n-1) \lambda_i} \)。
            """#
        )

        #expect(result.engine == .gfm)
        #expect(!containsProtectionMarker(result.blocks))
        guard case .unorderedList(let items) = result.blocks.first, items.count == 2 else {
            Issue.record("expected a two-item list, got \(result.blocks)")
            return
        }
        #expect(items[1].content.contains(.strong("奇异值与特征值的关系")))
        #expect(items[1].content.contains { inline in
            guard case .inlineMath(let latex) = inline else { return false }
            return latex.contains(#"\sigma_i"#) && latex.contains(#"\lambda_i"#)
        })
    }

    @Test
    func strongBesideCJKPunctuationPairsOnGFM() {
        // The opening `**` sits between a CJK letter and `“`, so
        // cmark alone left it unpaired, bolded the clause in between, and
        // this went to the legacy parser. The flanking shim lets cmark pair
        // it, so the reopen stays on GFM like the stream.
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "在数学分析（微积分）中，无穷小乘无穷大是一个典型的**“未定式”**，它的结果取决于无穷小趋近于 0 的速度和无穷大趋近于无穷大的速度**谁更快**。"
        )

        #expect(result.engine == .gfm)
        guard case .paragraph(let inlines) = result.blocks.first else {
            Issue.record("expected one paragraph, got \(result.blocks)")
            return
        }
        #expect(inlines.contains(.strong("“未定式”")))
        let strongIndex = inlines.firstIndex(of: .strong("谁更快"))
        #expect(strongIndex != nil)
        if let strongIndex, strongIndex > 0,
           case .text(let preceding) = inlines[strongIndex - 1] {
            // Boundary recovery no longer splits before a mid-sentence `**`.
            #expect(preceding.hasSuffix("速度"))
        }
    }

    @Test
    func strongTheAdapterRecoversFromATextRunStaysOnGFM() {
        // Cmark cannot pair `**“…”**` here, but the adapter's
        // inline parser already recovers it from the literal text run.
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "- **协作模式：** 我可以将自己视为一个**“精通 Python 的结对编程伙伴”**。你可以直接对我说。"
        )

        #expect(result.engine == .gfm)
        guard case .unorderedList(let items) = result.blocks.first else {
            Issue.record("expected a list, got \(result.blocks)")
            return
        }
        #expect(items[0].content.contains(.strong("协作模式：")))
        #expect(items[0].content.contains(.strong("“精通 Python 的结对编程伙伴”")))
    }

    @Test
    func legacyRecoveryDoesNotInferFormulasInsideProtectedMathAgain() {
        // This block needs legacy recovery for another reason -- a bare
        // `--verbose`, which cmark would turn into an en dash -- and recovery
        // used to normalize it from scratch, nesting the markers of reply
        // 647's formula into raw `\sigmai = \sqrt{(n-1) \lambdai}`. (The
        // interval `[0,+\infty)` was the trigger until a bracket inside a
        // formula stopped counting as an unclosed link.)
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            #"奇异值与特征值的关系为 \( \sigma_i = \sqrt{(n-1) \lambda_i} \)，定义在 \([0,+\infty)\) 上，运行时加 --verbose。"#
        )

        #expect(result.engine == .legacy)
        #expect(!containsProtectionMarker(result.blocks))
        guard case .paragraph(let inlines) = result.blocks.first else {
            Issue.record("expected one paragraph, got \(result.blocks)")
            return
        }
        #expect(inlines.contains { inline in
            guard case .inlineMath(let latex) = inline else { return false }
            return latex.contains(#"\sigma_i"#) && latex.contains(#"\lambda_i"#)
        })
    }

    @Test
    func colonLabelGluedToPrecedingTextStillTakesBoundaryRecovery() {
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "优缺点**优点：**"
        )

        #expect(result.engine == .legacy)
    }

    @Test
    func strongDelimiterPairCountIgnoresCodeMathEscapesAndBreaks() {
        let open = AssistantMarkdownTransportNormalizer.mathOpenMarker
        let close = AssistantMarkdownTransportNormalizer.mathCloseMarker

        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "**a** 和 **b**") == 2)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "`**code**` 与 **粗体**") == 1)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "```\n**code**\n```\n**粗体**") == 1)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: #"\*\*literal\*\* **粗体**"#) == 1)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "\(open)a**b**c\(close) **粗体**") == 1)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "***\n**粗体**") == 1)
        #expect(AssistantGFMMarkdownFallback.strongDelimiterPairCount(in: "***粗斜体***") == 1)
    }

    /// True when a transport protection marker (U+0019...U+001F) leaked into
    /// any parsed text, which is what nested math markers look like.
    /// CommonMark pairs `*` intra-word, so two optimality stars in one
    /// paragraph — the ordinary way to write a KKT condition — became a single
    /// emphasis span that swallowed the math delimiters between them. The
    /// formulas then reached the screen as `x^` with the star, the subscripts
    /// and the braces stripped. `_` was already protected inside math for the
    /// same reason; `*` was not.
    @Test
    func superscriptStarsDoNotPairAsEmphasisAcrossTwoInlineFormulas() {
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "在最优点 \\(x^*\\)，若满足正则性条件，则存在乘子 \\(\\lambda_i^*\\)，使得："
        )

        #expect(!containsProtectionMarker(result.blocks))
        guard case .paragraph(let inlines) = result.blocks.first else {
            Issue.record("expected one paragraph, got \(result.blocks)")
            return
        }
        let formulas = inlines.compactMap { inline -> String? in
            guard case .inlineMath(let latex) = inline else { return nil }
            return latex
        }
        #expect(formulas == [#"x^*"#, #"\lambda_i^*"#])
        #expect(!inlines.contains { inline in
            if case .emphasis = inline { return true }
            return false
        })
    }

    /// `x[2r](\omega_N^2)^{kr}` in an FFT derivation is a
    /// CommonMark link, text `2r`, wherever it stands. The display formula
    /// split around it and the whole `aligned` block showed as prose with
    /// `\begin{aligned}` in it; an inline formula did the same.
    @Test
    func bracketThenParenthesisInsideMathIsNotALink() {
        let display = #"""
        X[k]&=\sum_{r=0}^{N/2-1}x[2r](\omega_N^2)^{kr}
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "前文：\n\n$$\n" + display + "\n$$\n\n后文。"
        )
        #expect(!containsProtectionMarker(blocks))
        #expect(blocks.contains { block in
            if case .displayMath(let latex) = block { return latex == display }
            return false
        })

        let inline = AssistantMarkdownPipeline.parseBlocks(
            from: #"偶数项 $x[2r](\omega_N^2)^{kr}$ 与 [链接](https://example.com)。"#
        )
        #expect(!containsProtectionMarker(inline))
        guard case .paragraph(let inlines) = inline.first else {
            Issue.record("expected one paragraph, got \(inline)")
            return
        }
        #expect(inlines.contains(.inlineMath(#"x[2r](\omega_N^2)^{kr}"#)))
        // A link in the prose around it is still a link.
        #expect(inlines.contains { inline in
            if case .link = inline { return true }
            if case .linkChildren = inline { return true }
            return false
        })
    }

    /// Two `$` on one line of R code read as an inline formula.
    /// The code block lost both dollars and, with the bracket marker, the
    /// `[` between them. Formula passes leave fenced code alone.
    @Test
    func dollarsInsideFencedCodeStayCode() {
        let code = #"scores$condition <- metadata[scores$sample, "condition"]"#
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "代码：\n\n```r\n" + code + "\n```\n\n公式 $x[2r](\\omega_N^2)^{kr}$ 照旧。"
        )
        #expect(!containsProtectionMarker(blocks))
        #expect(blocks.contains { block in
            if case .code(_, let content) = block {
                return content.trimmingCharacters(in: .newlines) == code
            }
            return false
        })
        #expect(blocks.contains { block in
            if case .paragraph(let inlines) = block {
                return inlines.contains(.inlineMath(#"x[2r](\omega_N^2)^{kr}"#))
            }
            return false
        })
    }

    @Test
    func displayMathKeepsItsStarsSubscriptsAndBraces() {
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "\\[\n\\nabla f(x^*)+\\sum_{i=1}^m \\lambda_i^* \\nabla h_i(x^*)=0,\n\\]"
        )

        #expect(!containsProtectionMarker(result.blocks))
        // A `\\[ ... \\]` block is its own block kind, not a paragraph.
        let formulas = result.blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }
        #expect(
            formulas == [#"\nabla f(x^*)+\sum_{i=1}^m \lambda_i^* \nabla h_i(x^*)=0,"#]
        )
    }

    /// The protection may only reach stars the math delimiters own. Emphasis
    /// in prose, next to a formula on the same line, still has to work.
    @Test
    func proseEmphasisBesideAFormulaIsUnaffected() {
        let result = AssistantMarkdownParseRouter.parseCommittedPresentation(
            "看 \\(x^*\\) 和 *这段强调*，以及 **这段加粗**。"
        )

        #expect(!containsProtectionMarker(result.blocks))
        guard case .paragraph(let inlines) = result.blocks.first else {
            Issue.record("expected one paragraph, got \(result.blocks)")
            return
        }
        #expect(inlines.contains(.emphasis("这段强调")))
        #expect(inlines.contains(.strong("这段加粗")))
        #expect(inlines.contains { inline in
            guard case .inlineMath(let latex) = inline else { return false }
            return latex == #"x^*"#
        })
    }

    private func containsProtectionMarker(_ blocks: [AssistantMarkdownBlock]) -> Bool {
        // 0x16 is the open-bracket marker; the range must keep covering
        // every transport marker or a leak of the newest one reads as clean.
        let markers = CharacterSet(
            charactersIn: UnicodeScalar(0x16)!...UnicodeScalar(0x1F)!
        )
        func inText(_ text: String) -> Bool {
            text.unicodeScalars.contains { markers.contains($0) }
        }
        func inInlines(_ inlines: [AssistantMarkdownInline]) -> Bool {
            inlines.contains { inline in
                switch inline {
                case .text(let text), .strong(let text), .emphasis(let text),
                     .strikethrough(let text), .inlineCode(let text),
                     .inlineMath(let text), .displayMath(let text),
                     .link(let text, _):
                    return inText(text)
                case .strongChildren(let children), .emphasisChildren(let children),
                     .strikethroughChildren(let children), .linkChildren(let children, _):
                    return inInlines(children)
                }
            }
        }
        return blocks.contains { block in
            switch block {
            case .heading(_, let text), .recoveryText(let text), .displayMath(let text):
                return inText(text)
            case .richHeading(_, let content), .paragraph(let content):
                return inInlines(content)
            case .unorderedList(let items):
                return items.contains { inInlines($0.content) }
            case .orderedList(let items):
                return items.contains { inInlines($0.content) }
            case .quote(let lines):
                return lines.contains { inInlines($0.content) }
            case .table(let table):
                return (table.headers + table.rows.flatMap(\.cells)).contains(where: inInlines)
            case .divider, .code:
                return false
            }
        }
    }
}
