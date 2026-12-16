import Foundation

@_spi(OrynHost) public nonisolated enum AssistantMarkdownInline: Equatable, Sendable {
    case text(String)
    // Leaf cases remain for source compatibility with the legacy recovery
    // parser. The GFM adapter emits recursive cases whenever formatting nests.
    case strong(String)
    case emphasis(String)
    case strikethrough(String)
    case inlineCode(String)
    case link(text: String, url: String)
    case strongChildren([AssistantMarkdownInline])
    case emphasisChildren([AssistantMarkdownInline])
    case strikethroughChildren([AssistantMarkdownInline])
    case linkChildren([AssistantMarkdownInline], url: String)
    case inlineMath(String)
    case displayMath(String)
}

@_spi(OrynHost) public nonisolated enum AssistantMarkdownTaskState: Equatable, Sendable {
    case unchecked
    case checked
}

@_spi(OrynHost) public nonisolated struct AssistantMarkdownOrderedItem: Equatable, Sendable {
    public let number: Int
    public let content: [AssistantMarkdownInline]
    public let indentationLevel: Int

    nonisolated init(number: Int, content: [AssistantMarkdownInline], indentationLevel: Int = 0) {
        self.number = number
        self.content = content
        self.indentationLevel = indentationLevel
    }
}

@_spi(OrynHost) public nonisolated struct AssistantMarkdownUnorderedItem: Equatable, Sendable {
    public let content: [AssistantMarkdownInline]
    public let indentationLevel: Int
    public let taskState: AssistantMarkdownTaskState?

    nonisolated init(
        content: [AssistantMarkdownInline],
        indentationLevel: Int = 0,
        taskState: AssistantMarkdownTaskState? = nil
    ) {
        self.content = content
        self.indentationLevel = indentationLevel
        self.taskState = taskState
    }
}

@_spi(OrynHost) public nonisolated struct AssistantMarkdownQuoteLine: Equatable, Sendable {
    public let content: [AssistantMarkdownInline]
    public let indentationLevel: Int

    nonisolated init(content: [AssistantMarkdownInline], indentationLevel: Int = 0) {
        self.content = content
        self.indentationLevel = indentationLevel
    }
}
