import Foundation

enum AssistantMarkdownParser {
    nonisolated static func parse(_ content: String) -> [AssistantMarkdownBlock] {
        AssistantMarkdownParseRouter.parse(content).blocks
    }

}
