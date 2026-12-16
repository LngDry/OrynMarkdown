import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownPresentationPlannerTests {
    @Test
    func keepsQualifyingFieldListAsListWhileStreaming() {
        let blocks: [AssistantMarkdownBlock] = [
            .unorderedList([
                [.text("元编程：生成代码。")],
                [.text("RAII：管理资源。")],
                [.text("模板：泛型计算。")]
            ])
        ]

        #expect(
            AssistantMarkdownPresentationPlanner.plan(blocks, mode: .streaming) == blocks
        )
    }

    @Test
    func completedFieldListNeverChangesIntoACard() {
        let blocks: [AssistantMarkdownBlock] = [
            .unorderedList([
                [.text("元编程：生成代码。")],
                [.text("RAII：管理资源。")],
                [.text("模板：泛型计算。")]
            ])
        ]

        #expect(
            AssistantMarkdownPresentationPlanner.plan(blocks, mode: .completed) == blocks
        )
    }

    @Test
    func doesNotConvertNestedOrIncompleteFieldLists() {
        let nested: [AssistantMarkdownBlock] = [
            .unorderedList([
                AssistantMarkdownUnorderedItem(content: [.text("元编程：生成代码。")], indentationLevel: 1),
                AssistantMarkdownUnorderedItem(content: [.text("RAII：管理资源。")], indentationLevel: 1),
                AssistantMarkdownUnorderedItem(content: [.text("模板：泛型计算。")], indentationLevel: 1)
            ])
        ]
        let incomplete: [AssistantMarkdownBlock] = [
            .unorderedList([
                [.text("元编程：生成代码。")],
                [.text("RAII：管理资源。")]
            ])
        ]

        #expect(AssistantMarkdownPresentationPlanner.plan(nested, mode: .completed) == nested)
        #expect(AssistantMarkdownPresentationPlanner.plan(incomplete, mode: .completed) == incomplete)
    }
}
