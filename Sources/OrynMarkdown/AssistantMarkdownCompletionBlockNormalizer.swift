import Foundation

/// Keeps parsed block identity stable between streaming and completion.
/// Structural emphasis must come from explicit Markdown syntax, not guesses
/// based on text that arrives later in the response.
enum AssistantMarkdownCompletionBlockNormalizer {
    nonisolated static func normalize(_ blocks: [AssistantMarkdownBlock]) -> [AssistantMarkdownBlock] {
        blocks
    }
}
