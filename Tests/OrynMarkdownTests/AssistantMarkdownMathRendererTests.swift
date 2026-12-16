import Foundation
import Testing
import OrynSwiftMath
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownMathRendererTests {
    @Test
    func vectorClosingBracketDoesNotBecomeDisplayMathCloser() {
        let source = #"""
\[
W_(d) = [w_1,\ldots,w_(d)] \in \mathbb{R}^{p\times d}
\]
"""#

        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(source) == source
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )
        for mode in [
            AssistantMarkdownPresentationMode.streaming,
            .completed,
        ] {
            #expect(
                AssistantMarkdownPipeline.parseBlocks(
                    from: source,
                    presentationMode: mode
                ) == [
                    .displayMath(
                        #"W_(d) = [w_1,\ldots,w_(d)] \in \mathbb{R}^{p\times d}"#
                    )
                ]
            )
        }
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"W_(d) = [w_1,\ldots,w_(d)] \in \mathbb{R}^{p\times d}"#
            )
                == #"W_{d} = [w_1,\ldots,w_{d}] \in \mathbb{R}^{p\times d}"#
        )
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                #"W_(d) = [w_1,\ldots,w_(d)] \in \mathbb{R}^{p\times d}"#,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )

        let droppedCloser = #"\[MSE=\frac{1}{n}\sum_i\lambda_i ] 后续说明"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(droppedCloser)
                == #"\[MSE=\frac{1}{n}\sum_i\lambda_i \] 后续说明"#
        )
    }

    @Test
    func normalizesParenthesizedSingleTokenScriptsFromCompatibleProviders() {
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"U=[u_1,\ldots,u_(d)],\quad \lambda_(d)\ge 0"#
            ) == #"U=[u_1,\ldots,u_{d}],\quad \lambda_{d}\ge 0"#
        )
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"x_(i,j)+f_(n+1)"#
            ) == #"x_(i,j)+f_(n+1)"#
        )
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"W=[w_1,\ldots,w_{(d)}],\quad \lambda_{(d)}\ge 0"#
            ) == #"W=[w_1,\ldots,w_{d}],\quad \lambda_{d}\ge 0"#
        )
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"\mathbf{W}=[\mathbf{w}_1,\ldots,\mathbf{w}_{(\mathbf{d})}],\quad x_(\lambda)"#
            )
                == #"\mathbf{W}=[\mathbf{w}_1,\ldots,\mathbf{w}_{\mathbf{d}}],\quad x_{\lambda}"#
        )
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"\sigma_(min(d,n))+\sigma_{(\min(d,n))}"#
            )
                // SwiftMath 1.7.3 rejects `\operatorname`; its normalizer
                // spells named operators `\mathrm{...}`.
                == #"\sigma_{\mathrm{min}(d,n)}+\sigma_{\min(d,n)}"#
        )
    }

    @Test
    func canonicalizesSVDOperatorsAndEllipsisInsideClassifiedMath() {
        let source = #"\Lambda=diag(\sigma_1,...,\sigma_(d))"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(source)

        #expect(
            normalized
                == #"\Lambda=\operatorname{diag}(\sigma_1,\ldots,\sigma_{d})"#
        )

        let prose = "diag(...) 是普通说明。"
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(prose) == prose
        )
    }

    @Test
    func canonicalizesDisplayStyleFractionsInsideClassifiedMath() {
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizeClassifiedMathSource(#"\dfrac{f(x)}{g(x)}"#)
                == #"\frac{f(x)}{g(x)}"#
        )
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizeClassifiedMathSource(#"\tfrac{1}{x^p}"#)
                == #"\frac{1}{x^p}"#
        )
    }

    @Test
    func canonicalizesMixedUnicodeTexAndUnsupportedVerticalMatrices() {
        let equation = "Σ v_j = λ_j v_j, j=1,...,p"
        #expect(
            AssistantMarkdownTransportNormalizer
                .normalizeClassifiedMathSource(equation)
                == #"\Sigma v_j = \lambda_j v_j, j=1,\ldots,p"#
        )

        let matrix = #"X=\left[\begin{array}{c}x_1^T\\x_2^T\\\vdots\\x_n^T\end{array}\right]\in ℝ(n×p)"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(matrix)
        #expect(normalized.contains(#"\begin{bmatrix}"#))
        #expect(normalized.contains(#"x_1^{\top}\\x_2^{\top}"#))
        #expect(normalized.contains(#"\end{bmatrix}"#))
        #expect(normalized.contains(#"\mathbb{R}^{n\times p}"#))
        #expect(!normalized.contains(#"\begin{array}"#))
        #expect(!normalized.contains("ℝ"))
    }

    @Test
    func canonicalizesDirtyAlignmentWrappersBeforeSwiftMathPreflight() {
        let dirty = #"""
\beginaligned
\max_{v_k} & \Var(Xv_k)=v_k^T \Sigma v_k\\
\mathrm{s.t.} & v_k^T v_k=1,\quad v_k^T v_j=0\;(j<k)
\endaligned
"""#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(dirty)

        // Spelled out and kept: `matrix` centred the columns (2026-10-01).
        #expect(normalized.contains(#"\begin{aligned}"#))
        #expect(normalized.contains(#"\end{aligned}"#))
        // SwiftMath 1.7.3 rejects `\operatorname`; its normalizer spells
        // named operators `\mathrm{...}`.
        #expect(normalized.contains(#"\mathrm{Var}(Xv_k)"#))
        #expect(!normalized.contains(#"\beginaligned"#))
        #expect(!normalized.contains(#"\endaligned"#))
        let readableFallback = AssistantMarkdownMathRenderer.renderUnicode(
            from: dirty
        )
        #expect(!readableFallback.contains(#"\begin"#))
        #expect(!readableFallback.contains(#"\end"#))
    }

    @Test
    func unsupportedUnderbracePreservesItsMathBodyWithoutLeakingControlText() {
        let malformed = #"z^Tz=w^T\underbrace(1/n X^T X)\Sigma w"#
        let malformedNormalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(malformed)
        #expect(malformedNormalized.contains(#"w^{\top}(1/n X^{\top} X)\Sigma w"#))
        #expect(!malformedNormalized.contains(#"\underbrace"#))

        let annotated = #"w^T\underbrace{\frac{1}{n}X^TX}_{\Sigma}w"#
        let annotatedNormalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(annotated)
        // The label survives as the subscript of the underlined body.
        #expect(annotatedNormalized.contains(#"w^{\top}\underline{\frac{1}{n}X^TX}_{\Sigma}w"#))
        #expect(!annotatedNormalized.contains(#"\underbrace"#))
    }

    @Test
    func canonicalizesProviderScriptsDomainsAndNamedControlsTogether() {
        let dirty = #"V=[v_1,\ldots,v_(d)],\quad \Lambda=\diag(\lambda_1,\ldots,\lambda_{(d)}),\quad U\in\mathbb R(d\times k),\quad \tr(U^T\Sigma U)"#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(dirty)

        #expect(normalized.contains(#"v_{d}"#))
        #expect(normalized.contains(#"\lambda_{d}"#))
        #expect(normalized.contains(#"\mathbb{R}^{d\times k}"#))
        // SwiftMath 1.7.3 rejects `\operatorname`; its normalizer spells
        // named operators `\mathrm{...}`.
        #expect(normalized.contains(#"\mathrm{diag}("#))
        #expect(normalized.contains(#"\mathrm{tr}("#))
        #expect(!normalized.contains("_(d)"))
        #expect(!normalized.contains("_{(d)}"))
    }

    @Test
    func repairsDirtyCommandArgumentsNormsAndScalarIndexTypography() {
        let dirty = #"\boxedG=V^T V,\quad \mathbf{j=1,\ldots,p},\quad \|Vc\|_2^2,\quad c^\dagger Gc"#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(dirty)

        #expect(
            normalized
                == #"G=V^{\top} V,\quad j=1,\ldots,p,\quad \Vert Vc\Vert_2^2,\quad c^\dagger Gc"#
        )
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                normalized,
                pointSize: 21
            )
        )

        let vectorFamily = #"\mathbf{v}_1,\ldots,\mathbf{v}_p"#
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(vectorFamily)
                == vectorFamily
        )
    }

    @Test
    func canonicalizesProviderSizedDelimiterTraceAndSVDSubscripts() {
        let dirty = #"tr!\big1[X^{T}\big1(-UU^{T}\bigr)\bigr]+Σ_svd+V_svd"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(dirty)

        #expect(normalized.contains(#"\operatorname{tr}\bigl["#))
        #expect(!normalized.contains(#"\big1"#))
        #expect(normalized.contains(#"\Sigma_{\mathrm{svd}}"#))
        #expect(normalized.contains(#"V_{\mathrm{svd}}"#))
    }

    @Test
    func recoversBoldQuadraticFormsWithoutExposingLatexControls() {
        let source = #"- 目标函数值 \mathbf{w}^{\top}S\mathbf{w} = \lambda 为对应特征值"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)

        #expect(
            normalized.contains(
                #"\(\mathbf{w}^{\top}S\mathbf{w} = \lambda\)"#
            )
        )
    }

    @Test
    func groupsExtremaIndicesAndRepairsFrobeniusNormBars() {
        let source = #"\Sigma=\operatorname{diag}(\sigma_1,...,\sigma_min(n,p))+|X-\widehat X|_F^2"#
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizeClassifiedMathSource(source)

        #expect(
            normalized.contains(
                #"\sigma_{\operatorname{min}(n,p)}"#
            )
        )
        #expect(normalized.contains(#"\Vert X-\widehat X\Vert_F^2"#))
    }

    @Test
    func unwrapsOnlyMathLikeNestedQuotePayloads() {
        #expect(
            AssistantMarkdownQuoteLineScanner.normalizedQuoteContent(
                #"> \sum_{j=1}^{k}\lambda_j >"#
            ) == #"\sum_{j=1}^{k}\lambda_j"#
        )
        #expect(
            AssistantMarkdownQuoteLineScanner.normalizedQuoteContent(
                "> ordinary >"
            ) == "> ordinary >"
        )

        let nestedMathQuote = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(
                #"> > P.V. \int_{-R}^{R} f(x)\,dx >"#
            )
        #expect(nestedMathQuote == #"> P.V. \int_{-R}^{R} f(x)\,dx"#)
    }

    @Test
    func rendersNestedFractionGroupsWithoutLeakingLatexControls() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}"#
        )

        #expect(rendered == "λᵢ⁄(∑ⱼ₌₁ᵈλⱼ)")
        #expect(!rendered.contains("\\"))
        #expect(!rendered.contains("{"))
        #expect(!rendered.contains("}"))
        #expect(!rendered.contains("_"))
        #expect(!rendered.contains("^"))
    }

    @Test
    func unbracedScriptsConsumeExactlyOneTexToken() {
        #expect(
            AssistantMarkdownMathRenderer.renderUnicode(
                from: #"\mathbf{C} = X^\top X"#
            ) == "C = Xᵀ X"
        )
        #expect(
            AssistantMarkdownMathRenderer.renderUnicode(
                from: #"\lambda_i/\lambda_j"#
            ) == "λᵢ/λⱼ"
        )
    }

    @Test
    func unsupportedNestedScriptsStayReadableWithoutRawLatexMarkers() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"a_{i_{k}}"#
        )

        #expect(rendered == "a₍iₖ₎")
        #expect(!rendered.contains("_"))
        #expect(!rendered.contains("{"))
    }

    @Test
    func rendersBlackboardSetsAndMalformedBareMathbbShorthand() {
        #expect(
            AssistantMarkdownMathRenderer.renderUnicode(
                from: #"\mathbb{R}^d"#
            ) == "ℝᵈ"
        )
        #expect(
            AssistantMarkdownMathRenderer.renderUnicode(
                from: #"\mathbbR^{d \times k}"#
            ) == "ℝ⁽d × k⁾"
        )
    }

    @Test
    func stripsDisplayStyleControlsFromProfessionalDisplayMath() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"\displaystyle \frac{\sum_{i=1}^{k}\lambda_i}{\sum_{j=1}^{d}\lambda_j}"#
        )

        #expect(rendered == " ∑ᵢ₌₁ᵏλᵢ⁄(∑ⱼ₌₁ᵈλⱼ)")
        #expect(!rendered.contains("\\"))
        #expect(!rendered.contains("displaystyle"))
    }

    @Test
    func rendersCalligraphicObjectivesAndNormDelimitersWithoutLeakingCommands() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"\mathcal{L}(a_1, \lambda_1) = \max_{\lVert a_1\rVert=1} a_1^\top \Sigma a_1"#
        )
        let malformedButCommon = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"\mathcalL(a_1, \lambda_1)"#
        )

        #expect(rendered.contains("L(a₁, λ₁)"))
        #expect(rendered.contains("max ‖a₁‖=1"))
        #expect(!rendered.contains("max₍"))
        #expect(!rendered.contains("\\mathcal"))
        #expect(malformedButCommon == "L(a₁, λ₁)")
    }

    @Test
    func complexNamedOperatorLimitsDoNotGainArtificialParentheses() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"\max_{w \in \mathbb{R}^d} w^\top Cw"#
        )

        #expect(rendered == "max w ∈ ℝᵈ wᵀ Cw")
        #expect(!rendered.contains("₍"))
        #expect(!rendered.contains("₎"))
    }

    @Test
    func displayMathUsesTheReducedProfessionalBaseSize() {
        #expect(AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize == 18)
    }

    @Test
    func strictBareMathRecognitionDoesNotRewriteOrdinaryBackslashText() {
        let source = #"Explained Variance Ratio, C:\Users\Mathcal\Logs, \mathcalL is literal prose."#

        #expect(AssistantMarkdownInlineParser.parse(source) == [.text(source)])
    }

    @Test
    func providerDoubleEscapesAreRepairedOnlyAfterTextIsKnownToBeMath() {
        let latex = #"Explained\ Ratio_j = \\frac{\\lambda_j}{\\sum_{i=1}^{d}\\lambda_i}"#
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(from: latex)

        #expect(rendered.contains("λⱼ"))
        #expect(rendered.contains("∑ᵢ₌₁ᵈλᵢ"))
        #expect(!rendered.contains(#"\frac"#))
        #expect(!rendered.contains(#"\lambda"#))
        #expect(!rendered.contains(#"\sum"#))

        let prose = #"日志保留 \\frac、C:\Users\Mathcal\Logs 和普通文字。"#
        #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)])
    }

    @Test
    func providerEscapeRepairDoesNotConsumeMatrixRowBreaks() {
        let matrix = #"X = \begin{bmatrix} x_1 \\ x_2 \\ \lambda_3 \end{bmatrix}"#

        #expect(AssistantMarkdownMathRenderer.normalizedProviderEscapes(in: matrix) == matrix)
    }

    @Test
    func swiftMathSourceNormalizationIsConfinedToDisplayMath() {
        let source = #"\[\\frac{1}{n}\\|X-ZU_k^T\\|_F^{2}\]"#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(source)

        #expect(normalized == #"\frac{1}{n}\Vert X-ZU_k^{\top}\Vert_F^{2}"#)
    }

    @Test
    func classifiedMathCanonicalizationRepairsProviderShorthandOnlyInsideMath() {
        #expect(
            AssistantMarkdownTransportNormalizer.normalizeClassifiedMathSource(
                #"X \in mathbb R (n x p)"#
            ) == #"X \in \mathbb{R}^{n\times p}"#
        )
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(
                #"\[X \in \mathbb R^{n\times p}\]"#
            ) == #"X \in \mathbb{R}^{n\times p}"#
        )

        let prose = #"文档中出现 mathbb R、X{ij} 和 C:\mathbb R，仍是普通文字。"#
        #expect(
            AssistantMarkdownTransportNormalizer
                .repairHighConfidenceUndelimitedInlineMath(prose) == prose
        )
    }

    @Test
    func wideExplainedVarianceFormulaKeepsBothLeadingAndTrailingTerms() {
        let latex = #"\text{Explained Variance Ratio} = \frac{\sum_{i=1}^{k}\lambda_i}{\sum_{i=1}^{p}\lambda_i}"#
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(from: latex)

        #expect(rendered.hasPrefix("Explained Variance Ratio = "))
        #expect(rendered.hasSuffix("⁄(∑ᵢ₌₁ᵖλᵢ)"))
        #expect(!rendered.contains("\\"))
    }

    @Test
    func rendersStandardMatrixEnvironmentsWithoutLeakingControls() {
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"X = \begin{bmatrix} x_1^\top \\ x_2^\top \\ \vdots \\ x_n^\top \end{bmatrix} \in \mathbb{R}^{n \times d}"#
        )

        #expect(rendered.contains("⎡ x₁ᵀ ⎤"))
        #expect(rendered.contains("⎢ x₂ᵀ ⎥"))
        #expect(rendered.contains("⎢ ⋮ ⎥"))
        #expect(rendered.contains("⎣ xₙᵀ ⎦"))
        #expect(rendered.contains("∈ ℝ⁽n × d⁾"))
        #expect(!rendered.contains(#"\begin"#))
        #expect(!rendered.contains(#"\end"#))
    }

    @Test
    func pairedDollarVariablesRenderAsMathButUnpairedCurrencyStaysProse() {
        let parsed = AssistantMarkdownInlineParser.parse(
            "给定 $n$ 个样本和 $d$ 维特征，价格 $100，代码 $AAPL。"
        )

        #expect(parsed == [
            .text("给定 "),
            .inlineMath("n"),
            .text(" 个样本和 "),
            .inlineMath("d"),
            .text(" 维特征，价格 $100，代码 $AAPL。")
        ])
    }

    /// A boxed final answer, as in a real screenshot where the whole formula
    /// fell back to Unicode text with a literal `\boxed`: the brace-free
    /// regex could not unwrap a body with nested groups, and SwiftMath 1.7.3
    /// rejects `\boxed`.
    @Test
    func boxedAnswerWithNestedGroupsIsUnwrappedAndTypeset() {
        let boxed = #"\boxed{\int \frac{dx}{1+\cos^2 x} = \frac{1}{\sqrt{2}}\arctan\left(\frac{\tan x}{\sqrt{2}}\right) + C}"#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(boxed)

        #expect(!normalized.contains(#"\boxed"#))
        #expect(normalized.contains(#"\arctan"#))
        #expect(normalized.hasSuffix("+ C"))
        #expect(AssistantSwiftMathDisplayValidator.canRender(boxed, pointSize: 17))

        // Dirty and unbalanced forms keep their existing behaviour.
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\boxed{G}=V"#) == "G=V")
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\boxed{x"#).contains(#"\boxed"#))
    }

    /// A stress-test answer (2026-09-23) lost 20 of 81 formulas to
    /// commands SwiftMath rejects outright. Each is rewritten into commands
    /// it draws; none of these rendered before.
    @Test
    func unsupportedLaTeXIsRewrittenIntoCommandsSwiftMathDraws() {
        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        for latex in [
            #"a_0+\cfrac{1}{a_1+\cfrac{1}{a_2+\cfrac{1}{a_3}}}"#,
            #"\forall,\exists,\nexists,\neg,\therefore,\because,\complement A,\varnothing"#,
            #"\mapsto,\longmapsto,\lvert x\rvert,\left\lvert \frac{a}{b}\right\rvert"#,
            #"\iint_D f\,dA,\quad \iiint_V f\,dV,\quad \oiint_S \mathbf{F}\cdot d\mathbf{S}"#,
            #"\begin{smallmatrix} a & b \\ c & d \end{smallmatrix}"#,
            #"\left(\begin{array}{cc|c} 1 & 2 & 3 \\ 4 & 5 & 6 \end{array}\right)"#,
            #"\begin{array}{c|c} x & y \\ \hline 1 & 2 \end{array}"#,
            #"\begin{gathered} a+b=c \\ d+e=f \end{gathered}"#,
            #"\binom{n}{k},\quad \dbinom{n}{k},\quad \tbinom{n}{k},\quad {}_nP_k"#,
            #"\ce{2H2 + O2 -> 2H2O}"#,
            #"\ce{N2(g) + 3H2(g) <=> 2NH3(g)}"#,
            #"\stackrel{?}{=},\quad \overset{\text{def}}{=},\quad \underset{x\to0}{\lim}"#,
            #"\overbrace{a+b+c}^{n},\quad \underbrace{a+b+c}_{n}"#,
        ] {
            #expect(AssistantSwiftMathDisplayValidator.canRender(latex, pointSize: size), "\(latex)")
        }
        #expect(
            AssistantSwiftMathCompatibility.rewrite(#"\ce{2H2 + O2 -> 2H2O}"#)
                == #"2\mathrm{H}_{2} + \mathrm{O}_{2}  \rightarrow  2\mathrm{H}_{2}\mathrm{O}"#
        )
        #expect(
            AssistantSwiftMathCompatibility.rewrite(#"\underset{x\to0}{\lim} f"#)
                == #"\lim_{x\to0} f"#
        )
        #expect(AssistantSwiftMathCompatibility.rewrite(#"a \stackrel{?}{=} b"#) == #"a =^{?} b"#)
        // Already renderable source is left alone.
        let plain = #"\frac{a}{b} + \sum_{i=1}^{n} x_i"#
        #expect(AssistantSwiftMathCompatibility.rewrite(plain) == plain)
    }

    /// Real display formulas that SwiftMath 1.7.3 rejected over a single AMS
    /// spelling, so the whole formula fell back to slanted Unicode text
    /// (`Λ =diag(λ₁,…,λ₍d₎)` in a device screenshot).
    @Test
    func amsSpellingsSwiftMathLacksAreMappedToRegisteredCommands() {
        let displays = [
            #"\boldsymbol{\Lambda}=\operatorname{diag}(\lambda_1,\lambda_2,\ldots,\lambda_d),"#,
            #"\mathbf{S}=\mathbf{U}\boldsymbol{\Lambda}\mathbf{U}^\top=\sum_{j=1}^d\lambda_j\mathbf{u}_j\mathbf{u}_j^\top."#,
            #"\tilde{\mathbf{X}} = \mathbf{U}\boldsymbol{\Sigma}\mathbf{V}^\top,"#,
            #"\frac{\partial \mathcal{L}}{\partial w} = 2Sw - 2\lambda w = 0 \implies Sw = \lambda w"#,
            #"|X-\hat{X}|_F^2 = \operatorname{tr}\bigl[(I_p-WW^\top)X^\top X(I_p-WW^\top)\bigr]."#
        ]
        for latex in displays {
            #expect(AssistantSwiftMathDisplayValidator.canRender(latex, pointSize: 18), "\(latex)")
        }
        let font = AssistantMarkdownStyle.bodyUIFont
        for latex in [
            #"\boldsymbol{\mu} = \frac{1}{n} \sum_{i=1}^n \mathbf{x}_i"#,
            #"f(x) \equiv 0 \pmod p"#,
            #"a \bmod b"#,
            #"\displaystyle\int_0^1 \frac{1}{x}dx = \ln x\Big|_\varepsilon^1"#
        ] {
            #expect(
                AssistantSwiftMathInlineAttachmentRenderer.canRender(latex: latex, baseFont: font, color: .label),
                "\(latex)"
            )
        }

        // Uppercase Greek stays upright as in LaTeX; other symbols go bold italic.
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\boldsymbol{\Lambda}"#) == #"\mathbf{\Lambda}"#)
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\boldsymbol{\mu}"#) == #"\bm{\mu}"#)
        // Big operators that merely start with `\big` are left alone.
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\bigcup_i A_i \bigoplus B"#) == #"\bigcup_i A_i \bigoplus B"#)
        #expect(AssistantSwiftMathSourceNormalizer.normalize(#"\Bigl(x\Bigr)"#) == #"\left(x\right)"#)
    }

    /// A display formula that is one `\boxed{…}` -- the usual final answer,
    /// 13 in the phone corpus -- lost its box. It is drawn around the body
    /// now, with a trailing mark outside it as LaTeX sets it.
    @Test
    func wholeFormulaBoxIsDrawnAroundItsBody() throws {
        let boxed = try #require(AssistantSwiftMathBoxedFormula(#"  \boxed{ I=\sqrt{\pi} }. "#))
        #expect(boxed.body == #"I=\sqrt{\pi}"#)
        #expect(boxed.trailing == ".")
        #expect(AssistantSwiftMathBoxedFormula(#"\boxed{\begin{aligned} a&=b \\ c&=d \end{aligned} \qquad k=0}"#)?.trailing == "")
        #expect(AssistantSwiftMathBoxedFormula(#"\boxed{\{x\}}"#)?.body == #"\{x\}"#)
        // A box inside a larger formula, two boxes, or more after it: not this.
        #expect(AssistantSwiftMathBoxedFormula(#"x=\boxed{3}"#) == nil)
        #expect(AssistantSwiftMathBoxedFormula(#"\boxed{a}\boxed{b}"#) == nil)
        #expect(AssistantSwiftMathBoxedFormula(#"\boxed{a}+b"#) == nil)
        #expect(AssistantSwiftMathBoxedFormula(#"\boxed{a"#) == nil)

        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let plain = try #require(AssistantSwiftMathDisplayValidator.renderedImage(#"I=\sqrt{\pi}."#, pointSize: size))
        let body = try #require(AssistantSwiftMathDisplayValidator.renderedImage(#"I=\sqrt{\pi}"#, pointSize: size))
        let image = try #require(AssistantSwiftMathDisplayValidator.renderedImage(#"\boxed{I=\sqrt{\pi}}."#, pointSize: size))
        // The unboxed formula is not served from the boxed one's cache entry.
        #expect(AssistantSwiftMathDisplayValidator.renderedImage(#"I=\sqrt{\pi}."#, pointSize: size)?.size == plain.size)
        let padding = (size * AssistantSwiftMathBoxedFormula.paddingRatio * image.scale).rounded() / image.scale
        let rule = max(1 / image.scale, (size * AssistantSwiftMathBoxedFormula.ruleRatio * image.scale).rounded() / image.scale)
        let boxWidth = body.size.width + 2 * (padding + rule)
        #expect(abs(image.size.width - (plain.size.width + 2 * (padding + rule))) < 0.01)
        #expect(abs(image.size.height - (plain.size.height + 2 * (padding + rule))) < 0.01)

        let cgImage = try #require(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        func inked(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 + 3] > 128 }
        let boxPixels = Int((boxWidth * image.scale).rounded())
        // The top and bottom rules run the box's width; the sides its height.
        #expect((1..<(boxPixels - 1)).allSatisfy { inked($0, 0) && inked($0, height - 1) })
        #expect((1..<(height - 1)).allSatisfy { inked(0, $0) && inked(boxPixels - 1, $0) })
        // The period is outside the box.
        #expect((boxPixels..<width).contains { x in (0..<height).contains { inked(x, $0) } })
    }

    /// 2026-10-01 audit of the phone corpus: three rewrites lost content a
    /// reader needs. Sized delimiters around a sum came out at text size and
    /// no longer enclosed it, `\underbrace` labels naming the halves of an
    /// FFT split vanished, and `\tag` numbers cited in the prose were
    /// dropped. Each keeps its meaning now and every formula still draws.
    @Test
    func sizedDelimitersBraceLabelsAndTagsKeepWhatTheySay() {
        func normalized(_ latex: String) -> String {
            AssistantSwiftMathSourceNormalizer.normalize(latex)
        }
        let nested = #"X=\sum_{n_2}\Biggl(\Biggl(\sum_{n_1=0}^{N_1-1} x[n_1]\Biggr)\omega_N\Biggr)\omega"#
        #expect(normalized(nested) == #"X=\sum_{n_2}\left(\left(\sum_{n_1=0}^{N_1-1} x[n_1]\right)\omega_N\right)\omega"#)
        #expect(normalized(#"F_N=\bigl[\omega_N^{nk}\bigr]_{0\le n,k<N}."#) == #"F_N=\left[\omega_N^{nk}\right]_{0\le n,k<N}."#)
        #expect(normalized(#"\lambda\bigl(g(\mathbf{x})-c\bigr)"#) == #"\lambda\left(g(\mathbf{x})-c\right)"#)
        // A pair split by a cell, a row or a group is not paired; nor is an
        // evaluation bar. They lose their size as before.
        #expect(normalized(#"\begin{matrix} \bigl(b & c\bigr) \end{matrix}"#) == #"\begin{matrix} (b & c) \end{matrix}"#)
        #expect(normalized(#"a=\bigl(b \\ c\bigr)"#) == #"a=(b \\ c)"#)
        #expect(normalized(#"{a\bigl(b} c\bigr)"#) == #"{a(b} c)"#)
        #expect(normalized(#"\ln x\Big|_\varepsilon^1"#) == #"\ln x|_\varepsilon^1"#)
        // An existing `\left … \right` is never crossed.
        #expect(normalized(#"\bigl(a\left[b\bigr)c\right]"#) == #"(a\left[b)c\right]"#)

        let braces = #"X[k]= \underbrace{\sum_{m=0}^{N/2-1} x[2m]\omega_{N/2}^{mk}}_{E[k]} + \omega_N^k \underbrace{\sum_{m=0}^{N/2-1} x[2m+1]\omega_{N/2}^{mk}}_{O[k]}"#
        #expect(normalized(braces).contains(#"\underline{\sum_{m=0}^{N/2-1} x[2m]\omega_{N/2}^{mk}}_{E[k]}"#))
        #expect(normalized(braces).contains(#"}_{O[k]}"#))
        #expect(normalized(#"\underbrace{a+b}"#) == "a+b")
        #expect(normalized(#"\overbrace{a+b+c}^{n}"#) == #"\overline{a+b+c}^{n}"#)

        #expect(normalized(#"S w = \lambda w. \tag{2}"#) == #"S w = \lambda w. \qquad (2)"#)

        for latex in [nested, braces, #"S w = \lambda w. \tag{2}"#, #"\overbrace{a+b+c}^{n}"#] {
            #expect(
                AssistantSwiftMathDisplayValidator.renderedImage(
                    latex,
                    pointSize: AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
                ) != nil,
                "\(latex)"
            )
        }
    }

    /// Both lines are from a real answer where `$0$` and `$1$` showed their
    /// dollars. A paired number is math; a price is never paired.
    @Test
    func pairedDollarNumbersRenderAsMathButPricesStayProse() {
        #expect(AssistantMarkdownInlineParser.parse("被积函数趋于 $0$ 不保证积分收敛。") == [
            .text("被积函数趋于 "),
            .inlineMath("0"),
            .text(" 不保证积分收敛。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("所以该积分收敛且值为 $1$。") == [
            .text("所以该积分收敛且值为 "),
            .inlineMath("1"),
            .text("。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("约为 $1.5$ 倍") == [
            .text("约为 "),
            .inlineMath("1.5"),
            .text(" 倍")
        ])
        #expect(AssistantMarkdownInlineParser.parse("从 $5 涨到 $10，预算 $100。") == [
            .text("从 $5 涨到 $10，预算 $100。")
        ])
    }

    /// 2026-10-01: a composition between dollars showed them.
    @Test
    func pairedDollarCompositionRendersAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("则 $f(g(x))$ 可展开，$h(f(g(x)))$ 同理。") == [
            .text("则 "),
            .inlineMath("f(g(x))"),
            .text(" 可展开，"),
            .inlineMath("h(f(g(x)))"),
            .text(" 同理。")
        ])
        // A ticker before parentheses is never a formula.
        #expect(!AssistantMarkdownInlineParser.parse("买 $AAPL(x)$ 吗").contains { inline in
            if case .inlineMath = inline { return true }
            return false
        })
    }

    /// Bit-reversed indices between dollars showed their dollars.
    /// Only bare commas join the numbers; a space or a price keeps prose.
    @Test
    func pairedDollarNumberListsRenderAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("对应下标二进制 $000,100,010,110$，正是位反转。") == [
            .text("对应下标二进制 "),
            .inlineMath("000,100,010,110"),
            .text("，正是位反转。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("取 $5, 10$ 两个值") == [
            .text("取 $5, 10$ 两个值")
        ])
        // Three or more integers may take a space after each
        // comma; two may not, so `$5, 10$` above stays prose.
        #expect(AssistantMarkdownInlineParser.parse(
            "the indices $00, 10, 01, 11$ are the bit-reversed versions of $00, 01, 10, 11$ ($0, 1, 2, 3$)."
        ) == [
            .text("the indices "),
            .inlineMath("00, 10, 01, 11"),
            .text(" are the bit-reversed versions of "),
            .inlineMath("00, 01, 10, 11"),
            .text(" ("),
            .inlineMath("0, 1, 2, 3"),
            .text(").")
        ])
        for literal in ["取 $1.5, 2.5, 3.5$ 三个价", "取 $1,  2, 3$ 三个值"] {
            #expect(AssistantMarkdownInlineParser.parse(literal) == [.text(literal)], "\(literal)")
        }
        #expect(AssistantMarkdownInlineParser.parse("价格 $1,000 和 $2,000。") == [
            .text("价格 $1,000 和 $2,000。")
        ])
    }

    @Test
    func pairedDollarIntervalsFunctionApplicationsAndGroupIndicesRenderAsMath() {
        let source = "积分区间 $[a,b]$ 有限，被积函数 $f(x)$ 在 $[a,b]$ 上有界，子群指数 $[G:H]$ 是正整数。"
        let parsed = AssistantMarkdownInlineParser.parse(source)

        #expect(parsed == [
            .text("积分区间 "),
            .inlineMath("[a,b]"),
            .text(" 有限，被积函数 "),
            .inlineMath("f(x)"),
            .text(" 在 "),
            .inlineMath("[a,b]"),
            .text(" 上有界，子群指数 "),
            .inlineMath("[G:H]"),
            .text(" 是正整数。"),
        ])
        #expect(
            AssistantMarkdownInlineParser.parse("股票 $AAPL$ 保持正文")
                == [.text("股票 $AAPL$ 保持正文")]
        )
    }

    /// Seen 2026-10-03: `考虑有序四元组 $(x,y,z,w)$，其中` showed
    /// its dollars; only a two-entry interval was math.
    @Test
    func pairedDollarTuplesRenderAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("考虑有序四元组 $(x,y,z,w)$，其中") == [
            .text("考虑有序四元组 "),
            .inlineMath("(x,y,z,w)"),
            .text("，其中")
        ])
        for body in ["(x, y, z)", "(1,0,0)", "[a,b,c]", "(a,b,c,d,e,f,g,h)"] {
            #expect(
                AssistantMarkdownInlineParser.parse("点 $\(body)$ 在") == [
                    .text("点 "), .inlineMath(body), .text(" 在")
                ],
                "\(body)"
            )
        }
        for prose in ["取 $(AB,CD)$ 两段", "共 $(a,b,c,d,e,f,g,h,i)$ 九项"] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
    }

    /// Seen 2026-09-24: `其中 $k!$ 表示阶乘` showed its
    /// dollars while `$3!=3\cdot2\cdot1$` beside it rendered -- `!` is not
    /// one of the operators that make a compact body mathematical.
    @Test
    func pairedDollarFactorialsRenderAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("其中 $k!$ 表示阶乘") == [
            .text("其中 "),
            .inlineMath("k!"),
            .text(" 表示阶乘")
        ])
        for body in ["n!", "0!", "10!", "(n-1)!", "(2n)!", "n!!"] {
            #expect(
                AssistantMarkdownInlineParser.parse("记 $\(body)$ 为") == [
                    .text("记 "), .inlineMath(body), .text(" 为")
                ],
                "\(body)"
            )
        }
        for prose in ["股票 $AAPL$ 保持正文", "从 $5 涨到 $10! 真的", "喊 $Hello!$ 一声"] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
    }

    /// Seen 2026-09-24: `乘积 $f(x)g(x)$ 的极限` showed its dollars
    /// while `$f(x)$` beside it rendered.
    @Test
    func pairedDollarProductOfApplicationsRendersAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("乘积 $f(x)g(x)$ 的极限") == [
            .text("乘积 "),
            .inlineMath("f(x)g(x)"),
            .text(" 的极限")
        ])
        #expect(AssistantMarkdownInlineParser.parse("取 $f(x) g(y) h(z)$") == [
            .text("取 "),
            .inlineMath("f(x) g(y) h(z)")
        ])
        #expect(
            AssistantMarkdownInlineParser.parse("股票 $AAPL$ 保持正文")
                == [.text("股票 $AAPL$ 保持正文")]
        )
    }

    /// From real answers where `$O(1)$` showed its dollars.
    @Test
    func pairedDollarFunctionOfANumberRendersAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("查找是 $O(1)$ 的，插入均摊 $O(1)$。") == [
            .text("查找是 "),
            .inlineMath("O(1)"),
            .text(" 的，插入均摊 "),
            .inlineMath("O(1)"),
            .text("。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("初值 $f(0)$ 与 $g(2.5)$") == [
            .text("初值 "),
            .inlineMath("f(0)"),
            .text(" 与 "),
            .inlineMath("g(2.5)")
        ])
        #expect(
            AssistantMarkdownInlineParser.parse("第 $3(2)$ 条从 $5 起")
                == [.text("第 $3(2)$ 条从 $5 起")]
        )
    }

    /// Qwen, 2026-09-23: `$f(x, y)$` stayed literal because the function
    /// form took one argument only; `$x, y$` for the same reason.
    @Test
    func pairedDollarFunctionOfSeveralArgumentsAndAVariableListRenderAsMath() {
        #expect(AssistantMarkdownInlineParser.parse("目标函数 $f(x, y)$ 与约束 $g(x_1,x_2,3)$") == [
            .text("目标函数 "),
            .inlineMath("f(x, y)"),
            .text(" 与约束 "),
            .inlineMath("g(x_1,x_2,3)")
        ])
        #expect(AssistantMarkdownInlineParser.parse("未知数 $x, y$ 和 $x_1, x_2, x_3$") == [
            .text("未知数 "),
            .inlineMath("x, y"),
            .text(" 和 "),
            .inlineMath("x_1, x_2, x_3")
        ])
        #expect(
            AssistantMarkdownInlineParser.parse("价格 $5, 10$ 不变，股票 $AAPL, MSFT$")
                == [.text("价格 $5, 10$ 不变，股票 $AAPL, MSFT$")]
        )
    }

    /// From a real answer: spaces inside
    /// both dollars left `$ ∫…|dt $` half typeset. A padded pair counts when
    /// its body opens with a TeX command; padded prices stay prose.
    @Test
    func spacePaddedDollarPairOpeningWithATeXCommandIsMath() {
        let source = #"实质是判断 $ \int_{0}^{+\infty}|f(t)e^{-st}|dt $ 是否收敛。"#
        let formula = #"\int_{0}^{+\infty}|f(t)e^{-st}|dt"#
        #expect(AssistantMarkdownInlineParser.parse(source) == [
            .text("实质是判断 "),
            .inlineMath(formula),
            .text(" 是否收敛。")
        ])
        #expect(
            AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
                from: source,
                parseEngine: .gfm
            ) == [.paragraph([
                .text("实质是判断 "),
                .inlineMath(formula),
                .text(" 是否收敛。")
            ])]
        )
        #expect(AssistantSwiftMathInlineAttachmentRenderer.canRender(
            latex: formula,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            color: .label
        ))
        #expect(AssistantMarkdownInlineParser.parse(#"令 $\alpha $ 为常数"#) == [
            .text("令 "),
            .inlineMath(#"\alpha"#),
            .text(" 为常数")
        ])

        for prose in ["从 $ 5 涨到 $ 10", "cost $ 5 and $ 10"] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
        #expect(AssistantMarkdownInlineParser.parse(#"cost $5 for \alpha then $10"#) == [
            .text("cost $5 for "),
            .inlineMath(#"\alpha"#),
            .text(" then $10")
        ])
        // A rejected padded pair leaves its closer free for a real formula.
        #expect(AssistantMarkdownInlineParser.parse(#"$ \alpha 是希腊字母，$x$ 是变量"#) == [
            .text("$ "),
            .inlineMath(#"\alpha"#),
            .text(" 是希腊字母，"),
            .inlineMath("x"),
            .text(" 是变量")
        ])
    }

    /// An FFT's butterfly pairs, `$(0,1), (2,3), (4,5), (6,7)$`, showed their
    /// dollars (2026-10-15): a list of tuples is one formula.
    @Test
    func aListOfTuplesBetweenDollarsIsMath() {
        for formula in [
            "(0,1), (2,3), (4,5), (6,7)",
            "(0,4), (1,5), (2,6), (3,7)",
            "[a,b], [c,d]",
            "(x, y),(u, v)",
        ] {
            #expect(AssistantMarkdownInlineParser.parse("对 $" + formula + "$ 执行蝴蝶操作") == [
                .text("对 "),
                .inlineMath(formula),
                .text(" 执行蝴蝶操作")
            ], "\(formula)")
            #expect(AssistantSwiftMathInlineAttachmentRenderer.canRender(
                latex: formula,
                baseFont: AssistantMarkdownStyle.bodyUIFont,
                color: .label
            ), "\(formula)")
        }
        // While it streams, the opener is held, so nothing is painted as
        // prose and then replaced.
        for prefix in ["(0,1), (2", "(0,1), (2,3), "] {
            #expect(AssistantMarkdownTransportNormalizer.isPotentialSingleDollarInlineMathPrefix(prefix), "\(prefix)")
        }
        // Prose between tuples is not one.
        for prose in ["价格 $(1,2) 和 (3,4)$ 不变", "pay $(1,2) or (3,4)$ now"] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
    }

    /// `组$ {V_1, V_2, ..., V_n}$ 线性无关` showed its dollars (2026-10-15, on
    /// device): a padded opener whose body is a TeX group counts like one
    /// that opens with a command.
    @Test
    func spacePaddedDollarPairWrappingATeXGroupIsMath() {
        let formula = "{V_1, V_2, ..., V_n}"
        #expect(AssistantMarkdownInlineParser.parse("若向量组$ " + formula + "$ 线性无关") == [
            .text("若向量组"),
            .inlineMath(formula),
            .text(" 线性无关")
        ])
        let blocks = AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
            from: "若向量组$ " + formula + "$ **线性无关**，则格拉姆矩阵**可逆**。",
            parseEngine: .gfm
        )
        guard case .paragraph(let inlines)? = blocks.first else {
            Issue.record("not a paragraph: \(blocks)")
            return
        }
        // Smart punctuation makes the dots `…` here; the SwiftMath
        // normalizer turns that back into `\ldots`.
        #expect(inlines.contains(.inlineMath("{V_1, V_2, …, V_n}")))
        #expect(AssistantSwiftMathInlineAttachmentRenderer.canRender(
            latex: "{V_1, V_2, …, V_n}",
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            color: .label
        ))
        #expect(AssistantSwiftMathInlineAttachmentRenderer.canRender(
            latex: formula,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            color: .label
        ))
        // A group that does not close the body is not one.
        for prose in ["设 $ {a} + b$ 为和", "cost $ {a}b$"] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
    }

    /// From the 2026-10-09 library scan: `4~6核；…32~64核` became
    /// strikethrough between the two tildes (cmark-gfm pairs single ones),
    /// and `unique_ptr、shared_ptr` lost two underscores to emphasis (the
    /// legacy parser paired them again inside a text run cmark had already
    /// left plain). Real strikethrough and emphasis still work. (`2*3 与 4*5`
    /// is emphasis by CommonMark itself: `*` may open inside a word.)
    @Test
    func tildeRangesAndIntrawordUnderscoresStayText() {
        func inlines(_ source: String) -> [AssistantMarkdownInline] {
            switch AssistantMarkdownPipeline.parseBlocks(from: source).first {
            case .paragraph(let inlines)?: return inlines
            case .unorderedList(let items)?: return items.first?.content ?? []
            default: return []
            }
        }
        for prose in [
            "线程利用率 plateau 于4~6核；有效核心数可扩展至32~64核。",
            "通常额外占用24~40字节，约 ~10% 的开销。",
            "智能指针（unique_ptr、shared_ptr、weak_ptr）实现自动内存管理",
            "函数 snake_case_name 与 max_value 的比较。",
        ] {
            #expect(inlines(prose) == [.text(prose)], "\(prose)")
        }
        #expect(inlines("- 智能指针（unique_ptr、shared_ptr）") == [.text("智能指针（unique_ptr、shared_ptr）")])
        #expect(inlines("这是 ~~删除~~ 线") == [.text("这是 "), .strikethrough("删除"), .text(" 线")])
        #expect(inlines("这是 *强调* 文本") == [.text("这是 "), .emphasis("强调"), .text(" 文本")])
        #expect(inlines("这是 **加粗** 文本") == [.text("这是 "), .strong("加粗"), .text(" 文本")])
    }

    /// Bare C++ words set in the code face (2026-10-09 library scan): only a
    /// whole word (`knew` drew its `new` as code), and the six that are also
    /// English words only beside CJK text or joined by `/` to a code word.
    /// `It requires`, `a new feature` and `core concept` were code 50 times.
    @Test
    func bareCodeWordsAreWholeWordsAndEnglishOnesNeedACJKNeighbour() {
        func inlines(_ source: String) -> [AssistantMarkdownInline] {
            switch AssistantMarkdownPipeline.parseBlocks(from: source).first {
            case .paragraph(let inlines)?: return inlines
            case .unorderedList(let items)?: return items.first?.content ?? []
            default: return []
            }
        }
        for prose in [
            "I knew it would renew anew.",
            "It requires a new feature and a core concept.",
            "Use auto here, then delete the template.",
            "The “new” approach and the new/delete pair in English.",
        ] {
            #expect(inlines(prose) == [.text(prose)], "\(prose)")
        }
        #expect(inlines("C++11 引入 auto、nullptr 等") == [
            .text("C++11 引入 "), .inlineCode("auto"), .text("、"),
            .inlineCode("nullptr"), .text(" 等"),
        ])
        #expect(inlines("内存管理（new/delete、malloc/free）") == [
            .text("内存管理（"), .inlineCode("new"), .text("/"),
            .inlineCode("delete"), .text("、malloc/free）"),
        ])
        #expect(inlines("模板 (template) 与 concepts") == [
            .text("模板 ("), .inlineCode("template"), .text(") 与 concepts"),
        ])
        // The rest are code wherever they stand.
        #expect(inlines("Use constexpr and nullptr.") == [
            .text("Use "), .inlineCode("constexpr"), .text(" and "),
            .inlineCode("nullptr"), .text("."),
        ])
    }

    /// A formula the model wrapped in a code span is the formula: the format
    /// instruction once showed `` `$…$` `` and models copied the backticks
    /// (13 of 187 answers, 2026-10-09). Any other code span keeps its text
    /// byte for byte; the formula passes used to turn its `$` and `_` into
    /// markers, so `` `$\omega_N$` `` read `\omegaN` in a gray code span.
    @Test
    func codeSpanHoldingOneFormulaIsMathAndOtherCodeKeepsItsText() {
        func inlines(_ source: String) -> [AssistantMarkdownInline] {
            guard case .paragraph(let inlines)? = AssistantMarkdownPipeline
                .parseBlocks(from: source).first else { return [] }
            return inlines
        }
        #expect(inlines(#"twiddle factor, `$\omega_N^{N/2} = e^{-i \pi} = -1$`, we get"#) == [
            .text("twiddle factor, "),
            .inlineMath(#"\omega_N^{N/2} = e^{-i \pi} = -1"#),
            .text(", we get"),
        ])
        #expect(inlines(#"properties of `$\omega_N$`:"#) == [
            .text("properties of "),
            .inlineMath(#"\omega_N"#),
            .text(":"),
        ])
        #expect(inlines(#"double ``$x_1$`` fence"#) == [
            .text("double "), .inlineMath("x_1"), .text(" fence"),
        ])
        for code in [
            "a_b_c",
            "price $5 and $10",
            "$AAPL$",
            #"$x$ and $y_1$"#,
            #"$$x_1$$"#,
            #"echo $HOME_DIR"#,
            #"\(a_b\)"#,
        ] {
            #expect(
                inlines("run `\(code)` now") == [.text("run "), .inlineCode(code), .text(" now")],
                "\(code)"
            )
        }
    }

    /// From the 2026-10-09 library census: a big-O of a product, a function
    /// of an interval and a primed function showed their dollars and source.
    /// Prices and tickers stay text.
    @Test
    func productsIntervalsAndPrimesBetweenDollarsAreMath() {
        #expect(AssistantMarkdownInlineParser.parse("复杂度从 $O(LM)$ 降低到 $O(N\\log N)$。") == [
            .text("复杂度从 "),
            .inlineMath("O(LM)"),
            .text(" 降低到 "),
            .inlineMath(#"O(N\log N)"#),
            .text("。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("空间 $C([0,1])$ 上") == [
            .text("空间 "),
            .inlineMath("C([0,1])"),
            .text(" 上")
        ])
        for primed in ["f’", "f'", "y''", "f'(x)", "f’(\\xi)"] {
            #expect(
                AssistantMarkdownInlineParser.parse("且 $\(primed)$ 的级数") == [
                    .text("且 "), .inlineMath(primed), .text(" 的级数")
                ],
                "\(primed)"
            )
        }
        for prose in ["股票 $AAPL$ 涨了", "每月 $10，节省 $5", "John’s $5 and $10 tip"] {
            #expect(
                AssistantMarkdownInlineParser.parse(prose) == [.text(prose)],
                "\(prose)"
            )
        }
    }

    /// From real answers (2026-10-01): a named variable, `$cwnd$`, and an
    /// indexed entry or list, `$E[k]$`, `$x[0],x[2],x[4],x[6]$`, showed their
    /// dollars. Tickers, prices and prose between dollars stay text.
    @Test
    func namedVariablesAndIndexedEntriesBetweenDollarsAreMath() {
        #expect(AssistantMarkdownInlineParser.parse("拥塞窗口 $cwnd$ 和慢启动阈值 $ssthresh$。") == [
            .text("拥塞窗口 "),
            .inlineMath("cwnd"),
            .text(" 和慢启动阈值 "),
            .inlineMath("ssthresh"),
            .text("。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("Call their outputs $E[k]$ and $O[k]$, for") == [
            .text("Call their outputs "),
            .inlineMath("E[k]"),
            .text(" and "),
            .inlineMath("O[k]"),
            .text(", for")
        ])
        #expect(AssistantMarkdownInlineParser.parse("uses $x[0],x[2],x[4],x[6]$.") == [
            .text("uses "),
            .inlineMath("x[0],x[2],x[4],x[6]"),
            .text(".")
        ])
        // The list wrapped in brackets, as an FFT's split stages
        // write a subsequence.
        #expect(AssistantMarkdownInlineParser.parse(
            "Even splits into $[x[0]]$ and $[x[2]]$; order $[x[0], x[2], x[1], x[3]]$."
        ) == [
            .text("Even splits into "),
            .inlineMath("[x[0]]"),
            .text(" and "),
            .inlineMath("[x[2]]"),
            .text("; order "),
            .inlineMath("[x[0], x[2], x[1], x[3]]"),
            .text(".")
        ])
        #expect(AssistantMarkdownInlineParser.parse("$X[k+N/2]$ 与 $x_1[m]$") == [
            .inlineMath("X[k+N/2]"),
            .text(" 与 "),
            .inlineMath("x_1[m]")
        ])
        for literal in [
            "股票 $AAPL$ 涨了",
            "变量 $abcdefghijklm$ 太长",
            "单价 $[5]$ 元"
        ] {
            #expect(AssistantMarkdownInlineParser.parse(literal) == [.text(literal)], "\(literal)")
        }
    }

    /// From the local Qwen3 0.6B/1.7B answers (2026-10-01): every inline
    /// formula pads both dollars, `$ a_n $`, and showed as literal source.
    /// Padding on both sides is what makes a variable-led pair math; prices,
    /// operator-ended ranges and English text between dollars stay prose.
    @Test
    func variableLedPairPaddedOnBothSidesIsMath() {
        #expect(AssistantMarkdownInlineParser.parse("其中，$ a_n $ 是实数或复数，$ x $ 是变量。") == [
            .text("其中，"),
            .inlineMath("a_n"),
            .text(" 是实数或复数，"),
            .inlineMath("x"),
            .text(" 是变量。")
        ])
        #expect(AssistantMarkdownInlineParser.parse("幂级数在 $ |x|< R $ 时收敛，当 $ R = 0 $ 时") == [
            .text("幂级数在 "),
            .inlineMath("|x|< R"),
            .text(" 时收敛，当 "),
            .inlineMath("R = 0"),
            .text(" 时")
        ])
        #expect(AssistantMarkdownInlineParser.parse("范围（如 $ -1< x< 1 $）") == [
            .text("范围（如 "),
            .inlineMath("-1< x< 1"),
            .text("）")
        ])
        let source = "通项为 $ a_n x^n $，其中 $ a_n $ 是常数"
        #expect(
            AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
                from: source,
                parseEngine: .gfm
            ) == [.paragraph([
                .text("通项为 "),
                .inlineMath("a_n x^n"),
                .text("，其中 "),
                .inlineMath("a_n"),
                .text(" 是常数")
            ])]
        )
        #expect(AssistantSwiftMathInlineAttachmentRenderer.canRender(
            latex: "|x|< R",
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            color: .label
        ))

        for prose in [
            "从 $ 5 涨到 $ 10",
            "cost $ 5 and $ 10",
            "cost $ 5 - $10 total",
            "cost $ 5 per item-level fee $ extra",
            "cost $5 and $ 10 later"
        ] {
            #expect(AssistantMarkdownInlineParser.parse(prose) == [.text(prose)], "\(prose)")
        }
        // A padded single word is a variable; padded English is not.
        #expect(AssistantMarkdownInlineParser.parse("窗口 $ cwnd $ 翻倍") == [
            .text("窗口 "),
            .inlineMath("cwnd"),
            .text(" 翻倍")
        ])
        // One padded side is not enough: `$x $` and `$ x$` keep their text.
        for oneSided in ["令 $x $ 为常数", "令 $ x$ 为常数"] {
            #expect(
                !AssistantMarkdownInlineParser.parse(oneSided).contains(.inlineMath("x")),
                "\(oneSided)"
            )
        }
    }

    @Test
    func parenthesizedOptimizationConstraintBecomesOneLimitScript() {
        let dirty = #"max_(V_(d)^T V_(d)=I_(d)) tr(V_(d)^T S V_(d))"#
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(dirty)

        #expect(normalized.contains(#"\max_{V_{d}^{\top} V_{d}=I_{d}}"#))
        // SwiftMath 1.7.3 rejects `\operatorname`; its normalizer spells
        // named operators `\mathrm{...}`.
        #expect(normalized.contains(#"\mathrm{tr}(V_{d}^{\top} S V_{d})"#))
        #expect(!normalized.contains("_("))
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                dirty,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        )
    }

    @Test
    func malformedMathRichCardRepairsSizingControlAndSingleOrphanVariableOnly() {
        let source = #"方差比例为 \lambda_j \big/ \sum_{i=1}^{p}\lambda_i，通常选择 $k"#
        let parsed = AssistantMarkdownInlineParser.parse(source)

        #expect(parsed == [
            .text("方差比例为 "),
            .inlineMath(#"\lambda_j"#),
            .text(" "),
            .inlineMath(#"\big"#),
            .text("/ "),
            .inlineMath(#"\sum_{i=1}^{p}"#),
            .inlineMath(#"\lambda_i"#),
            .text("，通常选择 "),
            .inlineMath("k")
        ])
        #expect(AssistantMarkdownMathRenderer.renderUnicode(from: #"\big/"#) == "/")

        let ordinary = "价格 $k，股票 $AAPL，预算 $100。"
        #expect(AssistantMarkdownInlineParser.parse(ordinary) == [.text(ordinary)])
    }

    @Test
    func completedAndStreamingParsersKeepTheSameFinishedMathAST() {
        let source = #"给定 $n$ 个样本，贡献率为 $\frac{\lambda_j}{\sum_{i=1}^{d}\lambda_i}$。"#

        let completed = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .completed
        )
        let streaming = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .streaming
        )

        #expect(streaming == completed)
        #expect(completed == [
            .paragraph([
                .text("给定 "),
                .inlineMath("n"),
                .text(" 个样本，贡献率为 "),
                .inlineMath(#"\frac{\lambda_j}{\sum_{i=1}^{d}\lambda_i}"#),
                .text("。")
            ])
        ])
    }

    @Test
    func protectedDisplayMathKeepsBlockSemantics() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: #"\[\mathbf{W} = [\mathbf{u}_1, \ldots, \mathbf{u}_k]\]"#,
            presentationMode: .completed
        )

        #expect(blocks == [
            .displayMath(#"\mathbf{W} = [\mathbf{u}_1, \ldots, \mathbf{u}_k]"#)
        ])
    }

    @Test
    func multilineDisplayMatrixStaysOneBlockAcrossStreamingAndCompletion() throws {
        let source = #"""
        \[
        X = \begin{bmatrix}
        x_1^\top \\
        x_2^\top \\
        \vdots \\
        x_n^\top
        \end{bmatrix} \in \mathbb{R}^{n \times d}
        \]
        """#

        let completed = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .completed
        )
        let streaming = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .streaming
        )

        #expect(streaming == completed)
        guard case .displayMath(let latex) = try #require(completed.first) else {
            Issue.record("Expected one display-math block")
            return
        }
        let rendered = AssistantMarkdownMathRenderer.renderUnicode(from: latex)
        #expect(rendered.contains("⎡ x₁ᵀ ⎤"))
        #expect(rendered.contains("⎣ xₙᵀ ⎦"))
        #expect(!rendered.contains(#"\begin"#))
        #expect(!rendered.contains(#"\end"#))
    }

    @Test
    func incompleteDisplayMathRemainsVisibleDuringStreaming() {
        let items = AssistantStreamingMarkdownRenderLedger().renderItems(
            for: #"公式：\[\frac{a}{b}"#
        )

        #expect(items.map(\.markdown).joined(separator: "\n\n") == #"公式：\[\frac{a}{b}"#)
        #expect(items.first?.presentationMode == .completed)
    }

    @Test
    func removesAStandaloneMathTransportSlashButPreservesOrdinaryText() {
        #expect(AssistantMarkdownInlineParser.parse("\\") == [])
        #expect(AssistantMarkdownInlineParser.parse(#"C:\Users"#) == [.text(#"C:\Users"#)])
    }

    @Test
    func promotesDelimiterFreeLatexCommandsWithoutChangingSurroundingProse() {
        let parsed = AssistantMarkdownInlineParser.parse(
            #"特征值 \lambda_j，对应 \mathbf{u}_j，空间 \mathbbR^{d \times k}。"#
        )

        #expect(parsed == [
            .text("特征值 "),
            .inlineMath(#"\lambda_j"#),
            .text("，对应 "),
            .inlineMath(#"\mathbf{u}_j"#),
            .text("，空间 "),
            .inlineMath(#"\mathbbR^{d \times k}"#),
            .text("。")
        ])
    }

    @Test
    func acceptsSingleTokenUnbracedFontArgumentsWithoutConsumingProse() {
        let parsed = AssistantMarkdownInlineParser.parse(
            #"协方差 Σ∈\mathbb R^{p\times p}，向量 \mathbf X_c 保持居中。"#
        )

        #expect(parsed == [
            .text("协方差 Σ∈"),
            .inlineMath(#"\mathbb{R}^{p\times p}"#),
            .text("，向量 "),
            .inlineMath(#"\mathbf{X}_c"#),
            .text(" 保持居中。")
        ])

        let ordinary = #"普通路径 C:\mathbf docs 与中文说明保持不变。"#
        #expect(AssistantMarkdownInlineParser.renderText(
            AssistantMarkdownInlineParser.parse(ordinary)
        ) == ordinary)
    }

    @Test
    func attributedMathUsesSerifItalicVariablesAndBoldVectors() throws {
        let baseFont = UIFont.preferredFont(forTextStyle: .body)
        let rendered = AssistantMarkdownMathRenderer.renderAttributed(
            from: #"\mathbf{W}x = \lambda_i"#,
            baseFont: baseFont,
            color: .label,
            paragraphStyle: NSParagraphStyle.default
        )

        #expect(rendered.string == "Wx = λᵢ")
        let vectorFont = try #require(rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let variableFont = try #require(rendered.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)
        let equalsLocation = ("Wx " as NSString).length
        let equalsFont = try #require(
            rendered.attribute(.font, at: equalsLocation, effectiveRange: nil) as? UIFont
        )

        #expect(vectorFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(vectorFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(variableFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(!equalsFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(variableFont.fontDescriptor.withDesign(.serif) != nil)
    }

    @Test
    func parsedInlineMathUsesSwiftMathAttachmentWithoutChangingProseAttributes() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .text("普通文字 "),
            .inlineMath(#"u_i^T u_j = 0"#),
            .text(" 保持原排版")
        ])

        #expect(rendered.string == "普通文字 \u{FFFC} 保持原排版")
        let proseFont = try #require(
            rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )
        let attachmentLocation = ("普通文字 " as NSString).length
        #expect(
            rendered.attribute(
                .attachment,
                at: attachmentLocation,
                effectiveRange: nil
            ) is NSTextAttachment
        )
        #expect(proseFont == AssistantMarkdownStyle.bodyUIFont)
        let trailingLocation = attachmentLocation + 2
        let trailingFont = try #require(
            rendered.attribute(.font, at: trailingLocation, effectiveRange: nil) as? UIFont
        )
        #expect(trailingFont == AssistantMarkdownStyle.bodyUIFont)
    }

    @Test
    func completedInlineMathPrefixRemainsAnAppendOnlyTextKitUpdate() throws {
        let prefix: [AssistantMarkdownInline] = [
            .strong("埃尔米特性（Hermitian）："),
            .text("在实数域中，"),
            .inlineMath(#"G^\top = G"#),
            .text("；在复数域中，"),
            .inlineMath(#"G^* = G"#),
            .text("。")
        ]
        let current = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine(prefix)
        let next = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine(prefix + [.text(" 后续文字继续流式传输。")])

        let patch = try #require(
            AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
                current: current,
                next: next
            )
        )

        #expect(
            patch.replacementRange
                == NSRange(location: current.length, length: 0)
        )
        #expect(patch.replacement.string == " 后续文字继续流式传输。")
    }

    @Test
    func aChangedInlineFormulaStillReplacesItsMutableTail() throws {
        let current = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine([
                .text("矩阵满足 "),
                .inlineMath(#"G^\top = G"#)
            ])
        let next = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine([
                .text("矩阵满足 "),
                .inlineMath(#"G^* = G"#)
            ])

        let patch = try #require(
            AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
                current: current,
                next: next
            )
        )

        #expect(patch.replacementRange.length == 1)
        #expect(patch.replacement.length == 1)
        #expect(patch.replacementRange.location < current.length)
    }

    @Test
    func pendingSwiftMathCandidatesCloseOnlyThePresentationCopy() {
        let fraction = AssistantPendingSwiftMathSourceCompleter.candidates(
            for: #"\frac{\lambda_i}{\sum_{j=1}"#
        )
        #expect(!fraction.isEmpty)
        #expect(fraction.first?.hasPrefix(#"\frac{\lambda_i}{\sum_{j=1}"#) == true)
        #expect(fraction.first?.hasSuffix("}") == true)

        let cases = AssistantPendingSwiftMathSourceCompleter.candidates(
            for: #"\begin{cases}x, & x > 0 \\"#
        )
        #expect(cases.first?.contains(#"\end{cases}"#) == true)

        let left = AssistantPendingSwiftMathSourceCompleter.candidates(
            for: #"\left( w^T S w"#
        )
        #expect(left.first?.contains(#"\right."#) == true)
    }

    /// `\\[5pt]` arrives a few characters at a time. Until its `]`, the
    /// candidate is the rows before the break, the same frame each time, so
    /// the rows already drawn do not step down and back up (2026-10-08).
    @Test
    func pendingRowSpacingKeepsTheRowsBeforeItUntilItCloses() {
        let rows = #"\begin{cases} a = 1, \\[5pt]"#.replacingOccurrences(of: "[5pt]", with: "")
        let complete = AssistantPendingSwiftMathSourceCompleter.candidates(for: #"\begin{cases} a = 1,"#)
        for partial in ["[", "[5", "[5p", "[5pt"] {
            #expect(
                AssistantPendingSwiftMathSourceCompleter.candidates(for: rows + partial) == complete,
                "\(partial)"
            )
        }
        let closed = AssistantPendingSwiftMathSourceCompleter.candidates(for: rows + "[5pt] b")
        #expect(closed.first?.contains("[5pt] b") == true)
    }

    @Test
    func pendingMatrixPreviewHoldsItsLastCompleteRowAcrossUnstableTexSuffixes() throws {
        let completeFirstRow =
            #"X = \begin{bmatrix}\mathbf{x}_1^{\top}"#
        let stable = try #require(
            AssistantPendingSwiftMathSourceCompleter.renderableCandidate(
                for: completeFirstRow,
                kind: .display
            )
        )

        // These are the exact boundaries produced while a provider is
        // streaming the matrix shown in IMG_1760. A lone slash, a row break
        // with no next cell, and a partial control word must keep the previous
        // formatted row instead of becoming a new image containing raw TeX.
        for suffix in [
            #"\"#,
            #"\\"#,
            #"\\ \"#,
            #"\\ \m"#,
            #"\\ \ma"#,
            #"\\ \math"#,
            #"\\ \mathbf"#,
        ] {
            let candidate = try #require(
                AssistantPendingSwiftMathSourceCompleter.renderableCandidate(
                    for: completeFirstRow + suffix,
                    kind: .display
                )
            )
            #expect(candidate == stable)
        }

        let secondRow = try #require(
            AssistantPendingSwiftMathSourceCompleter.renderableCandidate(
                for: completeFirstRow + #"\\ \mathbf{x}_2"#,
                kind: .display
            )
        )
        #expect(secondRow != stable)
        #expect(secondRow.contains(#"\mathbf{x}_2"#))
    }

    /// 2026-10-01, DeepSeek writing the root test: the closer for `\frac{`
    /// turned `\frac{1}{\limsup_{n \to \infty} \sqrt[` into `…\sqrt[}`.
    /// SwiftMath reads a radical's degree up to `]` and asserts on the `}`,
    /// so the debug build crashed mid-answer. An open degree keeps the frame
    /// before the radical; every prefix must get through SwiftMath.
    @Test
    func pendingRadicalDegreeKeepsTheFrameBeforeTheRadical() throws {
        let body = #"R = \frac{1}{\limsup_{n \to \infty} \sqrt[n]{|a_n|}}"#
        var prefix = ""
        for character in body {
            prefix.append(character)
            for kind in [AssistantPendingMathPresentation.Kind.display, .inline] {
                let candidate = AssistantPendingSwiftMathSourceCompleter
                    .renderableCandidate(for: prefix, kind: kind)
                if let opening = prefix.range(of: #"\sqrt["#),
                   !prefix[opening.upperBound...].contains("]") {
                    #expect(candidate?.contains(#"\sqrt"#) != true, "prefix: \(prefix)")
                }
            }
        }
        let held = try #require(
            AssistantPendingSwiftMathSourceCompleter.renderableCandidate(
                for: #"R = \frac{1}{\limsup_{n \to \infty} \sqrt[n"#,
                kind: .display
            )
        )
        #expect(held == #"R = \frac{1}{\limsup_{n \to \infty}}"#)
    }

    @Test
    func pendingMatrixPreviewKeepsAValidFrameAcrossEveryCharacterBoundary() throws {
        let body =
            #"X = \begin{bmatrix}\mathbf{x}_1^{\top}\\ \mathbf{x}_2^{\top}\\ \vdots\\ \mathbf{x}_n^{\top}\end{bmatrix}"#
        var prefix = ""
        var hasProducedFrame = false

        for character in body {
            prefix.append(character)
            if hasProducedFrame {
                _ = try #require(
                    AssistantPendingSwiftMathSourceCompleter
                        .renderableCandidate(for: prefix, kind: .display),
                    "lost frame at prefix: \(prefix)"
                )
            } else if AssistantPendingSwiftMathSourceCompleter
                .renderableCandidate(for: prefix, kind: .display) != nil {
                hasProducedFrame = true
            }
        }

        #expect(hasProducedFrame)
    }

    @Test
    func primaryProjectionFindsAFormattedPartialFraction() {
        let candidate = AssistantPendingSwiftMathSourceCompleter
            .renderableCandidate(
                for: #"\frac{\lambda_i}{\sum_{j=1}"#,
                kind: .inline
            )

        #expect(candidate != nil)
        #expect(candidate?.contains("\\") == true)
    }

    @Test
    func strongMarkdownContainerDoesNotTurnItsMathChildIntoBoldProse() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.renderListBodyLine([
            .strongChildren([
                .text("特征分解："),
                .inlineMath(#"S = W\Lambda W^{\top}"#),
            ])
        ])

        #expect(rendered.string == "特征分解：\u{FFFC}")
        let attachmentLocation = ("特征分解：" as NSString).length
        #expect(
            rendered.attribute(
                .attachment,
                at: attachmentLocation,
                effectiveRange: nil
            ) is NSTextAttachment
        )
        #expect(
            rendered.attribute(
                .assistantMathAlternativeText,
                at: attachmentLocation,
                effectiveRange: nil
            ) as? String == "S = WΛ Wᵀ"
        )
    }
    /// An unfinished inline formula is typeset on every streamed step, so a
    /// superscript arriving must not move the glyphs already shown. Checked
    /// on the pixels: the lowest ink of `x` and of `x^2` (whose exponent sits
    /// above) must land at the same height relative to the prose baseline.
    /// Centring on cap height moved `x` down by half the superscript.
    @Test
    func inlineFormulaStaysOnItsBaselineWhileItGrows() throws {
        /// The formula image's pixels per point: one of its pixels is the
        /// tolerance below.
        var rasterScale: CGFloat = 1
        /// Lowest inked row, in points above the prose baseline.
        func inkBottom(_ latex: String) throws -> CGFloat {
            let rendered = try #require(
                AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                    latex: latex,
                    baseFont: AssistantMarkdownStyle.bodyUIFont,
                    color: .black,
                    paragraphStyle: NSParagraphStyle()
                )
            )
            let attachment = try #require(
                rendered.attribute(.attachment, at: 0, effectiveRange: nil)
                    as? NSTextAttachment
            )
            let bounds = attachment.attachmentBounds(
                for: nil,
                proposedLineFragment: CGRect(x: 0, y: 0, width: 400, height: 40),
                glyphPosition: .zero,
                characterIndex: 0
            )
            let image = try #require(attachment.image?.cgImage)
            rasterScale = attachment.image?.scale ?? 1
            let width = image.width, height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(
                data: &pixels, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // Rows are stored top-down; find the last row with ink.
            var lowestInkRow = -1
            for row in 0..<height {
                for column in 0..<width where pixels[(row * width + column) * 4 + 3] > 128 {
                    lowestInkRow = row
                    break
                }
            }
            #expect(lowestInkRow >= 0)
            let pixelsBelowInk = CGFloat(height - 1 - lowestInkRow)
            let pointsPerPixel = bounds.height / CGFloat(height)
            return bounds.minY + pixelsBelowInk * pointsPerPixel
        }

        let base = try inkBottom("x")
        let grown = try inkBottom("x^2")
        let screenPixel = 1 / max(1, rasterScale)
        #expect(abs(grown - base) <= screenPixel + 0.01)
        // `x` rests on the baseline instead of floating above it.
        #expect(abs(base) <= screenPixel + 0.01)
        // A subscript does reach below it.
        #expect(try inkBottom("x_i") < base - 1)
    }

    /// From device recordings (2026-10-08/09): a formula that wrapped to the
    /// start of a line sat on a shorter line than prose (`\lambda` alone
    /// 16 pt against 25 pt), so the line grew and its formula moved down
    /// 3-9 pt when the text after it arrived. The formula's line must already
    /// have the prose line's height and baseline.
    @MainActor
    @Test
    func formulaAloneOnALineHasTheProseLineHeightAndBaseline() throws {
        /// The first line of a body paragraph in the text view's own layout
        /// (`AssistantMarkdownTextViewFactory`): its used height and where its
        /// first glyph, the formula, sits. TextKit 1 reports an attachment
        /// glyph at its bottom edge, which is the same edge in both layouts.
        func firstLine(_ inlines: [AssistantMarkdownInline]) -> (height: CGFloat, formulaBottom: CGFloat) {
            let textView = AssistantMarkdownTextViewFactory.makeTextView(
                attributedText: AssistantMarkdownAttributedTextRenderer.render([.paragraph(inlines)])
            )
            textView.textContainer.size = CGSize(width: 362, height: CGFloat.greatestFiniteMagnitude)
            let layoutManager = textView.layoutManager
            layoutManager.ensureLayout(for: textView.textContainer)
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            return (used.height, fragment.minY + layoutManager.location(forGlyphAt: 0).y)
        }

        for latex in [#"\lambda"#, #"|r| < 1"#, #"\sum_{n=1}^{\infty} \frac{1}{n}"#] {
            let alone = firstLine([.inlineMath(latex)])
            let withProse = firstLine([.inlineMath(latex), .text(" 时收敛；")])
            #expect(abs(alone.height - withProse.height) < 0.5, "\(latex): \(alone) vs \(withProse)")
            #expect(abs(alone.formulaBottom - withProse.formulaBottom) < 0.5, "\(latex): \(alone) vs \(withProse)")
        }
    }

    /// The same for a line that starts with inline code (2026-10-09 layout
    /// scan): the code face is shorter than the text around it, so when the
    /// prose after `std::function` arrived the line grew and moved down 1 pt.
    @MainActor
    @Test
    func lineStartingWithInlineCodeHasTheProseLineHeightAndBaseline() {
        func firstLine(_ inlines: [AssistantMarkdownInline]) -> (height: CGFloat, baseline: CGFloat) {
            let textView = AssistantMarkdownTextViewFactory.makeTextView(
                attributedText: AssistantMarkdownAttributedTextRenderer.render([.paragraph(inlines)])
            )
            textView.textContainer.size = CGSize(width: 362, height: CGFloat.greatestFiniteMagnitude)
            let layoutManager = textView.layoutManager
            layoutManager.ensureLayout(for: textView.textContainer)
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            return (used.height, fragment.minY + layoutManager.location(forGlyphAt: 0).y)
        }
        for code in ["std::function", "Entity.h", "<future>"] {
            let alone = firstLine([.inlineCode(code)])
            for prose in ["、闭包传递", " – declares the type"] {
                let withProse = firstLine([.inlineCode(code), .text(prose)])
                #expect(abs(alone.height - withProse.height) < 0.5, "\(code)\(prose): \(alone) vs \(withProse)")
                #expect(abs(alone.baseline - withProse.baseline) < 0.5, "\(code)\(prose): \(alone) vs \(withProse)")
            }
        }
    }

    /// An inline formula a little taller than its text reaches into the
    /// line spacing at its full size (user decision, 2026-10-09): `\bar{x}^2`
    /// moved its line's text down 1.5 pt when it arrived. A `∑` with stacked
    /// limits does not fit there and still grows its line.
    @MainActor
    @Test
    func slightlyTallInlineFormulaReachesIntoTheLineSpacing() {
        // The text views stay alive: a layout manager does not keep its text.
        var textViews: [UITextView] = []
        func layout(_ inlines: [AssistantMarkdownInline], width: CGFloat = 362) -> NSLayoutManager {
            let textView = AssistantMarkdownTextViewFactory.makeTextView(
                attributedText: AssistantMarkdownAttributedTextRenderer.render([.paragraph(inlines)])
            )
            textView.textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            textView.layoutManager.ensureLayout(for: textView.textContainer)
            textViews.append(textView)
            return textView.layoutManager
        }
        func line(_ layoutManager: NSLayoutManager, at glyph: Int = 0) -> (height: CGFloat, baseline: CGFloat, top: CGFloat) {
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            var range = NSRange()
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &range)
            return (used.height, fragment.minY + layoutManager.location(forGlyphAt: range.location).y, used.minY)
        }
        func formulaTop(_ layoutManager: NSLayoutManager) -> CGFloat {
            let storage = layoutManager.textStorage!
            let index = (storage.string as NSString).range(of: "\u{FFFC}").location
            let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as! NSTextAttachment
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let bounds = attachment.attachmentBounds(
                for: layoutManager.textContainers[0], proposedLineFragment: fragment,
                glyphPosition: .zero, characterIndex: index)
            return line(layoutManager, at: glyph).baseline - bounds.maxY
        }
        let prose = line(layout([.text("若函数满足 ")]))
        let barred = layout([.text("若函数满足 "), .inlineMath(#"\bar{x}^2"#)])
        #expect(abs(line(barred).baseline - prose.baseline) < 0.3, "\(line(barred)) vs \(prose)")
        #expect(abs(line(barred).height - prose.height) < 0.3)
        // Drawn at its full size, above the line's text.
        #expect(formulaTop(barred) < prose.top - 0.5)
        // A sum with stacked limits needs more than the spacing.
        let sum = line(layout([.text("若函数满足 "), .inlineMath(#"\displaystyle\sum_{n=0}^{\infty} x^n"#)]))
        #expect(sum.height > prose.height + 3)

        // On the next line, what the line above already reaches into the
        // spacing is left to it: the two formulas never touch.
        let filler = String(repeating: "函数", count: 12)
        let two = layout([.text("设 "), .inlineMath(#"x_{i_k}"#), .text(filler), .inlineMath(#"\bar{x}^2"#), .text(" 成立")])
        let storage = two.textStorage!
        var attachments: [(glyph: Int, bounds: CGRect)] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            let glyph = two.glyphIndexForCharacter(at: range.location)
            let fragment = two.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            attachments.append((glyph, attachment.attachmentBounds(
                for: two.textContainers[0], proposedLineFragment: fragment,
                glyphPosition: .zero, characterIndex: range.location)))
        }
        #expect(attachments.count == 2)
        // A subscript's line keeps the height of a line of text followed by
        // another, its spacing included.
        let plain = layout([.text(filler + filler)])
        let subscripted = layout([.text("设 "), .inlineMath(#"a_i"#), .text(filler + filler)])
        #expect(abs(line(subscripted).height - line(plain).height) < 0.3, "\(line(subscripted)) vs \(line(plain))")
        if attachments.count == 2,
           line(two, at: attachments[0].glyph).baseline < line(two, at: attachments[1].glyph).baseline {
            let firstBottom = line(two, at: attachments[0].glyph).baseline - attachments[0].bounds.minY
            let secondTop = line(two, at: attachments[1].glyph).baseline - attachments[1].bounds.maxY
            #expect(secondTop - firstBottom >= AssistantMarkdownLineMetricsFloor.formulaOverflowClearance - 0.01,
                    "\(firstBottom) \(secondTop)")
        }
    }

    /// Bold Text, large type): the `n=0` under a sum and the
    /// `n` of `a_n` had flat bottoms. SwiftMath sizes the inline image from
    /// font metrics and those subscripts reach a faint row or two past it.
    /// The attachment must carry every pixel a generously padded drawing has.
    @Test
    func inlineFormulaImageKeepsInkBelowItsMetricBox() throws {
        func totalAlpha(_ image: UIImage) throws -> Int {
            let cgImage = try #require(image.cgImage)
            var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try #require(CGContext(
                data: &pixels, width: cgImage.width, height: cgImage.height,
                bitsPerComponent: 8, bytesPerRow: cgImage.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
        }
        for latex in [#"f(x) = \sum_{n=0}^\infty a_n x^n"#, #"a_n"#, #"O(1)"#, #"x^n"#] {
            let rendered = try #require(
                AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                    latex: latex,
                    baseFont: AssistantMarkdownStyle.bodyUIFont,
                    color: .black,
                    paragraphStyle: NSParagraphStyle()
                )
            )
            let attachment = try #require(
                rendered.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
            )
            var reference = MathImage(
                latex: AssistantSwiftMathCJKText.prepare(
                    AssistantSwiftMathSourceNormalizer.normalize(latex)
                ),
                fontSize: AssistantMarkdownStyle.bodyUIFont.pointSize,
                textColor: .black,
                labelMode: .text,
                textAlignment: .left
            )
            reference.contentInsets = MTEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
            let (error, padded, _) = AssistantSwiftMathCJKText.parsing { reference.asImage() }
            #expect(error == nil)
            let drawn = try totalAlpha(try #require(attachment.image))
            let full = try totalAlpha(try #require(padded))
            #expect(drawn == full, "\(latex): \(drawn) of \(full)")
        }
    }

    /// Device screenshot, 2026-09-23: a `cases` row after `\\[4pt]` began
    /// with a painted `[4pt]`. SwiftMath has no row spacing and read the
    /// length as symbols.
    @Test
    func rowSpacingArgumentIsDroppedAndOnlyTheBreakKept() throws {
        let spaced = #"\begin{cases} \nabla f(\mathbf{x}) = 0,\\[4pt] g(\mathbf{x}) = 0. \end{cases}"#
        let plain = #"\begin{cases} \nabla f(\mathbf{x}) = 0,\\ g(\mathbf{x}) = 0. \end{cases}"#
        #expect(!AssistantSwiftMathSourceNormalizer.normalize(spaced).contains("4pt"))
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(spaced)
                == AssistantSwiftMathSourceNormalizer.normalize(plain)
        )
        for length in [#"\\[6pt]"#, #"\\ [0.5em]"#, #"\\[-2mm]"#, #"\\[.3ex]"#] {
            #expect(
                AssistantSwiftMathSourceNormalizer.normalize("a" + length + " b")
                    == AssistantSwiftMathSourceNormalizer.normalize(#"a\\ b"#),
                "\(length)"
            )
        }
        // Not a length: a row that starts with an interval keeps it.
        #expect(
            AssistantSwiftMathSourceNormalizer.normalize(#"x \\ [a, b]"#)
                .contains("[a, b]")
        )
        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let spacedImage = try #require(AssistantSwiftMathDisplayValidator.renderedImage(spaced, pointSize: size))
        let plainImage = try #require(AssistantSwiftMathDisplayValidator.renderedImage(plain, pointSize: size))
        #expect(spacedImage.size == plainImage.size)
    }

    /// `\!` is dropped for SwiftMath, but it must still end the command
    /// before it, as the transport layer's `\,` does.
    @Test
    func negativeThinSpaceStillEndsTheCommandBeforeIt() {
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(#"\lambda\!g(x)"#)
        #expect(!normalized.contains(#"\lambdag"#), "\(normalized)")
        #expect(!normalized.contains("!"), "\(normalized)")
        #expect(
            AssistantSwiftMathDisplayValidator.canRender(
                #"\lambda\!g(x)"#,
                pointSize: AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
            )
        )
    }

    /// Device screenshot, 2026-09-23: an inline `$c$` looked cut off. SwiftMath
    /// placed a list shorter than half the font size below its own image, so
    /// a lone x-height letter lost 6-9% of its ink at the bottom edge. The
    /// reference is the same formula with a full font size of room above
    /// and below, which nothing can clip.
    @Test
    func shortFormulaIsNotCutOffAtTheBottomOfItsImage() throws {
        func ink(_ image: UIImage) throws -> Int {
            let cgImage = try #require(image.cgImage)
            let width = cgImage.width, height = cgImage.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(
                data: &pixels, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
        }
        func roomy(_ size: CGFloat) -> MTEdgeInsets {
            MTEdgeInsets(top: size, left: 0, bottom: size, right: 0)
        }

        let inlineSize = AssistantMarkdownStyle.bodyUIFont.pointSize
        let displaySize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        for latex in ["c", "x", "a", "o"] {
            let rendered = try #require(
                AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                    latex: latex,
                    baseFont: AssistantMarkdownStyle.bodyUIFont,
                    color: .black,
                    paragraphStyle: NSParagraphStyle()
                )
            )
            let attachment = try #require(
                rendered.attribute(.attachment, at: 0, effectiveRange: nil)
                    as? NSTextAttachment
            )
            var inlineReference = MathImage(
                latex: latex, fontSize: inlineSize, textColor: .black,
                labelMode: .text, textAlignment: .left
            )
            inlineReference.contentInsets = roomy(inlineSize)
            let inline = try ink(try #require(attachment.image))
            let inlineExpected = try ink(try #require(AssistantSwiftMathCJKText.parsing { inlineReference.asImage() }.1))
            #expect(abs(inline - inlineExpected) * 100 <= inlineExpected, "inline \(latex): \(inline) of \(inlineExpected)")

            let display = try ink(try #require(
                AssistantSwiftMathDisplayValidator.renderedImage(latex, pointSize: displaySize)
            ))
            let displayReference = MTMathImage(
                latex: latex, fontSize: displaySize, textColor: .black,
                labelMode: .display, textAlignment: .center
            )
            displayReference.font = AssistantSwiftMathFont.latinModern(size: displaySize)
            displayReference.contentInsets = roomy(displaySize)
            let displayExpected = try ink(try #require(AssistantSwiftMathCJKText.parsing { displayReference.asImage() }.1))
            #expect(abs(display - displayExpected) * 100 <= displayExpected, "display \(latex): \(display) of \(displayExpected)")
        }
    }
}
