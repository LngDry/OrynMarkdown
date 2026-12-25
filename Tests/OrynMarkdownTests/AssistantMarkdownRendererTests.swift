import SwiftUI
import Testing
import UIKit
import CoreText
@_spi(OrynHost) @testable import OrynMarkdown

extension AssistantMarkdownUnorderedItem: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: AssistantMarkdownInline...) {
        self.init(content: elements)
    }
}

extension AssistantMarkdownQuoteLine: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: AssistantMarkdownInline...) {
        self.init(content: elements)
    }
}

struct AssistantMarkdownRendererTests {
    @Test
    func parsesHeadingsParagraphsListsAndCodeBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            """
            # Title

            This is **important** text.
            - first item
            - `second` item

            ```swift
            let value = 1
            ```
            """
        )

        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph([.text("This is "), .strong("important"), .text(" text.")]),
            .unorderedList([
                [.text("first item")],
                [.inlineCode("second"), .text(" item")]
            ]),
            .code(language: "swift", content: "let value = 1")
        ])
    }

    @Test
    func parsesDeepSeekStyleLowerLevelHeadingsWithoutShowingHashMarkers() {
        let blocks = AssistantMarkdownParser.parse(
            "##### 2.4 现代 C++ 的演进 从 C++11 开始"
        )

        #expect(blocks == [
            .heading(level: 3, text: "2.4 现代 C++ 的演进 从 C++11 开始")
        ])
    }

    @Test
    func parsesCompactCJKHeadingsWithoutShowingHashMarkers() {
        let blocks = AssistantMarkdownParser.parse("###训练阶段")

        #expect(blocks == [
            .heading(level: 3, text: "训练阶段")
        ])
    }

    @Test
    func keepsSingleHashTagsAsPlainText() {
        let blocks = AssistantMarkdownParser.parse("#DeepSeek 输出标签")

        #expect(blocks == [
            .paragraph([.text("#DeepSeek 输出标签")])
        ])
    }

    @Test
    func normalizesHTMLBreakTagsInsideParagraphs() {
        let blocks = AssistantMarkdownParser.parse("① 空气太干燥。 <br>② 施肥过浓。<br />③ 浇水太少。")

        #expect(blocks == [
            .paragraph([.text("① 空气太干燥。 \n② 施肥过浓。\n③ 浇水太少。")])
        ])
    }

    @Test
    func keepsUnmarkedLinesAfterListMarkersInsideThePreviousListItem() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 程序码大小可能略增，但现代系统中通常
            不是大问题
            - 需要关注内存管理：尽管有智能指针，
            但底层概念必须理解。
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("程序码大小可能略增，但现代系统中通常\n不是大问题")],
                [.text("需要关注内存管理：尽管有智能指针，\n但底层概念必须理解。")]
            ])
        ])
    }

    @Test
    func preservesLooseColonSectionBulletsAsAList() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 训练阶段（学习过程）:
            - 我们给它一本“书”，让它反复读。
            - 比如：“天空是____的。”
            - 生成阶段（你提问的时候）:
            - 当你给它一个提示，它会做概率计算。
            - 给定“写一首诗”，第一个字最可能是“秋”。
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("训练阶段（学习过程）:")],
                [.text("我们给它一本“书”，让它反复读。")],
                [.text("比如：“天空是____的。”")],
                [.text("生成阶段（你提问的时候）:")],
                [.text("当你给它一个提示，它会做概率计算。")],
                [.text("给定“写一首诗”，第一个字最可能是“秋”。")]
            ])
        ])
    }

    @Test
    func preservesStrongShortListItemsAsListItems() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - **聊天与问答**
            - 日常闲聊、讨论观点
            - 解释概念、科普知识
            - **学习与工作辅助**
            - 总结文章、整理笔记
            - 辅助写作：作文、报告、邮件
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.strong("聊天与问答")],
                [.text("日常闲聊、讨论观点")],
                [.text("解释概念、科普知识")],
                [.strong("学习与工作辅助")],
                [.text("总结文章、整理笔记")],
                [.text("辅助写作：作文、报告、邮件")]
            ])
        ])
    }

    @Test
    func preservesRepeatedPlainShortListItemsAsListItems() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 聊天与问答
            - 日常闲聊、讨论观点
            - 解释概念、科普知识
            - 学习与工作辅助
            - 总结文章、整理笔记
            - 辅助写作：作文、报告、邮件
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("聊天与问答")],
                [.text("日常闲聊、讨论观点")],
                [.text("解释概念、科普知识")],
                [.text("学习与工作辅助")],
                [.text("总结文章、整理笔记")],
                [.text("辅助写作：作文、报告、邮件")]
            ])
        ])
    }

    @Test
    func keepsPlainShortListsAsListsWhenTheyDoNotFormSections() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 聊天
            - 问答
            - 翻译
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("聊天")],
                [.text("问答")],
                [.text("翻译")]
            ])
        ])
    }

    @Test
    func keepsIndependentColonListItemsSeparate() {
        let blocks = AssistantMarkdownParser.parse(
            """
            - 优点:
            - 缺点:
            """
        )

        #expect(blocks == [
            .unorderedList([
                [.text("优点:")],
                [.text("缺点:")]
            ])
        ])
    }

    @Test
    func labeledListItemsKeepOneStableBulletPresentation() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **继承：** 支持单继承和多继承。
            - **多态：**
              - **编译时多态：** 通过函数重载和模板实现。
              - **运行时多态：** 通过虚函数实现。
            - 普通提醒
            - [ ] 状态：未完成
            """,
            usesCompletionLayout: false,
            presentationMode: .streamingGFM
        )

        guard case .unorderedList(let items) = sections.first else {
            Issue.record("Expected one semantic unordered-list section")
            return
        }
        #expect(items.count == 6)

        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
        #expect(items[5].taskState == .unchecked)
    }

    @Test
    func explicitFieldCardNeverPromotesOrdinarySiblings() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **第一项：** 卡片内容。
            - 同层普通内容。
                - 嵌套普通内容。
            - [ ] 同层任务内容。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )

        guard case .unorderedList(let items) = sections.first else {
            Issue.record("Expected one semantic unordered-list section")
            return
        }

        #expect(items.count == 4)
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
    }

    @Test
    func fieldCardGrammarDoesNotLeakAcrossSeparatedLists() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            **Xcode remote debugging:**

            - Real-time logs keep radios active.

            **Background daemon:**

            - **If it runs:** `/Library/LaunchDaemons` keeps the task alive.

            **Console:**

            - Reading logs repeatedly consumes I/O.
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )

        let listRows = sections.flatMap { section -> [AssistantUnorderedListRenderItem] in
            guard case .unorderedList(let rows) = section else { return [] }
            return rows
        }
        #expect(listRows.count == 3)
        guard case .bullet = listRows[0].presentation else {
            Issue.record("Ordinary first list should remain a bullet")
            return
        }
        guard case .bullet = listRows[1].presentation else {
            Issue.record("Explicit labels must remain in their Markdown list")
            return
        }
        guard case .bullet = listRows[2].presentation else {
            Issue.record("Card grammar must not leak into a later list")
            return
        }
    }

    @Test
    func labelOnlyRowRemainsABulletBesideAnExplicitFieldCard() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            **多范式支持：**

            - **过程式（C 风格）：**

            **函数式能力：**

            - **函数式编程：** 支持 lambda 和不可变对象。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )

        let listRows = sections.flatMap { section -> [AssistantUnorderedListRenderItem] in
            guard case .unorderedList(let rows) = section else { return [] }
            return rows
        }
        #expect(listRows.count == 2)
        guard case .bullet = listRows[0].presentation else {
            Issue.record("A label-only row should keep its Markdown bullet")
            return
        }
        guard case .bullet = listRows[1].presentation else {
            Issue.record("Expected the explanatory sibling to remain a bullet")
            return
        }
    }

    @Test
    func emphasizedNarrativeRowsRequireAnExplicitLabelColonForCards() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **直接支持指针运算和内存操作**，允许精确控制内存布局。
            - **RAII（资源获取即初始化）惯用法：** 将资源生命周期绑定到对象。
            - **智能指针**（`unique_ptr`、`shared_ptr`）自动管理动态内存。
            """,
            usesCompletionLayout: false,
            presentationMode: .streamingGFM
        )

        guard case .unorderedList(let items) = sections.first else {
            Issue.record("Expected one semantic unordered-list section")
            return
        }

        #expect(items.count == 3)
        guard case .bullet = items[0].presentation else {
            Issue.record("Leading emphasis alone must remain a bullet")
            return
        }
        guard case .bullet = items[1].presentation else {
            Issue.record("A labeled sentence in the middle of an ordinary list should remain a bullet")
            return
        }
        guard case .bullet = items[2].presentation else {
            Issue.record("A narrative emphasized prefix must remain a bullet")
            return
        }
    }

    @Test
    func isolatedLabeledRecommendationDoesNotSplitAnOrdinaryListIntoCards() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - 优先使用 RAII 与智能指针。
            - 开启编译器警告并视为错误。
            - 使用 constexpr 与 inline。
            - **遵循作用域限定（Scope）原则：** 尽量让变量的作用域最小化。
            - 对外接口使用 const、noexcept。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered-list section")
            return
        }

        #expect(items.count == 5)
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
    }

    @Test
    func blankLineDoesNotDetachShallowBulletsFromTheirOrderedParent() {
        let source = """
            1. **语言基础**

              - 阅读 C++ Primer。
              - 完成 STL 练习。
            2. **面向对象与 RAII**

              - 实现一个图形系统。
            """
        let normalized = AssistantMarkdownControlNormalizer
            .normalizeProviderArtifactsForPresentation(source)
        let blocks = AssistantMarkdownPipeline.parseBlocks(
            from: source
        )

        let childItems = blocks.flatMap { block -> [AssistantMarkdownUnorderedItem] in
            guard case .unorderedList(let items) = block else { return [] }
            return items
        }
        #expect(childItems.count == 3)
        #expect(normalized.contains("\n    - 阅读 C++ Primer。"))
        #expect(normalized.contains("\n    - 完成 STL 练习。"))
        #expect(normalized.contains("\n    - 实现一个图形系统。"))
    }

    @Test
    func namespaceQualifiedListItemsNeverBecomeFieldCards() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: "- 使用 std::thread、std::async 等标准并发库，进行安全的多线程编程。",
            usesCompletionLayout: false,
            presentationMode: .streamingGFM
        )

        guard case .unorderedList(let items) = sections.first,
              let item = items.first else {
            Issue.record("Expected one semantic unordered-list item")
            return
        }

        guard case .bullet = item.presentation else {
            Issue.record("Expected C++ namespace separators to remain ordinary list content")
            return
        }
    }

    @Test
    func namespaceQualifiedListItemKeepsBulletPresentationAcrossStreamingPrefixes() {
        let prefixes = [
            "使用 std:",
            "使用 std::",
            "使用 std::thread",
            "使用 std::thread、std::async 等标准并发库"
        ]

        for prefix in prefixes {
            let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
                content: NSAttributedString(string: prefix),
                taskState: nil
            )

            guard case .bullet = presentation else {
                Issue.record("Expected bullet presentation for streaming prefix: \(prefix)")
                continue
            }
        }
    }

    @Test
    func plainASCIIFieldSeparatorStaysAListItemWithoutExplicitEmphasis() {
        let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
            content: NSAttributedString(string: "性能: 适合高吞吐场景"),
            taskState: nil
        )

        guard case .bullet = presentation else {
            Issue.record("Plain colon prose should not be promoted to a card without an emphasized label")
            return
        }
    }

    @Test
    func plainParentheticalEnglishAliasRemainsAListItemWithoutExplicitEmphasis() {
        let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
            content: NSAttributedString(
                string: "思维链推理 (Chain-of-Thought, CoT)：在提示中引导模型逐步推理。"
            ),
            taskState: nil
        )

        guard case .bullet = presentation else {
            Issue.record("A long plain label should remain a bullet unless Markdown explicitly emphasizes it")
            return
        }
    }

    @Test
    func narrativeColonAfterEmphasisDoesNotCreateAFieldCard() {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **零代价抽象与高性能** 语言设计的核心原则是：
              “你不用的特性，不需要为你付费”。编译器可直接生成机器码。
            """,
            usesCompletionLayout: false,
            presentationMode: .streamingGFM
        )

        guard case .unorderedList(let items) = sections.first,
              case .bullet = items.first?.presentation else {
            Issue.record("A narrative colon outside the emphasized label must stay a bullet")
            return
        }
    }

    /// An item that starts outside the BMP (📌, 👨‍👩‍👧, 𝑥) begins with a UTF-16
    /// surrogate, which is no `UnicodeScalar`; the leading-whitespace scan
    /// force-unwrapped it and crashed every render path, reopen included.
    @MainActor
    @Test
    func listItemsThatStartOutsideTheBMPRenderAsBullets() {
        for item in ["📌 要点", "👨‍👩‍👧 家庭", "𝑥 是变量", "  🔥 前面有空格"] {
            let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
                content: NSAttributedString(string: item),
                taskState: nil
            )
            guard case .bullet = presentation else {
                Issue.record("Expected a bullet for \(item)")
                continue
            }
        }

        let source = "说明：\n\n- 📌 要点\n- 🚀 第二项\n"
        for isFinal in [false, true] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: source,
                isFinal: isFinal
            )
            #expect(session.renderBlocks.last?.stableUnorderedList?.items.count == 2)
        }
    }

    @Test
    func narrativeCommaOutsideParenthesesStillKeepsBulletPresentation() {
        let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
            content: NSAttributedString(string: "性能良好，成本可控：适合日常任务。"),
            taskState: nil
        )

        guard case .bullet = presentation else {
            Issue.record("Narrative punctuation outside parentheses must not become a field card.")
            return
        }
    }

    @Test
    func parsesLinksDividersAndLanguageTaggedCodeBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            """
            See [OpenAI](https://openai.com) and https://example.com/docs.

            ---

            ```json
            {"ok": true}
            ```
            """
        )

        #expect(blocks == [
            .paragraph([
                .text("See "),
                .link(text: "OpenAI", url: "https://openai.com"),
                .text(" and "),
                .link(text: "https://example.com/docs", url: "https://example.com/docs"),
                .text(".")
            ]),
            .divider,
            .code(language: "json", content: "{\"ok\": true}")
        ])
    }

    @Test
    func bareLinksEndAtFullWidthPunctuationAndKeepBalancedParentheses() {
        let cases: [(String, [AssistantMarkdownInline])] = [
            ("见 https://example.com/a。下一句", [
                .text("见 "),
                .link(text: "https://example.com/a", url: "https://example.com/a"),
                .text("。下一句"),
            ]),
            ("见https://example.com/a，然后继续", [
                .text("见"),
                .link(text: "https://example.com/a", url: "https://example.com/a"),
                .text("，然后继续"),
            ]),
            ("链接（https://example.com/a）里", [
                .text("链接（"),
                .link(text: "https://example.com/a", url: "https://example.com/a"),
                .text("）里"),
            ]),
            ("Wiki https://en.wikipedia.org/wiki/Swift_(programming_language) end", [
                .text("Wiki "),
                .link(
                    text: "https://en.wikipedia.org/wiki/Swift_(programming_language)",
                    url: "https://en.wikipedia.org/wiki/Swift_(programming_language)"
                ),
                .text(" end"),
            ]),
            ("(see https://example.com/a_(b).)", [
                .text("(see "),
                .link(text: "https://example.com/a_(b)", url: "https://example.com/a_(b)"),
                .text(".)"),
            ]),
            ("(see https://example.com/a)", [
                .text("(see "),
                .link(text: "https://example.com/a", url: "https://example.com/a"),
                .text(")"),
            ]),
        ]
        for (source, expected) in cases {
            #expect(AssistantMarkdownParser.parse(source) == [.paragraph(expected)], "\(source)")
        }
    }

    @Test
    func parsesCommonDividerVariants() {
        let blocks = AssistantMarkdownParser.parse(
            """
            Before

            ***

            Middle

            ___

            After
            """
        )

        #expect(blocks == [
            .paragraph([.text("Before")]),
            .divider,
            .paragraph([.text("Middle")]),
            .divider,
            .paragraph([.text("After")])
        ])
    }

    @Test
    func parsesOrderedListsAndInlineCode() {
        let blocks = AssistantMarkdownParser.parse(
            """
            1. Set `model` to gpt-image-2
            2. Keep API-key and #tag visible
            """
        )

        #expect(blocks == [
            .orderedList([
                AssistantMarkdownOrderedItem(
                    number: 1,
                    content: [.text("Set "), .inlineCode("model"), .text(" to gpt-image-2")]
                ),
                AssistantMarkdownOrderedItem(
                    number: 2,
                    content: [.text("Keep API-key and #tag visible")]
                )
            ])
        ])
    }

    @Test
    func parsesMarkdownTableRowsAsStructuredTableBlocks() {
        let blocks = AssistantMarkdownParser.parse(
            """
            | 模块 | 作用 |
            | --- | --- |
            | 寄存器 | 保存临时数据 |
            | 内存模型 | 组织地址和访问顺序 |
            """
        )

        #expect(blocks == [
            .table(AssistantMarkdownTable(
                headers: [
                    [.text("模块")],
                    [.text("作用")]
                ],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("寄存器")],
                        [.text("保存临时数据")]
                    ]),
                    AssistantMarkdownTableRow(cells: [
                        [.text("内存模型")],
                        [.text("组织地址和访问顺序")]
                    ])
                ]
            ))
        ])
    }

    @Test
    func usesComparisonLayoutForThreeOrMoreTableColumns() {
        let sections = AssistantMarkdownRenderSectionBuilder.sections(from: [
            .table(AssistantMarkdownTable(
                headers: [[.text("维度")], [.text("Python")], [.text("C/C++")], [.text("Java")]],
                rows: [
                    AssistantMarkdownTableRow(cells: [
                        [.text("类型系统")],
                        [.text("动态、强类型")],
                        [.text("静态、强类型")],
                        [.text("静态、强类型")]
                    ])
                ]
            ))
        ])

        guard let firstSection = sections.first,
              case .table(let table) = firstSection else {
            Issue.record("Expected a table section")
            return
        }

        #expect(table.usesComparisonLayout)
    }

    @Test
    func parsesThreeColumnMarkdownTablesAsStructuredTableBlocks() {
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
    func keepsInlinePipeCharactersInOrdinaryParagraphs() {
        let blocks = AssistantMarkdownParser.parse(
            "LOAD R1, [R2 + 0x04] | 内存模型 | 中断处理"
        )

        #expect(blocks == [
            .paragraph([.text("LOAD R1, [R2 + 0x04] | 内存模型 | 中断处理")])
        ])
    }

    @Test
    func inlineCodeUsesTextEmphasisWithoutGrayBackground() {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("Use "), .inlineCode("requests"), .text(" normally.")])
        ])
        let inlineCodeLocation = ("Use " as NSString).length

        #expect(rendered.attribute(.backgroundColor, at: inlineCodeLocation, effectiveRange: nil) == nil)
        #expect(rendered.attribute(.font, at: inlineCodeLocation, effectiveRange: nil) is UIFont)
    }

    @Test
    func assistantBodyUsesStableLocalWordWrapping() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("贝尔实验室开始设计")])
        ])
        let paragraphStyle = try #require(
            rendered.attribute(
                .paragraphStyle,
                at: 0,
                effectiveRange: nil
            ) as? NSParagraphStyle
        )

        #expect(paragraphStyle.lineBreakMode == .byWordWrapping)
        #expect(paragraphStyle.lineBreakStrategy.isEmpty)
    }

    @Test
    func recognizesOnlyHighConfidenceBareCodeIdentifiers() {
        #expect(
            AssistantMarkdownInlineParser.parse("使用 std::vector 和 <iostream>") == [
                .text("使用 "),
                .inlineCode("std::vector"),
                .text(" 和 "),
                .inlineCode("<iostream>")
            ]
        )
        #expect(
            AssistantMarkdownInlineParser.parse("Bjarne Stroustrup") == [
                .text("Bjarne Stroustrup")
            ]
        )
    }

    /// From a real answer where `O` and `n` were set in the code face, read
    /// as zeros, and split `**O(n²)**` into unbolded code plus bold `(n²)`.
    @Test
    func singleLetterWithAnArgumentIsProseNotACodeCall() {
        #expect(
            AssistantMarkdownInlineParser.parse("仍然会执行 O(n²) 次比较，约为 n(n-1)/2 次") == [
                .text("仍然会执行 O(n²) 次比较，约为 n(n-1)/2 次")
            ]
        )
        #expect(
            AssistantGFMMarkdownAdapter.parse("时间复杂度是 **O(n²)**。") == [
                .paragraph([.text("时间复杂度是 "), .strong("O(n²)"), .text("。")])
            ]
        )
        #expect(
            AssistantMarkdownInlineParser.parse("调用 f() 和 printf(x)") == [
                .text("调用 "),
                .inlineCode("f"),
                .text("() 和 "),
                .inlineCode("printf"),
                .text("(x)")
            ]
        )
    }

    @Test
    func bareCodeIdentifiersUseMonospacedSecondaryTextWithoutBackground() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph(AssistantMarkdownInlineParser.parse("使用 std::vector"))
        ])
        let location = ("使用 " as NSString).length
        let font = try #require(
            rendered.attribute(.font, at: location, effectiveRange: nil) as? UIFont
        )
        let color = try #require(
            rendered.attribute(.foregroundColor, at: location, effectiveRange: nil) as? UIColor
        )

        #expect(font.fontName == AssistantMarkdownStyle.inlineCodeUIFont.fontName)
        #expect(color != UIColor.label)
        #expect(rendered.attribute(.backgroundColor, at: location, effectiveRange: nil) == nil)
    }

    @Test
    func recoversResidualStrongMarkersInsidePlainTextSegments() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("模型拥有 **涌现能力**。")])
        ])

        #expect(rendered.string == "模型拥有 涌现能力。")
        let strongLocation = ("模型拥有 " as NSString).length
        let strongFont = try #require(rendered.attribute(.font, at: strongLocation, effectiveRange: nil) as? UIFont)
        #expect(fontWeightValue(strongFont) > fontWeightValue(AssistantMarkdownStyle.bodyUIFont))
    }

    @Test
    func mathInsideMixedStrongContentKeepsTheParagraphMathMetrics() throws {
        let latex = #"S = W\Lambda W^T"#
        let ordinary = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .inlineMath(latex)
        ])
        let mixedStrong = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .strongChildren([
                .text("特征值分解："),
                .inlineMath(latex),
                .text("，其中矩阵按列排列")
            ])
        ])

        let ordinaryAttachment = try #require(
            ordinary.attribute(.attachment, at: 0, effectiveRange: nil)
                as? NSTextAttachment
        )
        let formulaLocation = ("特征值分解：" as NSString).length
        let nestedAttachment = try #require(
            mixedStrong.attribute(
                .attachment,
                at: formulaLocation,
                effectiveRange: nil
            ) as? NSTextAttachment
        )
        #expect(ordinaryAttachment.image?.size == nestedAttachment.image?.size)

        let proseFont = try #require(
            mixedStrong.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )
        #expect(fontWeightValue(proseFont) > fontWeightValue(AssistantMarkdownStyle.bodyUIFont))
    }

    @Test
    func inlineCodeFontIsSlightlySmallerThanBodyText() {
        #expect(AssistantMarkdownStyle.inlineCodeUIFont.pointSize < AssistantMarkdownStyle.bodyUIFont.pointSize)
    }

    /// Inline code follows the weight of the text around it and keeps the
    /// body ratio of 16/17 to its size. A fixed 16 pt regular face made a
    /// heading or card title that is all code read lighter than the body
    /// text under it.
    @Test
    func inlineCodeFollowsTheWeightAndSizeOfItsSurroundings() throws {
        func codeFont(_ rendered: NSAttributedString, at location: Int = 0) throws -> UIFont {
            let font = try #require(
                rendered.attribute(.font, at: location, effectiveRange: nil) as? UIFont
            )
            #expect(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            return font
        }
        func textFont(_ rendered: NSAttributedString, at location: Int) throws -> UIFont {
            try #require(rendered.attribute(.font, at: location, effectiveRange: nil) as? UIFont)
        }
        let semibold = UIFont.Weight.semibold.rawValue - 0.01

        // Body text keeps the exact face it had.
        let body = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .inlineCode("x")
        ])
        #expect(try codeFont(body).isEqual(AssistantMarkdownStyle.inlineCodeUIFont))

        // H2-H6: body-sized semibold heading, so 16/17 of it, semibold.
        let heading = AssistantMarkdownAttributedTextRenderer.render([
            .richHeading(level: 3, content: [.inlineCode("std::atomic_ref")])
        ])
        let headingCode = try codeFont(heading)
        #expect(fontWeightValue(headingCode) >= semibold)
        #expect(abs(headingCode.pointSize - AssistantMarkdownStyle.inlineCodeUIFont.pointSize) < 0.5)

        // H1 is larger; its code scales with it.
        let title = AssistantMarkdownAttributedTextRenderer.render([
            .richHeading(level: 1, content: [.text("C++ 中 "), .inlineCode("std::atomic")])
        ])
        let titleText = try textFont(title, at: 0)
        let titleCode = try codeFont(title, at: ("C++ 中 " as NSString).length)
        #expect(fontWeightValue(titleCode) >= semibold)
        // UIFontMetrics rounds the scaled size, so allow half a point.
        #expect(abs(titleCode.pointSize - titleText.pointSize * 16 / 17) < 0.5)
        #expect(titleCode.pointSize > AssistantMarkdownStyle.inlineCodeUIFont.pointSize)

        // Bold text and the card label written as `**`x`**`.
        let strong = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .strongChildren([.inlineCode("compare_exchange_strong")])
        ])
        #expect(fontWeightValue(try codeFont(strong)) >= semibold)

        // A table card title is bold; so is the code in it.
        let cardTitle = AssistantMarkdownAttributedTextRenderer.renderTableTitleLine([
            .inlineCode("fetch_xor(n)")
        ])
        #expect(fontWeightValue(try codeFont(cardTitle)) >= semibold)
    }

    @Test
    func listStrongTextMatchesParagraphStrongText() throws {
        let paragraph = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .strong("内容庞大"),
            .text("：语言特性极多")
        ])
        let list = AssistantMarkdownAttributedTextRenderer.renderListBodyLine([
            .strong("内容庞大"),
            .text("：语言特性极多")
        ])

        let paragraphFont = try #require(paragraph.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let listFont = try #require(list.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)

        #expect(
            abs(fontWeightValue(listFont) - fontWeightValue(paragraphFont))
                < 0.01
        )
    }

    @Test
    func unorderedListMarkerUsesLightweightVisualStyle() {
        let markerFont = AssistantMarkdownStyle.listMarkerUIFont
        #expect(!markerFont.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    @Test
    func listMarkerFootprintKeepsContentCloseToBodyText() {
        #expect(AssistantMarkdownStyle.listMarkerWidth + AssistantMarkdownStyle.listMarkerSpacing <= 18)
        #expect(AssistantMarkdownStyle.orderedMarkerWidth + AssistantMarkdownStyle.orderedMarkerSpacing <= 30)
    }

    @Test
    func orderedListUsesCompactSingleDigitMarkerWithRoomForLargerNumbers() {
        let singleDigitFootprint = AssistantMarkdownStyle.orderedMarkerWidth(for: 1)
            + AssistantMarkdownStyle.orderedMarkerSpacing
        let doubleDigitFootprint = AssistantMarkdownStyle.orderedMarkerWidth(for: 10)
            + AssistantMarkdownStyle.orderedMarkerSpacing

        #expect(singleDigitFootprint <= 25)
        #expect(doubleDigitFootprint > singleDigitFootprint)
    }

    @Test
    func orderedListContentRendererDoesNotIncludeNumberMarkerInTextColumn() {
        let content = AssistantMarkdownAttributedTextRenderer.renderListBodyLine([
            .strong("明确目标"),
            .text("：不要试图学完所有特性。先从核心子集开始。")
        ])

        #expect(content.string.hasPrefix("明确目标"))
        #expect(!content.string.hasPrefix("1."))
    }

    @Test
    func orderedListStartsAtBodyTextLeadingEdge() {
        #expect(AssistantMarkdownStyle.orderedListLeadingPadding == 0)
    }

    @Test
    func keepsParagraphAfterShortOrderedTitleAtTheRootLeadingEdge() {
        let blocks = AssistantMarkdownParser.parse(
            """
            1. 从小例子开始

            写一个简单“移动方块”的 demo：Position、Velocity 组件。
            """
        )

        #expect(blocks == [
            .orderedList([
                AssistantMarkdownOrderedItem(
                    number: 1,
                    content: [.text("从小例子开始")]
                )
            ]),
            .paragraph([.text("写一个简单“移动方块”的 demo：Position、Velocity 组件。")])
        ])
    }

    @Test
    func dataCenteringBodyDoesNotInheritOrderedMarkerIndentation() {
        let blocks = AssistantMarkdownParser.parse(
            """
            1. **数据中心化**

            给定 n 条样本，先计算均值向量。
            """
        )

        #expect(blocks == [
            .orderedList([
                AssistantMarkdownOrderedItem(
                    number: 1,
                    content: [.strong("数据中心化")]
                )
            ]),
            .paragraph([.text("给定 n 条样本，先计算均值向量。")])
        ])
    }

    @Test
    func keepsLongOrderedListItemAndFollowingParagraphSeparate() {
        let blocks = AssistantMarkdownParser.parse(
            """
            1. 这是一个已经很完整的编号段落，不应该吞掉下面的普通说明

            下面是新的正文段落。
            """
        )

        #expect(blocks == [
            .orderedList([
                AssistantMarkdownOrderedItem(
                    number: 1,
                    content: [.text("这是一个已经很完整的编号段落，不应该吞掉下面的普通说明")]
                )
            ]),
            .paragraph([.text("下面是新的正文段落。")])
        ])
    }

    @Test
    func unorderedListTextRendererDoesNotEmitBulletGlyphs() {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .unorderedList([
                [.text("程序码大小可能略增，但现代系统中通常不是大问题")]
            ])
        ])

        #expect(!rendered.string.contains("•"))
    }

    @Test
    func parsesIsolatedUnorderedListItemAsParagraphToAvoidStrayBulletIndent() {
        let blocks = AssistantMarkdownParser.parse(
            """
            上一段普通说明。
            - 数据的类型和大小 指令操作的数据是什么？
            下一段普通说明。
            """
        )

        #expect(blocks == [
            .paragraph([.text("上一段普通说明。")]),
            .paragraph([.text("数据的类型和大小 指令操作的数据是什么？")]),
            .paragraph([.text("下一段普通说明。")])
        ])
    }

    @Test
    func markdownSpacingUsesReadableBlockRhythm() {
        #expect(AssistantMarkdownStyle.blockSpacing == 15)
        #expect(AssistantMarkdownStyle.listItemSpacing <= 6)
        #expect(AssistantMarkdownStyle.dividerVerticalPadding == 6)
        // A quote is a glass card since 12-12, with a table card's room.
        #expect(AssistantMarkdownStyle.quoteVerticalPadding <= 14)
    }

    @Test
    func tableCardsUseLightweightReadingDensity() {
        #expect(AssistantMarkdownStyle.tableRowSpacing <= 6)
        #expect(AssistantMarkdownStyle.tableCardHorizontalPadding <= 10)
        #expect(AssistantMarkdownStyle.tableCardVerticalPadding <= 8)
        #expect(AssistantMarkdownStyle.tableCardBackgroundOpacity < AssistantMarkdownStyle.quoteBackgroundOpacity)
    }

    @Test
    func singleRowTableFieldsUseEvenLighterReadingDensity() {
        #expect(AssistantMarkdownStyle.singleRowTableHorizontalPadding <= AssistantMarkdownStyle.tableCardHorizontalPadding)
        #expect(AssistantMarkdownStyle.singleRowTableVerticalPadding < AssistantMarkdownStyle.tableCardVerticalPadding)
        #expect(AssistantMarkdownStyle.singleRowTableBackgroundOpacity < AssistantMarkdownStyle.tableCardBackgroundOpacity)
    }

    @Test
    func codeBlockHasTheTableCardFillInBothAppearances() {
        let card = Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity)
        #expect(AssistantCodeBlockView.background(for: .light) == card)
        #expect(AssistantCodeBlockView.background(for: .dark) == card)
    }

    /// The language's own spelling, whatever the fence says (user,
    /// 2026-10-10); an unlisted one keeps the model's casing after its
    /// first letter.
    @Test
    func codeBlockNamesItsLanguageTheWayTheLanguageIsSpelled() {
        let cases: [(String, String)] = [
            ("ts", "TypeScript"), ("typescript", "TypeScript"), ("TypeScript", "TypeScript"),
            ("javascript", "JavaScript"), ("objc", "Objective-C"), ("objective-c", "Objective-C"),
            ("json", "JSON"), ("python", "Python"), ("py", "Python"), ("cpp", "C++"),
            ("c++", "C++"), ("csharp", "C#"), ("sh", "Shell"), (" go ", "Go"),
            ("someLang", "SomeLang"), ("brainfuck", "Brainfuck"),
        ]
        for (fence, shown) in cases {
            #expect(AssistantCodeLanguageName.display(fence) == shown, "\(fence)")
        }
    }

    @Test
    func codeBlockLanguageIsOpticallyCenteredWithHeaderButtons() {
        #expect(
            AssistantMarkdownStyle.codeLanguageOpticalVerticalOffset == -2
        )
    }

    @Test
    func quoteRenderingDoesNotUseTextGlyphAsVerticalRule() {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .quote([[.text("Keep this subtle.")]])
        ])

        #expect(!rendered.string.contains("▏"))
    }

    @Test
    func groupsConsecutiveQuoteLinesIntoQuoteBlock() {
        let blocks = AssistantMarkdownParser.parse(
            """
            Before
            > Keep this visible.
            > Use `model` carefully.
            After
            """
        )

        // One paragraph is one quote line with its breaks inside, as the GFM
        // route has it. One line per `>` line left a stray line behind whenever a
        // streamed frame took this route.
        #expect(blocks == [
            .paragraph([.text("Before")]),
            .quote([
                [.text("Keep this visible.\nUse "), .inlineCode("model"), .text(" carefully.")]
            ]),
            .paragraph([.text("After")])
        ])
    }

    @Test
    func preservesLooseMarkdownMarkersWithoutBreakingValidStrongText() {
        let blocks = AssistantMarkdownParser.parse("**A** * keep API-key #B `C")

        #expect(blocks == [
            .paragraph([.strong("A"), .text(" * keep API-key #B `C")])
        ])
    }

    @Test
    func preservesIncompleteInlineMarkdownWhileStreaming() {
        let blocks = AssistantMarkdownParser.parse(
            "Use `model and **bold and [OpenAI](https://open"
        )

        #expect(blocks == [
            .paragraph([
                .text("Use `model and bold and [OpenAI](https://open")
            ])
        ])
    }

    @Test
    func hidesUnclosedStrongMarkersWhileStreaming() {
        let blocks = AssistantMarkdownParser.parse("This is **still streaming")

        #expect(blocks == [
            .paragraph([.text("This is still streaming")])
        ])
    }

    @Test
    func unclosedStrongStaysPlainUntilItsClosingMarkerArrives() throws {
        let partial = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownParser.parse("**性能")
        )
        let completed = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownParser.parse("**性能极致**")
        )

        let partialFont = try #require(
            partial.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )
        let completedFont = try #require(
            completed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )

        #expect(partialFont.fontName != completedFont.fontName)
        #expect(partialFont.pointSize == completedFont.pointSize)
    }

    @Test
    func legacyStreamingParserKeepsUnclosedStrongPlain() throws {
        let partial = AssistantMarkdownAttributedTextRenderer.render(
            AssistantLegacyMarkdownParser.parse("**性能")
        )
        let completed = AssistantMarkdownAttributedTextRenderer.render(
            AssistantLegacyMarkdownParser.parse("**性能极致**")
        )

        #expect(partial.string == "性能")
        #expect(completed.string == "性能极致")

        let partialFont = try #require(
            partial.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )
        let completedFont = try #require(
            completed.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        )
        #expect(partialFont.fontName != completedFont.fontName)
        #expect(partialFont.pointSize == completedFont.pointSize)
    }

    @Test
    func streamingPipelinePreservesClosedInlineStyles() {
        let source = "C++ 是一门 **通用、编译型** 且 *高性能* 的语言。"

        let completed = AssistantMarkdownPipeline.parseBlocks(
            from: source,
            presentationMode: .completed
        )

        for mode in [
            AssistantMarkdownPresentationMode.streaming,
            .streamingGFM
        ] {
            #expect(AssistantMarkdownPipeline.parseBlocks(
                from: source,
                presentationMode: mode
            ) == completed)
        }
        #expect(completed == [
            .paragraph([
                .text("C++ 是一门 "),
                .strong("通用、编译型"),
                .text(" 且 "),
                .emphasis("高性能"),
                .text(" 的语言。")
            ])
        ])
    }

    @Test
    func attributedTextUpdateAppendsOnlyTheNewStableSuffix() throws {
        let current = NSAttributedString(
            string: "卡片内容",
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        )
        let next = NSMutableAttributedString(attributedString: current)
        next.append(NSAttributedString(
            string: "继续生成",
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        ))

        let suffix = try #require(
            AssistantMarkdownAttributedTextUpdate.appendableSuffix(
                current: current,
                next: next
            )
        )

        #expect(suffix.string == "继续生成")
    }

    @Test
    func attributedTextUpdateRejectsAFormattedPrefixChange() {
        let current = NSAttributedString(
            string: "重点",
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        )
        let next = NSAttributedString(
            string: "重点内容",
            attributes: [.font: UIFont.boldSystemFont(ofSize: 17)]
        )

        #expect(
            AssistantMarkdownAttributedTextUpdate.appendableSuffix(
                current: current,
                next: next
            ) == nil
        )
    }

    @Test
    func newlyCreatedMarkdownTextViewStartsWithItsRenderedContent() {
        let rendered = NSAttributedString(
            string: "性能极高",
            attributes: [.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]
        )

        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: rendered
        )

        // UIKit may add an `NSOriginalFont` attribute when resolving a Latin
        // system font to its CJK fallback. The visible content and requested
        // weight still have to be installed before the first SwiftUI update.
        #expect(textView.attributedText.string == rendered.string)
        #expect(textView.attributedText.length > 0)
        #expect(textView.textLayoutManager == nil)
    }

    @Test
    func streamingTextViewMeasuresTheNewLayoutBeforePublishingItsHeight() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(
                string: "C++ 是一种通用编程语言，由 Bjarne Stroustrup 设计。",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 20),
                    .paragraphStyle: paragraph
                ]
            )
        )
        let initialHeight = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: textView,
            width: 220
        )

        textView.textStorage.append(NSAttributedString(
            string: "它建立在 C 语言的基础上，同时引入了面向对象和泛型编程。",
            attributes: [
                .font: UIFont.systemFont(ofSize: 20),
                .paragraphStyle: paragraph
            ]
        ))
        let appendedHeight = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: textView,
            width: 220
        )

        #expect(appendedHeight > initialHeight)
        #expect(
            appendedHeight
                == ceil(
                    textView.layoutManager.usedRect(for: textView.textContainer).height
                        + textView.textContainerInset.top
                        + textView.textContainerInset.bottom
                ) + 1
        )
    }

    @Test
    func markdownTextViewKeepsAStableVerticalGlyphSafetyBand() {
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(
                string: "顶部不能被裁切",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 28, weight: .bold)
                ]
            )
        )

        #expect(
            textView.textContainerInset.top
                == AssistantMarkdownStyle.textContainerVerticalSafetyInset
        )
        #expect(textView.textContainerInset.bottom == textView.textContainerInset.top)
        #expect(!textView.clipsToBounds)
    }

    @Test
    func streamingAppendKeepsAllPreviouslyCompletedLineFragmentsStable() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = []
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 20),
            .paragraphStyle: paragraph
        ]
        let prefix = "C++ 是一种通用编程语言，由 Bjarne Stroustrup 于 20 世纪 80 年代初期在贝尔实验室设计并实现。它建立在 C 语言的基础上"
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(
                string: prefix,
                attributes: attributes
            )
        )
        _ = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: textView,
            width: 300
        )
        let originalLines = lineFragments(in: textView)

        textView.textStorage.append(NSAttributedString(
            string: "，同时引入了面向对象、泛型编程等高级抽象机制。",
            attributes: attributes
        ))
        _ = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: textView,
            width: 300
        )
        let appendedLines = lineFragments(in: textView)

        #expect(originalLines.count > 2)
        #expect(Array(appendedLines.prefix(originalLines.count - 1)) == originalLines.dropLast())
    }

    @Test
    func streamingTextWidthIgnoresFractionalProposalJitter() {
        #expect(
            AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                320,
                for: 321.5
            )
        )
        #expect(
            AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                320,
                for: 324
            ) == false
        )
    }

    @Test
    func streamingTextWidthIgnoresDegenerateProposalsInEitherDirection() {
        // A degenerate proposal (e.g. pixelAligned's sentinel for a
        // non-finite/non-positive width) must not evict a real existing
        // width: the next real proposal should still measure against it.
        #expect(
            AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                320,
                for: 1
            )
        )
        // A degenerate existing width has nothing legitimate to preserve:
        // the first real proposal after it must be adopted, not ignored.
        #expect(
            AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                1,
                for: 320
            ) == false
        )
        // Two degenerate values either side: still "keep existing" (the
        // degenerate proposal branch wins), which is a no-op either way.
        #expect(
            AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                1,
                for: 1
            )
        )
    }

    /// A bullet beside `对 x：$\displaystyle \frac{∂L}{∂x_j}=0$` floated about 10
    /// pt above the text: the fraction grows the first line upward and the
    /// text's baseline moves down with it (2026-09-24). The marker now follows
    /// exactly that shift, measured the way the real text view lays the line
    /// out.
    @MainActor
    @Test
    func listMarkerFollowsAFormulaThatRaisesTheFirstLine() throws {
        let body = AssistantMarkdownStyle.bodyUIFont
        let width: CGFloat = 320
        let formula = try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
            latex: #"\displaystyle \frac{\partial \mathcal{L}}{\partial x_j}=0,\; j=1,\dots,n"#,
            baseFont: body,
            color: .label,
            paragraphStyle: .default
        ))
        let content = NSMutableAttributedString(string: "对 x：", attributes: [.font: body])
        content.append(formula)

        let shift = AssistantMarkdownStyle.firstLineAttachmentBaselineShift(in: content, width: width)
        // 3 pt of the fraction reach into the line spacing instead
        // (`formulaOverflowAllowance`); the rest still raises the line.
        #expect(shift > 4, "shift \(shift)")
        #expect(
            AssistantMarkdownStyle.listMarkerBaselineOffset(in: content, width: width)
                == AssistantMarkdownStyle.firstBaselineOffset(in: content) + shift
        )

        // The same distance in the real text view: its first baseline with
        // the formula, against the same line of prose without it.
        func realFirstBaseline(_ text: NSAttributedString) -> CGFloat {
            let view = AssistantMarkdownTextViewFactory.makeTextView(attributedText: text)
            view.textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            view.layoutManager.ensureLayout(for: view.textContainer)
            let fragment = view.layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            return fragment.minY + view.layoutManager.location(forGlyphAt: 0).y
        }
        let prose = NSMutableAttributedString(string: "对 x：", attributes: [.font: body])
        #expect(abs((realFirstBaseline(content) - realFirstBaseline(prose)) - shift) < 0.01)
    }

    /// Prose, bold and CJK fallback included, and a formula no taller than
    /// the text leave the marker exactly where the font puts it.
    @MainActor
    @Test
    func listMarkerStaysOnTheFontBaselineBesideProse() throws {
        let body = AssistantMarkdownStyle.bodyUIFont
        let bold = UIFont.systemFont(ofSize: body.pointSize, weight: .semibold)
        let prose = NSMutableAttributedString(string: "加粗标题：", attributes: [.font: bold])
        prose.append(NSAttributedString(string: "正文 with Latin 与中文。", attributes: [.font: body]))
        let short = NSMutableAttributedString(string: "变量 ", attributes: [.font: body])
        short.append(try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
            latex: "x",
            baseFont: body,
            color: .label,
            paragraphStyle: .default
        )))
        short.append(NSAttributedString(string: " 是未知数。", attributes: [.font: body]))
        for text in [prose, short] {
            #expect(
                AssistantMarkdownStyle.listMarkerBaselineOffset(in: text, width: 320)
                    == AssistantMarkdownStyle.firstBaselineOffset(in: text),
                "\(text.string)"
            )
        }
    }

    @Test
    func firstBaselineOffsetComesFromTheFontNotTheLaidOutLine() {
        let body = AssistantMarkdownStyle.bodyUIFont
        let inset = AssistantMarkdownStyle.textContainerVerticalSafetyInset

        // Empty content still has to answer, so the marker has somewhere to
        // sit before the first token arrives.
        #expect(
            AssistantMarkdownStyle.firstBaselineOffset(
                in: NSAttributedString(string: "")
            ) == inset + body.ascender
        )

        let plain = NSAttributedString(
            string: "普通正文",
            attributes: [.font: body]
        )
        #expect(
            AssistantMarkdownStyle.firstBaselineOffset(in: plain)
                == inset + body.ascender
        )

        // The whole point of deriving this from the font: a tall attachment
        // further along the line grows the real line fragment, and the offset
        // must not follow it, or the marker would move whenever a formula is
        // rasterised or rescaled.
        let withTallAttachment = NSMutableAttributedString(attributedString: plain)
        let attachment = NSTextAttachment()
        attachment.bounds = CGRect(x: 0, y: -40, width: 120, height: 90)
        withTallAttachment.append(NSAttributedString(attachment: attachment))
        #expect(
            AssistantMarkdownStyle.firstBaselineOffset(in: withTallAttachment)
                == AssistantMarkdownStyle.firstBaselineOffset(in: plain)
        )

        // A larger first-run font does move it -- that part is genuine.
        let larger = UIFont.systemFont(ofSize: body.pointSize + 8)
        let heading = NSAttributedString(
            string: "标题",
            attributes: [.font: larger]
        )
        #expect(
            AssistantMarkdownStyle.firstBaselineOffset(in: heading)
                > AssistantMarkdownStyle.firstBaselineOffset(in: plain)
        )
    }

    private func lineFragments(in textView: UITextView) -> [String] {
        let layoutManager = textView.layoutManager
        let textStorage = textView.textStorage
        var lines: [String] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { _, _, _, glyphRange, _ in
            let characterRange = layoutManager.characterRange(
                forGlyphRange: glyphRange,
                actualGlyphRange: nil
            )
            lines.append(
                textStorage.attributedSubstring(from: characterRange).string
            )
        }
        return lines
    }

    @Test
    func streamingTextLayoutOnlyInvalidatesWhenItsMeasuredHeightChanges() {
        #expect(
            AssistantMarkdownTextLayoutInvalidationPolicy.shouldInvalidate(
                previousHeight: 42,
                nextHeight: 42
            ) == false
        )
        #expect(
            AssistantMarkdownTextLayoutInvalidationPolicy.shouldInvalidate(
                previousHeight: 42,
                nextHeight: 63
            ) == true
        )
        #expect(
            AssistantMarkdownTextLayoutInvalidationPolicy.shouldInvalidate(
                previousHeight: nil,
                nextHeight: 42
            ) == true
        )
    }

    @Test
    func streamingRichTextHeightNeverMovesBackwardAtAStableWidth() {
        var stabilizer = AssistantMarkdownTextHeightStabilizer()

        #expect(
            stabilizer.stabilizedHeight(
                84,
                availableWidth: 320
            ) == 84
        )
        #expect(
            stabilizer.stabilizedHeight(
                63,
                availableWidth: 320
            ) == 84
        )
        #expect(
            stabilizer.stabilizedHeight(
                105,
                availableWidth: 320
            ) == 105
        )
    }

    @Test
    func streamingRichTextHeightStartsANewEpochForARealWidthChange() {
        var stabilizer = AssistantMarkdownTextHeightStabilizer()

        #expect(
            stabilizer.stabilizedHeight(
                84,
                availableWidth: 320
            ) == 84
        )
        #expect(
            stabilizer.stabilizedHeight(
                63,
                availableWidth: 390
            ) == 63
        )
    }

    @MainActor
    @Test
    func protectedRichTextCoordinatorPublishesOnlyMonotonicHeights() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )

        #expect(
            coordinator.recordMeasurement(width: 320, height: 84) == 84
        )
        #expect(
            coordinator.recordMeasurement(width: 320, height: 63) == 84
        )
        #expect(coordinator.measuredHeight == 84)
    }

    @MainActor
    @Test
    func literalTailDoesNotKeepAHeightReservationAfterPromotion() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener(),
            updatePolicy: .replaceableLiteralTail
        )

        #expect(
            coordinator.recordMeasurement(width: 320, height: 84) == 84
        )
        #expect(
            coordinator.recordMeasurement(width: 320, height: 42) == 42
        )
    }

    @Test
    func fieldCardsKeepOneSemanticNestingLevelWhileAbsorbingNoisyIndentation() {
        let value = NSAttributedString(string: "可精细控制内存和硬件。")

        #expect(
            AssistantUnorderedListLayoutResolver.visualIndentationLevel(
                sourceLevel: 2,
                presentation: .fieldCard(label: "性能极高", value: value)
            ) == 1
        )
        #expect(
            AssistantUnorderedListLayoutResolver.visualIndentationLevel(
                sourceLevel: 2,
                presentation: .bullet
            ) == 2
        )
        #expect(
            AssistantUnorderedListLayoutResolver.visualIndentationLevel(
                sourceLevel: 2,
                presentation: .plainCard
            ) == 1
        )
    }

    @Test
    func keepsUnclosedCodeFenceAsCodeBlockWhileStreaming() {
        let blocks = AssistantMarkdownParser.parse(
            """
            Before

            ```swift
            let value =
            """
        )

        #expect(blocks == [
            .paragraph([.text("Before")]),
            .code(language: "swift", content: "let value =")
        ])
    }

    @Test
    func labeledRunKeepsEveryTrailingRowInTheList() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **传播权与 FIFA：** 有帖称相关版权报价存在争议。
            - **假球与黑幕论：** 相关视频被大量转发。
            - 互联网营销与“正义必胜”口号：平台营销号制造冲突引流。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered-list section")
            return
        }

        #expect(items.count == 3)
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
    }

    @Test
    func separatedBoldLabelsKeepOneBulletFamily() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **编译与性能：** 代码直接转化为机器码。
            - **多范式编程：**
              - 过程式：可沿用 C 风格。
              - 面向对象：支持类与继承。
            - **内存管理模型：** 同时支持手动与自动管理。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered-list section")
            return
        }

        #expect(items.count == 5)
        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
    }

    @Test
    func nestedBulletRowsStayInsideTheirParentListGroup() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **泛型编程：** 借助模板实现类型无关的算法与容器。
              - 模板在编译期实例化。
              - C++20 引入 Concepts。
            - **底层操作能力：** 允许直接控制内存地址。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered-list section")
            return
        }

        let groups = AssistantUnorderedListRenderGroupResolver.groups(from: items)
        #expect(groups.count == 2)
        #expect(!groups[0].rendersCardContainer)
        #expect(groups[0].descendants.count == 2)
        #expect(groups[0].descendants.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
        #expect(!groups[1].rendersCardContainer)
        #expect(groups[1].descendants.isEmpty)
    }

    @Test
    func oneBoldFieldAndOneNestedLabelRemainAConsistentListFamily() throws {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: """
            - **共同点：** 语法与基本类型相似。
            - **主要差异：**
              - C++ 增加了面向对象和泛型。
              - C++ 提倡 RAII。
            """,
            usesCompletionLayout: false,
            presentationMode: .completed
        )
        guard case .unorderedList(let items) = try #require(sections.first) else {
            Issue.record("Expected one unordered-list section")
            return
        }

        #expect(items.allSatisfy { item in
            if case .bullet = item.presentation { return true }
            return false
        })
        let groups = AssistantUnorderedListRenderGroupResolver.groups(from: items)
        #expect(groups.count == 2)
        #expect(!groups[1].rendersCardContainer)
        #expect(groups[1].descendants.count == 2)
    }

    @MainActor
    @Test
    func linkInteractionOpensURLThroughCoordinator() throws {
        let opener = RecordingMarkdownURLOpener()
        let coordinator = AssistantMarkdownTextViewCoordinator(urlOpener: opener)
        let url = try #require(URL(string: "https://docs.anthropic.com/en/docs/claude-code"))

        let shouldContinue = coordinator.openURL(url)

        #expect(shouldContinue == false)
        #expect(opener.openedURLs == [url])
    }

    @MainActor
    @Test
    func selectableTextDefersStreamingUpdatesWhileSelectionIsActive() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: RecordingMarkdownURLOpener()
        )
        let next = NSAttributedString(string: "new content")

        #expect(coordinator.stagePendingTextUpdate(next, whileSelecting: true))
        #expect(coordinator.hasPendingTextUpdate)
        #expect(coordinator.consumePendingTextUpdate()?.string == "new content")
    }

    @MainActor
    @Test
    func selectableTextKeepsOnlyTheLatestDeferredValue() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: RecordingMarkdownURLOpener()
        )

        _ = coordinator.stagePendingTextUpdate(
            NSAttributedString(string: "one"),
            whileSelecting: true
        )
        _ = coordinator.stagePendingTextUpdate(
            NSAttributedString(string: "two"),
            whileSelecting: true
        )

        #expect(coordinator.consumePendingTextUpdate()?.string == "two")
        #expect(!coordinator.hasPendingTextUpdate)
    }

    @MainActor
    @Test
    func selectableTextReusesOnlyAnExactSourceAndWidthMeasurement() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: RecordingMarkdownURLOpener()
        )
        coordinator.installInitialSource(
            NSAttributedString(string: "measured source")
        )

        #expect(coordinator.cachedMeasuredHeight(for: 320) == nil)
        coordinator.recordMeasurement(
            width: 320,
            height: 48,
            contentSizeCategory: .large
        )
        #expect(
            coordinator.cachedMeasuredHeight(
                for: 320,
                contentSizeCategory: .large
            ) == 48
        )
        #expect(
            coordinator.cachedMeasuredHeight(
                for: 320,
                contentSizeCategory: .extraLarge
            ) == nil
        )
        #expect(
            coordinator.cachedMeasuredHeight(
                for: 390,
                contentSizeCategory: .large
            ) == nil
        )

        coordinator.recordAppliedSource(
            NSAttributedString(string: "changed source")
        )
        #expect(
            coordinator.cachedMeasuredHeight(
                for: 320,
                contentSizeCategory: .large
            ) == nil
        )
    }

    @MainActor
    @Test
    func selectableTextReplacesOnlyTheRefinedStreamingTail() throws {
        let regular = UIFont.systemFont(ofSize: 17)
        let italic = UIFont.italicSystemFont(ofSize: 17)
        let current = NSAttributedString(
            string: "单位向量 (",
            attributes: [.font: regular]
        )
        let next = NSMutableAttributedString(
            string: "单位向量 ",
            attributes: [.font: regular]
        )
        next.append(NSAttributedString(
            string: "w",
            attributes: [.font: italic]
        ))
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: current
        )
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: RecordingMarkdownURLOpener()
        )
        coordinator.observe(textView)
        coordinator.installInitialSource(current)
        // UIKit may resolve the requested system font to the concrete CJK
        // fallback before this test runs (for example PingFang instead of
        // .SFUI). The invariant is that the tail patch preserves whatever
        // font TextKit actually installed on the frozen prefix.
        let installedPrefixFont = try #require(
            textView.attributedText.attribute(
                .font,
                at: 0,
                effectiveRange: nil
            ) as? UIFont
        )

        AssistantMarkdownTextViewUpdater.apply(
            next,
            to: textView,
            coordinator: coordinator
        )

        #expect(textView.attributedText.string == "单位向量 w")
        let prefixFont = try #require(
            textView.attributedText.attribute(
                .font,
                at: 0,
                effectiveRange: nil
            ) as? UIFont
        )
        let tailFont = try #require(
            textView.attributedText.attribute(
                .font,
                at: textView.attributedText.length - 1,
                effectiveRange: nil
            ) as? UIFont
        )
        #expect(prefixFont.fontName == installedPrefixFont.fontName)
        #expect(tailFont.fontName == italic.fontName)
    }

    @MainActor
    @Test
    func selectableTextRecoversWhenSwiftUICoalescesPastAFormulaTransition() {
        let prefix = NSAttributedString(
            string: "设原始数据矩阵为：\n",
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        )
        let current = NSMutableAttributedString(attributedString: prefix)
        current.append(NSAttributedString(
            string: #"\["#,
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        ))

        let next = NSMutableAttributedString(attributedString: prefix)
        next.append(NSAttributedString(attachment: NSTextAttachment()))
        next.append(NSAttributedString(
            string: String(repeating: "后续正文继续流式显示。", count: 96),
            attributes: [.font: UIFont.systemFont(ofSize: 17)]
        ))

        // The render model is allowed to accept the formula refinement and
        // every later append one revision at a time. SwiftUI is not required
        // to deliver those intermediate view updates, so the mounted
        // UITextView must also be able to converge directly to the newest
        // authoritative model value.
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: current
        )
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: RecordingMarkdownURLOpener()
        )
        coordinator.observe(textView)
        coordinator.installInitialSource(current)

        AssistantMarkdownTextViewUpdater.apply(
            next,
            to: textView,
            coordinator: coordinator
        )

        #expect(textView.attributedText.string == next.string)
        #expect(textView.attributedText.length == next.length)
        #expect(coordinator.sourceAttributedText?.isEqual(to: next) == true)
    }

    @MainActor
    @Test
    func inlineNormFormulaShowsNoSourceAndAppearsOnItsCloser() {
        let paragraphPrefix = "对于单位向量 "
        let bodies = [
            #"w \in \mathbb{R}^d"#,
            #"w \in \mathbb{R}^d,"#,
            #"w \in \mathbb{R}^d, "#,
            #"w \in \mathbb{R}^d, \"#,
            #"w \in \mathbb{R}^d, \|"#,
            #"w \in \mathbb{R}^d, \|w"#,
            #"w \in \mathbb{R}^d, \|w\"#,
            #"w \in \mathbb{R}^d, \|w\|"#,
            #"w \in \mathbb{R}^d, \|w\|_"#,
            #"w \in \mathbb{R}^d, \|w\|_2"#,
            #"w \in \mathbb{R}^d, \|w\|_2 ="#,
            #"w \in \mathbb{R}^d, \|w\|_2 = 1"#
        ]
        let session = AssistantStreamingMarkdownRenderSession(
            content: paragraphPrefix,
            isFinal: false
        )
        func attachments() -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(into: 0) { count, model in
                model.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: model.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { count += 1 }
                }
            }
        }

        // Held until its closer: no attachment and no raw TeX at any step.
        for body in bodies {
            let revision = paragraphPrefix + #"\("# + body
            _ = session.update(content: revision, isFinal: false)
            let paintedText = session.renderBlocks.compactMap(\.stableText)
                .map { $0.attributedText.string }.joined()
            #expect(attachments() == 0, "previewed at revision: \(revision)")
            #expect(
                !paintedText.contains("\\") && !paintedText.contains("$"),
                "raw TeX became visible at revision: \(revision); painted: \(paintedText)"
            )
        }

        _ = session.update(
            content: paragraphPrefix + #"\("# + bodies.last! + #"\)。"#,
            isFinal: false
        )
        #expect(attachments() == 1)
    }

    @MainActor
    @Test
    func unfinishedDisplayFormulaKeepsOneBlockIdentityWhileItGrows() throws {
        let revisions = [
            "\\[\nX",
            "\\[\nX = U",
            "\\[\nX = U \\Sigma V^{\\top}",
            "\\[\nX = U \\Sigma V^{\\top}, \\quad "
                + "\\|X-XWW^{\\top}\\|_F^2"
        ]
        let session = AssistantStreamingMarkdownRenderSession(
            content: revisions[0],
            isFinal: false
        )
        let originalBlock = try #require(session.renderBlocks.first)

        // A display formula is drawn by the SwiftMath display view,
        // not by a TextKit owner. What must hold
        // while it grows is single ownership: one block identity, and
        // a closed copy that parses as exactly one display formula, so no
        // backslash ever reaches the screen as text.
        for revision in [revisions[0]] + revisions.dropFirst() {
            _ = session.update(content: revision, isFinal: false)
            let block = try #require(session.renderBlocks.first)
            #expect(
                session.renderBlocks.count == 1,
                "pending display math split into several blocks at: \(revision)"
            )
            #expect(
                block.id == originalBlock.id,
                "pending display math changed its block identity at: \(revision)"
            )
            let sections = AssistantMarkdownPipeline.renderSections(
                from: block.fallbackMarkdown,
                usesCompletionLayout: false
            )
            #expect(sections.count == 1)
            guard case .displayMath? = sections.first else {
                Issue.record("pending display math did not parse as a display formula at: \(revision)")
                continue
            }
        }

        let completed = revisions.last! + "\n\\]\n\n后续正文立即显示。"
        #expect(session.update(content: completed, isFinal: false))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(session.renderBlocks.first?.id == originalBlock.id)
        #expect(
            session.renderBlocks.first?.markdown.contains("\\]") == true
        )
        #expect(
            session.renderBlocks.last?.markdown.contains("后续正文立即显示。")
                == true
        )
    }

    @MainActor
    @Test
    func reportedPCADisplayFormulasStayNativeAcrossLiveClosureAndFinality() {
        let formulas = [
            #"S=\frac{1}{n}X_c^{\top}X_c=\frac{1}{n}V\Sigma^{\top}\Sigma V^{\top}=V\,\mathrm{diag}\!\left(\frac{\sigma_1^2}{n},\dots,\frac{\sigma_p^2}{n}\right)V^{\top}."#,
            #"w_1=\arg\max_{w^{\top}w=1}\ \operatorname{Var}(X_c w)=\arg\max_{w^{\top}w=1}\ w^{\top}S w."#
        ]

        for formula in formulas {
            let source = "前置正文。\n\n$$\n" + formula
                + "\n$$\n\n后续正文继续出现。"
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var revision = ""

            for character in source {
                revision.append(character)
                _ = session.update(content: revision, isFinal: false)

                guard revision.contains("\n$$\n\n后续") else { continue }
                let displayLatexes = session.renderBlocks.flatMap { block in
                    AssistantMarkdownPipeline.renderSections(
                        from: block.renderItem.markdown,
                        usesCompletionLayout: false,
                        presentationMode: block.presentationMode,
                        parseEngine: block.parseEngine
                    ).compactMap { section -> String? in
                        guard case .displayMath(let latex, _) = section else {
                            return nil
                        }
                        return latex
                    }
                }
                #expect(displayLatexes.count == 1)
                #expect(
                    displayLatexes.allSatisfy {
                        AssistantSwiftMathDisplayValidator.canRender(
                            $0,
                            pointSize: AssistantMarkdownAttributedTextRenderer
                                .displayMathBasePointSize
                        )
                    },
                    "a closed live display formula demoted to the Unicode fallback: \(displayLatexes)"
                )
            }

            _ = session.update(content: source, isFinal: true)
            let finalDisplayLatexes = session.renderBlocks.flatMap { block in
                AssistantMarkdownPipeline.renderSections(
                    from: block.renderItem.markdown,
                    usesCompletionLayout: false,
                    presentationMode: block.presentationMode,
                    parseEngine: block.parseEngine
                ).compactMap { section -> String? in
                    guard case .displayMath(let latex, _) = section else {
                        return nil
                    }
                    return latex
                }
            }
            #expect(finalDisplayLatexes.count == 1)
            #expect(
                finalDisplayLatexes.allSatisfy {
                    AssistantSwiftMathDisplayValidator.canRender(
                        $0,
                        pointSize: AssistantMarkdownAttributedTextRenderer
                            .displayMathBasePointSize
                    )
                },
                "finality demoted a closed display formula: \(finalDisplayLatexes)"
            )
        }
    }

    @MainActor
    @Test
    func invalidStreamingFormulaSuffixDoesNotChangeTheHeldFrame() throws {
        let prefix = "对于单位向量 "
        let formatted = prefix + #"\(w \in \mathbb{R}^d"#
        let session = AssistantStreamingMarkdownRenderSession(
            content: formatted,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let textOwner = try #require(block.stableText)
        let initialAttributedText = textOwner.attributedText

        var initialAttachmentCount = 0
        textOwner.attributedText.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: textOwner.attributedText.length)
        ) { value, _, _ in
            if value is NSTextAttachment { initialAttachmentCount += 1 }
        }
        // The unclosed inline formula is held, so only the prose is painted.
        #expect(initialAttachmentCount == 0)

        let invalidTail = formatted + #" \notacommand{z}"#
        let didChangeVisibleContent = session.update(
            content: invalidTail,
            isFinal: false
        )

        #expect(
            !didChangeVisibleContent,
            "an unrenderable source suffix must not emit a visual/haptic revision"
        )
        #expect(session.renderBlocks.first === block)
        #expect(session.renderBlocks.first?.stableText === textOwner)
        #expect(
            textOwner.attributedText === initialAttributedText,
            "the held frame must remain mounted unchanged"
        )
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(!textOwner.attributedText.string.contains("\\"))
        #expect(!textOwner.attributedText.string.contains("…"))
    }

    // MARK: - CJK strong fallback

    @Test
    func strongCJKDirectlyAfterCJKProseNamesItsOwnFallbackFace() throws {
        // With iOS Bold Text on, TextKit reused the body's PingFang Semibold
        // for this span instead of PingFang Heavy, so the bold disappeared.
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("先对每个变量"), .strong("标准化"), .text("。")])
        ])
        let strongFont = AssistantMarkdownStyle.semiboldUIFont(
            matching: AssistantMarkdownStyle.bodyUIFont
        )
        let location = (rendered.string as NSString).range(of: "标准化").location
        let font = try #require(
            rendered.attribute(.font, at: location, effectiveRange: nil) as? UIFont
        )
        let expected = CTFontCreateForString(
            strongFont as CTFont,
            "标准化" as CFString,
            CFRange(location: 0, length: 3)
        ) as UIFont

        #expect(font.fontName == expected.fontName)
        #expect(font.fontName != strongFont.fontName)
        #expect(abs(font.pointSize - strongFont.pointSize) < 0.01)
        var span = NSRange(location: 0, length: 0)
        #expect(rendered.attribute(
            .assistantStrongSpan,
            at: location,
            longestEffectiveRange: &span,
            in: NSRange(location: 0, length: rendered.length)
        ) != nil)
        #expect(span == NSRange(location: location, length: 3))
    }

    @Test
    func strongLatinKeepsTheStrongFontBesidePinnedCJK() throws {
        let rendered = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("使用"), .strong("EAX 寄存器"), .text("。")])
        ])
        let strongFont = AssistantMarkdownStyle.semiboldUIFont(
            matching: AssistantMarkdownStyle.bodyUIFont
        )
        let source = rendered.string as NSString
        let latin = try #require(rendered.attribute(
            .font,
            at: source.range(of: "EAX").location,
            effectiveRange: nil
        ) as? UIFont)
        let cjk = try #require(rendered.attribute(
            .font,
            at: source.range(of: "寄存器").location,
            effectiveRange: nil
        ) as? UIFont)

        #expect(latin.isEqual(strongFont))
        #expect(cjk.fontName != strongFont.fontName)
    }

    @Test
    func mixedScriptStrongLabelStillBecomesAFieldCard() {
        // Pinning splits `GPT-5 模型：` into two font runs; the label must
        // still be the whole strong span.
        let content = AssistantMarkdownAttributedTextRenderer.renderListBodyLine([
            .strong("GPT-5 模型："), .text(" 最新的通用模型。")
        ])
        let presentation = AssistantUnorderedListItemPresentationResolver.resolve(
            content: content,
            taskState: nil
        )

        guard case .fieldCard(let label, let value) = presentation else {
            Issue.record("expected a field card, got \(presentation)")
            return
        }
        #expect(label == "GPT-5 模型")
        #expect(value.string.contains("最新的通用模型"))
    }

}

private func fontWeightValue(_ font: UIFont) -> CGFloat {
    let traits = CTFontCopyTraits(font as CTFont) as NSDictionary
    return traits[kCTFontWeightTrait] as? CGFloat ?? 0
}

@MainActor
private final class RecordingMarkdownURLOpener: AssistantMarkdownURLOpening {
    private(set) var openedURLs: [URL] = []

    func open(_ url: URL) {
        openedURLs.append(url)
    }
}
