import Foundation

enum AssistantMarkdownRenderBlockNormalizer {
    nonisolated static func normalize(_ blocks: [AssistantMarkdownBlock]) -> [AssistantMarkdownBlock] {
        // A blank line ends an ordered-list item in the presentation model.
        // Preserve the following paragraph as a root-level block so wrapped
        // prose does not inherit the number column's hanging indentation.
        blocks
    }
}
