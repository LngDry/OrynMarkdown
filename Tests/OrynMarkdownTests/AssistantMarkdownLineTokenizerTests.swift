import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownLineTokenizerTests {
    @Test
    func tokenizesBlankLines() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "   ") == .blank)
    }

    @Test
    func tokenizesCodeFencesWithLanguage() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "```swift") == .codeFence(language: "swift"))
        #expect(AssistantMarkdownLineTokenizer.token(for: "~~~json") == .codeFence(language: "json"))
        #expect(AssistantMarkdownLineTokenizer.token(for: "```") == .codeFence(language: nil))
    }

    @Test
    func tokenizesMarkdownTables() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "| 模块 | 作用 |") == .tableRow(
            cells: ["模块", "作用"],
            isDivider: false
        ))
        #expect(AssistantMarkdownLineTokenizer.token(for: "| --- | :---: |") == .tableRow(
            cells: ["---", ":---:"],
            isDivider: true
        ))
    }

    @Test
    func tokenizesBlockDividersBeforeListItems() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "---") == .divider)
        #expect(AssistantMarkdownLineTokenizer.token(for: "***") == .divider)
        #expect(AssistantMarkdownLineTokenizer.token(for: "___") == .divider)
    }

    @Test
    func tokenizesHeadingsAndKeepsHashTagsAsParagraphs() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "# 标题") == .heading(.heading(level: 1, text: "标题")))
        #expect(AssistantMarkdownLineTokenizer.token(for: "###标题") == .heading(.heading(level: 3, text: "标题")))
        #expect(AssistantMarkdownLineTokenizer.token(for: "#DeepSeek 标签") == .paragraph("#DeepSeek 标签"))
    }

    @Test
    func tokenizesOrderedAndUnorderedListItems() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "1. 明确目标") == .orderedListItem(
            AssistantMarkdownOrderedItem(number: 1, content: [.text("明确目标")])
        ))
        #expect(AssistantMarkdownLineTokenizer.token(for: "- 总结文章") == .unorderedListItem([
            .text("总结文章")
        ]))
        #expect(AssistantMarkdownLineTokenizer.token(for: "• 总结文章") == .unorderedListItem([
            .text("总结文章")
        ]))
    }

    @Test
    func tokenizesQuotes() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "> 重点说明") == .quote([
            .text("重点说明")
        ]))
    }

    @Test
    func tokenizesOrdinaryDashSentencesAsParagraphs() {
        #expect(AssistantMarkdownLineTokenizer.token(for: "API-key 和 2 - 1 都不是列表") == .paragraph(
            "API-key 和 2 - 1 都不是列表"
        ))
    }
}
