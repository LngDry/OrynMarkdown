import Foundation
import OrynMarkdownManifest

@_spi(OrynHost) public nonisolated enum AssistantMarkdownRenderManifestBuilder {
    public static func make(for content: String) -> MarkdownRenderManifest? {
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let items = ledger.renderItems(for: content, isFinal: true)
        guard !items.isEmpty else { return nil }

        let commits = items.map { item in
            let parsed = AssistantMarkdownParseRouter.parseCommittedPresentation(
                item.markdown,
                using: item.parseEngine
            )
            return MarkdownRenderCommit(
                id: item.id,
                source: item.markdown,
                parserSource: parserSource(for: parsed),
                presentationKind: presentationKind(for: parsed.blocks),
                listDepth: item.listDepth > 0 ? item.listDepth : nil
            )
        }
        return MarkdownRenderManifest(
            rendererVersion: AssistantMarkdownPipeline.cacheVersion,
            content: content,
            commits: commits
        )
    }

    static func renderItems(
        from manifest: MarkdownRenderManifest,
        content: String
    ) -> [AssistantStreamingMarkdownRenderItem]? {
        guard manifest.isCompatible(
            with: content,
            rendererVersion: AssistantMarkdownPipeline.cacheVersion
        ) else {
            AssistantMarkdownRenderDiagnostics.recordManifestValidationFailure()
            return nil
        }
        return manifest.commits.map { commit in
            AssistantStreamingMarkdownRenderItem(
                id: commit.id,
                markdown: commit.source,
                presentationMode: .completed,
                parseEngine: commit.parserSource == .gfm ? .gfm : .legacy,
                listDepth: commit.listDepth ?? 0
            )
        }
    }

    private static func parserSource(
        for result: AssistantMarkdownParseResult
    ) -> MarkdownRenderCommitSource {
        if result.blocks.contains(where: { block in
            if case .recoveryText = block { return true }
            return false
        }) {
            return .plainTextRecovery
        }
        return result.engine == .gfm ? .gfm : .legacyRecovery
    }

    private static func presentationKind(
        for blocks: [AssistantMarkdownBlock]
    ) -> MarkdownRenderPresentationKind {
        guard blocks.count == 1, let block = blocks.first else { return .text }
        switch block {
        case .displayMath: return .displayMath
        case .unorderedList: return .unorderedList
        case .orderedList: return .orderedList
        case .quote: return .quote
        case .divider: return .divider
        case .code: return .code
        case .table: return .table
        case .heading, .richHeading, .paragraph, .recoveryText: return .text
        }
    }
}
