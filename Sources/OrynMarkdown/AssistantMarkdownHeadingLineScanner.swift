import Foundation

enum AssistantMarkdownHeadingLineScanner {
    nonisolated static func heading(from line: String) -> AssistantMarkdownLineToken? {
        guard let heading = parseHeading(line) else {
            return nil
        }
        return .heading(heading)
    }

    nonisolated private static func parseHeading(_ line: String) -> AssistantMarkdownBlock? {
        let markerCount = line.prefix { $0 == "#" }.count
        guard markerCount > 0,
              markerCount <= 6 else {
            return nil
        }
        let remainder = line.dropFirst(markerCount)
        let titleText: String

        if remainder.first == " " {
            titleText = String(remainder.dropFirst())
        } else if markerCount >= 2, !remainder.isEmpty {
            titleText = String(remainder)
        } else {
            return nil
        }

        let title = AssistantMarkdownInlineParser.cleanBlockText(titleText)
        guard !title.isEmpty else {
            return nil
        }
        return .heading(level: min(markerCount, 3), text: title)
    }
}
