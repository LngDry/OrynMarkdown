import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantGFMMarkdownAdapterTests {
    @Test
    func mapsNestedInlineFormattingWithoutControlMarkers() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            "Use **bold _italic_** and `code`."
        )

        #expect(blocks == [
            .paragraph([
                .text("Use "),
                .strongChildren([
                    .text("bold "),
                    .emphasis("italic")
                ]),
                .text(" and "),
                .inlineCode("code"),
                .text(".")
            ])
        ])
    }

    @Test
    func recoversTexCommandsThatGFMPreviouslyMistookForEmphasis() {
        let source = #"中心化公式：\bar{x}_j = \frac{1}{n}\sum_{i=1}^{n} X_{ij}。"#
        let attributed = AssistantMarkdownAttributedTextRenderer.render(
            AssistantGFMMarkdownAdapter.parse(source)
        )
        let rendered = AssistantMarkdownAttributedTextRenderer.visibleString(
            attributed
        )

        #expect(rendered.contains("x"))
        #expect(rendered.contains("1⁄n"))
        #expect(rendered.contains("∑"))
        #expect(!rendered.contains(#"\bar"#))
        #expect(!rendered.contains(#"\frac"#))
        #expect(!rendered.contains(#"\sum"#))
    }

    @Test
    func ordinaryEmphasisAndUnderscoresKeepTheirExistingSemantics() {
        let source = #"普通 *强调文字*、snake_case 与 C:\Users\Notes 保持原样。"#

        #expect(AssistantGFMMarkdownAdapter.parse(source) == [
            .paragraph([
                .text("普通 "),
                .emphasis("强调文字"),
                .text(#"、snake_case 与 C:\Users\Notes 保持原样。"#)
            ])
        ])
    }

    @Test
    func mapsFencedCodeWithoutRewritingItsContents() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            "```python\n# keep | and *\nprint(1)\n```"
        )

        #expect(blocks == [
            .code(language: "python", content: "# keep | and *\nprint(1)")
        ])
    }

    @Test
    func mapsNestedTaskListWithIndentation() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            - [x] done
              - child
            """
        )
        #expect(blocks == [
            .unorderedList([
                .init(content: [.text("done")], taskState: .checked),
                .init(content: [.text("child")], indentationLevel: 1)
            ])
        ])
    }

    @Test
    func mapsGFMTableWithInlineCodePipe() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            | Name | Value |
            | --- | --- |
            | A | `x\\|y` |
            """
        )

        #expect(blocks == [
            .table(.init(
                headers: [[.text("Name")], [.text("Value")]],
                rows: [.init(cells: [[.text("A")], [.inlineCode("x|y")]])]
            ))
        ])
    }

    @Test
    func mapsOrderedListWithSourceNumbers() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            3. third
            4. fourth
            """
        )

        #expect(blocks == [
            .orderedList([
                .init(number: 3, content: [.text("third")]),
                .init(number: 4, content: [.text("fourth")])
            ])
        ])
    }

    @Test
    func preservesNestedOrderedListDepth() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            1. parent
               1. child
            2. sibling
            """
        )

        #expect(blocks == [
            .orderedList([
                .init(number: 1, content: [.text("parent")]),
                .init(number: 1, content: [.text("child")], indentationLevel: 1),
                .init(number: 2, content: [.text("sibling")])
            ])
        ])
    }

    @Test
    func preservesMixedNestedListsInsteadOfDroppingTheirChildren() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            1. 监督学习
               - 有标签数据，学习输入与输出映射。
            2. 无监督学习
               - 仅利用数据内部结构。
            """
        )

        #expect(blocks == [
            .orderedList([
                .init(number: 1, content: [.text("监督学习")])
            ]),
            .unorderedList([
                .init(
                    content: [.text("有标签数据，学习输入与输出映射。")],
                    indentationLevel: 1
                )
            ]),
            .orderedList([
                .init(number: 2, content: [.text("无监督学习")])
            ]),
            .unorderedList([
                .init(
                    content: [.text("仅利用数据内部结构。")],
                    indentationLevel: 1
                )
            ])
        ])
    }

    @Test
    func normalizesDirtySiblingBulletsIntroducedByAnOrderedLabel() {
        let source = """
        4. **多读经典书籍：**
        - 《C++ Primer》
          - 《Effective Modern C++》
          - 《The C++ Programming Language》
          - 《Effective STL》
        5. **实践项目：** 编写小型工具。
        """
        let normalized = AssistantMarkdownControlNormalizer
            .normalizeProviderArtifactsForPresentation(source)
        let blocks = AssistantGFMMarkdownAdapter.parse(normalized)
        let bullets = blocks.compactMap { block -> [AssistantMarkdownUnorderedItem]? in
            guard case .unorderedList(let items) = block else { return nil }
            return items
        }.flatMap { $0 }

        #expect(bullets.count == 4)
        #expect(Set(bullets.map(\.indentationLevel)) == [1])
        #expect(bullets.map {
            AssistantMarkdownInlineParser.renderText($0.content)
        } == [
            "《C++ Primer》",
            "《Effective Modern C++》",
            "《The C++ Programming Language》",
            "《Effective STL》"
        ])
    }

    @Test
    func softWrappedNestedListTextFlowsWithoutArtificialHangingIndent() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            2. 适配性极强的视觉框架
               - 外框采用超椭圆，
                 适合作为应用图标。
            """
        )

        let nestedText = blocks.compactMap { block -> String? in
            guard case .unorderedList(let items) = block,
                  let item = items.first else {
                return nil
            }
            return AssistantMarkdownInlineParser.renderText(item.content)
        }.first

        #expect(nestedText == "外框采用超椭圆， 适合作为应用图标。")
        #expect(nestedText?.contains("\n") == false)
    }

    @Test
    func explicitMarkdownLineBreakStillProducesANewline() {
        let blocks = AssistantGFMMarkdownAdapter.parse("第一行  \n第二行")
        let rendered = AssistantMarkdownAttributedTextRenderer.render(blocks)

        #expect(rendered.string == "第一行\n第二行")
    }

    @Test
    func trimsFencePaddingAndNormalizesLanguageDirectives() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            ```py linenos
            let value = 1
            ```
            """
        )

        #expect(blocks == [
            .code(language: "python", content: "let value = 1")
        ])
    }

    @Test
    func mapsQuoteAndDividerAsStructuralBlocks() {
        let blocks = AssistantGFMMarkdownAdapter.parse(
            """
            > quoted **text**

            ---
            """
        )

        #expect(blocks == [
            .quote([.init(content: [.text("quoted "), .strong("text")])]),
            .divider
        ])
    }
}
