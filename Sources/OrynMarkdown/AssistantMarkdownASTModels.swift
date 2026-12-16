import Foundation

struct AssistantMarkdownDocument: Equatable {
    let blocks: [AssistantMarkdownBlock]
}

@_spi(OrynHost) public enum AssistantMarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case richHeading(level: Int, content: [AssistantMarkdownInline])
    case paragraph([AssistantMarkdownInline])
    case recoveryText(String)
    case displayMath(String)
    case unorderedList([AssistantMarkdownUnorderedItem])
    case orderedList([AssistantMarkdownOrderedItem])
    case quote([AssistantMarkdownQuoteLine])
    case divider
    case code(language: String?, content: String)
    case table(AssistantMarkdownTable)
}

@_spi(OrynHost) public nonisolated struct AssistantMarkdownTable: Equatable, Sendable {
    public let headers: [[AssistantMarkdownInline]]
    public let rows: [AssistantMarkdownTableRow]
}

@_spi(OrynHost) public nonisolated struct AssistantMarkdownTableRow: Equatable, Sendable {
    public let cells: [[AssistantMarkdownInline]]
}
