import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownRealOutputRegressionTests {
    @Test
    func emphasizedNarrativeListsDoNotTurnIntoCardsOrLoseBullets() throws {
        let source = """
        - **掌握 C++ 基础语法与面向对象概念：**
        - **熟悉常用容器（Vector、map）和算法：**
        - **深入理解智能指针、RAII 原则：**
        - **学习模板编程与 STL 原理：**
        """

        let sections = AssistantMarkdownPipeline.renderSections(from: source)
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered list")
            return
        }
        #expect(items.count == 4)
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
        #expect(items.allSatisfy { item in
            if case .plainCard = item.presentation { return false }
            return true
        })
    }

    @Test
    func boldNarrativeWithALaterColonRemainsAnOrdinaryBullet() throws {
        let source = """
        - **实时日志输出（Console、In-App Logging）** 持续写入大量日志会占用 CPU 与磁盘 I/O，进而增加功耗。
        - **位置模拟（Simulated Location）** 不断切换或保持模拟 GPS 会驱动定位硬件持续工作。
        """
        let sections = AssistantMarkdownPipeline.renderSections(from: source)
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered list")
            return
        }
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
    }

    @Test
    func malformedMathRichBoldBulletDoesNotLeakProviderControls() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: #"- **方差解释比：** 第 j 个主成分为 \lambda_j \big/ \sum_{i=1}^{p}\lambda_i，通常选择 $k"#
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered list")
            return
        }
        let firstItem = try #require(items.first)
        guard case .bullet = firstItem.presentation else {
            Issue.record("Expected one Markdown bullet")
            return
        }

        let visibleValue = AssistantMarkdownAttributedTextRenderer.visibleString(
            firstItem.content
        )
        #expect(visibleValue.contains("λⱼ / ∑ᵢ₌₁ᵖλᵢ"))
        #expect(visibleValue.contains("通常选择 k"))
        #expect(!visibleValue.contains(#"\big"#))
        #expect(!visibleValue.contains("$"))
    }

    @Test
    func malformedPCACenteringFormulaDoesNotLeakTexOrChangeSurroundingProse() {
        let source = #"""
        1. **数据中心化**

           对于原始数据矩阵 X，先减去每列均值，使得每个特征的均值为 0。

           \bar{x}_j = \frac{1}{n}\sum_{i=1}^{n} X_{ij}, \quad X_{ij}=X_{ij}-\bar{x}_j

           记中心化后的矩阵为 X。
        """#
        let attributed = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(from: source)
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.visibleString(
            attributed
        )

        #expect(rendered.contains("对于原始数据矩阵 X，先减去每列均值，使得每个特征的均值为 0。"))
        #expect(rendered.contains("记中心化后的矩阵为 X。"))
        #expect(rendered.contains("1⁄n"))
        #expect(rendered.contains("∑"))
        #expect(!rendered.contains(#"\bar"#))
        #expect(!rendered.contains(#"\frac"#))
        #expect(!rendered.contains(#"\sum"#))
    }

    @Test
    func legacyFallbackDoesNotExposeBackticksNestedInsideStrongText() {
        let source = "- **对稀疏集合的 `dense` 进行顺序遍历**，避免分支跳转。\n\n占位符 ____"
        let result = AssistantMarkdownParseRouter.parse(source)
        let rendered = AssistantMarkdownAttributedTextRenderer.render(result.blocks)

        #expect(result.engine == .legacy)
        #expect(rendered.string.contains("dense"))
        #expect(!rendered.string.contains("`"))
    }

    @Test
    func twoColumnTablesKeepHeadersAndEmptyCellsInTheRenderModel() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: "| 项目 | 说明 |\n| --- | --- |\n| CPU | 采样 |\n| GPU | |"
        )
        guard case .table(let table) = try #require(sections.first) else {
            Issue.record("Expected a table section")
            return
        }

        #expect(table.headers.count == 2)
        #expect(table.rows.count == 2)
        #expect(table.rows.allSatisfy { $0.fields.count == 1 })
        #expect(table.rows[0].fields[0].label == "说明")
        #expect(table.rows[1].fields[0].value.string.isEmpty)
    }

    @Test
    func danglingInlineCodeMarkersDoNotLeakIntoFinalOutput() {
        let source = """
        - **模板库（STL）** 即基于模板构建，提供容器（
        `vector

        - **底层内存控制** 保留 C 语言的指针、手动内存分配（new/
        `delete
        """

        let rendered = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(from: source)
        )

        #expect(!rendered.string.contains("`"))
        #expect(rendered.string.contains("vector"))
        #expect(rendered.string.contains("delete"))
    }

    @Test
    func shallowIndentedCommonMarkBulletsKeepTheirRealNesting() {
        let source = """
        3. **标准库（STL）** C++ 标准库提供了丰富且高效的组件：
          - **容器**（vector、map、set）
          - **算法**（sort、find、transform）
        """

        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)
        let unorderedItems = blocks.compactMap { block -> [AssistantMarkdownUnorderedItem]? in
            guard case .unorderedList(let items) = block else { return nil }
            return items
        }.flatMap { $0 }

        #expect(unorderedItems.count == 2)
        #expect(unorderedItems.allSatisfy { $0.indentationLevel == 1 })
    }

    @Test
    func deepSeekMilestoneTableWithDoubleOuterPipesIsRecoveredAsATable() {
        let source = """
        以下为里程碑版本：

        | 标准 | 发布年份 | 核心变化与新增特性
        ||------|---------|-------------------||
        C++98 | 1998 | 首个正式标准，确立模板、STL 与异常 |
        | C++11 | 2011 | 自动类型推导、Lambda、移动语义、智能指针 |
        | C++14 | 2014 | 泛型 Lambda、变量模板、二进制字面量 |
        """

        let blocks = AssistantMarkdownPipeline.parseBlocks(from: source)

        #expect(blocks.contains { block in
            guard case .table(let table) = block else { return false }
            return table.headers.count == 3
                && table.rows.count == 3
                && AssistantMarkdownInlineParser.renderText(table.rows[0].cells[0]) == "C++98"
        })

        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)
        #expect(!rendered.string.contains("||------"))
    }

    @Test
    func deepSeekStyleHeadingsDoNotLeakHashMarkersInFinalBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            """
            Codex 是什么

            OpenAI Codex 是 OpenAI 开发的一套人工智能系统。

            # 核心能力

            - 自然语言到代码的转换
            - 多语言支持

            #####应用场景

            AI 结对编程可以实时给出代码建议。
            """
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(!rendered.string.contains("#"))
        #expect(rendered.string.contains("核心能力"))
        #expect(rendered.string.contains("应用场景"))
    }

    @Test
    func streamingTailFallbackDoesNotLeakMarkdownControls() {
        let visibleText = AssistantMarkdownPlainTextRenderer.render(
            from: """
            ###主要特点
            - **简洁易读**：使用缩进定义代码块。
            一个极简示例```python
            print(\"Hello\")
            ```
            """
        )

        #expect(!visibleText.contains("###"))
        #expect(!visibleText.contains("**"))
        #expect(!visibleText.contains("```"))
        #expect(visibleText.contains("主要特点"))
        #expect(visibleText.contains("简洁易读"))
        #expect(visibleText.contains("print(\"Hello\")"))
    }

    @Test
    func headingAttachedToChineseSentenceDoesNotLeakHashMarkers() {
        let blocks = AssistantMarkdownParser.parse(
            "这段代码展示了 Python 的直观性。#### 为什么 Python 如此流行？"
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(!rendered.string.contains("####"))
        #expect(rendered.string.contains("为什么 Python 如此流行？"))
    }

    @Test
    func dividerJoinedToHeadingDoesNotLeakControlMarkers() {
        let blocks = AssistantMarkdownParser.parse(
            "---### C++ 与 C 语言的关系"
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(blocks == [
            .divider,
            .heading(level: 3, text: "C++ 与 C 语言的关系")
        ])
        #expect(!rendered.string.contains("---"))
        #expect(!rendered.string.contains("###"))
        #expect(rendered.string.contains("C++ 与 C 语言的关系"))
    }

    @Test
    func headingJoinedToOrderedListRendersSeparateBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            "### 学习路径简示1.掌握基本语法\n2.理解面向对象"
        )

        #expect(blocks == [
            .heading(level: 3, text: "学习路径简示"),
            .orderedList([
                AssistantMarkdownOrderedItem(number: 1, content: [.text("掌握基本语法")]),
                AssistantMarkdownOrderedItem(number: 2, content: [.text("理解面向对象")])
            ])
        ])
    }

    @Test
    func controlsAttachedToPriorTextDoNotLeakIntoRenderedOutput() {
        let blocks = AssistantMarkdownParser.parse(
            "主要特性####1. 面向对象编程\n优缺点**优点：**"
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(!rendered.string.contains("####"))
        #expect(!rendered.string.contains("**"))
        #expect(rendered.string.contains("面向对象编程"))
        #expect(rendered.string.contains("优点："))
    }

    @Test
    func isolatedBulletsFromModelOutputPreserveTheirListSyntax() {
        let blocks = AssistantMarkdownParser.parse(
            """
            GPT 能做什么？

            - 聊天与问答

            它可以解释概念、讨论观点。

            - 学习与工作辅助

            它可以总结文章、整理笔记。
            """
        )

        #expect(blocks == [
            .paragraph([.text("GPT 能做什么？")]),
            .unorderedList([[.text("聊天与问答")]]),
            .paragraph([.text("它可以解释概念、讨论观点。")]),
            .unorderedList([[.text("学习与工作辅助")]]),
            .paragraph([.text("它可以总结文章、整理笔记。")])
        ])
    }

    @Test
    func plantCareHtmlBreakOutputDoesNotLeakBreakTags() {
        let blocks = AssistantMarkdownParser.parse(
            """
            整株枯萎、落叶

            主要原因分析
            ① 浇水太少，长期干旱。 <br>② 温度太低，冻伤。

            解决办法
            ① 用“浸盆法”让盆土慢慢吸饱水。<br />② 剪掉冻伤的枝叶。
            """
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(!rendered.string.localizedCaseInsensitiveContains("<br>"))
        #expect(rendered.string.contains("① 浇水太少"))
        #expect(rendered.string.contains("② 温度太低"))
        #expect(rendered.string.contains("② 剪掉冻伤的枝叶"))
    }

    /// Real answer, 2026-10-15: a cell written `（实）<br>（复）`.
    /// The ledger's source turned the tag into a newline, which cut the row
    /// in two; the rows after it became a second table headed by the next
    /// row, whose cell then labelled every card. The tag stays inside a
    /// table row and breaks the line inside its cell.
    @Test
    func aBreakTagInsideATableCellStaysInItsRow() {
        let source = """
        | 性质 | 说明 |
        |------|------|
        | **对称性** | \\(G_{ij}=G_{ji}\\)（实）<br>\\(G_{ij}=\\overline{G_{ji}}\\)（复）。 |
        | **半正定** | 对任意实向量 \\(\\mathbf{x}\\)，有 \\(\\mathbf{x}^\\top G \\mathbf{x}\\ge 0\\)。 |
        | **不变性** | 在正交变换下不变。 |

        说明。 <br> 下一行。
        """
        let preserved = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(source)
        let lines = preserved.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.filter { $0.hasPrefix("|") }.count == 5)
        #expect(lines.contains { $0.contains("（实）<br>") })
        // Prose still breaks its line.
        #expect(!preserved.contains("说明。 <br>"))

        let blocks = AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
            from: preserved,
            parseEngine: .gfm
        )
        let tables = blocks.compactMap { block -> AssistantMarkdownTable? in
            if case .table(let table) = block { return table }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables.first?.rows.count == 3)
        let visible = AssistantMarkdownPipeline.visibleText(from: source)
        #expect(!visible.localizedCaseInsensitiveContains("<br>"))
    }

    /// A matrix already inside `$…$` is not an undelimited one,
    /// so its line stays a list item; a bare matrix line is still repaired.
    @Test
    func aMatrixInsideInlineMathKeepsItsLine() {
        let item = #"- **反例：** 设 $A = \begin{pmatrix} 1 & 0 \end{pmatrix}$，则 $AB = (1)$。"#
        let bare = #"X = \begin{bmatrix} x_1 & x_2 \end{bmatrix} \in \mathbb{R}^{1 \times 2}"#
        let repaired = AssistantMarkdownTransportNormalizer
            .repairMalformedDisplayMathBoundaries(item + "\n\n" + bare)
        let lines = repaired.components(separatedBy: "\n")
        #expect(lines[0] == item)
        #expect(lines[2] == #"\["# + bare + #"\]"#)

        let final = AssistantStreamingMarkdownRenderSession(content: item, isFinal: true)
        #expect(final.renderBlocks.count == 1)
        #expect(final.renderBlocks.first?.stableUnorderedList?.items.count == 1)
    }

    @Test
    func mixedMarkdownStreamingOutputHidesTransientControlMarkers() {
        let visibleText = AssistantMarkdownPipeline.visibleText(
            from: """
            ### 核心能力
            - **自然语言到代码的转换**
            - 多语言支持
            说明。 <br> 下一行。
            """
        )

        #expect(!visibleText.contains("###"))
        #expect(!visibleText.contains("- **"))
        #expect(!visibleText.contains("**"))
        #expect(!visibleText.localizedCaseInsensitiveContains("<br>"))
        #expect(visibleText.contains("核心能力"))
        #expect(visibleText.contains("自然语言到代码的转换"))
    }

    @Test
    func inlineDashHeavyOutputDoesNotBecomeAList() {
        let blocks = AssistantMarkdownParser.parse(
            "API-key、--flag、-v、2 - 1、Load-Store Architecture 都应该保持为普通文本。"
        )

        #expect(blocks == [
            .paragraph([.text("API-key、--flag、-v、2 - 1、Load-Store Architecture 都应该保持为普通文本。")])
        ])
    }
}
