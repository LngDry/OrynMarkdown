import SwiftUI
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// What a copy holds. The pasteboard itself needs a host app, so nothing here
/// reads it.
@MainActor
@Suite
struct AssistantMarkdownCopyTests {
    // MARK: Plain text

    @Test
    func plainTextKeepsTheWordsAndTheListsAndDropsTheMarks() {
        let markdown = """
        ## 安装 **步骤**

        先看 `README`，再*动手*。
        第二行

        1. 安装依赖

           - 打开终端

           - 运行 `make`

        2. 配置

        - [x] 做完
        - [ ] 没做

        > 引用 **一句**

        ---

        ```swift
        let a = 1

            let b = "**"
        ```
        """
        #expect(AssistantMarkdownPlainText.string(from: markdown) == """
        安装 步骤

        先看 README，再动手。
        第二行

        1. 安装依赖
            • 打开终端
            • 运行 make
        2. 配置
        ☑ 做完
        ☐ 没做

        引用 一句

        let a = 1

            let b = "**"
        """)
    }

    /// Every nested list of a loose list, also after a block of the item.
    @Test
    func aListNestedAfterABlankLineKeepsItsDepth() {
        let markdown = """
        1. 一

           说明

           - 二

             - 三

        2. 四
        """
        #expect(AssistantMarkdownPlainText.string(from: markdown) == """
        1. 一

        说明

            • 二
                • 三
        2. 四
        """)
    }

    @Test
    func aLineBrokenInsideAnItemStaysUnderItsText() {
        #expect(AssistantMarkdownPlainText.string(from: "10. 第一行\n    第二行\n11. 下一项") == """
        10. 第一行
            第二行
        11. 下一项
        """)
    }

    @Test(arguments: [
        ("见[文档](https://example.com/a)。", "见文档 (https://example.com/a)。"),
        ("见[**文档**](https://example.com/a)。", "见文档 (https://example.com/a)。"),
        ("见 https://example.com/a 。", "见 https://example.com/a 。"),
        ("见[example.com](https://example.com/)。", "见example.com。"),
        ("见[www.example.com/a](https://example.com/a)。", "见www.example.com/a。"),
        ("[https://example.com/中](https://example.com/%E4%B8%AD)", "https://example.com/中"),
        ("装[v1.2](https://example.com/releases/v1.2)", "装v1.2 (https://example.com/releases/v1.2)"),
        ("> 一\n> > 二", "一\n    二"),
        ("质能 $E=mc^2$ 和 $\\lambda$", "质能 E=mc² 和 λ"),
        ("", ""),
        ("---", "")
    ])
    func plainTextOfInlines(markdown: String, expected: String) {
        #expect(AssistantMarkdownPlainText.string(from: markdown) == expected)
    }

    @Test
    func aTableIsTabSeparatedInPlainText() {
        let markdown = "| 型号 | 价格 |\n|---|---:|\n| **A** | $1,999 |\n| B |\n"
        #expect(AssistantMarkdownPlainText.string(from: markdown) == "型号\t价格\nA\t$1,999\nB\t")
    }

    @Test
    func plainTextHasNoCharacterTheRendererAdds() {
        let markdown = "第一行  \n第二行\\\n第三行<br>第四行\n\n| a | b |\n|---|---|\n| 1<br>2 | 3 |"
        let text = AssistantMarkdownPlainText.string(from: markdown)
        #expect(!text.unicodeScalars.contains { ["\u{1E}", "\u{2028}", "\u{FFFC}"].contains($0) })
        #expect(text.contains("第一行\n第二行"))
        #expect(text.hasSuffix("1 2\t3"))
    }

    // MARK: Tables

    private func table(_ markdown: String) throws -> AssistantMarkdownTable {
        try #require(AssistantMarkdownPipeline.parseBlocks(from: markdown).compactMap {
            if case .table(let table) = $0 { table } else { nil }
        }.first)
    }

    @Test
    func csvQuotesOnlyWhatNeedsIt() throws {
        let table = try table("""
        | 型号 | 价格 | 备注 |
        |---|---:|---|
        | **A** | 1,999 | 屏幕 `6.1"` |
        | B | 2 | 一<br>二 |
        | C | 3 |
        """)
        #expect(table.csv == """
        型号,价格,备注
        A,"1,999","屏幕 6.1""\"
        B,2,"一
        二"
        C,3,
        """)
    }

    @Test
    func aBlankCornerIsAnEmptyValue() throws {
        #expect(try table("| | A | B |\n|---|---|---|\n| 价格 | 1 | 2 |").csv == ",A,B\n价格,1,2")
    }

    @Test
    func aStreamedTableCopiesWhatHasArrived() throws {
        func render(_ markdown: String) throws -> AssistantMarkdownTableRenderModel {
            try #require(AssistantMarkdownPipeline.renderSections(from: markdown).compactMap {
                if case .table(let table) = $0 { table } else { nil }
            }.first)
        }
        let head = "| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |"
        let model = AssistantStreamingTableModel(table: try render(head))
        #expect(model.copiedTable.csv == "a,b,c\n1,2,3")
        _ = model.update(with: try render(head + "\n| 4 | 5 | 6 |"))
        #expect(model.copiedTable.csv == "a,b,c\n1,2,3\n4,5,6")
    }

    @Test
    func aCellOffersItsTableRightAfterCopy() throws {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextView()
        let suggested: [UIMenuElement] = ["Copy", "Look Up"].map { UIAction(title: $0) { _ in } }
        let range = NSRange(location: 0, length: 0)
        #expect(coordinator.textView(
            textView, editMenuForTextIn: range, suggestedActions: suggested
        ) == nil)

        let source = AssistantMarkdownSettledTable(try table("| a | b |\n|---|---|\n| 1 | 2 |"))
        coordinator.tableCopySource = source
        #expect(coordinator.textView(
            textView, editMenuForTextIn: range, suggestedActions: suggested
        )?.children.map(\.title) == ["Copy", "Copy Table as CSV", "Look Up"])
    }

    // MARK: Selected formulas

    private func paragraph(_ markdown: String) -> NSAttributedString {
        AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(from: markdown)
        )
    }

    @Test
    func aSelectedFormulaIsCopiedAsItsLatex() throws {
        let text = paragraph(#"由 $E=mc^2$ 和 $\frac{a}{b}$ 得 **$x_1$**。"#)
        #expect(text.string.contains("\u{FFFC}"))
        let written = try #require(
            AssistantSwiftMathInlineAttachmentRenderer.writingFormulas(in: text)
        )
        #expect(written.string == #"由 $E=mc^2$ 和 $\frac{a}{b}$ 得 $x_1$。"#)
        written.enumerateAttributes(in: NSRange(location: 0, length: written.length)) { attributes, _, _ in
            #expect(attributes[.attachment] == nil)
            #expect(attributes[.assistantMathAlternativeText] == nil)
            #expect(attributes[.font] != nil)
        }
    }

    @Test
    func equalFormulasSideBySideAreEachCopied() throws {
        let one = try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
            latex: " x^2 ", baseFont: .systemFont(ofSize: 17), color: .label,
            paragraphStyle: NSParagraphStyle()
        ))
        let two = NSMutableAttributedString(attributedString: one)
        two.append(one)
        #expect(AssistantSwiftMathInlineAttachmentRenderer
            .writingFormulas(in: two)?.string == "$x^2$$x^2$")
    }

    @Test
    func aDisplayFormulaInAQuoteKeepsItsDelimiters() throws {
        let blocks = AssistantMarkdownPipeline.parseBlocks(from: "> 所以\n>\n> $$\n> a^2+b^2\n> $$")
        let lines = blocks.flatMap { block -> [AssistantMarkdownQuoteLine] in
            if case .quote(let lines) = block { lines } else { [] }
        }
        let formula = try #require(lines.map(\.content).first {
            $0.contains { if case .displayMath = $0 { true } else { false } }
        })
        #expect(AssistantSwiftMathInlineAttachmentRenderer.writingFormulas(
            in: AssistantMarkdownAttributedTextRenderer.renderTableFieldLine(formula)
        )?.string == "$$a^2+b^2$$")
    }

    @Test
    func textWithoutAFormulaIsLeftToUIKit() {
        #expect(AssistantSwiftMathInlineAttachmentRenderer
            .writingFormulas(in: paragraph("没有公式的 **一段**。")) == nil)
    }

    /// The breaks a stream sealed are out and the formulas are written, also
    /// when the selection starts or ends at one of them.
    @Test
    func aStreamedSelectionHasNeitherSealedBreaksNorAttachments() throws {
        let start = "由 $E=mc^2$ 可知，质量和能量可以互相换算，"
        let end = "再由 $x_1$ 继续往下推导，直到得出最后的结论为止。"
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextView()
        textView.isScrollEnabled = false
        textView.textContainerInset = .zero
        textView.attributedText = paragraph(start)
        textView.delegate = coordinator
        coordinator.observe(textView)
        coordinator.installInitialSource(paragraph(start))
        let width: CGFloat = 150
        coordinator.recordMeasurement(
            width: width,
            height: AssistantMarkdownTextViewUpdater.fittingHeight(for: textView, width: width)
        )
        AssistantMarkdownTextViewUpdater.apply(
            paragraph(start + end), to: textView, coordinator: coordinator
        )
        let display = textView.textStorage.string as NSString
        #expect(display.contains("\u{2028}"))

        textView.selectedRange = NSRange(location: 0, length: display.length)
        #expect(textView.writtenSelection?.string == start + end)
        let formula = display.range(of: "\u{FFFC}")
        textView.selectedRange = formula
        #expect(textView.writtenSelection?.string == "$E=mc^2$")
    }

    // MARK: Display formulas

    @Test
    func aDisplayFormulaOffersItsLatex() throws {
        let view = AssistantStableMathImageView()
        view.latex = "\n\\int_0^1 x\\,dx\n"
        #expect(view.isUserInteractionEnabled)
        #expect(view.gestureRecognizers?.count == 1)
        #expect(view.accessibilityCustomActions?.map(\.name) == ["Copy LaTeX"])

        // A streamed formula grows in the same view.
        view.latex = #"\int_0^1 x^2\,dx"#
        #expect(view.gestureRecognizers?.count == 1)
        let interaction = try #require(view.copyInteraction)
        #expect(interaction.latex == #"\int_0^1 x^2\,dx"#)
        let menu = interaction.editMenuInteraction(
            UIEditMenuInteraction(delegate: interaction),
            menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
            suggestedActions: []
        )
        #expect(menu?.children.map(\.title) == ["Copy LaTeX"])
    }
}

/// A formula in copied text is Unicode only where that says the same.
@Suite
struct AssistantMarkdownFormulaTextTests {
    @Test(arguments: [
        (#"E=mc^2"#, "E=mc²"),
        (#"\lambda"#, "λ"),
        (#"F = \frac{GMm}{r^2}"#, "F = GMm/r²"),
        (#"\frac{1}{2}mv^2"#, "½mv²"),
        (#"\frac12 mv^2"#, "½ mv²"),
        // What is around a fraction or a root, also through braces.
        (#"2{\frac{a}{b}}"#, "2(a/b)"),
        (#"x{\frac12}"#, "x(1/2)"),
        (#"{\frac{1}{3}}^2"#, "(1/3)²"),
        (#"{\sqrt{x}}y"#, "√(x)y"),
        (#"\frac{1}{2}\div\frac{3}{4}"#, "½÷(3/4)"),
        (#"\nabla\frac{1}{r}"#, "∇(1/r)"),
        (#"\frac{d}{dx}\frac{u}{v}"#, "(d/dx)(u/v)"),
        (#"x \cdot \frac{1}{x}"#, "x · 1/x"),
        (#"\frac{n}{2}!"#, "(n/2)!"),
        (#"\frac{a}{b}[x+1]"#, "(a/b)[x+1]"),
        (#"\frac{a}{b}|x|"#, "(a/b)|x|"),
        (#"\frac{a}{b}~c"#, "(a/b) c"),
        (#"\sqrt{x}!"#, "(√x)!"),
        (#"\sqrt{x}^2"#, "(√x)²"),
        (#"\sqrt{a+b}^2"#, "(√(a+b))²"),
        (#"\frac{\sqrt{2}}{2}"#, "√(2)/2"),
        (#"\sqrt{2}/2"#, "√(2)/2"),
        // A letter without a lowered form is a letter, not a script.
        (#"\frac{x-\mu}{n\sigma}"#, "(x-μ)/(nσ)"),
        (#"\sqrt{x\sigma}"#, "√(xσ)"),
        (#"\sin\lambda"#, "sin λ"),
        (#"\frac{\sin^2\theta}{2}"#, "(sin²θ)/2"),
        (#"\frac{\log_2N}{N}"#, "(log₂N)/N"),
        // Delimiters, names and upright text.
        (#"\biggl(x+y\biggr)"#, "(x+y)"),
        (#"P(A\bigm|B)"#, "P(A|B)"),
        (#"x>0\text{ and }y>0"#, "x>0 and y>0"),
        (#"y\text{ for all }x"#, "y for all x"),
        (#"\operatorname{sgn}x"#, "sgn x"),
        (#"a\operatorname{tr}B"#, "a tr B"),
        (#"\mathrm{CO_2}"#, "CO₂"),
        (#"\frac{\mathrm{d}y}{\mathrm{d}x}"#, "dy/dx"),
        (#"f'(x) = \frac{1}{10.5}"#, "f'(x) = 1/10.5"),
        (#"\frac{3}{2}"#, "3/2"),
        (#"\frac{a+b}{2c}"#, "(a+b)/(2c)"),
        (#"\frac{1}{3}x"#, "(1/3)x"),
        (#"a/\frac{b}{c}"#, "a/(b/c)"),
        (#"x \frac{1}{2}"#, "x (1/2)"),
        (#"x_1\frac{a}{b}"#, "x₁(a/b)"),
        (#"\log\frac{a}{b}"#, "log(a/b)"),
        (#"-\frac{1}{3}"#, "-1/3"),
        (#"N\log_2N"#, "N log₂N"),
        (#"r\sin\theta"#, "r sin θ"),
        (#"\arg\max f"#, "arg max f"),
        (#"\sin^2\theta"#, "sin²θ"),
        (#"\ln\sqrt{2}"#, "ln √2"),
        (#"\frac{\sin\theta}{\cos\theta}"#, "(sin θ)/(cos θ)"),
        (#"\frac{\partial L}{\partial \lambda} = 0"#, "∂L/∂λ = 0"),
        (#"\frac{dx}{dt}"#, "dx/dt"),
        (#"\frac{v}{dt}"#, "v/(dt)"),
        (#"\frac{\infty}{\infty}"#, "∞/∞"),
        (#"\left(\frac{x}{2\lambda}\right)^2"#, "(x/(2λ))²"),
        (#"\frac{1}{3}\pi r^3"#, "(1/3)πr³"),
        (#"\frac{1}{\sqrt{x}}"#, "1/√x"),
        (#"\frac{1}{\sigma\sqrt{2\pi}}"#, "1/(σ√(2π))"),
        (#"\frac{a}{\frac{b}{c}}"#, "a/(b/c)"),
        (#"\frac{\frac{a}{b}}{c}"#, "(a/b)/c"),
        (#"\sqrt{2}"#, "√2"),
        // Brackets that are there already are enough.
        (#"\frac{1}{(1-x)^k}"#, "1/(1-x)ᵏ"),
        (#"\frac{(a+b)^2}{(c)}"#, "(a+b)²/(c)"),
        (#"\frac{1}{(a)(b)}"#, "1/((a)(b))"),
        (#"\frac{(a)+(b)}{c}"#, "((a)+(b))/c"),
        (#"\sqrt{(a+b)}"#, "√(a+b)"),
        (#"\sqrt{(a+b)^2}"#, "√((a+b)²)"),
        (#"\sqrt{2\pi}\sigma"#, "√(2π)σ"),
        (#"\sqrt{2}\pi"#, "√(2)π"),
        (#"90^\circ"#, "90°"),
        (#"25^{\circ}\text{C}"#, "25°C"),
        (#"x_{n+1}^2"#, "xₙ₊₁²"),
        (#"\sum_{i=1}^{n} a_i"#, "∑ᵢ₌₁ⁿ aᵢ"),
        (#"A^T"#, "Aᵀ"),
        (#"x \in \mathbb{R}"#, "x ∈ ℝ"),
        (#"\vec{F}=m\vec a"#, "F\u{20D7}=ma\u{20D7}"),
        (#"P\left(A\right) \le 1"#, "P(A) ≤ 1"),
        (#"\{1, 2\}"#, "{1, 2}"),
        (#"\int x\,\mathrm{d}x"#, "∫x dx"),
        (#"5\,\text{m/s}"#, "5 m/s"),
        // Upright text is not one thing because it is one command.
        (#"\frac{\text{收入-成本}}{\text{收入}}"#, "(收入-成本)/收入"),
        (#"\frac{10}{\text{m/s}}"#, "10/(m/s)"),
        (#"\frac{a\text{+}b}{c}"#, "(a+b)/c"),
        (#"\sqrt{\mathrm{a·b}}"#, "√(a·b)"),
        (#"\mathbb{R^n}"#, "ℝⁿ"),
        (#"\mathbb{RP}^2"#, "ℝℙ²"),
        (#"\sqrt{x^2}"#, "√(x²)"),
        (#"\frac{\Delta x}{\Delta t}"#, "Δx/Δt"),
        (#"\frac{\partial^2 f}{\partial x^2}"#, "∂²f/∂x²"),
        // The space after a command's name, and a space meant as one.
        (#"n\times n"#, "n×n"),
        (#"n \times n"#, "n × n"),
        (#"2\pi r"#, "2πr"),
        (#"U \Sigma V"#, "U Σ V"),
        (#"\theta \in S"#, "θ ∈ S"),
        (#"x\cdot y'(t)\le 0"#, "x·y'(t)≤0"),
        (#"\langle x,y \rangle"#, "⟨ x,y ⟩"),
        (#"\langle x,y\rangle"#, "⟨x,y⟩"),
        (#"x \text{ and } y"#, "x and y"),
        (#"\sin -x"#, "sin -x"),
        (#"\lVert x \rVert_2"#, "‖ x ‖₂"),
        (#"5\mathrm{~kg}"#, "5 kg"),
        (#"9.8 \mathrm{~m} / \mathrm{s}^{2}"#, "9.8 m / s²"),
        // Upright text is set close.
        (#"\text{H}_2\text{SO}_4"#, "H₂SO₄"),
        (#"\mathrm{Na}\mathrm{O}\mathrm{H}"#, "NaOH"),
        (#"n\text{th}"#, "nth"),
        (#"5\text{kg}"#, "5 kg"),
        (#"\frac{1}{3}\text{kg}"#, "(1/3) kg"),
        (#"\mathrm{rank}A"#, "rank A"),
        // A script on nothing.
        (#"n\,{}^{235}U"#, "n ²³⁵U"),
        (#"{}^{14}\mathrm{C}"#, "¹⁴C"),
        (#"U \to ^{234}_{90}\mathrm{Th} + ^4_2\mathrm{He}"#, "U → ²³⁴₉₀Th + ⁴₂He"),
        // Scripts written as such.
        (#"\sqrt{x}²"#, "(√x)²"),
        ("v₀t+x²", "v₀t+x²"),
        // A function of a fraction, and nothing after it to belong to both.
        (#"\ln\frac{V_2}{V_1}+C"#, "ln(V₂/V₁)+C"),
        (#"\sin\frac{x}{2}\cos\frac{x}{2}"#, "sin(x/2) cos(x/2)"),
        (#"\epsilon<\varepsilon"#, "ϵ<ε"),
        (#"\phi+\varphi"#, "ϕ+φ"),
        (#"\\lambda + 1"#, "λ + 1")
    ])
    func exactFormulasAreUnicode(latex: String, expected: String) {
        #expect(AssistantMarkdownFormulaText.readable(latex, isDisplay: false) == expected)
    }

    @Test(arguments: [
        #"\begin{cases} x \\ y \end{cases}"#,
        #"\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#,
        #"\lim_{x \to 0} f(x)"#,
        #"v_A"#,
        #"e^{-\frac{x^2}{2}}"#,
        #"x^{y^2}"#,
        #"\sqrt[3]{x}"#,
        #"\binom{n}{k}"#,
        // Two and a third, or two times a third.
        #"2\frac{1}{3}"#,
        #"1 \frac12"#,
        #"\mathrm{2}\frac{1}{3}"#,
        // cos(at/b), or cos(a/b) times t.
        #"\cos\frac{2\pi}{T}t"#,
        #"\log_2\frac{a}{b}x"#,
        #"\sin\sqrt{x}y"#,
        // A name in a script runs into what is next to it.
        #"e^{\ln x}"#,
        #"x_{\text{in out}}"#,
        #"2{}^{1}\mathrm{H}"#,
        "x³\\sqrt{2}",
        #"\mathbf{v}"#,
        #"\vec{AB}"#,
        #"\left. x \right|_0"#,
        #"\underset{x}{y}"#,
        #"\unknown x"#,
        #"\lnot p"#,
        #"a \lneq b"#,
        #"\kern3pt"#,
        #"x^3\sqrt{2}"#,
        #"x^2^3"#,
        #"x=1\\P=2"#,
        #"\operatorname*{arg\,max}_x f"#,
        #"x^"#,
        #"{x"#,
        #"\"#
    ])
    func otherFormulasKeepTheirLatex(latex: String) {
        #expect(AssistantMarkdownFormulaText.readable(latex, isDisplay: false) == "$\(latex)$")
        #expect(AssistantMarkdownFormulaText.readable(latex, isDisplay: true) == "$$\(latex)$$")
    }

    @Test
    func deepBracesKeepTheirLatex() {
        let braces = String(repeating: "{", count: 20_000) + "x" + String(repeating: "}", count: 20_000)
        let fractions = String(repeating: #"\frac"#, count: 20_000) + "x"
        for deep in [braces, fractions] {
            #expect(AssistantMarkdownFormulaText.readable(deep, isDisplay: false) == "$\(deep)$")
        }
    }

    /// `f'` and `...` reach a formula as Markdown's typography.
    @Test(arguments: [
        (#"$f'(x)=\begin{cases}a\\b\end{cases}$"#, #"$f'(x)=\begin{cases}a\\b\end{cases}$"#),
        (#"$\mathbf{x}=1,2,...,n$"#, #"$\mathbf{x}=1,2,\ldots,n$"#),
        (#"$\mathbf{x}=1+...n$"#, #"$\mathbf{x}=1+\ldots n$"#),
        ("$f'(x)$", "f'(x)")
    ])
    func latexIsWhatTeXReads(markdown: String, expected: String) {
        #expect(AssistantMarkdownPlainText.string(from: markdown) == expected)
    }

    /// Read aloud and searched, too.
    @Test
    func threeHalvesAreNotThreeQuarters() {
        #expect(AssistantMarkdownMathRenderer.renderUnicode(from: #"\frac{3}{2}"#) == "3⁄2")
        #expect(AssistantMarkdownMathRenderer.renderUnicode(from: #"\frac{1}{2}"#) == "½")
    }
}
