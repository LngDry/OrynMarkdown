import OrynMarkdownManifest
import SwiftUI
import UIKit

/// The package's entry point: one Markdown answer, drawn while it streams
/// and after it is done.
///
/// Give it the whole text received so far on every update, with `isFinal`
/// false while the answer is still arriving and true once it is complete.
/// The text only grows: each update must start with the previous one
/// (append-only; to rewrite an answer, show a new view). Formulas (`$…$`,
/// `$$…$$`, `\(…\)`, `\[…\]`), tables, code blocks, lists and quotes are
/// held back until they can be drawn without being taken back.
///
/// The other public pieces are settings read from the environment
/// (`assistantCodeTheme`, `assistantCodeReader`,
/// `assistantCodeBlockSurface`), the fenced blocks the app draws itself
/// (`assistantContentBlocks`) and `MarkdownRevealPreference`. Everything
/// marked `@_spi(OrynHost)` is the Oryn app's own hooks and measurement and
/// may change without notice.
public struct AssistantMarkdownDocumentTextView: View {
    let content: String
    let isFinal: Bool
    let manifest: MarkdownRenderManifest?
    /// Characters of this message's tail the page window asks for. `nil`
    /// renders the whole message, which is what every message except the
    /// page's oldest one gets.
    let visibleTailCharacterCount: Int?
    let onVisibleContentReady: () -> Void
    /// Called while streaming whenever a revision changes what is drawn --
    /// not on every transport byte: a partial word, delimiter or TeX control
    /// word can arrive without producing a new glyph. The host decides what
    /// to do with it (Oryn plays its stream haptic).
    let onStreamingVisibleUpdate: @MainActor @Sendable () -> Void

    @StateObject private var renderSession: AssistantStreamingMarkdownRenderSession
    @State private var finalizedPresentationContent: String?
    /// The fade mode's state for this answer; nil for one that was complete
    /// when its view appeared, or with the mode off.
    @State private var revealScope: AssistantMarkdownRevealScope?

    private var renderInput: AssistantMarkdownDocumentRenderInput {
        AssistantMarkdownDocumentRenderInput(
            content: content,
            isFinal: isFinal
        )
    }

    /// - Parameters:
    ///   - content: The answer's Markdown received so far.
    ///   - isFinal: Whether the answer is complete.
    ///   - manifest: A render manifest saved from an earlier render of the
    ///     same text, which lets a reopened answer skip its planning.
    ///   - visibleTailCharacterCount: Draws only this many characters from
    ///     the end of the answer (a paged list's oldest message); nil draws
    ///     all of it.
    ///   - onVisibleContentReady: Called once the first content is drawn.
    ///   - onStreamingVisibleUpdate: Called while streaming whenever an
    ///     update changes what is drawn.
    public init(
        content: String,
        isFinal: Bool,
        manifest: MarkdownRenderManifest? = nil,
        visibleTailCharacterCount: Int? = nil,
        onVisibleContentReady: @escaping () -> Void,
        onStreamingVisibleUpdate: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.content = content
        self.isFinal = isFinal
        self.manifest = manifest
        self.visibleTailCharacterCount = visibleTailCharacterCount
        self.onVisibleContentReady = onVisibleContentReady
        self.onStreamingVisibleUpdate = onStreamingVisibleUpdate
        // The fade mode applies to an answer that is streaming when its
        // view appears: its new text fades in,
        // and a display formula waits until written to be unveiled whole.
        let isRevealing = !isFinal && AssistantMarkdownReveal.timing != nil
        _renderSession = StateObject(
            wrappedValue: AssistantStreamingMarkdownRenderSession(
                content: content,
                isFinal: isFinal,
                // The render session keeps stable reference identity for
                // paragraphs, lists, tables, quotes, and code blocks, so the
                // active block refines in place instead of waiting in the
                // literal tail for a blank-line seal. Closed math still
                // commits atomically and raw TeX stays private through the
                // literal safety gate.
                manifest: manifest,
                previewsUnfinishedDisplayMath: !isRevealing
            )
        )
        _finalizedPresentationContent = State(
            initialValue: isFinal ? content : nil
        )
        // An answer already partly written when its view appears -- a
        // conversation opened mid-stream -- shows that part as it is.
        _revealScope = State(
            initialValue: isRevealing
                ? AssistantMarkdownRevealScope(startsInBaseline: content.utf16.count > 160)
                : nil
        )
    }

    public var body: some View {
        let displayablePendingLiteralTail = renderSession
            .displayablePendingLiteralTail
        let lastRenderBlock = renderSession.renderBlocks.last
        let coalescesPendingLiteralTail =
            AssistantPendingMathPlaceholderLayout.shouldCoalesce(
                displayableTail: displayablePendingLiteralTail,
                lastBlockHasTextOwner: lastRenderBlock?.stableText != nil
            )
        let separatePendingLiteralTail = coalescesPendingLiteralTail
            ? ""
            : displayablePendingLiteralTail
        let hasVisibleContent = !renderSession.renderBlocks.isEmpty
            || !separatePendingLiteralTail.isEmpty

        AssistantMarkdownRenderBlockStack(
            blocks: renderSession.renderBlocks,
            lastRenderBlockID: lastRenderBlock?.id,
            openTailBlockID: isFinal ? nil : lastRenderBlock?.id,
            displayablePendingLiteralTail: displayablePendingLiteralTail,
            coalescesPendingLiteralTail: coalescesPendingLiteralTail,
            separatePendingLiteralTail: separatePendingLiteralTail,
            visibleTailCharacterCount: visibleTailCharacterCount
        )
        .environment(\.assistantMarkdownRevealScope, revealScope)
        .transaction { transaction in
            transaction.animation = nil
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(
            for: AssistantMarkdownVisibleLayoutMilestone?.self
        ) { geometry in
            guard hasVisibleContent, geometry.size.height > 0 else {
                return nil
            }
            if isFinal {
                // `isFinal` belongs to the parent row and can change one
                // SwiftUI pass before the render session applies its
                // synchronous canonical final projection. Do not release the
                // hot terminal draft merely because the old projection still
                // has a non-zero height. Including the exact final content in
                // the milestone also guarantees a callback when streaming
                // and final layouts happen to have the same height.
                guard finalizedPresentationContent == content else {
                    return nil
                }
                // Quantize away subpixel noise while retaining every real
                // TextKit height refinement for restored completed answers.
                return AssistantMarkdownVisibleLayoutMilestone(
                    roundedHeight: geometry.size.height.rounded(),
                    finalizedContent: content
                )
            }
            // Streaming content already has a frame-coalesced scroll path; it
            // only needs the first visible-layout milestone here.
            return AssistantMarkdownVisibleLayoutMilestone(
                roundedHeight: 1,
                finalizedContent: nil
            )
        } action: { completedLayoutMilestone in
            guard completedLayoutMilestone != nil else { return }
            onVisibleContentReady()
        }
        .onChange(of: renderInput) { _, newInput in
            updateSession(
                content: newInput.content,
                isFinal: newInput.isFinal
            )
        }
    }

    private func updateSession(content: String, isFinal: Bool) {
        revealScope?.endBaseline()
        if !isFinal, finalizedPresentationContent != nil {
            finalizedPresentationContent = nil
        }
        // Transport progress and visual progress are deliberately different:
        // a partial TeX control word can receive bytes without producing a new
        // valid glyph. Report only a revision accepted by the primary ledger
        // or its genuinely unrenderable literal fallback.
        let onStreamingVisibleUpdate = self.onStreamingVisibleUpdate
        let didChangeVisibleContent = renderSession.scheduleUpdate(
            content: content,
            isFinal: isFinal,
            completion: { result in
                guard !isFinal, result.didChangeVisibleContent else { return }
                onStreamingVisibleUpdate()
            }
        )
        if !isFinal, didChangeVisibleContent {
            onStreamingVisibleUpdate()
        }
        if isFinal {
            // Final updates are applied synchronously by the render session.
            // Publishing this token afterwards creates a true
            // render-then-layout acknowledgement for the transfer store.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                finalizedPresentationContent = content
            }
        }
    }
}

private struct AssistantMarkdownDocumentRenderInput: Equatable {
    let content: String
    let isFinal: Bool
}

nonisolated enum AssistantCompletedMarkdownLayoutPolicy {
    /// The blocks a folded answer shows for a given budget: the tail, taken
    /// backwards until the budget is met, so the end of the answer -- the part
    /// the timeline opens on -- is always the part that is present.
    static func visibleTailStartIndex(
        blockLengths: [Int],
        characterBudget: Int
    ) -> Int {
        guard !blockLengths.isEmpty else { return 0 }
        var total = 0
        var index = blockLengths.count
        while index > 0 {
            total += blockLengths[index - 1]
            index -= 1
            if total >= characterBudget { break }
        }
        return index
    }
}

#if DEBUG
/// Cheap stand-in for "the mounted block set may have changed", so the census
/// never makes the render path pay for being observed.
private struct AssistantMarkdownBlockCensusKey: Equatable {
    var blockCount: Int
    var visibleTailCharacterCount: Int?
}
#endif

private struct AssistantMarkdownRenderBlockStack: View {
    let blocks: [AssistantStreamingMarkdownRenderBlock]
    let lastRenderBlockID: String?
    /// The block a streamed answer is still writing, whose display
    /// equations may still grow; `nil` once the answer is final.
    let openTailBlockID: String?
    let displayablePendingLiteralTail: String
    let coalescesPendingLiteralTail: Bool
    let separatePendingLiteralTail: String
    /// Characters of this message's tail to render, counted from its end.
    /// `nil` renders the whole message.
    let visibleTailCharacterCount: Int?

    #if DEBUG
    @State private var censusKey = UUID()
    #endif

    var body: some View {
        // Always a plain `VStack`. This used to be a `LazyVStack` for long
        // completed answers, and a lazy container reports a height
        // extrapolated from the rows it currently holds -- measured
        // as exactly `94*104 + 93*10 = 10,706` against a true 15,924, and
        // 50,211 elsewhere. A keyboard inset change re-materializes a
        // different set, the total moves by thousands of points, the legal
        // maximum content offset moves with it, and UIKit clamps the viewport
        // to that new maximum. The clamp is a scroll-view invariant, so
        // nothing downstream of the height can prevent it.
        //
        // Every block present here is really laid out, so the height is
        // exact and nothing re-materializes behind it. What bounds the cost is
        // how much of the answer is present at all: a folded answer starts at
        // its tail -- the part the timeline opens on -- and only ever grows,
        // on an explicit tap. Growth cannot make the content shorter, so the
        // clamp has nothing to fire on.
        //
        // Measured A/B behind this: rendering a 16,088 character answer
        // eagerly made its visible-layout milestone fire once instead of seven
        // times over forty seconds, and the answer stopped being thrown -- at
        // the cost of 6x the frames over 25ms and twice the memory, which is
        // what folding is for.
        VStack(
            alignment: .leading,
            spacing: 0
        ) {
            content
        }
        #if DEBUG
        // Keyed on two integers, never on `visibleBlocks`. Reading that runs
        // `visibleTailStartIndex`, which grapheme-counts every block, and a
        // device trace has already cost this project its frame rate once by
        // doing real work on a per-body-pass path. The count itself is taken
        // inside the action, which runs only when one of the two moves.
        .onChange(
            of: AssistantMarkdownBlockCensusKey(
                blockCount: blocks.count,
                visibleTailCharacterCount: visibleTailCharacterCount
            ),
            initial: true
        ) { _, _ in
            AssistantMarkdownMountedBlockCensus.shared
                .report(mountedBlockTally, for: censusKey)
        }
        .onDisappear {
            AssistantMarkdownMountedBlockCensus.shared.retire(censusKey)
        }
        #endif
    }

    #if DEBUG
    /// Classified the same way the block view dispatches, so the tally counts
    /// what SwiftUI actually built rather than what the parser produced.
    /// Evaluated only from the census action, never from `body`.
    private var mountedBlockTally: AssistantMarkdownBlockKindTally {
        var tally = AssistantMarkdownBlockKindTally()
        var run = 0
        for block in visibleBlocks {
            var isText = false
            if let list = block.stableUnorderedList {
                tally.lists += 1
                tally.listRows += list.items.count
            } else if let list = block.stableOrderedList {
                tally.lists += 1
                tally.listRows += list.items.count
            } else if block.stableQuote != nil {
                tally.quote += 1
            } else if block.stableCode != nil {
                tally.code += 1
            } else if block.stableTable != nil {
                tally.table += 1
            } else if block.stableDivider {
                tally.rule += 1
            } else if block.stableText != nil {
                tally.text += 1
                isText = true
            } else {
                tally.fallback += 1
                classifyFallback(block.fallbackMarkdown, into: &tally)
            }
            if isText {
                if run > 0 { tally.mergeableText += 1 }
                run += 1
                tally.longestTextRun = max(tally.longestTextRun, run)
            } else {
                run = 0
            }
        }
        return tally
    }

    private func classifyFallback(
        _ markdown: String,
        into tally: inout AssistantMarkdownBlockKindTally
    ) {
        let head = markdown.drop(while: \.isWhitespace).prefix(3)
        if head.hasPrefix("#") {
            tally.fallbackHeading += 1
        } else if head.hasPrefix("$$") || head.hasPrefix("\\[") {
            tally.fallbackMath += 1
        } else if head.hasPrefix("![") {
            tally.fallbackImage += 1
        } else if head == "---" || head == "***" || head == "___" {
            tally.fallbackRule += 1
        } else {
            tally.fallbackOther += 1
        }
    }
    #endif

    /// Where this message's rendered tail starts. The page window decides the
    /// budget; the control that raises it lives at the top of the timeline,
    /// because what is folded is the earlier part of the *page*, not a
    /// truncated message.
    private var foldedTailStartIndex: Int {
        guard let visibleTailCharacterCount else { return 0 }
        return AssistantCompletedMarkdownLayoutPolicy.visibleTailStartIndex(
            blockLengths: blocks.map(\.markdown.count),
            characterBudget: visibleTailCharacterCount
        )
    }

    private var visibleBlocks: ArraySlice<AssistantStreamingMarkdownRenderBlock> {
        blocks[foldedTailStartIndex...]
    }

    @ViewBuilder
    private var content: some View {
#if DEBUG
        // The per-block ablation, inert unless ORYN_MD_BLOCKS.
        let visible = AssistantMarkdownTextViewInstrumentation
            .limited(Array(visibleBlocks))
#else
        let visible = Array(visibleBlocks)
#endif
        ForEach(Array(visible.enumerated()), id: \.element.id) { index, block in
            AssistantStreamingMarkdownBlockView(
                block: block,
                isOpenTail: block.id == openTailBlockID,
                endsAnswer: block.id == lastRenderBlockID,
                coalescedPendingLiteralTail:
                    coalescesPendingLiteralTail
                    && block.id == lastRenderBlockID
                    ? displayablePendingLiteralTail
                    : ""
            )
            .padding(
                .top,
                index == 0 ? 0 : AssistantMarkdownBlockSpacingResolver.spacing(
                    after: visible[index - 1].spacingRole,
                    before: block.spacingRole
                )
            )
        }

        if !separatePendingLiteralTail.isEmpty {
            MarkdownSelectableTextView(
                attributedText: AssistantMarkdownAttributedTextRenderer
                    .renderLiteralBody(separatePendingLiteralTail),
                updatePolicy: .replaceableLiteralTail
            )
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(separatePendingLiteralTail)
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
                .padding(
                    .top,
                    visible.last.map {
                        AssistantMarkdownBlockSpacingResolver.spacing(
                            after: $0.spacingRole,
                            before: .content
                        )
                    } ?? 0
                )
        }
    }
}

nonisolated private struct AssistantMarkdownVisibleLayoutMilestone: Equatable, Sendable {
    let roundedHeight: CGFloat
    let finalizedContent: String?
}

/// Keeps a formula's presentation-only pending preview out of both the source
/// ledger and a second vertical TextKit row. The source session continues to
/// own the exact pending bytes; this resolver only chooses where the
/// replaceable preview is painted.
nonisolated enum AssistantPendingMathPlaceholderLayout {
    static func shouldCoalesce(
        displayableTail: String,
        lastBlockHasTextOwner: Bool
    ) -> Bool {
        !displayableTail.isEmpty
            && !displayableTail.contains("\n")
            && lastBlockHasTextOwner
    }

    static func trailingLiteralText(
        _ literalTail: String,
        after baseText: String
    ) -> String {
        guard !literalTail.isEmpty else { return "" }
        let attachesDirectly = literalTail.first.map {
            $0.isWhitespace || "（([，。；！？、".contains($0)
        } == true
        if baseText.last?.isWhitespace == true || attachesDirectly {
            return literalTail
        }
        return " " + literalTail
    }
}

/// Not private: the block-granularity probe hosts one of these per cell, which
/// is the arrangement the migration would ship.
struct AssistantStreamingMarkdownBlockView: View {
    @ObservedObject var block: AssistantStreamingMarkdownRenderBlock
    var isOpenTail = false
    /// The answer's last block (`AssistantFormattedTextView.endsAnswer`).
    var endsAnswer = false
    let coalescedPendingLiteralTail: String

    var body: some View {
        Group {
            if let stableUnorderedList = block.stableUnorderedList {
                AssistantStreamingUnorderedListView(model: stableUnorderedList)
            } else if let stableOrderedList = block.stableOrderedList {
                AssistantStreamingOrderedListView(model: stableOrderedList)
            } else if let stableQuote = block.stableQuote {
                AssistantStreamingQuoteView(model: stableQuote)
                    .assistantMarkdownRevealsOnAppear("quote")
            } else if let stableCode = block.stableCode {
                AssistantStreamingCodeBlockView(
                    model: stableCode,
                    isOpenTail: isOpenTail
                )
            } else if let stableTable = block.stableTable {
                AssistantStreamingTableCardView(model: stableTable)
            } else if block.stableDivider {
                AssistantMarkdownDividerView()
                    .assistantMarkdownRevealsOnAppear("divider")
            } else if let stableText = block.stableText {
                AssistantStreamingMarkdownTextView(
                    model: stableText,
                    trailingLiteralText: !coalescedPendingLiteralTail.isEmpty
                        ? AssistantPendingMathPlaceholderLayout
                            .trailingLiteralText(
                                coalescedPendingLiteralTail,
                                after: stableText.attributedText.string
                            )
                        : ""
                )
            } else {
                AssistantFormattedTextView(
                    content: block.fallbackMarkdown,
                    usesCompletionLayout: false,
                    presentationMode: block.presentationMode,
                    usesStableSectionIdentity: true,
                    parseEngine: block.parseEngine,
                    settlesDisplayMath: !isOpenTail,
                    endsAnswer: endsAnswer
                )
            }
        }
        .assistantMarkdownRevealBlock(block.id)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}

private struct AssistantStreamingCodeBlockView: View {
    @ObservedObject var model: AssistantStreamingCodeModel
    let isOpenTail: Bool

    var body: some View {
        AssistantFencedBlockView(
            language: model.language,
            code: model.code,
            isComplete: model.isClosed || !isOpenTail
        )
    }
}

private struct AssistantStreamingOrderedListView: View {
    @ObservedObject var model: AssistantStreamingOrderedListModel

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            ForEach(model.items) { item in
                AssistantStreamingOrderedListRow(item: item)
            }
        }
        .padding(.leading, AssistantMarkdownStyle.orderedListLeadingPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AssistantStreamingOrderedListRow: View {
    @ObservedObject var item: AssistantStreamingOrderedListItem

    var body: some View {
        HStack(
            alignment: .firstTextBaseline,
            spacing: AssistantMarkdownStyle.listMarkerSpacing
        ) {
            Text("\(item.number).")
                .font(.system(
                    size: AssistantMarkdownStyle.orderedListMarkerUIFont.pointSize,
                    weight: .medium
                ))
                .foregroundStyle(.secondary.opacity(0.58))
                .frame(
                    width: AssistantMarkdownStyle.orderedMarkerWidth(for: item.number),
                    alignment: .trailing
                )

            AssistantStreamingMarkdownTextView(model: item.content)
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    // SwiftUI calls alignment guides during layout, on the
                    // main thread. The text is read then, not when the body
                    // is built: a streaming item's text changes without a
                    // new body.
                    MainActor.assumeIsolated {
                        AssistantMarkdownStyle.listMarkerBaselineOffset(
                            in: item.content.attributedText,
                            width: dimensions.width
                        )
                    }
                }
        }
        .padding(.leading, CGFloat(item.indentationLevel) * 16)
        .assistantMarkdownRevealsOnAppear("item.\(item.id)")
    }
}

private struct AssistantStreamingQuoteView: View {
    @ObservedObject var model: AssistantStreamingQuoteModel

    var body: some View {
        HStack(alignment: .top, spacing: AssistantMarkdownStyle.quoteContentSpacing) {
            Capsule()
                .fill(Color.secondary.opacity(AssistantMarkdownStyle.quoteBarOpacity))
                .frame(width: AssistantMarkdownStyle.quoteBarWidth)

            VStack(alignment: .leading, spacing: AssistantMarkdownStyle.quoteLineSpacing) {
                ForEach(model.lines) { line in
                    AssistantStreamingQuoteLineView(line: line)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, AssistantMarkdownStyle.quoteHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.quoteVerticalPadding)
        .assistantMarkdownGlassCard(
            cornerRadius: AssistantMarkdownStyle.quoteCornerRadius,
            fallbackOpacity: AssistantMarkdownStyle.quoteBackgroundOpacity
        )
    }
}

private struct AssistantStreamingQuoteLineView: View {
    @ObservedObject var line: AssistantStreamingQuoteLine

    var body: some View {
        AssistantStreamingMarkdownTextView(model: line.content)
            .padding(.leading, CGFloat(line.indentationLevel) * 12)
    }
}

private struct AssistantStreamingMarkdownTextView: View {
    @ObservedObject var model: AssistantStreamingMarkdownTextModel
    var trailingLiteralText = ""

    var body: some View {
        MarkdownSelectableTextView(attributedText: attributedText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }

    private var attributedText: NSAttributedString {
        guard !trailingLiteralText.isEmpty else {
            return model.attributedText
        }
        let result = NSMutableAttributedString(
            attributedString: model.attributedText
        )
        result.append(
            AssistantMarkdownAttributedTextRenderer.renderLiteralBody(
                trailingLiteralText
            )
        )
        return result
    }
}
