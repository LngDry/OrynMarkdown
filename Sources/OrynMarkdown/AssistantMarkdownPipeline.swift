import Foundation

@_spi(OrynHost) public enum AssistantMarkdownPipeline {
    public nonisolated static let cacheVersion = "markdown-pipeline-v91-table-column-alignment"

    /// A fingerprint, not the content itself. `AssistantMarkdownRenderCache`
    /// looks this up on every `body` evaluation of every rendered message, so
    /// embedding full message text here would mean hashing (via `NSString`'s
    /// own hashing) and copying the entire source on every frame. The box
    /// stored under this key keeps the real content for collision
    /// verification, matching `AssistantCompletedMarkdownPreRenderPlanCache`.
    nonisolated static func cacheKey(
        forNormalizedContent content: String,
        usesCompletionLayout: Bool,
        presentationMode: AssistantMarkdownPresentationMode,
        parseEngine: AssistantMarkdownParseEngine? = nil
    ) -> NSString {
        let engineComponent = parseEngine.map { engine in
            switch engine {
            case .gfm: "gfm"
            case .legacy: "legacy"
            }
        } ?? "automatic"
        var fingerprint: UInt64 = 14_695_981_039_346_656_037
        for byte in content.utf8 {
            fingerprint ^= UInt64(byte)
            fingerprint &*= 1_099_511_628_211
        }
        return "\(cacheVersion):\(usesCompletionLayout ? "completion-layout" : "streaming-layout"):\(presentationMode.cacheComponent):\(engineComponent):\(content.utf8.count):\(String(fingerprint, radix: 16))" as NSString
    }

    nonisolated static func normalizeForParsing(_ content: String) -> String {
        AssistantMarkdownControlNormalizer.normalize(
            AssistantMarkdownTableNormalizer.normalize(
                AssistantMarkdownTransportNormalizer.normalizeForMarkdownParsing(content)
            )
        )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func visibleText(from content: String) -> String {
        AssistantMarkdownPlainTextRenderer.render(from: content)
    }

    /// The blocks of a completed answer, as a reopen parses it.
    public nonisolated static func parseBlocks(
        fromCompleted content: String
    ) -> [AssistantMarkdownBlock] {
        parseBlocks(from: content)
    }

    nonisolated static func parseBlocks(
        from content: String,
        presentationMode: AssistantMarkdownPresentationMode = .completed,
        parseEngine: AssistantMarkdownParseEngine? = nil
    ) -> [AssistantMarkdownBlock] {
        let presentationSource = presentationMode == .completed
            ? AssistantMarkdownTransportNormalizer
                .repairTerminalPendingMathForPresentation(content)
            : content
        let normalized = AssistantMarkdownControlNormalizer
            .normalizeProviderArtifactsForPresentation(
                presentationSource,
                repairsDanglingStrongOnFinalLine: presentationMode == .completed
            )
        if let parseEngine {
            return AssistantMarkdownParseRouter.parse(
                normalized,
                using: parseEngine
            ).blocks
        }
        return AssistantMarkdownParseRouter.parse(normalized).blocks
    }

    /// Parses a render-ledger source that is already normalized for visible
    /// presentation. Unlike `parseBlocks`, this must not perform a second
    /// delimiter-free math inference pass or terminally rewrite its prefix.
    /// - Parameter usesDiskCache: false for a streamed revision of a block;
    ///   see `AssistantMarkdownParseRouter.parseCommittedPresentation`.
    nonisolated static func parseCommittedPresentationBlocks(
        from content: String,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        usesDiskCache: Bool = true
    ) -> [AssistantMarkdownBlock] {
        let normalized = AssistantMarkdownControlNormalizer
            .normalizeProviderArtifactsForPresentation(
                content,
                repairsDanglingStrongOnFinalLine: false
            )
        if let parseEngine {
            return AssistantMarkdownParseRouter.parseCommittedPresentation(
                normalized,
                using: parseEngine,
                usesDiskCache: usesDiskCache
            ).blocks
        }
        return AssistantMarkdownParseRouter
            .parseCommittedPresentation(normalized, usesDiskCache: usesDiskCache)
            .blocks
    }

    nonisolated static func renderSections(
        from content: String,
        usesCompletionLayout: Bool = true,
        presentationMode: AssistantMarkdownPresentationMode = .completed,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        storesResult: Bool = true
    ) -> [AssistantMarkdownRenderSection] {
        renderSections(
            fromNormalizedContent: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            storesResult: storesResult
        )
    }

    nonisolated static func renderSectionItems(
        from content: String,
        usesCompletionLayout: Bool = true,
        presentationMode: AssistantMarkdownPresentationMode = .completed,
        parseEngine: AssistantMarkdownParseEngine? = nil
    ) -> [AssistantMarkdownRenderSectionItem] {
        AssistantMarkdownRenderCache.shared.sectionItems(
            forNormalizedContent: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine
        )
    }

    nonisolated static func renderSections(
        fromNormalizedContent content: String,
        usesCompletionLayout: Bool = true,
        presentationMode: AssistantMarkdownPresentationMode = .completed,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        storesResult: Bool = true
    ) -> [AssistantMarkdownRenderSection] {
        AssistantMarkdownRenderCache.shared.sections(
            forNormalizedContent: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            storesResult: storesResult
        )
    }

    nonisolated static func streamingSnapshot(from content: String) -> AssistantStreamingMarkdownSnapshot {
        streamingSnapshot(fromNormalizedContent: AssistantMarkdownTransportNormalizer
            .normalizeForMarkdownParsing(content)
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func streamingSnapshot(
        fromNormalizedContent content: String
    ) -> AssistantStreamingMarkdownSnapshot {
        AssistantStreamingMarkdownSnapshotBuilder.snapshot(from: content)
    }

}

private extension AssistantMarkdownPresentationMode {
    nonisolated var cacheComponent: String {
        switch self {
        case .streaming:
            "streaming"
        case .streamingGFM:
            "streaming-gfm"
        case .completed:
            "completed"
        }
    }
}
