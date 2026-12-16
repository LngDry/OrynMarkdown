import Foundation

nonisolated enum AssistantMarkdownParseEngine: Equatable, Sendable {
    case gfm
    case legacy
}

struct AssistantMarkdownParseResult: Equatable {
    let engine: AssistantMarkdownParseEngine
    let blocks: [AssistantMarkdownBlock]
}

enum AssistantMarkdownParseRouter {
    nonisolated static func parse(_ content: String) -> AssistantMarkdownParseResult {
        let source = normalizedGFMSource(content)
        return parseByRecoveringIndividualBlocks(source)
    }

    /// Parses one already-visible render block with the engine selected when
    /// that block first became visible. Streaming source may gain syntax that
    /// would make the automatic router choose a different compatibility path;
    /// changing engines at that point reparses and reflows painted glyphs.
    nonisolated static func parse(
        _ content: String,
        using engine: AssistantMarkdownParseEngine
    ) -> AssistantMarkdownParseResult {
        let source = normalizedGFMSource(content)

        switch engine {
        case .gfm:
            return .init(
                engine: .gfm,
                blocks: AssistantGFMMarkdownAdapter.adapt(source).blocks
            )
        case .legacy:
            return parseByRecoveringIndividualBlocks(source)
        }
    }

    /// Parses source that has already crossed the streaming presentation
    /// boundary. This route is intentionally non-inferential: explicit math
    /// delimiters are protected for CommonMark, but ordinary visible prose is
    /// never reclassified as math by a downstream layer.
    /// - Parameter usesDiskCache: false for a streamed revision of a block,
    ///   whose source is still growing and is never asked for again.
    nonisolated static func parseCommittedPresentation(
        _ content: String,
        usesDiskCache: Bool = true
    ) -> AssistantMarkdownParseResult {
        parseByRecoveringIndividualBlocks(
            normalizedCommittedPresentationGFMSource(
                content,
                usesDiskCache: usesDiskCache
            )
        )
    }

    nonisolated static func parseCommittedPresentation(
        _ content: String,
        using engine: AssistantMarkdownParseEngine,
        usesDiskCache: Bool = true
    ) -> AssistantMarkdownParseResult {
        let source = normalizedCommittedPresentationGFMSource(
            content,
            usesDiskCache: usesDiskCache
        )
        switch engine {
        case .gfm:
            return .init(
                engine: .gfm,
                blocks: AssistantGFMMarkdownAdapter.adapt(source).blocks
            )
        case .legacy:
            return parseByRecoveringIndividualBlocks(source)
        }
    }

    nonisolated static func parseNormalized(_ content: String) -> AssistantMarkdownParseResult {
        parseByRecoveringIndividualBlocks(content)
    }

    /// GFM is the only primary parser. Compatibility parsing is scoped to the
    /// smallest blank-line-delimited block, so one damaged provider fragment
    /// cannot switch the semantic interpretation of the whole response.
    nonisolated private static func parseByRecoveringIndividualBlocks(
        _ source: String
    ) -> AssistantMarkdownParseResult {
        let sourceBlocks = recoverySourceBlocks(in: source)
        let looseBulletRecoveryIndex = singleLooseBulletRecoveryIndex(
            in: sourceBlocks
        )
        var usedRecovery = false
        var blocks: [AssistantMarkdownBlock] = []

        for (index, sourceBlock) in sourceBlocks.enumerated() {
            let adaptation = AssistantGFMMarkdownAdapter.adapt(sourceBlock)
            let convertsThisLooseBullet = index == looseBulletRecoveryIndex
            let requiresRecovery = convertsThisLooseBullet
                || AssistantGFMMarkdownFallback.requiresLegacyFallback(
                    source: sourceBlock,
                    adaptation: adaptation
                )
            guard requiresRecovery else {
                blocks.append(contentsOf: adaptation.blocks)
                continue
            }

            usedRecovery = true
            AssistantMarkdownRenderDiagnostics.recordBlockRecovery()
            // The GFM source intentionally omits heuristic boundary repair.
            // Run that repair only after this individual block has proven it
            // needs compatibility recovery -- but not formula inference again:
            // `sourceBlock` already carries protected math.
            let legacy = AssistantLegacyMarkdownParser.parseRecoveredBlock(sourceBlock)
            let recovered = legacyBlocksForPresentation(
                legacy,
                convertsSingleListItem: convertsThisLooseBullet
                    || AssistantGFMMarkdownFallback
                        .convertsSingleUnseparatedListItemToParagraph(in: sourceBlock)
            )
            if recovered.isEmpty,
               !sourceBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AssistantMarkdownRenderDiagnostics.recordPlainTextRecovery()
                blocks.append(.recoveryText(sourceBlock))
            } else {
                blocks.append(contentsOf: recovered)
            }
        }

        return .init(engine: usedRecovery ? .legacy : .gfm, blocks: blocks)
    }

    /// A lone bullet between two blank-line-delimited prose blocks is a common
    /// provider shorthand for a label. Context belongs to the router, but the
    /// repair itself still applies only to that one candidate block. Requiring
    /// exactly one list candidate avoids flattening real lists that happen to
    /// be separated by explanatory paragraphs.
    nonisolated private static func singleLooseBulletRecoveryIndex(
        in sourceBlocks: [String]
    ) -> Int? {
        let candidates = sourceBlocks.indices.filter { index in
            let blocks = AssistantGFMMarkdownAdapter.adapt(sourceBlocks[index]).blocks
            guard blocks.count == 1,
                  case .unorderedList(let items) = blocks[0] else {
                return false
            }
            return items.count == 1
                && items[0].indentationLevel == 0
                && items[0].taskState == nil
        }

        guard candidates.count == 1,
              let index = candidates.first,
              index > sourceBlocks.startIndex,
              index < sourceBlocks.index(before: sourceBlocks.endIndex) else {
            return nil
        }
        return index
    }

    /// Blank lines are the conservative recovery boundary. Fenced code and
    /// display math own their internal blank lines; all other adjacent source
    /// lines stay in one candidate so tables, lists, quotes and setext headings
    /// remain intact.
    nonisolated private static func recoverySourceBlocks(in source: String) -> [String] {
        var result: [String] = []
        var lines: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var isInsideDisplayMath = false

        func flush() {
            let block = lines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lines.removeAll(keepingCapacity: true)
            if !block.isEmpty { result.append(block) }
        }

        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                lines.append(line)
            } else if !fence.isInsideCodeFence {
                let beganInsideDisplayMath = isInsideDisplayMath
                let displayScan = AssistantMarkdownTransportNormalizer
                    .displayMathDelimiterScan(
                        in: line,
                        initiallyInside: isInsideDisplayMath
                    )
                isInsideDisplayMath = displayScan.isInsideAfterLine

                if beganInsideDisplayMath || displayScan.containsDelimiter {
                    lines.append(line)
                } else if trimmed.isEmpty, !isInsideDisplayMath {
                    flush()
                } else {
                    lines.append(line)
                }
            } else if trimmed.isEmpty {
                // Code fences own their internal whitespace verbatim.
                lines.append(line)
            } else {
                lines.append(line)
            }
        }
        flush()
        return result
    }

    nonisolated private static func legacyBlocksForPresentation(
        _ blocks: [AssistantMarkdownBlock],
        convertsSingleListItem: Bool
    ) -> [AssistantMarkdownBlock] {
        guard convertsSingleListItem else {
            return blocks
        }

        return blocks.map { block in
            guard case .unorderedList(let items) = block,
                  items.count == 1,
                  let item = items.first,
                  item.indentationLevel == 0,
                  item.taskState == nil else {
                return block
            }
            return .paragraph(item.content)
        }
    }

    nonisolated private static func normalizedGFMSource(_ content: String) -> String {
        let transported = AssistantMarkdownTransportNormalizer
            .normalizeForMarkdownParsing(content)
        let normalizedTable = AssistantMarkdownTableNormalizer.normalize(transported)
        return AssistantMarkdownControlNormalizer
            .normalizeForGFM(normalizedTable)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Memoized to disk: this chain is several full-text scans, and its
    /// result is a plain, unstyled string with no typography/environment
    /// dependency (see `AssistantMarkdownNormalizedSourceDiskCache`'s own
    /// documentation for why that makes it safe to persist across launches,
    /// unlike a rendered/attributed cache). The cache is consulted on the
    /// history cold-start path and when streaming creates a block. A
    /// streamed update of a block passes `usesDiskCache: false`: it used to
    /// read a file on the main thread and write another for every revision,
    /// none of which a reopen ever asks for.
    nonisolated private static func normalizedCommittedPresentationGFMSource(
        _ content: String,
        usesDiskCache: Bool = true
    ) -> String {
        let diskCache = usesDiskCache
            ? AssistantMarkdownNormalizedSourceDiskCache.hostConfigured
            : nil
        if let cached = diskCache?.normalizedContent(forSourceContent: content) {
            return cached
        }
        let transported = AssistantMarkdownTransportNormalizer
            .normalizeCommittedPresentationForMarkdownParsing(content)
        let normalizedTable = AssistantMarkdownTableNormalizer.normalize(transported)
        let normalized = AssistantMarkdownControlNormalizer
            .normalizeForGFM(normalizedTable)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        diskCache?.insert(normalized, forSourceContent: content)
        return normalized
    }
}
