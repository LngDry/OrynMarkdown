import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownPipelineTests {
    @Test
    func closesProviderStrongSpanAtItsPhysicalLineBoundary() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "历史与演变：**这一行需要完整强调\n下一行保持普通正文。"
        )

        guard case .paragraph(let inline) = blocks.first else {
            Issue.record("Expected one recovered prose paragraph")
            return
        }
        #expect(inline.contains(.strong("这一行需要完整强调")))
        #expect(
            AssistantMarkdownInlineParser.renderText(inline)
                == "历史与演变：这一行需要完整强调\n下一行保持普通正文。"
        )
    }

    @Test
    func unmatchedMathDelimitersNeverTruncateCompletedVisibleText() {
        #expect(
            AssistantMarkdownTransportNormalizer.protectMathDelimiters(
                #"前缀 \(未闭合尾部"#
            ) == #"前缀 \(未闭合尾部"#
        )
        #expect(
            AssistantMarkdownTransportNormalizer.protectDisplayMathDelimiters(
                #"前缀 \[未闭合尾部"#
            ) == #"前缀 \[未闭合尾部"#
        )
        #expect(
            AssistantMarkdownTransportNormalizer.protectDollarDisplayMathDelimiters(
                "前缀 $$未闭合尾部"
            ) == "前缀 $$未闭合尾部"
        )
    }

    @Test
    func pairedProviderEscapedDisplayDelimitersDoNotLeakBackslashes() throws {
        let source = #"\\[\\frac{1}{n}\\lVert X-ZU_k^T\\rVert_F^{2}\\]"#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)

        let block = try #require(blocks.first)
        guard case .displayMath(let latex) = block else {
            Issue.record("Expected one display-math block, got \(block)")
            return
        }

        #expect(latex.contains(#"\frac{1}{n}"#))
        #expect(latex.contains(#"\lVert"#))
        #expect(!latex.contains(#"\["#))
        #expect(!latex.contains(#"\]"#))
    }

    @Test
    func blankSeparatedDollarFormulaIsOneDisplayBlockWithoutVisibleDelimiters() {
        let source = #"""
        样本得分为：
        $$ t_{ik} = \mathbf{x}_i^T v_k.

        $$
        后续正文。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }

        #expect(displays.count == 1)
        #expect(displays.first?.contains(#"t_{ik}"#) == true)
        #expect(displays.first?.contains(#"\mathbf{x}_i^T"#) == true)
        #expect(!AssistantMarkdownPipeline.visibleText(from: source).contains("$$"))
    }

    @Test
    func blankLinesInsideBracketDisplayRemainOwnedByOneRecoveryBlock() throws {
        let source = #"""
        \[
        \begin{aligned}
        w_1 &= \operatorname{argmax}_{\lVert w\rVert=1}

            \operatorname{Var}(Xw) \\
            &= \operatorname{argmax}_{\lVert w\rVert=1}
               \frac{1}{n}\lVert Xw\rVert^2
        \end{aligned}
        \]
        """#
        let result = AssistantMarkdownParseRouter.parse(source)
        let formulas = result.blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }

        #expect(formulas.count == 1)
        let formula = try #require(formulas.first)
        #expect(formula.contains(#"\operatorname{Var}(Xw)"#))
        #expect(formula.contains(#"\frac{1}{n}"#))
    }

    @Test
    func blankLinesBeforeARealDollarCloserDoNotTriggerEarlyRecovery() throws {
        let source = #"""
        $$
        \begin{aligned}
        w_1 &= \operatorname{argmax}_{\lVert w\rVert=1}

            \operatorname{Var}(Xw) \\
            &= \frac{1}{n}\lVert Xw\rVert^2
        \end{aligned}
        $$
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let formula = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)

        #expect(formula.contains(#"\operatorname{Var}(Xw)"#))
        #expect(formula.contains(#"\frac{1}{n}"#))
    }

    @Test
    func proseTrailingDollarDisplayOpenerBecomesASeparateFormulaBlock() throws {
        let source = #"""
        重建误差（Frobenius 范数）： $$
        \lVert X-\widehat{X}\rVert_F^2 = \sum_{j=k+1}^{p}\sigma_j^2
        $$

        7. 算法流程
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        let prose = blocks.compactMap { block -> String? in
            guard case .paragraph(let inline) = block else { return nil }
            return AssistantMarkdownInlineParser.renderText(inline)
        }.joined(separator: "\n")

        #expect(display.contains(#"\lVert X-\widehat{X}\rVert_F^2"#))
        #expect(display.contains(#"\sum_{j=k+1}^{p}\sigma_j^2"#))
        #expect(prose.contains("重建误差（Frobenius 范数）："))
        #expect(!prose.contains("$$"))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                display,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )
    }

    @Test
    func frobeniusFormulaWithRawBracketCloserDoesNotLeakAsProse() throws {
        let source = #"""
        重构误差（Frobenius 范数）为

        \[
        |\widetilde{X}-\widehat{X}|F^2=\sum_{j=k+1}^{d}\lambda_j
        ]

        即等于被舍弃的特征值之和。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }
        let display = try #require(displays.first)
        let prose = blocks.compactMap { block -> String? in
            guard case .paragraph(let inline) = block else { return nil }
            return AssistantMarkdownInlineParser.renderText(inline)
        }.joined(separator: "\n")

        #expect(displays.count == 1)
        #expect(display.contains(#"\sum_{j=k+1}^{d}\lambda_j"#))
        #expect(!prose.contains(#"\["#))
        #expect(!prose.components(separatedBy: .newlines).contains("]"))
        #expect(prose.contains("即等于被舍弃的特征值之和。"))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                display,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )
    }

    @Test
    func markdownListsNeverMixCardsAndBullets() throws {
        let source = #"""
        - **模板（Templates）：** 允许编写类型无关的通用代码。
          - **STL：** 提供容器与算法。
        - 普通列表说明。
        - **智能指针：** 自动管理资源。
        """#
        let list = try #require(
            AssistantMarkdownRenderSectionBuilder.sections(
                from: AssistantMarkdownPipeline.parseBlocks(from: source)
            ).compactMap { section -> [AssistantUnorderedListRenderItem]? in
                guard case .unorderedList(let items) = section else { return nil }
                return items
            }.first
        )

        #expect(list.count == 4)
        #expect(list.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
        #expect(list[0].content.string.contains("模板（Templates）"))
        #expect(list[2].content.string.contains("普通列表说明"))
    }

    @Test
    func ordinaryBackslashAndBracketTextIsNotPromotedToMath() {
        let source = #"日志路径 C:\\[archive]\\result 保持普通文字。"#

        #expect(
            AssistantMarkdownTransportNormalizer.protectDisplayMathDelimiters(source)
                == source
        )
        #expect(
            !AssistantMarkdownPipeline.parseBlocks(from: source).contains { block in
                if case .displayMath = block { return true }
                return false
            }
        )
    }

    @Test
    func repairsOnlyHighConfidenceLineLeadingSingleDollarDisplayMath() {
        let malformed = #"$X=\begin{bmatrix}x_1^T \\ x_2^T\end{bmatrix}"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedSingleDollarDisplayLines(malformed)
                == #"$$X=\begin{bmatrix}x_1^T \\ x_2^T\end{bmatrix}$$"#
        )

        let ordinary = "价格 $100，股票 $AAPL，普通文字保持原样。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedSingleDollarDisplayLines(ordinary)
                == ordinary
        )

        let fenced = #"""
        ```text
        $X=\begin{bmatrix}x\end{bmatrix}
        ```
        """#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedSingleDollarDisplayLines(fenced)
                == fenced
        )
    }

    @Test
    func dirtySingleDollarPairAcrossChineseProseNeverOwnsMathTypography() throws {
        let source = "上述问题的解是 $Σ 的特征分解，随后取前 k$ 个主成分。"

        #expect(
            !AssistantMarkdownTransportNormalizer
                .isEligibleSingleDollarInlineMathBody("Σ 的特征分解，随后取前 k")
        )
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeForMarkdownParsing(source)
        #expect(
            !normalized.contains(
                AssistantMarkdownTransportNormalizer.mathOpenMarker
            )
        )
        #expect(AssistantMarkdownPipeline.visibleText(from: source) == source)
    }

    @Test
    func strayDollarCannotConsumeValidFormulaOnFollowingPhysicalLine() throws {
        let source = "第一行 $Σ 的说明没有关闭\n下一行 $x$ 正常。"
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let inlineMath = blocks.flatMap { block -> [String] in
            guard case .paragraph(let inline) = block else { return [] }
            return inline.compactMap { segment in
                guard case .inlineMath(let latex) = segment else { return nil }
                return latex
            }
        }

        #expect(inlineMath == ["x"])
        let visible = AssistantMarkdownPipeline.visibleText(from: source)
        #expect(visible.contains("第一行 $Σ 的说明没有关闭"))
        #expect(visible.contains("下一行 x 正常。"))
    }

    @Test
    func repairsOnlyHighConfidenceStandaloneBracketDisplayGroups() throws {
        let malformed = #"""
        重构均方误差为
        [
        MSE=\frac{1}{np}\sum_{j=k+1}^{p}\lambda_j
        ]
        后续普通文字。
        """#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(malformed)

        #expect(repaired.contains(#"\["#))
        #expect(repaired.contains(#"\]"#))
        #expect(!repaired.components(separatedBy: .newlines).contains("["))
        #expect(!repaired.components(separatedBy: .newlines).contains("]"))

        let displayBlocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
            .compactMap { block -> String? in
                guard case .displayMath(let latex) = block else { return nil }
                return latex
            }
        #expect(try #require(displayBlocks.first).contains(#"\frac{1}{np}"#))

        let ordinary = "说明如下：\n[\n这是一段普通文字。\n]\n正文继续。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedDisplayMathBoundaries(ordinary) == ordinary
        )
    }

    @Test
    func repairsAHighConfidenceDisplayOpenerWithARawCloserWithoutTouchingProse() throws {
        let malformed = #"""
        重构误差为 \[
        MSE=\frac{1}{n}\lVert X_c-ZW^\top\rVert_F^2
        =\frac{1}{n}\sum_{j=k+1}^{p}\lambda_j ] 该式表明误差等于被舍弃特征值之和。
        后续普通文字。
        """#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(malformed)

        #expect(repaired.contains(#"\lambda_j \] 该式表明"#))
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        #expect(display.contains(#"\frac{1}{n}"#))
        #expect(display.contains(#"\sum_{j=k+1}^{p}"#))

        let ordinary = #"数组说明为 \[first, second]，保持普通文字。"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedDisplayMathBoundaries(ordinary) == ordinary
        )
    }

    /// Real answer, 2026-09-23: `\lambda\,g` reached SwiftMath as the
    /// unknown `\lambdag` because the thin space was dropped instead of
    /// replaced, and the whole display fell back to Unicode text.
    @MainActor
    @Test
    func spacingControlAfterACommandStillEndsThatCommand() throws {
        let source = "构造**拉格朗日函数**  \n\\[\n\\mathcal{L}(\\mathbf{x},\\lambda) = f(\\mathbf{x}) + \\lambda\\,g(\\mathbf{x}) + \\alpha\\;\\beta\\!\\gamma\n\\]  \n其中 $\\lambda$ 为乘数。\n"
        let session = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        )
        var displays: [String] = []
        for block in session.renderBlocks where block.stableText == nil {
            for item in AssistantMarkdownPipeline.renderSectionItems(
                from: block.fallbackMarkdown,
                usesCompletionLayout: false,
                presentationMode: block.presentationMode,
                parseEngine: block.parseEngine
            ) {
                if case .displayMath(let latex, _) = item.section {
                    displays.append(latex)
                }
            }
        }
        let display = try #require(displays.first)
        #expect(!display.contains(#"\lambdag"#), "\(display)")
        // The only comma is the argument separator: no spacing control
        // leaked as visible punctuation.
        #expect(display.filter { $0 == "," }.count == 1, "\(display)")
        #expect(!display.contains("!") && !display.contains(";"), "\(display)")
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                display,
                pointSize: AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
            ),
            "\(display)"
        )
    }

    @Test
    func casesRowSpacingIsNotRepairedAsARawDisplayCloser() throws {
        let partial = #"""
        \[
        \int_1^{+\infty}\frac{1}{x^p}\,dx =
        \begin{cases}
        收敛, & p > 1 \\[4pt]
        发散, & p
        """#
        let repairedPartial = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(partial)

        #expect(repairedPartial == partial)
        #expect(!repairedPartial.contains(#"\\[4pt\]"#))

        let completed = partial + #"""
         \le 1
        \end{cases}
        \]
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: completed)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)

        #expect(display.contains(#"\begin{cases}"#))
        #expect(display.contains(#"\\[4pt]"#))
        #expect(display.contains(#"\end{cases}"#))
    }

    /// A stream that stops inside the same `cases`: `\\[4pt]` is row spacing,
    /// not a provider-escaped `\\[` opening a second display. Read as an
    /// opener, it was stripped as "not a formula", leaving `p > 1 4pt]` as
    /// prose and the outer formula unclosed.
    @Test
    func terminalRepairKeepsRowSpacingInsideTheUnfinishedFormula() {
        let partial = #"""
        \[
        \int_1^{+\infty}\frac{1}{x^p}\,dx =
        \begin{cases}
        收敛, & p > 1 \\[4pt]
        发散, & p
        """#
        let terminal = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(partial)

        #expect(terminal.contains(#"p > 1 \\[4pt]"#))
        #expect(terminal.hasSuffix(#"\]"#))
        #expect(terminal.hasPrefix(partial))
    }

    @Test
    func screenshotEigenEquationNeverLeavesARawClosingBracketBlock() throws {
        let malformed = #"""
        前 k 个特征向量构成投影矩阵

        \[
        S v_k = \lambda_k v_k,\quad \lambda_1 \ge \lambda_2 \ge \cdots \ge \lambda_p \ge 0
        ]

        后续说明。
        """#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(malformed)

        #expect(!normalized.components(separatedBy: .newlines).contains("]"))
        let displays = AssistantMarkdownPipeline.parseBlocks(from: malformed)
            .compactMap { block -> String? in
                guard case .displayMath(let latex) = block else { return nil }
                return latex
            }
        #expect(try #require(displays.first).contains(#"S v_k"#))
    }

    @Test
    func promotedProjectionEquationConsumesItsOrphanRawCloser() throws {
        let malformed = #"""
        降维表示

        取前 d 个特征向量组成投影矩阵：

        V_(d) = [v_(1), v_(2), ..., v_(d)] \in \mathbb R(p\times d)

        ]

        则原始中心化数据在低维空间的坐标为：
        """#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(malformed)

        #expect(!normalized.components(separatedBy: .newlines).contains("]"))
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        let swiftMathSource = AssistantSwiftMathSourceNormalizer
            .normalize(display)
        #expect(swiftMathSource.contains(#"V_{d}"#))
        #expect(swiftMathSource.contains(#"v_{1}"#))
        #expect(swiftMathSource.contains(#"\mathbb{R}^{p\times d}"#))
        #expect(!swiftMathSource.contains("_("))
    }

    @Test
    func doubleEscapedPCAOptimizationBlocksNeverSplitIntoBareMathAndRawTeX() throws {
        let malformed = #"""
        等价形式：最小化重构误差

        \\[
        \min_{W\in\mathbb{R}^{d\times k},W^TW=I}\lVert \widetilde{X}-WW^T\widetilde{X}\rVert_F^2
        ]

        其中 \(\lVert\cdot\rVert_F\) 为 Frobenius 范数。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }

        #expect(displays.count == 1)
        let display = try #require(displays.first)
        #expect(display.contains(#"\min_{W\in\mathbb{R}"#))
        #expect(display.contains(#"WW^T"#))
        #expect(display.contains(#"\rVert_F^2"#))

        let prose = blocks.compactMap { block -> String? in
            guard case .paragraph(let inline) = block else { return nil }
            return AssistantMarkdownInlineParser.renderText(inline)
        }.joined(separator: "\n")
        #expect(!prose.contains(#"\["#))
        #expect(!prose.components(separatedBy: .newlines).contains("]"))
    }

    @Test
    func multiplyEscapedDisplayDelimiterConsumesTheEntireSlashRun() throws {
        let malformed = #"""
        PCA 等价于：
        \\\\[
        \min_{W^TW=I_k}\sum_{i=1}^{n}\lVert x_i-WW^Tx_i\rVert^2
        ]
        后续正文。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }
        let display = try #require(displays.first)

        #expect(displays.count == 1)
        #expect(display.contains(#"\min_{W^TW=I_k}"#))
        let prose = blocks.compactMap { block -> String? in
            guard case .paragraph(let inline) = block else { return nil }
            return AssistantMarkdownInlineParser.renderText(inline)
        }.joined(separator: "\n")
        #expect(!prose.contains(#"\["#))
        #expect(!prose.contains(#"\\["#))
        #expect(!prose.components(separatedBy: .newlines).contains("]"))
    }

    @Test
    func unclosedInlineDollarIsClosedOnlyForStructuredMathAtLineBoundary() {
        let malformed = #"""
        PCA 的目标是找到标准正交基 $\{w_1,\dots,w_k\}\subset\mathbb{R}^p
        2. 最大方差形式
        """#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairUnclosedHighConfidenceInlineDollarLines(malformed)

        #expect(repaired.contains(
            #"$\{w_1,\dots,w_k\}\subset\mathbb{R}^p$"#
        ))

        let delayedCloser = #"""
        PCA 的目标是找到标准正交基 $\{w_1,\dots,w_k\}\subset\mathbb{R}^p

        $
        2. 最大方差形式
        """#
        let repairedDelayedCloser = AssistantMarkdownTransportNormalizer
            .repairUnclosedHighConfidenceInlineDollarLines(delayedCloser)
        #expect(repairedDelayedCloser.contains(
            #"$\{w_1,\dots,w_k\}\subset\mathbb{R}^p$"#
        ))
        #expect(!repairedDelayedCloser.components(separatedBy: .newlines).contains("$"))

        let ordinary = "价格是 $100\n股票是 $AAPL\n正文。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairUnclosedHighConfidenceInlineDollarLines(ordinary)
                == ordinary
        )
    }

    @Test
    func lineSealedContextualVariablesRecoverWithoutPromotingPricesOrTickers() {
        let malformed = #"""
        - 矩阵 $C
        - 特征分解：$C = W\Lambda W^T
        - $
        选取前 $k
        """#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairUnclosedHighConfidenceInlineDollarLines(malformed)

        #expect(repaired.contains("- 矩阵 $C$"))
        #expect(repaired.contains(#"- 特征分解：$C = W\Lambda W^T$"#))
        #expect(repaired.contains("选取前 $k$"))
        #expect(!repaired.components(separatedBy: .newlines).contains("- $"))

        let ordinary = "价格 $k\n股票 $C\n代码 $A\n预算 $x"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairUnclosedHighConfidenceInlineDollarLines(ordinary)
                == ordinary
        )
    }

    @Test
    func lineSealedSingleLetterMathDoesNotDependOnProseKeywords() {
        let source = "通常先对 $X\n然后计算协方差。"
        let repaired = AssistantMarkdownTransportNormalizer
            .repairUnclosedHighConfidenceInlineDollarLines(source)

        #expect(repaired == "通常先对 $X$\n然后计算协方差。")
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairUnclosedHighConfidenceInlineDollarLines(
                    "股票 $X\n预算 $k\n价格 $C"
                )
                == "股票 $X\n预算 $k\n价格 $C"
        )
    }

    @Test
    func completedPresentationRemovesAnOrphanDollarDisplayDelimiter() {
        let source = #"""
        样本协方差矩阵为：
        \[
        S=\frac{1}{n-1}\widetilde X^\top\widetilde X
        \]

        $$
        """#
        let terminal = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(source)

        #expect(!terminal.components(separatedBy: .newlines).contains("$$"))
        #expect(terminal.contains(#"S=\frac{1}{n-1}"#))
    }

    @Test
    func completedPresentationOmitsAnUnfinishedFormulaTableRow() throws {
        let source = #"""
        | 项目 | 数学表达 |
        | --- | --- |
        | 降维投影 | \(Z=\widetilde XW_k\) |
        | 重构误差 | \[
        """#
        let terminal = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(source)

        #expect(!terminal.contains("重构误差"))
        #expect(!terminal.contains(#"\["#))
        guard case .table(let table) = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        ) else {
            Issue.record("Expected the completed prefix to remain a table")
            return
        }
        #expect(table.rows.count == 1)
        #expect(table.rows.first?.cells.first == [.text("降维投影")])
    }

    @Test
    func classifiedMathCanonicalizesStatisticsOperatorsAndReciprocal() {
        let source = #"Var(z_j)=1/(n-1)\lVert z_j\rVert_2^2"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(source)

        #expect(normalized.contains(#"\operatorname{Var}(z_j)"#))
        #expect(normalized.contains(#"\frac{1}{n-1}"#))
        #expect(!normalized.contains("1/(n-1)"))

        let adjacentUnicode = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource("Cw = λw, S = WΛW^T, ΣV, p×k")
        #expect(adjacentUnicode.contains(#"Cw = \lambda w"#))
        #expect(adjacentUnicode.contains(#"S = W\Lambda W^{\top}"#))
        #expect(adjacentUnicode.contains(#"\Sigma V"#))
        #expect(adjacentUnicode.contains(#"p\times k"#))
    }

    @Test
    func terminalSimpleSymbolRelationClosesDroppedDollarWithoutTouchingCurrency() {
        let repaired = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(
                "选择 $w=v"
            )
        // This helper repairs transport delimiters only. The normalizer/parser
        // subsequently owns converting the now-complete `$...$` span into a
        // math node; changing delimiter families here would make the helper
        // non-idempotent with the rest of the terminal repair pipeline.
        #expect(repaired == "选择 $w=v$")

        let scripted = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(
                "令 $x_1=0"
            )
        #expect(scripted == "令 $x_1=0$")

        let currency = "价格为 $100"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairTerminalPendingMathForPresentation(currency)
                == currency
        )
        let ticker = "关注 $AAPL"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairTerminalPendingMathForPresentation(ticker)
                == ticker
        )
    }

    @Test
    func semanticMatrixSymbolsUseMathOwnershipInChineseDefinitions() {
        let source = "C 是对称半正定矩阵；对协方差矩阵 S 做特征分解。"
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(normalized.contains(#"\(C\) 是对称半正定矩阵"#))
        #expect(normalized.contains(#"协方差矩阵 \(S\) 做特征分解"#))
    }

    @Test
    func trailingSingleDollarOwnsTheNextSealedDisplayFormula() throws {
        let source = #"""
        则有 \(\lambda_j=d_j^2/(n-1)\)，且主成分为 $
        Z = U_k D_k
        后续正文。
        """#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(!normalized.contains("为 $"))
        #expect(normalized.contains(#"\[Z = U_k D_k\]"#))
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        #expect(display == "Z = U_k D_k")
        #expect(AssistantMarkdownPipeline.visibleText(from: source).contains("后续正文。"))

        let ordinary = "价格以美元 $\n下一段普通说明。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(ordinary)
                .contains("美元 $")
        )
    }

    @Test
    func compactInlineDollarMathSplitByOnePhysicalLineRemainsOneAtom() throws {
        let source = "第 \\(k\\) 主成分：在已找到前 $k-\n1$ 个主成分后继续。"
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(normalized.contains("$k-1$"))
        #expect(!normalized.contains("$k-\n"))
        guard case .paragraph(let inline) = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        ) else {
            Issue.record("Expected the repaired source to remain one paragraph")
            return
        }
        #expect(inline.contains(.inlineMath("k-1")))
        #expect(
            AssistantMarkdownInlineParser.renderText(inline)
                .contains("在已找到前 k-1 个主成分后继续")
        )
    }

    @Test
    func equationTagsAreRemovedOnlyInsideClassifiedMath() {
        let tagged = #"\frac{1}{2}\rho v_1^2 + \rho g z_1 = p_2 \tag1"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(tagged)

        #expect(!normalized.contains(#"\tag"#))
        // The number stays, a quad after the formula.
        #expect(normalized.hasSuffix(#"p_2 \qquad (1)"#))
        #expect(normalized.contains(#"\frac{1}{2}"#))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                normalized,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )

        let prose = #"正文里的 \tag1 保持原始文本。"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(prose)
                .contains(#"\tag1"#)
        )
    }

    @Test
    func sealedTableCellKeepsItsCompleteLimitFormulaOwner() throws {
        let source = #"""
        | 判别法 | 含义 |
        | --- | --- |
        | 极限比较 | 极限 \(\lim_{x\to a^+} f(x)\) |
        """#

        guard case .table(let table) = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        ) else {
            Issue.record("Expected a structured table")
            return
        }
        #expect(
            table.rows.first?.cells.last?.contains(
                .inlineMath(#"\lim_{x\to a^+} f(x)"#)
            ) == true
        )
    }

    @Test
    func tableCellContextualVariableClosesBeforeItsOuterPipe() throws {
        let source = #"""
        | 表达式 | 含义 |
        | --- | --- |
        | \(Z_k = \widetilde XW_k\) | 前 $k |
        """#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(normalized.contains(#"| \(Z_k = \widetilde XW_k\) | 前 $k$ |"#))
        guard case .table(let table) = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        ) else {
            Issue.record("Expected a structured table")
            return
        }
        #expect(table.rows.first?.cells.last?.contains(.inlineMath("k")) == true)
    }

    @Test
    func multilineDisplayFormulaInsideTableCellBecomesOneInlineOwnedCell() throws {
        let source = #"""
        | 项目 | 含义 |
        | --- | --- |
        | 重构误差 | \[
        \lVert X-\widehat X\rVert_F^2 = \sum_{j=k+1}^{d}\lambda_j
        \] |
        """#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(!normalized.contains(#"| 重构误差 | \["#))
        #expect(normalized.contains(
            #"| 重构误差 | \(\Vert X-\widehat X\Vert_F^2 = \sum_{j=k+1}^{d}\lambda_j\) |"#
        ))
        guard case .table(let table) = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        ) else {
            Issue.record("Expected the recovered source to remain a table")
            return
        }
        guard case .inlineMath(let latex) = try #require(
            table.rows.first?.cells.last?.first
        ) else {
            Issue.record("Expected one formula-owned value cell")
            return
        }
        #expect(latex.contains(#"\sum_{j=k+1}^{d}\lambda_j"#))
    }

    @Test
    func texSpacingControlsNeverLeakAsVisibleExclamationMarks() throws {
        let source = #"""
        \[
        tr\!(V_k^T \Sigma_{\!svd\!} V_k)
        \]
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(display)

        #expect(!display.contains("!"))
        // SwiftMath 1.7.3 rejects `\operatorname`; its normalizer spells
        // named operators `\mathrm{...}`.
        #expect(normalized.contains(#"\mathrm{tr}("#))
        #expect(normalized.contains(#"\Sigma_{\mathrm{svd}}"#))
    }

    @Test
    func plainRealSpaceDimensionInsideMathUsesBlackboardNotation() {
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(
                "U\\in R(n\\times d), V\\in R(d\\times p)"
            )

        #expect(normalized.contains(#"\mathbb{R}^{n\times d}"#))
        #expect(normalized.contains(#"\mathbb{R}^{d\times p}"#))
    }

    @Test
    func doubleEscapedSubstackOptimizationRemainsOneDisplayBlock() throws {
        let malformed = #"""
        即：
        \\[
        w_k=\argmax_{\substack{w:\lVert w\rVert=1 \\ w\perp w_1,\ldots,w_{k-1}}}w^TSw
        ]
        其解为对应的特征向量。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }

        #expect(displays.count == 1)
        let display = try #require(displays.first)
        #expect(display.contains(#"\argmax"#))
        #expect(display.contains(#"\substack"#))
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(display)
        #expect(!normalized.contains(#"\substack"#))
        #expect(normalized.contains(#"\begin{matrix}\scriptstyle "#))
        #expect(normalized.components(separatedBy: #"\scriptstyle "#).count == 3)
        #expect(normalized.contains(#"\end{matrix}"#))
        #expect(normalized.contains(#"\mathrm{arg\,max}"#))
        #expect(normalized.contains(#"\Vert w\Vert"#))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                display,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )
    }

    @Test
    func mixedEscapedDisplayDelimitersStillProduceOneFormulaBlock() throws {
        let malformed = #"""
        \\[
        \begin{aligned}
        \max_{w_k}\;& w_k^\top \Sigma w_k \\
        & w_k^\top w_j = 0,\quad j < k
        \end{aligned} ]
        后续正文保持可见。
        """#

        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)

        #expect(display.contains(#"\begin{aligned}"#))
        #expect(display.contains(#"w_k^\top"#))
        #expect(!display.contains(#"\["#))
        #expect(!display.contains(#"\]"#))
        #expect(
            blocks.contains { block in
                guard case .paragraph(let inline) = block else { return false }
                return AssistantMarkdownInlineParser.renderText(inline)
                    .contains("后续正文保持可见。")
            }
        )
    }

    @Test
    func alignedOptimizationWithoutAnEqualsSignRecoversItsRawCloser() throws {
        let malformed = #"""
        第一主成分方向为：
        \[
        \begin{aligned}
        \max_{w\in\mathbb{R}^{p}} & w^\top S w \\
        \end{aligned}
        ]
        利用拉格朗日乘子法继续推导。
        """#
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let displays = blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }
        let display = try #require(displays.first)
        let prose = blocks.compactMap { block -> String? in
            guard case .paragraph(let inline) = block else { return nil }
            return AssistantMarkdownInlineParser.renderText(inline)
        }.joined(separator: "\n")

        #expect(displays.count == 1)
        #expect(display.contains(#"\begin{aligned}"#))
        #expect(display.contains(#"\max_{w\in\mathbb{R}^{p}}"#))
        #expect(!prose.contains(#"\begin{aligned}"#))
        #expect(!prose.components(separatedBy: .newlines).contains("]"))
        #expect(prose.contains("利用拉格朗日乘子法继续推导。"))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                display,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )
    }

    @Test
    func unclosedHighConfidenceDisplayStopsBeforeLaterProse() throws {
        let malformed = #"""
        矩阵为：\[
        \widetilde{X} = ZW_K^\top
        下一节正文必须继续渲染。
        """#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(malformed)

        #expect(repaired.contains(#"ZW_K^\top \]"#))
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: malformed)
        let display = try #require(blocks.compactMap { block -> String? in
            guard case .displayMath(let latex) = block else { return nil }
            return latex
        }.first)
        #expect(display.contains(#"\widetilde{X}"#))
        #expect(
            blocks.contains { block in
                guard case .paragraph(let inline) = block else { return false }
                return AssistantMarkdownInlineParser.renderText(inline)
                    .contains("下一节正文必须继续渲染。")
            }
        )
    }

    @Test
    func swiftMathDropsUnsupportedNegativeThinSpaceWithoutChangingTranspose() {
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(
            #"W_K^{\!\top} = \widetilde{X}"#
        )

        #expect(!normalized.contains(#"\!"#))
        #expect(!normalized.contains("!"))
        #expect(normalized.contains(#"\top"#))
    }

    @Test
    func repairsOnlyCompleteUndelimitedMatrixEquations() throws {
        let malformed = #"X = \begin{bmatrix}x_1^T \\ x_2^T\end{bmatrix}\in\mathbb{R}^{n\times p}"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(malformed)
        #expect(repaired.hasPrefix(#"\["#))
        #expect(repaired.hasSuffix(#"\]"#))

        let block = try #require(AssistantMarkdownPipeline.parseBlocks(from: malformed).first)
        guard case .displayMath(let latex) = block else {
            Issue.record("Expected the undelimited matrix to become display math")
            return
        }
        #expect(latex.contains(#"\begin{bmatrix}"#))
        #expect(latex.contains(#"\end{bmatrix}"#))

        let prose = #"文档中提到 \begin{bmatrix} 和 \end{bmatrix} 两个命令。"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedDisplayMathBoundaries(prose) == prose
        )
        let fenced = #"""
        ```tex
        X = \begin{bmatrix}x\end{bmatrix}
        ```
        """#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairMalformedDisplayMathBoundaries(fenced) == fenced
        )
    }

    @Test
    func routesOnlyWholeHighConfidenceUndelimitedEquationsToDisplayMath() throws {
        let source = #"""
        Explained_j = \frac{\lambda_j}{\sum_{i=1}^{D}\lambda_i}
        Cumulative(K)=\sum_{j=1}^{K}\lambda_j/(\sum_{i=1}^{D}\lambda_i)
        X=ZU_k^T+1_n\mu^T
        """#
        let displays = AssistantMarkdownPipeline.parseBlocks(from: source)
            .compactMap { block -> String? in
                guard case .displayMath(let latex) = block else { return nil }
                return latex
            }

        #expect(displays.count == 3)
        #expect(displays[0].contains(#"\frac"#))
        #expect(displays[1].contains(#"\sum"#))
        #expect(displays[2].contains(#"U_k^T"#))

        let ordinary = #"""
        普通文字 = 保持正文，不升级为公式。
        Version = stable
        令 X = ZU_k^T 表示投影结果。
        | key = value | description |
        """#
        #expect(
            !AssistantMarkdownPipeline.parseBlocks(from: ordinary).contains { block in
                if case .displayMath = block { return true }
                return false
            }
        )

        let fenced = #"""
        ```swift
        X=ZU_k^T
        ```
        """#
        #expect(
            !AssistantMarkdownPipeline.parseBlocks(from: fenced).contains { block in
                if case .displayMath = block { return true }
                return false
            }
        )
    }

    @Test
    func repairsOnlyHighConfidenceInlineEquationsInsideProse() {
        let source = #"投影到主成分空间：Z = X\,U_k \in \mathbb R^{n\times k}，这里的 Z 是得分矩阵。"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(source)

        #expect(repaired.hasPrefix("投影到主成分空间：\\("))
        #expect(repaired.contains(#"Z = X\,U_k \in \mathbb{R}^{n\times k}"#))
        #expect(repaired.hasSuffix("\\)，这里的 Z 是得分矩阵。"))

        let indexed = #"先减去均值：X{ij}=X{ij}-1/n\sum_{k=1}^{n}X_{kj}，然后继续。"#
        let indexedRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(indexed)
        #expect(indexedRepair.contains(#"\(X_{ij}=X_{ij}-1/n\sum_{k=1}^{n}X_{kj}\)"#))

        let adjacentRelations = #"投影：Z = X\,U_k \in \mathbb R^{n\times k}，完成。"#
        let adjacentRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(adjacentRelations)
        #expect(
            adjacentRepair
                == #"投影：\(Z = X\,U_k \in \mathbb{R}^{n\times k}\)，完成。"#
        )

        let mixedProtectedSpans = #"已有 \(x_i\)；投影：Z = X\,U_k \in ℝ(n×p)，代码 `x = 3` 保持原样。"#
        let mixedRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(mixedProtectedSpans)
        #expect(mixedRepair.contains(#"已有 \(x_i\)；投影：\(Z = X\,U_k \in \mathbb{R}^{n\times p}\)"#))
        #expect(mixedRepair.hasSuffix("，代码 `x = 3` 保持原样。"))
    }

    @Test
    func screenshotMathRolesAndIndexedFamiliesDoNotFallBackToBoldProse() throws {
        let source = #"PCA 寻找一组正交方向（主成分） **w_1,w_2,...,w_k \in \mathbb R^p**（满足约束）。"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(source)

        #expect(repaired.contains(#"**\(w_1,w_2,\ldots,w_k \in \mathbb{R}"#))
        #expect(repaired.contains(#"\)**（满足约束）"#))

        let roleSource = #"主成分为 **U** 的列，特征值 λ_k = \sigma_k^2/n。"#
        let roleRepaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(roleSource)
        #expect(roleRepaired.contains(#"**\(U\)** 的列"#))
        #expect(roleRepaired.contains(#"\(\lambda_k = \sigma_k^2/n\)"#))

        let requestedMatrix = "求 S 的特征值和特征向量："
        let requestedMatrixRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(requestedMatrix)
        #expect(requestedMatrixRepair == #"求 \(S\) 的特征值和特征向量："#)
        let requestedMatrixBlocks = AssistantMarkdownPipeline.parseBlocks(
            from: requestedMatrix
        )
        guard case .paragraph(let requestedMatrixInline) = try #require(
            requestedMatrixBlocks.first
        ) else {
            Issue.record("Expected the requested matrix sentence to be a paragraph")
            return
        }
        #expect(requestedMatrixInline.contains(.inlineMath("S")))

        let blocks = AssistantMarkdownPipeline.parseBlocks(from: roleSource)
        guard case .paragraph(let inline) = try #require(blocks.first) else {
            Issue.record("Expected one math-rich paragraph")
            return
        }
        #expect(inline.contains(.inlineMath("U")))
        #expect(!inline.contains(.strong("U")))

        let covarianceSource = """
        这表明 w 是协方差矩阵 {S} 的特征向量，对应的特征值 λ 是投影方差。

        - **因此，第一主成分是 (S) 的最大特征值对应的特征向量，且各主成分相互正交（因为 S 是对称矩阵）。**

        对协方差矩阵 S 进行特征分解：
        """
        let covarianceRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(covarianceSource)
        #expect(covarianceRepair.contains(#"协方差矩阵 \({S}\) 的特征向量"#))
        #expect(covarianceRepair.contains(#"第一主成分是 (\(S\)) 的最大特征值"#))
        #expect(covarianceRepair.contains(#"因为 \(S\) 是对称矩阵"#))
        #expect(covarianceRepair.contains(#"协方差矩阵 \(S\) 进行特征分解"#))
        #expect(!covarianceRepair.contains("{\\(S\\)}"))

        let covarianceBlocks = AssistantMarkdownPipeline.parseBlocks(
            from: covarianceSource
        )
        func mathSources(
            in inline: [AssistantMarkdownInline]
        ) -> [String] {
            inline.flatMap { segment -> [String] in
                switch segment {
                case .inlineMath(let latex):
                    return [latex]
                case .strongChildren(let children),
                     .emphasisChildren(let children),
                     .strikethroughChildren(let children),
                     .linkChildren(let children, _):
                    return mathSources(in: children)
                default:
                    return []
                }
            }
        }
        let covarianceMath = covarianceBlocks.flatMap { block -> [String] in
            let inline: [AssistantMarkdownInline]
            switch block {
            case .paragraph(let value):
                inline = value
            case .unorderedList(let items):
                inline = items.flatMap(\.content)
            default:
                inline = []
            }
            return mathSources(in: inline)
        }
        #expect(
            covarianceMath.filter { $0 == "S" || $0 == "{S}" }
                == ["{S}", "S"]
        )

        let covarianceListBlocks = AssistantMarkdownPipeline.parseBlocks(
            from: "- **因此，第一主成分是 (S) 的最大特征值对应的特征向量，且各主成分相互正交（因为 S 是对称矩阵）。**"
        )
        guard case .unorderedList(let covarianceItems) = try #require(covarianceListBlocks.first) else {
            Issue.record("Expected the covariance statement to remain a list")
            return
        }
        let covarianceListMath = covarianceItems.flatMap { mathSources(in: $0.content) }
        #expect(covarianceListMath == ["S", "S"])

        let greek = #"否则先中心化，其中（μ = \frac{1}{n}\sum_{i=1}^{n}x_i，随后继续）。"#
        let greekRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(greek)
        #expect(greekRepair.contains(#"\(\mu = \frac{1}{n}\sum_{i=1}^{n}x_i\)"#))

        let screenshotSource = #"""
        - **特征值分解：** S = WΛW^T，其中 Λ 是对角矩阵。
        - **构建投影矩阵：** W_k = [w_1,w_2,...,w_k] \in \mathbb R(p×k)。
        - **降维投影：** Z = XW_k。
        求解 Cw = λw 得到特征值。
        """#
        let screenshotRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(screenshotSource)
        #expect(screenshotRepair.contains(#"\(S = W\Lambda W^{\top}\)"#))
        #expect(screenshotRepair.contains(
            #"\(W_k = [w_1,w_2,\ldots,w_k] \in \mathbb{R}^{p\times k}\)"#
        ))
        #expect(screenshotRepair.contains(#"\(Z = XW_k\)"#))
        #expect(screenshotRepair.contains(#"\(Cw = \lambda w\)"#))

        let semidefiniteSource = #"对任意系数向量 \(c \in \mathbb{R}^m\)，有 c^{\top}Gc = \|Vc\|_2^2 \ge 0。"#
        let semidefiniteRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(semidefiniteSource)
        #expect(
            semidefiniteRepair
                == #"对任意系数向量 \(c \in \mathbb{R}^m\)，有 \(c^{\top}Gc = \Vert Vc\Vert_2^2 \ge 0\)。"#
        )
        let semidefiniteBlocks = AssistantMarkdownPipeline.parseBlocks(
            from: semidefiniteSource
        )
        guard case .paragraph(let semidefiniteInline) = try #require(
            semidefiniteBlocks.first
        ) else {
            Issue.record("Expected the semidefinite sentence to remain a paragraph")
            return
        }
        #expect(
            semidefiniteInline.contains(
                .inlineMath(#"c^{\top}Gc = \Vert Vc\Vert_2^2 \ge 0"#)
            )
        )

        let parentheticalNorm = #"对单位向量 w \in \mathbb{R}^{d}(\|w\|_2=1)，继续说明。"#
        let parentheticalRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(parentheticalNorm)
        #expect(
            parentheticalRepair
                == #"对单位向量 \(w \in \mathbb{R}^{d}\)(\(\Vert w\Vert_2=1\))，继续说明。"#
        )

        let daggerQuadratic = #"因此 c^\dagger Gc = \|Vc\|_2^2 \ge 0。"#
        let daggerRepair = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(daggerQuadratic)
        #expect(
            daggerRepair
                == #"因此 \(c^\dagger Gc = \Vert Vc\Vert_2^2 \ge 0\)。"#
        )

        let ordinary = "其中 A 方案更稳定，产品发展方向为 B 方案，版本 V2，读取 file_name,other。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(ordinary) == ordinary
        )
    }

    /// On the 152-answer phone corpus: inference fired
    /// three times and was wrong each time. The role word was part of a
    /// longer word, up to 16 characters away from the letter.
    @Test
    func roleWordMustStandNextToTheSymbolItPromotes() {
        for prose in [
            "实现请求拦截、路由重写、A/B 测试等逻辑，无需管理服务器。",
            "AI 推理缓存：KV Cache、向量检索 Top-K 缓存、Prompt 模板缓存。",
            "- **模板（Templates）**：函数模板、类模板、变量模板（C++14）",
        ] {
            #expect(
                AssistantMarkdownTransportNormalizer
                    .repairHighConfidenceUndelimitedInlineMath(prose) == prose
            )
        }
    }

    /// A formula written with no delimiters at all came
    /// out half typeset and half raw (`S = 1/` prose, `n Z^T Z` math), which
    /// reads worse than the raw line. Such a line now stays as written.
    @Test
    func undelimitedFormulaIsTypesetWholeOrNotAtAll() {
        for line in [
            "[ μ = 1/n ∑_{i=1}^n x_i ]",
            "[ S = 1/n Z^T Z = 1/n X^T X ]",
            "[ max_w w^T S w， 约束 w^T w = 1 ]",
        ] {
            #expect(
                AssistantMarkdownTransportNormalizer
                    .repairHighConfidenceUndelimitedInlineMath(line) == line
            )
        }
        #expect(
            AssistantMarkdownTransportNormalizer.repairHighConfidenceUndelimitedInlineMath(
                #"投影：Z = X\,U_k \in \mathbb R^{n\times k}，完成。"#
            ) == #"投影：\(Z = X\,U_k \in \mathbb{R}^{n\times k}\)，完成。"#
        )
    }

    @Test
    func keepsTraceEqualityAndIndexedSumInOneInlineFormula() {
        let source = #"等价于最大化 tr(V_k^T \Sigma V_k) = \sum_{i=1}^{k}\lambda_i。"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(source)

        #expect(
            repaired
                == #"等价于最大化 \(\operatorname{tr}(V_k^{\top} \Sigma V_k) = \sum_{i=1}^{k}\lambda_i\)。"#
        )
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        guard case .paragraph(let inline) = blocks.first else {
            Issue.record("Expected one paragraph")
            return
        }
        let formulas = inline.compactMap { segment -> String? in
            guard case .inlineMath(let latex) = segment else { return nil }
            return latex
        }
        #expect(formulas.count == 1)
        #expect(formulas.first?.contains(#"\sum_{i=1}^{k}\lambda_i"#) == true)
    }

    @Test
    func normalizesAtomicParenthesizedScriptsOnlyInsideOwnedMath() {
        let source = #"V=[v_1,\ldots,v_(d)], \Lambda=\operatorname{diag}(\lambda_1,\ldots,\lambda_（d）)"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(source)

        #expect(normalized.contains(#"v_{d}"#))
        #expect(normalized.contains(#"\lambda_{d}"#))
        #expect(!normalized.contains("_(d)"))
        #expect(!normalized.contains("_（d）"))

        let prose = "第_(d)项与（d）维说明保持普通文字。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(prose) == prose
        )
    }

    @Test
    func ownsCompleteSummationRatioTogetherWithItsThreshold() {
        let source = #"累计方差贡献率 \sum_{i=1}^{k}\lambda_i/(\sum_{i=1}^{d}\lambda_i) ≥ τ，其中 τ 通常取 0.95。"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(source)

        #expect(
            repaired.contains(
                #"\(\sum_{i=1}^{k}\lambda_i/(\sum_{i=1}^{d}\lambda_i) \ge \tau\)"#
            )
        )
        #expect(!repaired.contains("≥ τ"))
    }

    @Test
    func removesOnlyAnAbandonedOrderedSeedBeforeRealBullets() {
        let abandoned = "学习建议\n\n1.\n\n- 《C++ Primer》\n- 《Effective C++》"
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(abandoned)

        #expect(normalized == "学习建议\n\n- 《C++ Primer》\n- 《Effective C++》")

        let realItem = "学习建议\n\n1. 先学习语法\n\n- 再做项目"
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(realItem) == realItem
        )
    }

    @Test
    func inlineEquationRepairLeavesOrdinaryTextAndCodeByteForByteUnchanged() {
        let ordinary = #"C++ 是一门通用语言，Version = stable，x = 3 都保持普通文字。"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(ordinary) == ordinary
        )

        let fenced = #"""
        ```cpp
        X_c = X - mean;
        ```
        Windows 路径 C:\Users\name 保持不变。
        """#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(fenced) == fenced
        )
    }

    @Test
    func repairsAClosedStandaloneSummationRatioAsOneInlineFormula() throws {
        let source = #"累计贡献率为 \sum_{i=1}^{k}\lambda_i/(\sum_{i=1}^{p}\lambda_i)，用于选择维度。"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairHighConfidenceUndelimitedInlineMath(source)

        #expect(
            repaired
                == #"累计贡献率为 \(\sum_{i=1}^{k}\lambda_i/(\sum_{i=1}^{p}\lambda_i)\)，用于选择维度。"#
        )
        let paragraph = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        )
        guard case .paragraph(let inline) = paragraph else {
            Issue.record("Expected one paragraph containing inline math")
            return
        }
        #expect(inline.contains {
            if case .inlineMath(let latex) = $0 {
                return latex.contains(#"\sum_{i=1}^{k}"#)
                    && latex.contains(#"\sum_{i=1}^{p}"#)
            }
            return false
        })

        let ordinary = "累计比例为 sum / total，路径 /usr/local/bin 保持普通文字。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(ordinary) == ordinary
        )
        let incomplete = #"累计贡献率为 \sum_{i=1}^{k}\lambda_i/(\sum_{i=1}^{p}"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(incomplete) == incomplete
        )
    }

    @Test
    func streamingParserPreservesClosedInlineCodeStyleImmediately() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "访问控制：`public` 控制成员可见性。",
            presentationMode: .streaming
        )

        #expect(blocks == [
            .paragraph([
                .text("访问控制："),
                .inlineCode("public"),
                .text(" 控制成员可见性。")
            ])
        ])
    }

    @Test
    func streamingLedgerKeepsUnclosedInlineCodeSourceVisible() throws {
        let item = try #require(
            AssistantStreamingMarkdownRenderLedger()
                .renderItems(for: "通过虚函数（`virtual")
                .first
        )

        #expect(item.markdown == "通过虚函数（`virtual")
        #expect(item.presentationMode == .completed)
    }

    @Test
    func streamingAndCompletedParsingRecoverCompactBoundariesIdentically() {
        let source = "正文已经显示。 - **资源管理：** 使用 RAII 管理生命周期。"

        let streaming = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .streaming
        )
        let completed = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .completed
        )

        #expect(streaming == completed)
        #expect(streaming.count == 2)
    }

    @Test
    func streamingParserDoesNotFoldALateParagraphIntoAnOrderedItem() {
        let source = """
        1. 从小例子开始

        写一个简单“移动方块”的 demo。
        """

        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .streaming
        )

        #expect(blocks == [
            .orderedList([
                .init(number: 1, content: [.text("从小例子开始")])
            ]),
            .paragraph([.text("写一个简单“移动方块”的 demo。")])
        ])
    }

    @Test
    func normalizesHeadingMarkersBeforeParsing() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            """
            # 应用场景
            #应用场景
            \\# 限制事项
            ＃ 注意事项
            ###核心能力
            #DeepSeek 标签
            """
        )

        #expect(normalized == """
        # 应用场景
        # 应用场景
        # 限制事项
        # 注意事项
        ### 核心能力
        #DeepSeek 标签
        """)
    }

    @Test
    func visibleTextRemovesMarkdownControlMarkersButKeepsHashTags() {
        let visible = AssistantMarkdownPipeline.visibleText(
            from:
            """
            # 应用场景
            #应用场景
            \\# 限制事项
            ###核心能力
            #DeepSeek 标签
            - 列表项
            1. 有序项
            """
        )

        #expect(visible == """
        应用场景
        应用场景
        限制事项
        核心能力
        #DeepSeek 标签
        列表项
        有序项
        """)
    }

    @Test
    func normalizesInlineMarkdownControlsOutsideCodeBlocks() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            """
            前一段。 #应用场景
            前一段。 - 列表项
            ```swift
            // #不要改变
            ```
            """
        )

        #expect(normalized == """
        前一段。
        # 应用场景
        前一段。
        - 列表项
        ```swift
        // #不要改变
        ```
        """)
    }

    @Test
    func normalizesHeadingAttachedDirectlyToSentenceOutsideCodeBlocks() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            """
            这段代码展示了 Python 的直观性。#### 为什么 Python 如此流行？
            ```python
            # 代码注释必须保留
            ```
            """
        )

        #expect(normalized == """
        这段代码展示了 Python 的直观性。
        #### 为什么 Python 如此流行？
        ```python
        # 代码注释必须保留
        ```
        """)
    }

    @Test
    func normalizesDividerJoinedToHeadingOutsideCode() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            "---### C++ 与 C 语言的关系"
        )

        #expect(normalized == "---\n### C++ 与 C 语言的关系")
    }

    @Test
    func keepsDividerHeadingTextInsideCodeFenceUntouched() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            """
            ```cpp
            ---### keep
            ```
            """
        )

        #expect(normalized == """
        ```cpp
        ---### keep
        ```
        """)
    }

    @Test
    func separatesGluedFenceLanguageAndDoesNotConsumeHeadingAfterClosingFence() {
        let normalized = AssistantMarkdownControlNormalizer.normalizeForGFM(
            """
            ```cppclass Shape {
            public:
                virtual double area() const = 0;
            };
            ```#### 资源管理
            C++ 使用 RAII 管理资源。
            """
        )

        #expect(normalized == """
        ```cpp
        class Shape {
        public:
            virtual double area() const = 0;
        };
        ```
        #### 资源管理
        C++ 使用 RAII 管理资源。
        """)
    }

    @Test
    func separatesHeadingJoinedToCompactOrderedList() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            "### 学习路径简示1.掌握基本语法\n2.理解面向对象"
        )

        #expect(normalized == "### 学习路径简示\n1. 掌握基本语法\n2. 理解面向对象")
    }

    @Test
    func normalizesControlsAttachedToPrecedingTextOutsideCodeBlocks() {
        let normalized = AssistantMarkdownPipeline.normalizeForParsing(
            "主要特性####1. 面向对象编程\n优缺点**优点：**"
        )

        #expect(normalized == """
        主要特性
        #### 1. 面向对象编程
        优缺点
        **优点：**
        """)
    }

    @Test
    func normalizesTransportBreakTagsBeforeParsingAndStreaming() {
        let parsed = AssistantMarkdownPipeline.normalizeForParsing(
            "① 空气太干燥。 <br>② 施肥过浓。<br />③ 浇水太少。"
        )
        let visible = AssistantMarkdownPipeline.visibleText(
            from:
            "① 空气太干燥。 <br>② 施肥过浓。<br />③ 浇水太少。"
        )

        #expect(!parsed.contains("<br>"))
        #expect(!visible.contains("<br>"))
        #expect(parsed == "① 空气太干燥。 \u{001E}② 施肥过浓。\u{001E}③ 浇水太少。")
        #expect(visible == "① 空气太干燥。 \n② 施肥过浓。\n③ 浇水太少。")
    }

    @Test
    func pipelineExposesRenderSectionsAsSingleFormattedEntryPoint() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            # 标题

            - 列表项
            """
        )

        #expect(sections.count == 2)
    }

    @Test
    func completionLayoutDoesNotPromotePlainParagraphIntoAHeading() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            核心特点

            这是正文内容。
            """,
            usesCompletionLayout: true,
            presentationMode: .completed
        )

        let firstSection = try #require(sections.first)
        guard case .text(let attributedText) = firstSection else {
            Issue.record("Expected the first block to remain text")
            return
        }
        let font = try #require(attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        #expect(font.pointSize == AssistantMarkdownStyle.bodyUIFont.pointSize)
        #expect(font.fontName == AssistantMarkdownStyle.bodyUIFont.fontName)
    }

    @Test
    func fieldListsStayListsInEveryPresentationPhase() throws {
        let source = """
        - 元编程：生成代码。
        - RAII：管理资源。
        - 模板：泛型计算。
        """
        let streamingSections = AssistantMarkdownPipeline.renderSections(
            from: source,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        let completedSections = AssistantMarkdownPipeline.renderSections(
            from: source,
            usesCompletionLayout: true,
            presentationMode: .completed
        )

        guard case .unorderedList = try #require(streamingSections.first) else {
            Issue.record("Expected deferred presentation to preserve the list")
            return
        }
        guard case .unorderedList = try #require(completedSections.first) else {
            Issue.record("Expected completion to preserve the list shape")
            return
        }
    }

    @Test
    func parsesDoubleDelimitedProviderTableAsStructuredTable() throws {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: """
            || 标准版本 | 发布年份 | 关键特性 ||
            || ---------- | ---------- | ---------------- ||
            || C++98 | 1998 | 第一个国际标准 ||
            || C++11 | 2011 | 智能指针、Lambda、移动语义 ||
            """
        )

        guard case .table(let table) = try #require(blocks.first) else {
            Issue.record("Expected the provider table to be parsed as a GFM table")
            return
        }
        #expect(table.headers.count == 3)
        #expect(table.rows.count == 2)
    }

    @Test
    func standaloneSectionLabelExitsAListInsteadOfJoiningItsLastItem() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: """
            - 与 C 语言、汇编可无缝交互，便于整合现有代码。
            挑战：
            - 语法复杂、特性繁多，学习曲线陡峭。
            """
        )

        #expect(blocks == [
            .unorderedList([
                .init(content: [.text("与 C 语言、汇编可无缝交互，便于整合现有代码。")])
            ]),
            .paragraph([.text("挑战：")]),
            .unorderedList([
                .init(content: [.text("语法复杂、特性繁多，学习曲线陡峭。")])
            ])
        ])
    }

    /// 2026-12-13: an *indented* line under a list item is the item's
    /// own continuation, even when it is short and ends with a colon. The
    /// section-label rule above is for unindented (lazy) lines only; firing
    /// on this one put a blank line inside the item, and a block parsed alone
    /// with the GFM engine (the streaming path) then dropped the line.
    @Test(arguments: [
        "- **变体一（含常数系数）：**\n  若已知 a 大于零，则：",
        "- **Variant one:**\n  if a is positive then:",
        "1. **变体一：**\n   若已知 a 大于零，则：",
    ])
    func indentedContinuationEndingInAColonStaysInItsListItem(source: String) {
        let continuation = source.components(separatedBy: "\n")[1]
            .trimmingCharacters(in: .whitespaces)
        let reopen = AssistantMarkdownPipeline.parseBlocks(from: source)
        let streamed = AssistantMarkdownParseRouter.parse(source, using: .gfm).blocks

        for blocks in [reopen, streamed] {
            #expect(blocks.count == 1)
            let content: [AssistantMarkdownInline]?
            switch blocks.first {
            case .unorderedList(let items) where items.count == 1:
                content = items[0].content
            case .orderedList(let items) where items.count == 1:
                content = items[0].content
            default:
                content = nil
            }
            let text = content.map(AssistantMarkdownInlineParser.renderText) ?? ""
            #expect(text.contains(continuation), "\(blocks)")
        }
    }

    @Test
    func trailingBoldSectionLabelExitsThePreviousListItem() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: """
            - 与 C 语言、汇编可无缝交互，便于整合现有代码。 **挑战：**
            - 语法复杂、特性繁多。
            - 手动内存管理需要谨慎。
            """
        )

        #expect(blocks == [
            .unorderedList([
                .init(content: [.text("与 C 语言、汇编可无缝交互，便于整合现有代码。")])
            ]),
            .paragraph([.strong("挑战：")]),
            .unorderedList([
                .init(content: [.text("语法复杂、特性繁多。")]),
                .init(content: [.text("手动内存管理需要谨慎。")])
            ])
        ])
    }

    @Test
    func pipelineStreamingSnapshotNormalizesTransportArtifacts() {
        let snapshot = AssistantMarkdownPipeline.streamingSnapshot(
            from: """
            已完成。<br>

            正在生成
            """
        )

        #expect(snapshot.frozenMarkdownBlocks == ["已完成。"])
        #expect(snapshot.activeMarkdown == "正在生成")
    }

    @Test
    func closedEnergyTermsKeepOneMathOwnerPerBullet() throws {
        let source = #"""
        - **压力能：** \(p\)
        - **动能：** \(\frac{1}{2}\rho v^2\)
        - **位能：** \(\rho g z\)
        """#
        let block = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        )
        guard case .unorderedList(let items) = block else {
            Issue.record("Expected the energy terms to remain one bullet list")
            return
        }

        #expect(items.count == 3)
        let formulas = items.flatMap { item in
            item.content.compactMap { segment -> String? in
                guard case .inlineMath(let latex) = segment else { return nil }
                return latex
            }
        }
        #expect(formulas == ["p", #"\frac{1}{2}\rho v^2"#, #"\rho g z"#])
    }

    @Test
    func taggedBernoulliAndEigenEquationsStayNativeDisplayMath() throws {
        let source = #"""
        伯努利方程为

        \[
        \frac{1}{2}\rho v_1^2 + \rho g z_1 = p_2 + \frac{1}{2}\rho v_2^2 + \rho g z_2 \tag1
        \]

        特征方程为

        \[
        \Sigma v_j = \lambda_j v_j,\quad j=1,\ldots,d
        \]
        """#
        let displays = AssistantMarkdownPipeline.parseBlocks(from: source)
            .compactMap { block -> String? in
                guard case .displayMath(let latex) = block else { return nil }
                return latex
        }

        #expect(displays.count == 2)
        #expect(displays[0].contains(#"\frac{1}{2}\rho v_1^2"#))
        #expect(displays[1].contains(#"\Sigma v_j = \lambda_j v_j"#))
        let rendererSources = displays.map(
            AssistantSwiftMathSourceNormalizer.normalize
        )
        #expect(!rendererSources[0].contains(#"\tag"#))
        #expect(displays.allSatisfy {
            AssistantSwiftMathDisplayValidator.canRender(
                $0,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        })
    }

    @Test
    func closedMathInsideTableCellsNeverFallsBackToLiteralTeX() throws {
        let source = #"""
        | 判别法 | 数学条件 |
        | --- | --- |
        | 极限比较 | \(\lim_{x\to a^+} f(x)\) |
        | 忽略符号 | \(\frac{\sin x}{x}\) 在 \(x\to 0\) |
        | 级数比较 | \(\sum_{n=1}^{\infty} a_n\) |
        """#
        let block = try #require(
            AssistantMarkdownPipeline.parseBlocks(from: source).first
        )
        guard case .table(let table) = block else {
            Issue.record("Expected one GFM table")
            return
        }

        let math = table.rows.flatMap { row in
            row.cells.flatMap { cell in
                cell.compactMap { segment -> String? in
                    guard case .inlineMath(let latex) = segment else { return nil }
                    return latex
                }
            }
        }
        #expect(math == [
            #"\lim_{x\to a^+} f(x)"#,
            #"\frac{\sin x}{x}"#,
            #"x\to 0"#,
            #"\sum_{n=1}^{\infty} a_n"#,
        ])
    }

    /// Collapsing a blank-line run also swallowed the next line's leading
    /// blanks. In prose that is established behaviour; inside a fence those
    /// blanks are the code's indentation, and 8 of the 22 stored answers with
    /// code lost it after every blank line.
    @Test
    func blankLineInsideACodeFenceKeepsTheNextLineIndented() throws {
        let body = "int main() {\n    int a = 0;\n\n    return a;\n}"
        let source = "示例：\n\n```cpp\n\(body)\n```\n\n后文。"
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)
        #expect(normalized.contains("\n\n    return a;"))

        let session = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        )
        let code = try #require(session.renderBlocks.compactMap(\.stableCode).first)
        #expect(code.code == body)

        // Runs still collapse to one empty line inside a fence, as before;
        // only the indentation after them is kept.
        let python = "```python\ndef f():\n    x = 1\n    \n\n    return x\n```"
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(python)
                .contains("    x = 1\n\n    return x")
        )

        // Outside a fence nothing changes.
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters("第一段\n\n   第二段")
                == "第一段\n\n第二段"
        )
    }

    /// GFM reads `\|` as a literal pipe inside a table cell, code spans
    /// included. The table normalizer split on it anyway, so the canonical
    /// row gained a third cell, cmark-gfm dropped it, and the card showed
    /// `` `x \ ``.
    @Test
    func escapedPipeStaysInsideItsTableCell() throws {
        let source = """
        | 函数 | 等价操作 |
        |------|----------|
        | `fetch_or(n)` | `x \\|= n`，返回旧值 |
        """
        #expect(
            AssistantMarkdownTableNormalizer.normalize(source)
                .contains(#"`x \|= n`，返回旧值"#)
        )
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        guard case .table(let table) = try #require(blocks.first) else {
            Issue.record("expected a table, got \(blocks)")
            return
        }
        #expect(blocks.count == 1)
        #expect(table.rows.count == 1)
        #expect(table.rows.first?.cells.count == 2)
        #expect(table.rows.first?.cells.last == [
            .inlineCode("x |= n"),
            .text("，返回旧值"),
        ])
    }

    /// Providers often leave a pipe inside inline code unescaped
    /// (`` `x |= n` ``). GFM cuts the cell there; the router's legacy fallback
    /// was meant to keep it, but the table normalizer had already split the
    /// row, so both engines showed `` `x ``. A pipe inside a
    /// closed code span is cell content.
    @Test
    func unescapedPipeInsideInlineCodeStaysInsideItsTableCell() throws {
        let source = """
        | 原子操作 | 等价操作 |
        | --- | --- |
        | `fetch_or(n)` | `x |= n`（返回旧值） |
        """
        for engine in [nil, AssistantMarkdownParseEngine.gfm, .legacy] {
            let blocks = AssistantMarkdownPipeline.parseBlocks(from: source, parseEngine: engine)
            guard case .table(let table) = try #require(blocks.first) else {
                Issue.record("expected a table, got \(blocks)")
                continue
            }
            #expect(blocks.count == 1, "\(String(describing: engine))")
            #expect(table.rows.first?.cells.count == 2, "\(String(describing: engine))")
            #expect(table.rows.first?.cells.last == [
                .inlineCode("x |= n"),
                .text("（返回旧值）"),
            ], "\(String(describing: engine))")
        }

        // A lone backtick opens no code span; its row splits as before.
        #expect(
            AssistantMarkdownTableNormalizer.normalize(
                "| a | b |\n| --- | --- |\n| x ` y | z |"
            ).hasSuffix("| x ` y | z |")
        )
    }

    /// Local Qwen3: absolute values inside table formulas, written
    /// without escaping their bars. The bars cut the formulas apart and the
    /// row lost its columns. A GitHub-style `\|` still reads as `|`.
    @Test
    func unescapedPipeInsideATableFormulaStaysInsideItsCell() throws {
        let source = #"""
        | 项数 | 收敛半径 | 收敛区间 | 说明 |
        |------|-----------|-----------|------|
        | $ n $ | $ R = \frac{1}{\limsup |a_n|^{1/n}} $ | $ |x|< R $ | 通项为 $ a_n x^n $ |
        | $m$ | $\|x\|$ | 无 | 无 |
        """#
        for engine in [nil, AssistantMarkdownParseEngine.gfm, .legacy] {
            let label = String(describing: engine)
            let blocks = AssistantMarkdownPipeline.parseBlocks(from: source, parseEngine: engine)
            guard case .table(let table) = try #require(blocks.first) else {
                Issue.record("expected a table, got \(blocks)")
                continue
            }
            #expect(blocks.count == 1, "\(label)")
            let rows = table.rows.map(\.cells)
            #expect(rows.count == 2, "\(label)")
            #expect(rows.first?.count == 4, "\(label)")
            #expect(rows.first?[1] == [.inlineMath(#"R = \frac{1}{\limsup |a_n|^{1/n}}"#)], "\(label)")
            #expect(rows.first?[2] == [.inlineMath("|x|< R")], "\(label)")
            #expect(rows.first?[3] == [.text("通项为 "), .inlineMath("a_n x^n")], "\(label)")
            #expect(rows.last?[1] == [.inlineMath("|x|")], "\(label)")
        }
    }
}
