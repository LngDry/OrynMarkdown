import Combine
import Foundation
import SwiftUI

/// Owns the identity and parser choice of every visible streaming block.
///
/// SwiftUI must never infer those two values from the latest text value: the
/// source is append-only, but its Markdown interpretation is not. For example,
/// a pipe-delimited paragraph becomes a table only after its divider and first
/// data row arrive. Recomputing identity or parser mode from every chunk makes
/// SwiftUI replace an already visible subtree, which is perceived as a flash.
/// This ledger makes visibility a one-way operation: pending -> visible. Once
/// visible, an item may only append source text; its id and parser mode are
/// permanently locked.
nonisolated final class AssistantStreamingMarkdownRenderLedger {
    private struct RevisionCheckpoint {
        let committedTransport: String
        let committedSource: String
        let visibleItems: [AssistantStreamingMarkdownRenderItem]
        let nextIdentifier: Int
    }

    private var snapshotCache = AssistantStreamingMarkdownSnapshotCache()
    private var cachedCommittedTransport = ""
    private var cachedCommittedSource = ""
    private var visibleItems: [AssistantStreamingMarkdownRenderItem] = []
    private var nextIdentifier = 0
    private(set) var didAcceptLastRevision = true
    private var pendingRevisionCheckpoint: RevisionCheckpoint?
    /// The visible segments of each frozen block, by its index in the
    /// snapshot. A frozen block never changes while the answer only grows,
    /// yet segmenting every one of them again was half of a revision's main
    /// thread time at 16k characters. This is
    /// a memo of a pure function of the block's source and `isFinal`, so a
    /// rolled-back revision or a rewritten source only costs a miss.
    private var frozenBlockSegmentMemo: [BlockSegmentMemo] = []

    func renderItems(
        for content: String,
        isFinal: Bool = false
    ) -> [AssistantStreamingMarkdownRenderItem] {
        // The render session hands over content it already normalized; the
        // manifest builder and the history prewarmer hand over a message's
        // stored content as it is.
        let content = AssistantMarkdownTransportNormalizer
            .normalizingLineEndings(content)
        beginRevision()
        let committed = AssistantMarkdownStreamingPhaseClock.measure(.ledgerNormalization) {
            AssistantStreamingMarkdownSourceCommitter
                .mutableTailCommittedSource(of: content, isFinal: isFinal)
        }
        let committedTransport = committed.transport
        let committedContent = committed.presentation

        let snapshot = AssistantMarkdownStreamingPhaseClock.measure(.snapshot) {
            snapshotCache.snapshot(for: committedContent)
        }
        let candidates = AssistantMarkdownStreamingPhaseClock.measure(.candidates) {
            renderCandidates(from: snapshot, isFinal: isFinal)
        }
        let didAcceptRevision = AssistantMarkdownStreamingPhaseClock.measure(.reconcile) {
            reconcile(with: candidates, isFinal: isFinal)
        }
        didAcceptLastRevision = didAcceptRevision
        if didAcceptRevision {
            cachedCommittedTransport = committedTransport
            cachedCommittedSource = committedContent
        } else {
            pendingRevisionCheckpoint = nil
            restoreSnapshotCacheToAcceptedSource()
        }
        return visibleItems
    }

    /// Parsing and visible TextKit reconciliation form one revision.  The
    /// ledger is allowed to stage a candidate first, but it is not accepted
    /// until the existing visible block graph confirms that every block can
    /// consume it.  Keeping this checkpoint closes the old split-brain state
    /// where source/cache cursors advanced even though the screen stayed on
    /// the previous attributed value.
    private func beginRevision() {
        pendingRevisionCheckpoint = RevisionCheckpoint(
            committedTransport: cachedCommittedTransport,
            committedSource: cachedCommittedSource,
            visibleItems: visibleItems,
            nextIdentifier: nextIdentifier
        )
    }

    func commitLastRevision() {
        pendingRevisionCheckpoint = nil
    }

    func rollbackLastRevision() {
        guard let checkpoint = pendingRevisionCheckpoint else { return }
        cachedCommittedTransport = checkpoint.committedTransport
        cachedCommittedSource = checkpoint.committedSource
        visibleItems = checkpoint.visibleItems
        nextIdentifier = checkpoint.nextIdentifier
        didAcceptLastRevision = false
        pendingRevisionCheckpoint = nil
        restoreSnapshotCacheToAcceptedSource()
    }

    /// The snapshot cache is an implementation detail of the *accepted*
    /// presentation. A rejected parser revision must not leave it pointing at
    /// source that the visible ledger never consumed; otherwise a later
    /// append is diffed from an invisible baseline and can remain hidden until
    /// a terminal/full rebuild.
    private func restoreSnapshotCacheToAcceptedSource() {
        snapshotCache = AssistantStreamingMarkdownSnapshotCache()
        guard !cachedCommittedSource.isEmpty else { return }
        _ = snapshotCache.snapshot(for: cachedCommittedSource)
    }

    private func renderCandidates(
        from snapshot: AssistantStreamingMarkdownSnapshot,
        isFinal: Bool
    ) -> [RenderCandidate] {
        let frozenBlocks = snapshot.frozenMarkdownBlocks
        if frozenBlockSegmentMemo.count > frozenBlocks.count {
            frozenBlockSegmentMemo.removeLast(
                frozenBlockSegmentMemo.count - frozenBlocks.count
            )
        }
        var visibleSegments: [VisibleSegment] = []
        // List nesting runs across blocks: a loose list's child after a
        // blank line is the next snapshot block.
        var nesting = ListNesting()
        for (index, source) in frozenBlocks.enumerated() {
            if frozenBlockSegmentMemo.indices.contains(index) {
                let memo = frozenBlockSegmentMemo[index]
                if memo.isFinal == isFinal,
                   memo.nestingBefore == nesting,
                   AssistantMarkdownUTF8.isEqual(memo.source, source) {
                    visibleSegments.append(contentsOf: memo.segments)
                    nesting = memo.nestingAfter
                    continue
                }
            }
            let nestingBefore = nesting
            let segments = self.visibleSegments(
                of: source,
                isActive: false,
                isFinal: isFinal,
                nesting: &nesting
            )
            let memo = BlockSegmentMemo(
                source: source,
                isFinal: isFinal,
                nestingBefore: nestingBefore,
                nestingAfter: nesting,
                segments: segments
            )
            if frozenBlockSegmentMemo.indices.contains(index) {
                frozenBlockSegmentMemo[index] = memo
            } else {
                frozenBlockSegmentMemo.append(memo)
            }
            visibleSegments.append(contentsOf: segments)
        }
        if !snapshot.activeMarkdown.isEmpty {
            visibleSegments.append(contentsOf: self.visibleSegments(
                of: snapshot.activeMarkdown,
                isActive: true,
                isFinal: isFinal,
                nesting: &nesting
            ))
        }

        var candidates: [RenderCandidate] = []
        candidates.reserveCapacity(visibleSegments.count)
        for segment in visibleSegments {
            let visibleMarkdown = segment.markdown
            let parseEngine: AssistantMarkdownParseEngine
            let candidateIndex = candidates.count
            if visibleItems.indices.contains(candidateIndex) {
                // Parser choice is part of the visible block's immutable
                // identity. Reuse it while the source only appends; apart
                // from avoiding needless full-block parses, this prevents
                // a later heuristic refinement from changing a painted
                // block's interpretation.
                parseEngine = visibleItems[candidateIndex].parseEngine
            } else {
                switch segment.kind {
                case .table:
                    parseEngine = .gfm
                case .ordinary:
                    parseEngine = AssistantMarkdownParseRouter
                        .parseCommittedPresentation(
                            visibleMarkdown
                        )
                        .engine
                }
            }
            // Every rich block uses the same canonical completed parser
            // during streaming, after finalization, and after restoration.
            // Any suffix that is not yet represented by this stable plan is
            // still visible through the session's literal source lane.
            candidates.append(RenderCandidate(
                markdown: visibleMarkdown,
                mode: .completed,
                parseEngine: parseEngine,
                listDepth: segment.listDepth
            ))
        }
        return candidates
    }

    /// The visible Markdown of each segment of one snapshot block, in order;
    /// a segment with nothing to show yet is left out.
    private func visibleSegments(
        of source: String,
        isActive: Bool,
        isFinal: Bool,
        nesting: inout ListNesting
    ) -> [VisibleSegment] {
        var visibleSegments: [VisibleSegment] = []
        for segment in semanticSegments(in: source, isFinal: isFinal, nesting: &nesting) {
            let visibleMarkdown: String?
            switch segment.kind {
            case .ordinary:
                let trimmed = segment.markdown
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isCodeFenceWithoutVisibleBody(trimmed) {
                    // Empty fenced blocks carry no visible model content.
                    // Apply this before active/sealed/final branching so a
                    // closed empty fence followed by another section never
                    // becomes a blank card with only reader/copy controls.
                    visibleMarkdown = nil
                } else if !isFinal,
                   isTableCandidate(trimmed),
                   !AssistantStreamingMarkdownTailClassifier
                       .hasCompleteTableSyntax(in: trimmed) {
                    // A block can become structurally sealed merely
                    // because the next streamed line has started. Do not
                    // let that boundary bypass the table gate: otherwise
                    // the header is painted as prose while the divider is
                    // incomplete, then the same block turns into a table
                    // and all of its lines reflow.
                    visibleMarkdown = nil
                } else {
                    visibleMarkdown = isActive && !segment.isSealed
                        ? visibleActiveMarkdown(segment.markdown, isFinal: isFinal)
                        : trimmed
                }
            case .table:
                visibleMarkdown = visibleTableMarkdown(
                    segment.markdown,
                    isFinal: isFinal,
                    isBeingWritten: isActive && !segment.isSealed
                )
            }

            guard let visibleMarkdown, !visibleMarkdown.isEmpty else { continue }
            visibleSegments.append(VisibleSegment(
                markdown: visibleMarkdown,
                kind: segment.kind,
                listDepth: segment.listDepth
            ))
        }
        return visibleSegments
    }

    private func semanticSegments(
        in markdown: String,
        isFinal: Bool,
        nesting: inout ListNesting
    ) -> [SemanticSegment] {
        structuralSegments(in: markdown, nesting: &nesting).flatMap { source in
            tableSeparatedSegments(
                in: source.markdown,
                isFinal: isFinal,
                isStructurallySealed: source.isSealed,
                listDepth: source.listDepth
            )
        }
    }

    /// A source block can change from one render-section kind into several as
    /// soon as the provider starts a list, quote, table, code fence, or heading
    /// without an optional blank line. Stable render models intentionally do
    /// not replace their already-visible section kind, so split at every real
    /// Markdown container boundary before reconciliation. This keeps a
    /// completed paragraph immutable while allowing the following structure to
    /// appear immediately instead of being swallowed by the paragraph model.
    ///
    /// A list cut out of its parent this way is parsed alone, so its depth
    /// in the answer is lost with that parent: an unordered list under an
    /// ordered item drew at the top level. `nesting` follows the list items
    /// seen so far, and each list segment carries the depth of its first
    /// item (`listDepth`), which the block adds to its items' own levels.
    private func structuralSegments(
        in markdown: String,
        nesting: inout ListNesting
    ) -> [(markdown: String, isSealed: Bool, listDepth: Int)] {
        // Repair only contextual list indentation before container splitting.
        // Once ordered and unordered children become independent render items,
        // their shared parent context is no longer available to the Markdown
        // parser and a dirty first-child indent would be locked on screen.
        let structuralMarkdown = AssistantMarkdownControlNormalizer
            .recoverShallowChildrenOfOrderedItems(in: markdown)
        let lines = structuralMarkdown.components(separatedBy: .newlines)
        var rawSegments: [(source: String, listDepth: Int)] = []
        var bufferedLines: [String] = []
        var bufferedKind: StructuralContainerKind?
        var bufferedListDepth = 0
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        // A fence inside a quote (`> ```python`) is a code block of its own,
        // as the adapter renders it: cut it out with the quote markers
        // removed, so every rule for streamed code applies to it. In the
        // quote's segment it parsed into a quote and a code block, which no
        // one render block can show (2026-10-17).
        var quotedFence = AssistantMarkdownLexicalScanner.FenceTracker()
        var quotedFenceIndentation = 0
        var cutQuotedFence = false
        var isInDisplayMath = false
        var lastUnorderedItemText = ""

        func flushBufferedLines() {
            let kind = bufferedKind
            let depth = bufferedListDepth
            var source = bufferedLines.joined(separator: "\n")
                .trimmingCharacters(in: .newlines)
            bufferedLines.removeAll()
            bufferedKind = nil
            bufferedListDepth = 0
            lastUnorderedItemText = ""
            if kind == .unorderedList || kind == .orderedList {
                source = AssistantMarkdownControlNormalizer
                    .rebaseListBlockForIndependentParsing(source)
            } else {
                source = source.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !source.isEmpty {
                let isList = kind == .unorderedList || kind == .orderedList
                rawSegments.append((source, isList ? depth : 0))
            }
        }

        func append(
            _ rawLine: String,
            as kind: StructuralContainerKind,
            listDepth: Int = 0
        ) {
            // An item further out than the first one here is not in its
            // list: `1. a` / `   - b` / `     1. c` / `2. d` drew `d` beside `c`.
            if let bufferedKind, bufferedKind != kind || listDepth < bufferedListDepth {
                flushBufferedLines()
            }
            if bufferedLines.isEmpty {
                bufferedListDepth = listDepth
            }
            bufferedKind = kind
            bufferedLines.append(rawLine)
        }

        /// A line at the left margin that is not a list item ends every
        /// list; an indented one may still belong to an item, and so may
        /// code and display formulas, which are often written at the margin
        /// inside one.
        func endListsIfUnindented(_ rawLine: String) {
            if ListNesting.indentation(of: rawLine) == 0 {
                nesting.reset()
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let wasInCodeFence = fence.isInsideCodeFence
            if fence.isFence(trimmed) {
                if !wasInCodeFence {
                    flushBufferedLines()
                    bufferedKind = .code
                    bufferedLines.append(rawLine)
                } else {
                    bufferedLines.append(rawLine)
                    flushBufferedLines()
                }
                continue
            }

            if fence.isInsideCodeFence {
                bufferedLines.append(rawLine)
                continue
            }

            if let quoted = Self.withoutQuoteMarkers(rawLine) {
                let wasInQuotedFence = quotedFence.isInsideCodeFence
                let indentation = quoted.prefix { $0 == " " }.count
                let line = String(quoted.dropFirst(
                    wasInQuotedFence ? min(quotedFenceIndentation, indentation) : indentation
                ))
                if quotedFence.isFence(quoted.trimmingCharacters(in: .whitespaces)) {
                    cutQuotedFence = true
                    if wasInQuotedFence {
                        bufferedLines.append(line)
                        flushBufferedLines()
                    } else {
                        flushBufferedLines()
                        bufferedKind = .code
                        bufferedLines.append(line)
                        quotedFenceIndentation = indentation
                    }
                    continue
                }
                if wasInQuotedFence {
                    bufferedLines.append(line)
                    continue
                }
            } else if quotedFence.isInsideCodeFence {
                // The quote ended, and its code with it.
                quotedFence = AssistantMarkdownLexicalScanner.FenceTracker()
                flushBufferedLines()
            }

            let beganInsideDisplayMath = isInDisplayMath
            let displayScan = AssistantMarkdownTransportNormalizer
                .displayMathDelimiterScan(
                    in: rawLine,
                    initiallyInside: isInDisplayMath
                )
            isInDisplayMath = displayScan.isInsideAfterLine
            if beganInsideDisplayMath || displayScan.containsDelimiter {
                if bufferedKind != .math {
                    flushBufferedLines()
                    bufferedKind = .math
                }
                bufferedLines.append(rawLine)
                if !isInDisplayMath {
                    flushBufferedLines()
                }
                continue
            }

            switch Self.structuralToken(for: rawLine) {
            case .blank:
                flushBufferedLines()
            case .heading, .divider:
                endListsIfUnindented(rawLine)
                flushBufferedLines()
                let source = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !source.isEmpty {
                    rawSegments.append((source, 0))
                }
            case .unorderedListItem(let item):
                append(
                    rawLine,
                    as: .unorderedList,
                    listDepth: nesting.enterItem(at: ListNesting.indentation(of: rawLine))
                )
                lastUnorderedItemText = AssistantMarkdownInlineParser.renderText(item.content)
            case .orderedListItem:
                append(
                    rawLine,
                    as: .orderedList,
                    listDepth: nesting.enterItem(at: ListNesting.indentation(of: rawLine))
                )
            case .quote:
                endListsIfUnindented(rawLine)
                append(rawLine, as: .quote)
            case .tableRow:
                endListsIfUnindented(rawLine)
                append(rawLine, as: .table)
            case .paragraph(let line):
                if isPotentialTableHeader(line) {
                    // Providers commonly omit the leading `|` from data rows
                    // even when the header/divider use outer pipes. Keep that
                    // loose row in the same pending table container so the
                    // whole table becomes visible atomically once its first
                    // data row arrives. This also captures a just-started `|`
                    // header before the tokenizer has enough cells to call it
                    // a table; exposing that prefix as text would later morph
                    // an already-visible section into a table and flash.
                    endListsIfUnindented(rawLine)
                    append(rawLine, as: .table)
                } else if bufferedKind == .unorderedList,
                   shouldContinueUnorderedListItem(lastUnorderedItemText) {
                    bufferedLines.append(rawLine)
                    lastUnorderedItemText += " \(line)"
                } else if bufferedKind == .orderedList {
                    // The canonical parser treats an unindented continuation
                    // after an ordered item as part of that item.
                    bufferedLines.append(rawLine)
                } else {
                    // Only its first line says which item a paragraph is in.
                    if bufferedKind != .paragraph { endListsIfUnindented(rawLine) }
                    append(rawLine, as: .paragraph)
                }
            case .codeFence:
                break
            }
        }
        flushBufferedLines()

        guard rawSegments.count > 1 || (cutQuotedFence && rawSegments.count == 1) else {
            // A block inside a list item still has its indentation.
            return [(
                AssistantMarkdownControlNormalizer
                    .rebaseListBlockForIndependentParsing(structuralMarkdown)
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                false,
                rawSegments.first?.listDepth ?? 0
            )]
        }
        return rawSegments.enumerated().map { index, segment in
            (segment.source, index < rawSegments.count - 1, segment.listDepth)
        }
    }

    /// The tokenizer's reading of a line, which knows `- ` and `1. ` only:
    /// a list written with `*`, `+` or `1)` is cut out of its parent like any
    /// other, or its items would run into the line before them.
    private static func structuralToken(for rawLine: String) -> AssistantMarkdownLineToken {
        let token = AssistantMarkdownLineTokenizer.token(for: rawLine)
        guard case .paragraph(let line) = token else { return token }
        if line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return AssistantMarkdownLineTokenizer.token(for: "- " + line.dropFirst(2))
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if (1...9).contains(digits.count), line.dropFirst(digits.count).hasPrefix(") ") {
            return AssistantMarkdownLineTokenizer
                .token(for: digits + "." + line.dropFirst(digits.count + 1))
        }
        return token
    }

    /// The line's content after its quote markers (`>`, `> `, `>>`, up to
    /// three spaces before each), or nil for a line outside a quote.
    private static func withoutQuoteMarkers(_ line: String) -> Substring? {
        var rest = Substring(line)
        var isQuoted = false
        while true {
            let afterSpaces = rest.drop { $0 == " " }
            guard rest.count - afterSpaces.count <= 3,
                  afterSpaces.first == ">" else { break }
            rest = afterSpaces.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            isQuoted = true
        }
        return isQuoted ? rest : nil
    }

    private func shouldContinueUnorderedListItem(_ content: String) -> Bool {
        guard let lastCharacter = content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .last else {
            return false
        }
        return !"。！？.!?".contains(lastCharacter)
    }

    private enum StructuralContainerKind: Equatable {
        case paragraph
        case unorderedList
        case orderedList
        case quote
        case table
        case code
        case math
    }

    private func tableSeparatedSegments(
        in markdown: String,
        isFinal: Bool,
        isStructurallySealed: Bool,
        listDepth: Int
    ) -> [SemanticSegment] {
        let lines = markdown.components(separatedBy: .newlines)
        guard let tableStart = potentialTableStart(in: lines, isFinal: isFinal) else {
            return [SemanticSegment(
                markdown: markdown,
                kind: .ordinary,
                isSealed: isStructurallySealed,
                listDepth: listDepth
            )]
        }

        var segments: [SemanticSegment] = []
        let prefix = lines[..<tableStart]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty {
            segments.append(SemanticSegment(
                markdown: prefix,
                kind: .ordinary,
                isSealed: true,
                listDepth: listDepth
            ))
        }

        let table = lines[tableStart...]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !table.isEmpty {
            segments.append(SemanticSegment(
                markdown: table,
                kind: .table,
                isSealed: isStructurallySealed,
                listDepth: 0
            ))
        }
        return segments
    }

    private func potentialTableStart(
        in lines: [String],
        isFinal: Bool
    ) -> Int? {
        for line in AssistantMarkdownLexicalScanner.lines(
            of: lines.joined(separator: "\n")
        ) {
            guard !line.isFence,
                  !line.isInsideCodeFence,
                  isPotentialTableHeader(line.trimmed) else { continue }

            let index = line.index
            let tail = lines[index...].joined(separator: "\n")
            if AssistantStreamingMarkdownTailClassifier.hasTableHeaderAndDivider(in: tail) {
                return index
            }

            // While the candidate header is still the final source line, keep
            // it pending for one more line. This prevents an optional table
            // header from first appearing as a paragraph and then becoming a
            // table when its divider arrives.
            if index == lines.index(before: lines.endIndex), !isFinal {
                return index
            }
        }
        return nil
    }

    private func isPotentialTableHeader(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        if line.hasPrefix("|") {
            // Preserve the existing one-token lookahead for an outer-pipe
            // table header while it is still arriving.
            return true
        }

        // A TeX norm such as `$\|w\|_2 = 1$` contains two vertical-bar
        // characters but no Markdown columns. Counting raw pipes promoted the
        // whole paragraph to a pending table, removed its already-visible
        // render candidate, and made the atomic ledger reject that revision
        // and every later append. Count only real Markdown delimiters outside
        // explicit math, inline code, and backslash escapes.
        var delimiterCount = 0
        var index = line.startIndex
        var codeFenceLength: Int?
        var dollarDelimiterLength: Int?
        var slashMathCloser: Character?

        func runLength(of character: Character, from start: String.Index) -> Int {
            var cursor = start
            var count = 0
            while cursor < line.endIndex, line[cursor] == character {
                count += 1
                cursor = line.index(after: cursor)
            }
            return count
        }

        func advance(_ count: Int) {
            for _ in 0..<count where index < line.endIndex {
                index = line.index(after: index)
            }
        }

        while index < line.endIndex {
            let character = line[index]

            if let activeCodeFenceLength = codeFenceLength {
                if character == "`" {
                    let length = runLength(of: "`", from: index)
                    advance(length)
                    if length == activeCodeFenceLength {
                        codeFenceLength = nil
                    }
                } else {
                    advance(1)
                }
                continue
            }

            if let activeDollarDelimiterLength = dollarDelimiterLength {
                if character == "$" {
                    let length = runLength(of: "$", from: index)
                    advance(length)
                    if length == activeDollarDelimiterLength {
                        dollarDelimiterLength = nil
                    }
                } else {
                    advance(1)
                }
                continue
            }

            if let activeSlashMathCloser = slashMathCloser {
                if character == "\\" {
                    let next = line.index(after: index)
                    if next < line.endIndex, line[next] == activeSlashMathCloser {
                        advance(2)
                        slashMathCloser = nil
                        continue
                    }
                }
                advance(1)
                continue
            }

            if character == "`" {
                let length = runLength(of: "`", from: index)
                codeFenceLength = length
                advance(length)
                continue
            }
            if character == "$" {
                let length = min(runLength(of: "$", from: index), 2)
                dollarDelimiterLength = length
                advance(length)
                continue
            }
            if character == "\\" {
                let next = line.index(after: index)
                if next < line.endIndex {
                    if line[next] == "(" {
                        slashMathCloser = ")"
                    } else if line[next] == "[" {
                        slashMathCloser = "]"
                    }
                    // `\|` is TeX/escaped text, never a table delimiter.
                    advance(2)
                    continue
                }
            }
            if character == "|" {
                delimiterCount += 1
                if delimiterCount >= 2 { return true }
            }
            advance(1)
        }
        return false
    }

    @discardableResult
    private func reconcile(
        with candidates: [RenderCandidate],
        isFinal _: Bool
    ) -> Bool {
        var reconciled: [AssistantStreamingMarkdownRenderItem] = []
        reconciled.reserveCapacity(max(candidates.count, visibleItems.count))
        var encounteredStreamingRevision = false

        for (index, candidate) in candidates.enumerated() {
            if encounteredStreamingRevision,
               visibleItems.indices.contains(index) {
                reconciled.append(visibleItems[index])
                continue
            }
            if visibleItems.indices.contains(index) {
                let existing = visibleItems[index]
                if AssistantStreamingMarkdownSourceCommitter.isAppendOnlyRevision(
                    from: existing.markdown,
                    to: candidate.markdown
                ) {
                    reconciled.append(AssistantStreamingMarkdownRenderItem(
                        id: existing.id,
                        markdown: candidate.markdown,
                        presentationMode: existing.presentationMode,
                        parseEngine: existing.parseEngine,
                        listDepth: existing.listDepth
                    ))
                } else if index == visibleItems.count - 1,
                          AssistantStreamingMarkdownSourceCommitter
                            .isBoundedMutableTailRevision(
                                from: existing.markdown,
                                to: candidate.markdown
                            ) {
                    // Only the final visible block is provisional. A closer
                    // may turn its literal `$`, `\(`, emphasis marker, or
                    // partial TeX into canonical attributed output. Replace
                    // that one block in place; every preceding block keeps
                    // both its source and reference identity.
                    reconciled.append(AssistantStreamingMarkdownRenderItem(
                        id: existing.id,
                        markdown: candidate.markdown,
                        presentationMode: candidate.mode,
                        parseEngine: candidate.parseEngine,
                        listDepth: existing.listDepth
                    ))
                } else {
                    // A parser disagreement is never a visible event, including
                    // terminal handoff. Freeze this block and every following
                    // block; `isFinal` is not permission to repair painted UI.
                    encounteredStreamingRevision = true
                    AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
                    reconciled.append(existing)
                }
                continue
            }

            guard !encounteredStreamingRevision else { continue }
            reconciled.append(AssistantStreamingMarkdownRenderItem(
                id: makeIdentifier(),
                markdown: candidate.markdown,
                presentationMode: candidate.mode,
                parseEngine: candidate.parseEngine,
                listDepth: candidate.listDepth
            ))
        }

        if reconciled.count < visibleItems.count {
            encounteredStreamingRevision = true
            reconciled.append(contentsOf: visibleItems.dropFirst(reconciled.count))
        }

        // Commit the entire ledger revision atomically. Partially committing
        // early blocks while freezing a later one would make the visible
        // graph describe neither the old nor the new source. More
        // importantly, callers must be able to distinguish a painted revision
        // from one that was merely parsed so their transport cursor cannot run
        // ahead of the UI.
        guard !encounteredStreamingRevision else { return false }
        visibleItems = reconciled
        return true
    }

    private func visibleActiveMarkdown(
        _ markdown: String,
        isFinal: Bool
    ) -> String? {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !isFinal else { return trimmed }

        if isTableCandidate(trimmed) {
            return visibleTableMarkdown(
                trimmed,
                isFinal: isFinal,
                isBeingWritten: true
            )
        }

        if isCodeFenceWithoutVisibleBody(trimmed) {
            // An opening fence is structural transport, not visible code.
            // Publishing it creates a zero-height horizontal ScrollView whose
            // cached ideal height may survive after body bytes arrive. Wait
            // for the first non-whitespace body byte, then create the stable
            // code owner once with a real intrinsic height.
            return nil
        }

        if isIncompleteHeadingPrefix(trimmed)
            || isIncompleteCodeFencePrefix(trimmed)
            || isIncompleteDivider(trimmed) {
            return nil
        }

        // A structurally empty `1.` is either an outline seed that
        // normalization removes once a bullet follows it, or an item whose
        // body has not arrived. `startsWithListMarker` needs the space after
        // the marker, so it used to pass as ordinary content and be painted;
        // the next revision then deleted a painted block, which the
        // append-only ledger rejects -- for every later revision, freezing the
        // answer until it was reopened. Only the marker waits; nothing after
        // it exists yet. A bare number waits too: it may still become that
        // marker, and a digit painted as prose and then withdrawn for `1.`
        // was a refused revision (one more character tells them apart).
        if trimmed.range(of: #"^\d+[.)]?$"#, options: .regularExpression) != nil {
            return nil
        }

        // A lone backslash starts an escape, `\(` or `\[`, and only the next
        // character says which. Painted, it was a text block with nothing
        // visible in it; when `\[` then became a display formula still
        // waiting for its body, the fresh parse had no block there, and the
        // ledger refused every frame until the formula had content -- 29 of
        // the 33 refusal runs left on the phone corpus.
        if trimmed == "\\" {
            return nil
        }

        // The same for a quote line that holds only its marker (`>`), or a
        // marker and a bare list marker (`> -`, `> 1.`). A fresh parse puts a
        // lone `>` in a block of its own and, once the line's text arrives,
        // folds it back into the quote above -- deleting a painted block, so
        // the ledger refused every later revision: 375 and 930 refusals in
        // two answers, each frozen until it finished. Hold only that line.
        // A marker and one or two backticks may still become a fence, which
        // is cut out of the quote (`structuralSegments`), as a lone `` ` ``
        // waits at the top level.
        if trimmed.hasPrefix(">") {
            let quoteLines = trimmed.components(separatedBy: .newlines)
            if let last = quoteLines.last,
               last.range(
                   of: #"^\s*(?:>\s*)+(?:(?:[-*+]|\d+[.)])\s*|`{1,2})?$"#,
                   options: .regularExpression
               ) != nil {
                let stable = quoteLines.dropLast().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return stable.isEmpty ? nil : stable
            }
        }

        if startsWithListMarker(trimmed) {
            let lines = trimmed.components(separatedBy: .newlines)
            if let activeLine = lines.last,
               isStableStreamingListLine(activeLine)
                || (lines.count > 1
                    && isStableStreamingContinuationLine(activeLine)) {
                // Ordinary bullets and ordered items cannot later become a
                // field card. Stream their active line immediately instead of
                // withholding a potentially long sentence until the provider
                // emits its next newline.
                return trimmed
            }
            guard lines.count > 1 else { return nil }
            let stableLines = lines.dropLast()
            let stable = stableLines.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return stable.isEmpty ? nil : stable
        }

        return trimmed
    }

    private func isStableStreamingListLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let body: String
        if let ordered = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
            body = String(trimmed[ordered.upperBound...])
        } else if let marker = ["- ", "* ", "+ "].first(where: trimmed.hasPrefix) {
            body = String(trimmed.dropFirst(marker.count))
        } else {
            return false
        }
        let text = body.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }

        // A body of only `*`, `_`, `-` or `+` is the start of emphasis or
        // of a nested marker; nothing says which yet. `- *` parses as an
        // item holding an empty nested item, the list model never removes an
        // item it has shown, and the next item's text then filled that
        // phantom at nesting level 1: most of the 82 answers that settled
        // unlike their reopen had a bold-led item mis-indented this way.
        // A body of only backticks (`- ``, `- **``) is a code span with no
        // text yet: shown, the empty item read as a continuation of the
        // item above, which lost its code font for a frame.
        if text.allSatisfy({ "*_-+`".contains($0) }) { return false }

        // A body of only `\` is the start of an escape or a formula such as
        // `\(\dfrac…`: painted as an empty item, then withdrawn while the
        // formula waited for its body (a refused revision).
        if text == "\\" { return false }

        // Strong emphasis is handled by the source committer. Once the body
        // is nonempty, later bytes can only append to this bullet; no list
        // item is ever promoted to a card container.
        return true
    }

    /// A continuation line of the last item (`1. **标题**⏎   正文…`). It used
    /// to wait until the next line began, and trimming hid its own newline,
    /// so a one-line paragraph stayed invisible until the list ended: 114
    /// characters of a Qwen answer appeared at once when the next heading
    /// arrived. Once its first character cannot open a block of its own --
    /// a nested marker, a fence, a formula, a table, a quote, a heading --
    /// later bytes can only extend that paragraph, as with a marker line's
    /// body. The item's bullet or card was locked when its first line showed.
    private func isStableStreamingContinuationLine(_ line: String) -> Bool {
        guard let first = line.trimmingCharacters(in: .whitespaces).first else {
            return false
        }
        if first.isASCII, first.isNumber { return false }
        return !"-*+>#|`~$\\<=_[".contains(first)
    }

    /// A streaming table is visible once it has a header, a divider and a
    /// row. A new row that is still only `|` plus openers parses as a
    /// paragraph after the table, which no table model holds: the whole card
    /// list went to the fallback renderer with a stray `|` under it until the
    /// first cell byte arrived. Like a body-less `1.`, only that row waits.
    private func visibleTableMarkdown(
        _ markdown: String,
        isFinal: Bool,
        isBeingWritten: Bool
    ) -> String? {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isFinal else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        let lineCount = lines.count
        if isBeingWritten {
            holdUnfinishedAlignedCell(in: &lines)
        }
        if lines.count > 1, let last = lines.last,
           isTableRowWithoutText(last, isBeingWritten: isBeingWritten)
            || (isBeingWritten && lines.count > 2 && isOnlyACellWithInnerPipes(last)) {
            lines.removeLast()
        }
        let table = lines.joined(separator: "\n")
        return AssistantStreamingMarkdownTailClassifier.hasCompleteTableSyntax(
            in: table,
            isLastLineWhole: !isBeingWritten || lines.count < lineCount
        ) ? table : nil
    }

    /// A cell of a right-aligned or centred column waits until it is written.
    /// Drawn as it arrives, every character would push the ones before it to
    /// the left; whole, it appears where it stays. Other columns grow at
    /// their end as before, and a finished row or table never waits.
    private func holdUnfinishedAlignedCell(in lines: inout [String]) {
        guard lines.count > 2, let row = lines.last,
              let shape = AssistantMarkdownTableShape(header: lines[0], divider: lines[1]),
              let divider = AssistantMarkdownTableLineScanner
                .dividerAlignments(in: lines[1]),
              AssistantMarkdownTableRenderModel
                .usesComparisonLayout(columnCount: divider.count),
              divider.contains(where: { $0 == .center || $0 == .right }) else {
            return
        }
        var cellStart = row.startIndex
        var column = -1 - shape.piecesBeforeFirstColumn(in: row)
        for end in cellDelimiters(in: row) + [row.endIndex] {
            defer {
                if end < row.endIndex { cellStart = row.index(after: end) }
            }
            column += 1
            guard divider.indices.contains(column),
                  divider[column] == .center || divider[column] == .right else {
                continue
            }
            // A pipe after an odd backtick may turn out to be inside a code
            // span, and the cell not to have ended there.
            let backticks = row[cellStart..<end].reduce(into: 0) { count, character in
                if character == "`" { count += 1 }
            }
            guard end == row.endIndex || !backticks.isMultiple(of: 2) else { continue }
            let held = String(row[..<cellStart])
            if held.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            } else {
                lines[lines.count - 1] = held.trimmingCharacters(in: .whitespaces)
            }
            return
        }
    }

    /// The pipes of `row` that end a cell once the parser has its formulas:
    /// those of `$|x|$` do not, and the ledger's source still has them raw.
    private func cellDelimiters(in row: String) -> [String.Index] {
        let parsed = AssistantMarkdownTransportNormalizer
            .protectingFormulas(inTableRow: row)
        let pipes = row.indices.filter { row[$0] == "|" }
        let parsedPipes = parsed.indices.filter { parsed[$0] == "|" }
        guard pipes.count == parsedPipes.count else {
            return AssistantMarkdownLexicalScanner.tableDelimiterIndices(in: row)
        }
        let delimiters = Set(
            AssistantMarkdownLexicalScanner.tableDelimiterIndices(in: parsed)
        )
        return zip(pipes, parsedPipes).filter { delimiters.contains($1) }.map(\.0)
    }

    /// `| $|x|$ |`: a row that so far is one cell with pipes of its own, in a
    /// formula or a code span. The table normalizer escapes those once a
    /// second cell makes the line a table row for sure; until then cmark
    /// cuts the row at them, and the pieces were withdrawn a cell later.
    private func isOnlyACellWithInnerPipes(_ row: String) -> Bool {
        let delimiters = cellDelimiters(in: row)
        var isEscaped = false
        var pipeCount = 0
        for character in row {
            if character == "|", !isEscaped { pipeCount += 1 }
            isEscaped = character == "\\" && !isEscaped
        }
        guard pipeCount > delimiters.count else { return false }
        var cellStart = row.startIndex
        var isBlank: [Bool] = []
        for end in delimiters + [row.endIndex] {
            isBlank.append(row[cellStart..<end].allSatisfy(\.isWhitespace))
            if end < row.endIndex { cellStart = row.index(after: end) }
        }
        // Outside the outer pipes there is no cell, blank or not.
        if isBlank.first == true { isBlank.removeFirst() }
        if isBlank.last == true { isBlank.removeLast() }
        return isBlank.count < 2
    }

    /// `|`, `| `, `` | ` ``, `| **`: a row whose first cell has no text yet.
    /// While the row is being written, blank cells before its first text
    /// (`| | `) wait as well, or an empty row would show first.
    private func isTableRowWithoutText(_ line: String, isBeingWritten: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return false }
        let openers = isBeingWritten ? "`*_~|" : "`*_~"
        return trimmed.dropFirst().allSatisfy { character in
            character.isWhitespace || openers.contains(character)
        }
    }

    private func isTableCandidate(_ content: String) -> Bool {
        guard let firstLine = content.components(separatedBy: .newlines).first else {
            return false
        }
        return firstLine.trimmingCharacters(in: .whitespaces).hasPrefix("|")
    }

    private func startsWithListMarker(_ content: String) -> Bool {
        guard let firstLine = content.components(separatedBy: .newlines).first else {
            return false
        }
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix("- ")
            || line.hasPrefix("* ")
            || line.hasPrefix("+ ")
            || line.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil
    }

    private func isIncompleteHeadingPrefix(_ content: String) -> Bool {
        guard let firstLine = content.components(separatedBy: .newlines).first else {
            return false
        }
        let line = firstLine.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("#") else { return false }
        return line.allSatisfy { $0 == "#" || $0.isWhitespace }
    }

    private func isIncompleteCodeFencePrefix(_ content: String) -> Bool {
        let line = content.components(separatedBy: .newlines).first ?? content
        return line == "`" || line == "``"
    }

    private func isCodeFenceWithoutVisibleBody(_ content: String) -> Bool {
        var lines = content.components(separatedBy: .newlines)
        guard let firstLine = lines.first,
              AssistantMarkdownTextScanner.isCodeFence(
                  firstLine.trimmingCharacters(in: .whitespaces)
              ) else {
            return false
        }

        lines.removeFirst()
        if let lastLine = lines.last,
           AssistantMarkdownTextScanner.isCodeFence(
               lastLine.trimmingCharacters(in: .whitespaces)
           ) {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func isIncompleteDivider(_ content: String) -> Bool {
        content == "-" || content == "--" || content == "---"
    }

    private func makeIdentifier() -> String {
        defer { nextIdentifier += 1 }
        return "assistant-streaming-ledger-\(nextIdentifier)"
    }

    private struct SemanticSegment {
        let markdown: String
        let kind: SemanticKind
        let isSealed: Bool
        let listDepth: Int
    }

    private enum SemanticKind {
        case ordinary
        case table
    }

    private struct RenderCandidate {
        let markdown: String
        let mode: AssistantMarkdownPresentationMode
        let parseEngine: AssistantMarkdownParseEngine
        let listDepth: Int
    }

    private struct VisibleSegment {
        let markdown: String
        let kind: SemanticKind
        let listDepth: Int
    }

    private struct BlockSegmentMemo {
        let source: String
        let isFinal: Bool
        let nestingBefore: ListNesting
        let nestingAfter: ListNesting
        let segments: [VisibleSegment]
    }

    /// The list items an answer is inside at a point of its source, as the
    /// indentation of each one's marker, outermost first. An item more
    /// indented than the last one is its child, as the line tokenizer and
    /// the parsers read it; one at or left of it closes it.
    struct ListNesting: Equatable {
        private var markerIndentations: [Int] = []

        /// The depth of an item whose marker is at `indentation`, which it
        /// then becomes the innermost item of.
        mutating func enterItem(at indentation: Int) -> Int {
            while let last = markerIndentations.last, last >= indentation {
                markerIndentations.removeLast()
            }
            let depth = markerIndentations.count
            markerIndentations.append(indentation)
            return depth
        }

        mutating func reset() {
            markerIndentations.removeAll()
        }

        /// Columns of leading space, a tab counting four.
        static func indentation(of line: String) -> Int {
            var width = 0
            for character in line {
                if character == " " {
                    width += 1
                } else if character == "\t" {
                    width += 4
                } else {
                    break
                }
            }
            return width
        }
    }
}
