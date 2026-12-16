import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownASTParserTests {
    @Test
    func parsesMarkdownTableAsStructuredASTNode() {
        let document = AssistantMarkdownASTParser.parse(
            """
            | 组成部分 | 说明 | 举例 |
            | --- | --- | --- |
            | 指令（Instructions） | CPU 能执行的基本操作。 | ADD、LOAD、JUMP |
            | 寄存器（Registers） | 保存临时数据。 | R0-R15、PC、SP |
            """
        )

        #expect(document.blocks == [
            .table(AssistantMarkdownTable(
                headers: [
                    [.text("组成部分")],
                    [.text("说明")],
                    [.text("举例")]
                ],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("指令（Instructions）")],
                        [.text("CPU 能执行的基本操作。")],
                        [.text("ADD、LOAD、JUMP")]
                    ]),
                    AssistantMarkdownTableRow(cells: [
                        [.text("寄存器（Registers）")],
                        [.text("保存临时数据。")],
                        [.text("R0-R15、PC、SP")]
                    ])
                ]
            ))
        ])
    }

    @Test
    func legacyParserPreservesMarkdownTablesAsStructuredBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            """
            | 组成部分 | 说明 | 举例 |
            | --- | --- | --- |
            | 指令（Instructions） | CPU 能执行的基本操作。 | ADD、LOAD、JUMP |
            """
        )

        #expect(blocks == [
            .table(AssistantMarkdownTable(
                headers: [
                    [.text("组成部分")],
                    [.text("说明")],
                    [.text("举例")]
                ],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("指令（Instructions）")],
                        [.text("CPU 能执行的基本操作。")],
                        [.text("ADD、LOAD、JUMP")]
                    ])
                ]
            ))
        ])
    }

    @Test
    func parsesTildeCodeFenceLanguage() {
        let blocks = AssistantMarkdownParser.parse(
            """
            ~~~swift
            let value = 1
            ~~~
            """
        )

        #expect(blocks == [
            .code(language: "swift", content: "let value = 1")
        ])
    }

    @Test
    func parsesStandardTableWithoutOuterPipeDelimiters() {
        let blocks = AssistantMarkdownParser.parse(
            """
            Name | Value
            --- | ---
            One | 1
            Two | 2
            """
        )

        #expect(blocks == [
            .table(AssistantMarkdownTable(
                headers: [[.text("Name")], [.text("Value")]],
                rows: [
                    AssistantMarkdownTableRow(cells: [[.text("One")], [.text("1")]]),
                    AssistantMarkdownTableRow(cells: [[.text("Two")], [.text("2")]])
                ]
            ))
        ])
    }

    @Test
    func infersDividerForConsecutiveOuterPipeTableRows() {
        let blocks = AssistantMarkdownParser.parse(
            """
            | Python | C/C++ | Java |
            | 动态、强类型 | 静态、强类型 | 静态、强类型 |
            """
        )

        #expect(blocks == [
            .table(AssistantMarkdownTable(
                headers: [[.text("Python")], [.text("C/C++")], [.text("Java")]],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("动态、强类型")],
                        [.text("静态、强类型")],
                        [.text("静态、强类型")]
                    ])
                ]
            ))
        ])
    }

    @Test
    func recoversAStandaloneOuterPipeHeaderWithoutLeakingRawMarkdown() {
        let blocks = AssistantMarkdownParser.parse(
            """
            发展简史与标准化

            | 标准 | 年份 | 标志性特性 |

            现代 C++ 的趋势是使语言更安全。
            """
        )

        #expect(blocks == [
            .paragraph([.text("发展简史与标准化")]),
            .table(AssistantMarkdownTable(
                headers: [
                    [.text("标准")],
                    [.text("年份")],
                    [.text("标志性特性")]
                ],
                rows: []
            )),
            .paragraph([.text("现代 C++ 的趋势是使语言更安全。")])
        ])
    }

    @Test
    func repairsSurplusDataCellsInAnOtherwiseValidMarkdownTable() {
        let blocks = AssistantMarkdownParser.parse(
            """
            | 领域 | 典型工具/库 | 说明 |
            | --- | --- | --- |
            | Web 开发 | Django、Flask、FastAPI | 快速构建后端服务 | 与 API |
            """
        )

        #expect(blocks == [
            .table(AssistantMarkdownTable(
                headers: [
                    [.text("领域")],
                    [.text("典型工具/库")],
                    [.text("说明")]
                ],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("Web 开发")],
                        [.text("Django、Flask、FastAPI")],
                        [.text("快速构建后端服务 | 与 API")]
                    ])
                ]
            ))
        ])
    }

    @Test
    func preservesLineBreaksInsideCodeFences() {
        let blocks = AssistantMarkdownParser.parse(
            """
            ```python
            # 输出问候
            name = "Alice"
            print(f"Hello, {name}")
            ```
            """
        )

        #expect(blocks == [
            .code(
                language: "python",
                content: "# 输出问候\nname = \"Alice\"\nprint(f\"Hello, {name}\")"
            )
        ])
    }

    @Test
    func restoresHTMLBreaksAsNewlinesInsideCodeFences() {
        let blocks = AssistantMarkdownParser.parse(
            """
            ```python
            # 输出问候<br>name = "Alice"<br />print(f"Hello, {name}")
            ```
            """
        )

        #expect(blocks == [
            .code(
                language: "python",
                content: "# 输出问候\nname = \"Alice\"\nprint(f\"Hello, {name}\")"
            )
        ])
    }

    @Test
    func keepsPipeDelimitedProseAsParagraphWithoutTableDivider() {
        let blocks = AssistantMarkdownParser.parse("命令可以写成 input | transform | output。")

        #expect(blocks == [
            .paragraph([.text("命令可以写成 input | transform | output。")])
        ])
    }

    @Test
    func keepsStandaloneSemanticTitleStableDuringCompletionLayout() {
        let blocks = AssistantMarkdownCompletionBlockNormalizer.normalize([
            .paragraph([.text("核心特点")]),
            .paragraph([.text("Python 使用缩进定义代码块，语法简洁易读。")])
        ])

        #expect(blocks == [
            .paragraph([.text("核心特点")]),
            .paragraph([.text("Python 使用缩进定义代码块，语法简洁易读。")])
        ])
    }

    @Test
    func keepsOrdinaryStandaloneShortTextAsParagraphDuringCompletionLayout() {
        let blocks = AssistantMarkdownCompletionBlockNormalizer.normalize([
            .paragraph([.text("好的")]),
            .paragraph([.text("接下来继续说明具体方案。")])
        ])

        #expect(blocks == [
            .paragraph([.text("好的")]),
            .paragraph([.text("接下来继续说明具体方案。")])
        ])
    }

    @Test
    func separatesCompressedStrongListItemsBeforeParsing() {
        let blocks = AssistantMarkdownParser.parse(
            "主要特点- **简洁易读**：语法清晰。 - **解释型**：无需预先编译。"
        )

        #expect(blocks == [
            .paragraph([.text("主要特点")]),
            .unorderedList([
                [.strong("简洁易读"), .text("：语法清晰。")],
                [.strong("解释型"), .text("：无需预先编译。")]
            ])
        ])
    }

    @Test
    func separatesInlineCodeFenceFromTitleBeforeParsing() {
        let blocks = AssistantMarkdownParser.parse(
            """
            一个极简示例```python
            print(\"Hello\")
            ```
            """
        )

        #expect(blocks == [
            .paragraph([.text("一个极简示例")]),
            .code(language: "python", content: "print(\"Hello\")")
        ])
    }

    @Test
    func parsesNestedQuotesWithoutLeakingMarkers() {
        let blocks = AssistantMarkdownParser.parse(
            """
            > Top-level quote
            >> Nested quote
            """
        )

        #expect(blocks == [
            .quote([
                [.text("Top-level quote")],
                AssistantMarkdownQuoteLine(
                    content: [.text("Nested quote")],
                    indentationLevel: 1
                )
            ])
        ])
    }

    @Test
    func normalizesCodeFenceLanguageAliases() {
        let blocks = AssistantMarkdownParser.parse(
            """
            ```py linenos
            print(\"hello\")
            ```
            """
        )

        #expect(blocks == [
            .code(language: "python", content: "print(\"hello\")")
        ])
    }

    @Test
    func preservesConsecutiveColonBulletsAsSyntaxList() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 指令（Instructions）：CPU 能执行的基本操作。
            - 数据类型（Data Types）：指令能操作的数据格式和大小。
            - 寄存器（Registers）：CPU 内部的小型存储单元。
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("指令（Instructions）：CPU 能执行的基本操作。")],
                [.text("数据类型（Data Types）：指令能操作的数据格式和大小。")],
                [.text("寄存器（Registers）：CPU 内部的小型存储单元。")]
            ])
        ])
    }

    @Test
    func preservesGrowingBulletsAsAListDuringStreaming() {
        let one = AssistantMarkdownPipeline.parseBlocks(from: "- 第一项")
        let two = AssistantMarkdownPipeline.parseBlocks(from: "- 第一项\n- 第二项")
        let three = AssistantMarkdownPipeline.parseBlocks(from: "- 第一项\n- 第二项\n- 第三项")

        #expect(one == [
            .unorderedList([[.text("第一项")]])
        ])
        #expect(two == [
            .unorderedList([[.text("第一项")], [.text("第二项")]])
        ])
        #expect(three == [
            .unorderedList([[.text("第一项")], [.text("第二项")], [.text("第三项")]])
        ])
    }

    @Test
    func keepsColonBulletsAsListsInStreamingMode() {
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: "- 元编程：生成代码。\n- RAII：管理资源。\n- 模板：泛型计算。"
        )

        #expect(blocks == [
            .unorderedList([
                [.text("元编程：生成代码。")],
                [.text("RAII：管理资源。")],
                [.text("模板：泛型计算。")]
            ])
        ])
    }

    @Test
    func preservesInlineFieldParagraphAsText() {
        let blocks = AssistantMarkdownParser.parse(
            "组成部分：指令（Instructions） 说明：CPU 能执行的基本操作。 举例：ADD、LOAD、JUMP"
        )

        #expect(blocks == [
            .paragraph([.text("组成部分：指令（Instructions） 说明：CPU 能执行的基本操作。 举例：ADD、LOAD、JUMP")])
        ])
    }

    @Test
    func parsesEmphasisAndStrikethroughWithoutLeavingMarkers() {
        let blocks = AssistantMarkdownParser.parse("普通 *强调*、_斜体_、~~删除~~ 和 **加粗**。")

        #expect(blocks == [
            .paragraph([
                .text("普通 "),
                .emphasis("强调"),
                .text("、"),
                .emphasis("斜体"),
                .text("、"),
                .strikethrough("删除"),
                .text(" 和 "),
                .strong("加粗"),
                .text("。")
            ])
        ])
    }

    @Test
    func preservesNestedListIndentationAndTaskStates() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - Parent
              - [ ] Child todo
              - [x] Child done
            1. First
              1. Nested first
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("Parent")],
                AssistantMarkdownUnorderedItem(
                    content: [.text("Child todo")],
                    indentationLevel: 1,
                    taskState: .unchecked
                ),
                AssistantMarkdownUnorderedItem(
                    content: [.text("Child done")],
                    indentationLevel: 1,
                    taskState: .checked
                )
            ]),
            .orderedList([
                AssistantMarkdownOrderedItem(number: 1, content: [.text("First")]),
                AssistantMarkdownOrderedItem(number: 1, content: [.text("Nested first")], indentationLevel: 1)
            ])
        ])
    }

    @Test
    func keepsOrdinaryColonParagraphsAsText() {
        let blocks = AssistantMarkdownParser.parse(
            "结论：ISA 是 CPU 能理解并执行的一套规则。"
        )

        #expect(blocks == [
            .paragraph([.text("结论：ISA 是 CPU 能理解并执行的一套规则。")])
        ])
    }

    @Test
    func keepsImplicitLeadTitlesAsOrdinaryTextWithoutGuessingStructure() {
        let blocks = AssistantMarkdownParser.parse(
            "数据科学与机器学习 拥有 NumPy、Pandas 等库。"
        )

        #expect(blocks == [
            .paragraph([.text("数据科学与机器学习 拥有 NumPy、Pandas 等库。")])
        ])
    }

    @Test
    func normalizesCompactUnorderedListMarkersBeforeParsing() {
        let blocks = AssistantMarkdownParser.parse(
            """
            主要特点

            -自然语言转代码。 - 多语言与多范式。
            """
        )

        #expect(blocks == [
            .paragraph([.text("主要特点")]),
            .unorderedList([
                [.text("自然语言转代码。")],
                [.text("多语言与多范式。")]
            ])
        ])
    }

    @Test
    func normalizesInlineHeadingMarkersBeforeParsing() {
        let blocks = AssistantMarkdownParser.parse(
            "前一段。 # 核心能力\n前一段。 #核心能力\n前一段。 \\# 转义标题\n前一段。 ###应用与影响 Codex 最知名的落地产品是 GitHub Copilot。"
        )

        let expected: [AssistantMarkdownBlock] = [
            .paragraph([.text("前一段。")]),
            .heading(level: 1, text: "核心能力"),
            .paragraph([.text("前一段。")]),
            .heading(level: 1, text: "核心能力"),
            .paragraph([.text("前一段。")]),
            .heading(level: 1, text: "转义标题"),
            .paragraph([.text("前一段。")]),
            .heading(level: 3, text: "应用与影响 Codex 最知名的落地产品是 GitHub Copilot。")
        ]

        #expect(blocks.count == expected.count)
        for index in expected.indices {
            #expect(blocks[index] == expected[index])
        }
    }

    @Test
    func normalizesDeepSeekCompactHeadingMarkersBeforeParsing() {
        let blocks = AssistantMarkdownParser.parse(
            """
            #####应用场景

            内容。
            """
        )

        #expect(blocks == [
            .heading(level: 3, text: "应用场景"),
            .paragraph([.text("内容。")])
        ])
    }

    @Test
    func keepsDashInsideSentencesAsPlainText() {
        let blocks = AssistantMarkdownParser.parse(
            "API-key 保留，2 - 1 = 1，--flag 和 -v 也保留。"
        )

        #expect(blocks == [
            .paragraph([.text("API-key 保留，2 - 1 = 1，--flag 和 -v 也保留。")])
        ])
    }

    @Test
    func treatsSingleLooseBulletAsParagraphInsteadOfAVisualList() {
        let blocks = AssistantMarkdownParser.parse(
            """
            GPT 可以做很多事。

            - 总结文章

            继续说明。
            """
        )

        #expect(blocks == [
            .paragraph([.text("GPT 可以做很多事。")]),
            .paragraph([.text("总结文章")]),
            .paragraph([.text("继续说明。")])
        ])
    }
}
