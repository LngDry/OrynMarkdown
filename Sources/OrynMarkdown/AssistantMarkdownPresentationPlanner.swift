import Foundation

nonisolated enum AssistantMarkdownPresentationMode: Equatable, Sendable {
    case streaming
    case streamingGFM
    case completed
}

/// Keeps presentation faithful to the syntax AST. In particular, an
/// unordered list is never reinterpreted as a table after it has appeared.
/// The render-section layer may choose a stable presentation for each
/// individual list item without changing the block's semantic identity.
enum AssistantMarkdownPresentationPlanner {
    nonisolated static func plan(
        _ blocks: [AssistantMarkdownBlock],
        mode _: AssistantMarkdownPresentationMode
    ) -> [AssistantMarkdownBlock] {
        blocks
    }
}
