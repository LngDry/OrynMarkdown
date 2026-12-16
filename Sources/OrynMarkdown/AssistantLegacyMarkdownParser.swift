import Foundation

enum AssistantLegacyMarkdownParser {
    nonisolated static func parse(_ content: String) -> [AssistantMarkdownBlock] {
        AssistantMarkdownRenderBlockNormalizer.normalize(
            AssistantMarkdownASTParser.parse(content).blocks
        )
    }

    nonisolated static func parseNormalized(_ content: String) -> [AssistantMarkdownBlock] {
        AssistantMarkdownRenderBlockNormalizer.normalize(
            AssistantMarkdownASTParser.parseNormalized(content).blocks
        )
    }

    /// Parses one block the router has already normalized for GFM, with its
    /// math protected by transport markers, when that block needs
    /// compatibility recovery.
    ///
    /// `parse` normalizes from scratch, and its delimiter-free formula
    /// inference then re-wraps TeX that is already inside the markers: the
    /// nested markers leak as raw TeX, lost subscripts and split formulas.
    /// Repeat every other pass -- the
    /// committed-presentation transport form is idempotent here -- plus the
    /// boundary recovery that GFM deliberately skipped.
    nonisolated static func parseRecoveredBlock(_ content: String) -> [AssistantMarkdownBlock] {
        let normalized = AssistantMarkdownControlNormalizer.normalize(
            AssistantMarkdownTableNormalizer.normalize(
                AssistantMarkdownTransportNormalizer
                    .normalizeCommittedPresentationForMarkdownParsing(content)
            )
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return parseNormalized(normalized)
    }
}
