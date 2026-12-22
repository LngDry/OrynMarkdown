import Combine
import Foundation
import OrynMarkdownManifest
import SwiftUI

/// Description of one unfinished explicit formula. This is parser state used
/// to build the primary ledger's presentation-only closed copy; it is not a
/// second visual owner.
nonisolated struct AssistantPendingMathPresentation: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case inline
        case display
    }

    let kind: Kind
    /// Preserve the provider's delimiter dialect in the presentation copy.
    /// Changing `$`/`$$` into `\(`/`\[` creates a non-prefix parser revision
    /// when the real closer arrives, which the immutable render ledger must
    /// reject. Keeping these exact delimiters makes completion an ordinary
    /// bounded-tail refinement of the same visible owner.
    let openingDelimiter: String
    let closingDelimiter: String
    let leadingLiteralText: String
    let latex: String
    /// Stable for the lifetime of one opener and different for a later
    /// formula, even when both start with the same TeX fragment.
    let ownerUTF16Offset: Int
}

@MainActor
private struct AssistantStreamingMarkdownPresentationProjection {
    let renderBlocks: [AssistantStreamingMarkdownRenderBlock]
    let displayablePendingLiteralTail: String
}

/// Stable owner for a single assistant message's streaming render state.
///
/// SwiftUI may evaluate `body` repeatedly for unrelated reasons (keyboard,
/// scrolling, glass materials, parent state). Advancing the Markdown ledger
/// from `body` made those read-only passes mutate block identity and replace
/// TextKit subtrees. The session advances only from explicit source changes;
/// reading `renderItems` is now side-effect free.
@MainActor
final class AssistantStreamingMarkdownRenderSession: ObservableObject {
    /// Rich blocks and the small literal fallback form one visual projection.
    /// A renderable unfinished formula already
    /// belongs to the primary rich owner; parser state may still retain its
    /// exact open source, but that state is not another visual lane.
    @Published private var presentationProjection:
        AssistantStreamingMarkdownPresentationProjection

    var renderBlocks: [AssistantStreamingMarkdownRenderBlock] {
        presentationProjection.renderBlocks
    }
    /// Exact parser-unsafe source suffix retained for diagnostics and fallback.
    /// It may already have a presentation-only closed representation in the
    /// primary rich owner, so it must not be interpreted as an uncovered or
    /// independently visible byte range.
    var pendingLiteralTail: String {
        pendingLiteralTailStorage
    }

    /// Visible part of ``pendingLiteralTail``.
    ///
    /// Only a genuinely unrenderable safe fallback is exposed; a renderable
    /// formula is already inside `renderBlocks`.
    var displayablePendingLiteralTail: String {
        presentationProjection.displayablePendingLiteralTail
    }

    /// Parser state for diagnostics and tests. A renderable formula described
    /// here is already painted by `renderBlocks`; it is never a second view.
    var pendingMathPresentation: AssistantPendingMathPresentation? {
        Self.pendingMathPresentation(
            in: pendingLiteralTailStorage,
            ownerUTF16Offset:
                content.utf16.count - pendingLiteralTailStorage.utf16.count
        )
            ?? Self.pendingMathPresentation(
                in: content,
                establishedOwnerUTF16Offset:
                    primaryPendingMathOwnerUTF16Offset
            )
    }

    var renderItems: [AssistantStreamingMarkdownRenderItem] {
        renderBlocks.map(\.renderItem)
    }

    /// Internal regression visibility for the atomic parser/TextKit ledger.
    /// A false value means the most recent candidate graph was rolled back
    /// before any visible owner was mutated.
    var didAcceptLastLedgerRevision: Bool {
        ledger.didAcceptLastRevision
    }

    /// Whether the last update was a refused final revision that was rebuilt
    /// from scratch. Tests treat it as a failure: it is a safety net for real
    /// output, never how a known shape is meant to settle.
    private(set) var didRebuildLastFinalRevision = false

    private var ledger: AssistantStreamingMarkdownRenderLedger
    private var content: String
    private var isFinal: Bool
    private var pendingLiteralTailStorage: String
    /// Exact provider prefix accepted by the current rich revision. It
    /// advances through renderable unfinished formulas; background
    /// preparation may warm caches but cannot advance the visible cursor.
    private var appliedTransport: String
    /// Identity of the pending formula currently painted by the primary rich
    /// owner. `appliedTransport` intentionally remains at the last renderable
    /// revision when a later streaming suffix cannot yet be rendered, so full
    /// source equality is not a valid ownership test. Retaining the opener's
    /// stable source offset keeps that last good attachment mounted until the
    /// same formula becomes renderable again or actually closes.
    private var primaryPendingMathOwnerUTF16Offset: Int?
    private var preparationCoordinator: AssistantStreamingMarkdownPreparationCoordinator?
    /// False in the fade mode: an unfinished display formula is held until
    /// it closes (`AssistantStreamingMarkdownSourceCommitter
    /// .singleOwnerLiveCommittedSource`).
    private let previewsUnfinishedDisplayMath: Bool

    init(
        content storedContent: String,
        isFinal: Bool,
        manifest: MarkdownRenderManifest? = nil,
        previewsUnfinishedDisplayMath: Bool = true
    ) {
        self.previewsUnfinishedDisplayMath = previewsUnfinishedDisplayMath
        // A manifest and a prepared plan are keyed by the stored content;
        // everything else reads its line endings as `\n`.
        let content = AssistantMarkdownTransportNormalizer
            .normalizingLineEndings(storedContent)
        let ledger = AssistantStreamingMarkdownRenderLedger()
        self.ledger = ledger
        self.content = content
        self.isFinal = isFinal
        let initialProjection = Self.richProjection(
            for: content,
            isFinal: isFinal,
            previewsUnfinishedDisplayMath: previewsUnfinishedDisplayMath
        )
        self.appliedTransport = initialProjection.transport
        let initialItems: [AssistantStreamingMarkdownRenderItem]
        if isFinal,
           let manifest,
           let manifestItems = AssistantMarkdownRenderManifestBuilder.renderItems(
               from: manifest,
               content: storedContent
           ) {
            initialItems = manifestItems
        } else if isFinal,
           let preparedPlan = AssistantCompletedMarkdownPreRenderPlanCache
            .shared.plan(for: storedContent) {
            initialItems = preparedPlan.items
        } else {
            initialItems = ledger.renderItems(
                for: initialProjection.presentation,
                isFinal: isFinal
            )
            ledger.commitLastRevision()
            if isFinal {
                AssistantCompletedMarkdownPreRenderPlanCache.shared.insert(
                    AssistantCompletedMarkdownPreRenderPlan(items: initialItems),
                    for: storedContent
                )
            }
        }
        let initialBlocks = initialItems.map(
            AssistantStreamingMarkdownRenderBlock.init
        )
        let initialLiteralTail = Self.pendingSourceTail(
            in: content,
            isFinal: isFinal
        )
        let initialPendingMath = Self.pendingMathPresentation(
            in: initialLiteralTail,
            ownerUTF16Offset:
                content.utf16.count - initialLiteralTail.utf16.count
        )
        let initialFormulaIsOwnedByPrimaryLedger = initialPendingMath.map {
            initialProjection.transport == content
                || AssistantStreamingMarkdownSourceCommitter
                    .holdsRenderableInlineFormula($0)
        } ?? false
        self.primaryPendingMathOwnerUTF16Offset =
            initialFormulaIsOwnedByPrimaryLedger
            ? initialPendingMath?.ownerUTF16Offset
            : nil
        self.pendingLiteralTailStorage = initialLiteralTail
        self.presentationProjection = AssistantStreamingMarkdownPresentationProjection(
            renderBlocks: initialBlocks,
            displayablePendingLiteralTail:
                initialFormulaIsOwnedByPrimaryLedger
                ? ""
                : Self.eagerLiteralPreview(in: initialLiteralTail)
        )
        let worker = AssistantStreamingMarkdownPreparationWorker()
        self.preparationCoordinator = AssistantStreamingMarkdownPreparationCoordinator(
            worker: worker,
            apply: { [weak self] preparedSource in
                self?.applyPreparedSource(preparedSource) ?? .rejected
            }
        )
    }

    @discardableResult
    func update(content storedContent: String, isFinal: Bool) -> Bool {
        let content = AssistantMarkdownTransportNormalizer
            .normalizingLineEndings(storedContent)
        guard content != self.content || isFinal != self.isFinal else {
            return false
        }

        didRebuildLastFinalRevision = false
        let appendsToPreviousContent = AssistantMarkdownUTF8
            .hasCharacterPrefix(content, self.content)
        // Append-only provider growth belongs to the coordinator's existing
        // newest-value queue. Canceling here on every token starved the exact
        // background preparation that parses and warms a closing formula;
        // the foreground then paid SwiftMath's first rasterization on
        // MainActor and all subsequently received text appeared in one burst.
        // Only a real source rewrite or the synchronous terminal barrier may
        // invalidate the current preparation lifecycle.
        if isFinal || !appendsToPreviousContent {
            preparationCoordinator?.cancel()
        }
        if !appendsToPreviousContent {
            // A corrected provider snapshot starts a new source branch. The
            // byte offset of an attachment on the abandoned branch must not
            // authorize a different `$` opener that happens to occupy the
            // same position in the corrected content.
            primaryPendingMathOwnerUTF16Offset = nil
        }
        self.content = content
        self.isFinal = isFinal
        // The projection, the pending tail and the published literal tail
        // all start from the same safe prefix: find it once, not three times
        // over the whole answer.
        let committedPrefix: String? = isFinal
            ? nil
            : AssistantMarkdownStreamingPhaseClock.measure(.committedPrefix) {
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: content,
                    isFinal: false
                )
            }
        let projection = AssistantMarkdownStreamingPhaseClock.measure(.projection) {
            Self.richProjection(
                for: content,
                isFinal: isFinal,
                establishedPendingMathOwnerUTF16Offset:
                    primaryPendingMathOwnerUTF16Offset,
                committedPrefix: committedPrefix,
                previewsUnfinishedDisplayMath: previewsUnfinishedDisplayMath
            )
        }
        let pendingMath = AssistantMarkdownStreamingPhaseClock.measure(.literalTail) {
            let literalTail = Self.pendingSourceTail(
                in: content,
                isFinal: isFinal,
                committedPrefix: committedPrefix
            )
            return Self.pendingMathPresentation(
                in: literalTail,
                ownerUTF16Offset:
                    content.utf16.count - literalTail.utf16.count
            )
                ?? Self.pendingMathPresentation(
                    in: content,
                    establishedOwnerUTF16Offset:
                        primaryPendingMathOwnerUTF16Offset
                )
        }
        // Only an owner that exists: with no formula on either side the two
        // nils compared equal, so every held entity/tag (`(&a`) dropped the
        // whole revision, including the bytes before the hold.
        if projection.transport != content,
           let owner = primaryPendingMathOwnerUTF16Offset,
           pendingMath?.ownerUTF16Offset == owner {
            // The new provider bytes still belong to the formula already
            // painted by this owner, but no presentation candidate is valid
            // yet. Applying `projection.presentation` here would remove the
            // existing attachment and replace it with the prose prefix; a
            // later renderable token would then add the formula back. That is
            // the formatted -> missing/raw -> formatted regression seen while
            // the haptic stream continued.
            //
            // Keep the last good rich frame. `publishProjection` still stores
            // the exact unsafe provider tail for the next revision, but its
            // stable owner suppresses a literal fallback and no visible
            // revision is emitted.
            return publishProjection(
                renderBlocks: renderBlocks,
                committedPrefix: committedPrefix
            )
        }
        let ledgerItems = ledger.renderItems(
            for: projection.presentation,
            isFinal: isFinal
        )
        let result = applyLedgerItems(
            ledgerItems,
            isFinal: isFinal
        )
        let didAcceptRevision = ledger.didAcceptLastRevision
            && result.didAcceptRevision
        if didAcceptRevision {
            ledger.commitLastRevision()
            appliedTransport = projection.transport
        } else {
            ledger.rollbackLastRevision()
            if isFinal {
                return rebuildRefusedFinalRevision(projection: projection)
            }
        }
        let didPublishVisibleProjection = AssistantMarkdownStreamingPhaseClock.measure(.publish) {
            publishProjection(
                renderBlocks: result.renderBlocks,
                committedPrefix: committedPrefix
            )
        }
        return result.didChangeVisibleContent || didPublishVisibleProjection
    }

    /// A streaming revision the painted graph refuses waits for the next one;
    /// a refused final revision has no next one, and the answer used to stay
    /// on the last accepted prefix until it was reopened. Build it the way a reopen does instead:
    /// a fresh ledger and fresh block models, so every block view is replaced
    /// once. That jump is the price of a correct answer, and it is logged
    /// because it means a ledger rule disagreed with a real stream.
    private func rebuildRefusedFinalRevision(
        projection: AssistantStreamingMarkdownSourceCommitter.CommittedSource
    ) -> Bool {
        let freshLedger = AssistantStreamingMarkdownRenderLedger()
        let items = freshLedger.renderItems(
            for: projection.presentation,
            isFinal: true
        )
        freshLedger.commitLastRevision()
        ledger = freshLedger
        appliedTransport = projection.transport
        primaryPendingMathOwnerUTF16Offset = nil
        didRebuildLastFinalRevision = true
        AssistantMarkdownRenderDiagnostics.recordFinalRevisionRebuild(
            characterCount: content.count,
            blockCount: items.count
        )
        publishProjection(
            renderBlocks: items.map(AssistantStreamingMarkdownRenderBlock.init)
        )
        return true
    }

    @discardableResult
    func scheduleUpdate(
        content storedContent: String,
        isFinal: Bool,
        completion: @escaping AssistantStreamingMarkdownPreparationCoordinator.Completion = {
            _ in
        }
    ) -> Bool {
        let content = AssistantMarkdownTransportNormalizer
            .normalizingLineEndings(storedContent)
        let matchesRequestedInput = content == self.content
            && isFinal == self.isFinal
        guard !matchesRequestedInput else {
            completion(.accepted(didChangeVisibleContent: false))
            return false
        }

        if isFinal {
            // Finality is a presentation commit barrier, not another
            // best-effort streaming revision.  Queuing the completed source
            // behind an older preparation left the row in a terminal-looking
            // state while it still displayed the previous rich prefix plus a
            // literal `$...$`/table suffix.  Reopening the conversation then
            // appeared to "recover" the answer because initialization uses
            // this same synchronous complete projection.
            //
            // Perform that canonical projection now and publish its blocks
            // and literal remainder as one @Published value.  Existing block
            // models are reconciled in place, so this does not replace the
            // already visible prefix or reintroduce streaming layout churn.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            let didChangeVisibleContent = withTransaction(transaction) {
                update(content: content, isFinal: true)
            }
            completion(.accepted(
                didChangeVisibleContent: didChangeVisibleContent
            ))
            return didChangeVisibleContent
        }

        // Publish one synchronous primary-owner projection. A renderable
        // unfinished formula is closed only in the presentation copy and
        // remains in this same ledger. Background preparation is cache
        // warming and never a visibility gate.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        let didChangeVisibleContent = withTransaction(transaction) {
            update(content: content, isFinal: false)
        }
        preparationCoordinator?.submit(
            content: content,
            isFinal: false,
            completion: completion
        )
        return didChangeVisibleContent
    }

    @discardableResult
    private func applyPreparedSource(
        _ preparedSource: AssistantStreamingMarkdownPreparedSource
    ) -> AssistantStreamingMarkdownApplicationResult {
        let request = preparedSource.request
        let matchesRequestedInput = request.content == content
            && request.isFinal == isFinal
        // Visibility belongs entirely to the synchronous foreground
        // projection. Preparation may populate caches, but it must never
        // gate or replay a source revision into the visible lane.
        return .accepted(
            didChangeVisibleContent: false,
            matchesLatestRequest: matchesRequestedInput
        )
    }

    private struct ReconcileResult {
        let didAcceptRevision: Bool
        let didChangeVisibleContent: Bool
        let renderBlocks: [AssistantStreamingMarkdownRenderBlock]
    }

    private func applyLedgerItems(
        _ ledgerItems: [AssistantStreamingMarkdownRenderItem],
        isFinal _: Bool
    ) -> ReconcileResult {
        reconcileBlocks(with: ledgerItems)
    }

    @discardableResult
    private func reconcileBlocks(
        with nextItems: [AssistantStreamingMarkdownRenderItem]
    ) -> ReconcileResult {
        let existingByID = Dictionary(
            uniqueKeysWithValues: renderBlocks.map { ($0.id, $0) }
        )
        var nextBlocks: [AssistantStreamingMarkdownRenderBlock] = []
        nextBlocks.reserveCapacity(nextItems.count)
        var preparedUpdates: [
            String: AssistantStreamingMarkdownRenderBlock.PreparedUpdate
        ] = [:]
        var didChangeVisibleContent = false
        // Mutability belongs to the block that was active in the previously
        // painted graph. A formula closer may finalize that owner and append a
        // heading/list/display block in the same provider revision, making it
        // no longer last in `nextItems`. Judging mutability from the new graph
        // rejects exactly that legitimate transition and leaves every later
        // revision queued behind an applied-transport cursor that never moved.
        let previousActiveTailID = renderBlocks.last?.id

        // Preflight the complete visible revision before mutating any TextKit
        // owner.  The old path updated early blocks as it walked the array and
        // replaced a later block when that block rejected the same revision.
        // That made the source ledger describe the new answer while one or
        // more visible attributed strings still described the old answer.
        // Later chunks were consequently diffed from bytes that had never
        // appeared on screen, producing the apparent pause followed by a
        // terminal/relaunch catch-up.
        for item in nextItems {
            guard let existing = existingByID[item.id],
                  existing.presentationMode == item.presentationMode,
                  existing.parseEngine == item.parseEngine else {
                nextBlocks.append(AssistantMarkdownStreamingPhaseClock.measure(.blockCreate) {
                    AssistantStreamingMarkdownRenderBlock(item)
                })
                didChangeVisibleContent = true
                continue
            }

            if existing.markdown == item.markdown {
                nextBlocks.append(existing)
                continue
            }

            guard let prepared = AssistantMarkdownStreamingPhaseClock.measure(.blockRender, {
                existing.prepareMarkdownUpdate(item.markdown)
            }) else {
                // A sealed block is immutable: failure there means the source
                // graph and visible graph disagree, so reject the revision.
                // The previously active tail is different. It may legitimately
                // cross parser/model shapes as its closer arrives, even when
                // this same revision appends later siblings. Recreate only
                // that owner instead of rolling the complete message back and
                // accumulating every future chunk behind a revision that can
                // never be accepted.
                if item.id == previousActiveTailID {
                    nextBlocks.append(AssistantMarkdownStreamingPhaseClock.measure(.blockCreate) {
                        AssistantStreamingMarkdownRenderBlock(item)
                    })
                    didChangeVisibleContent = true
                    continue
                }
                return ReconcileResult(
                    didAcceptRevision: false,
                    didChangeVisibleContent: false,
                    renderBlocks: renderBlocks
                )
            }
            preparedUpdates[item.id] = prepared
            nextBlocks.append(existing)
        }

        // Every existing owner has now accepted the revision in principle.
        // Applying the prepared values cannot encounter a new parser decision,
        // so all visible models advance together.
        for block in nextBlocks {
            guard let prepared = preparedUpdates[block.id] else { continue }
            didChangeVisibleContent = AssistantMarkdownStreamingPhaseClock.measure(.blockApply) {
                block.applyPreparedUpdate(prepared)
            } || didChangeVisibleContent
        }

        let changedBlockGraph = zip(renderBlocks, nextBlocks).contains { pair in
            pair.0 !== pair.1
        }
        let appendedBlocks = renderBlocks.count != nextBlocks.count
        return ReconcileResult(
            didAcceptRevision: true,
            didChangeVisibleContent: didChangeVisibleContent || appendedBlocks,
            renderBlocks: (appendedBlocks || changedBlockGraph)
                ? nextBlocks
                : renderBlocks
        )
    }

    @discardableResult
    private func publishProjection(
        renderBlocks: [AssistantStreamingMarkdownRenderBlock],
        committedPrefix: String? = nil
    ) -> Bool {
        let inferredLiteralTail = Self.pendingSourceTail(
            in: content,
            isFinal: isFinal,
            committedPrefix: committedPrefix
        )
        let inferredPendingMath = Self.pendingMathPresentation(
            in: inferredLiteralTail,
            ownerUTF16Offset:
                content.utf16.count - inferredLiteralTail.utf16.count
        )
        let establishedPendingMath = inferredPendingMath == nil
            ? Self.pendingMathPresentation(
                in: content,
                establishedOwnerUTF16Offset:
                    primaryPendingMathOwnerUTF16Offset
            )
            : nil
        let pendingMath = inferredPendingMath ?? establishedPendingMath
        let literalTail: String
        if let establishedPendingMath,
           let ownerTail = Self.sourceSuffix(
               in: content,
               utf16Offset: establishedPendingMath.ownerUTF16Offset
           ) {
            literalTail = ownerTail
        } else {
            literalTail = inferredLiteralTail
        }
        // Preserve exact parser state independently from its visual form. A
        // renderable unfinished formula is already represented by the primary
        // ledger; only a genuinely unrenderable fragment uses the fallback.
        pendingLiteralTailStorage = literalTail
        // A successful exact revision establishes ownership. If a later
        // append for the same opener is temporarily unrenderable, the ledger
        // correctly keeps its previous formatted attachment; do not demote
        // that attachment merely because `appliedTransport` is now an older
        // prefix. A closer, rewrite, or different opener changes/clears the
        // stable offset and therefore releases ownership deterministically.
        // A held inline formula is owned the same way although nothing of it
        // is painted, so it keeps its hold past the single-dollar budget.
        if let pendingMath,
           appliedTransport == content
            || AssistantStreamingMarkdownSourceCommitter
                .holdsRenderableInlineFormula(pendingMath) {
            primaryPendingMathOwnerUTF16Offset = pendingMath.ownerUTF16Offset
        } else if pendingMath?.ownerUTF16Offset
                    != primaryPendingMathOwnerUTF16Offset {
            primaryPendingMathOwnerUTF16Offset = nil
        }
        let formulaIsOwnedByPrimaryLedger = pendingMath != nil
            && primaryPendingMathOwnerUTF16Offset
                == pendingMath?.ownerUTF16Offset
        let displayableLiteralTail = formulaIsOwnedByPrimaryLedger
            || Self.tailWouldBePreviewedOutsideItsBlock(
                literalTail,
                in: content,
                lastBlockHasTextOwner: renderBlocks.last?.stableText != nil
            )
            ? ""
            : Self.eagerLiteralPreview(in: literalTail)
        let blocksAreIdentical = renderBlocks.count
            == presentationProjection.renderBlocks.count
            && zip(renderBlocks, presentationProjection.renderBlocks).allSatisfy { pair in
                pair.0 === pair.1
            }
        guard !blocksAreIdentical
                || displayableLiteralTail
                    != presentationProjection.displayablePendingLiteralTail else {
            return false
        }
        presentationProjection = AssistantStreamingMarkdownPresentationProjection(
            renderBlocks: renderBlocks,
            displayablePendingLiteralTail: displayableLiteralTail
        )
        return true
    }

    /// A held tail (`&a`, `<br`) is previewed as a prose row, and the view can
    /// only merge that row into a text block; anything else gets it painted
    /// under the whole block. So a tail inside an open code fence, or one that
    /// continues a line of a card, list item or quote (the line's start is
    /// already painted), waits for the next byte instead.
    nonisolated private static func tailWouldBePreviewedOutsideItsBlock(
        _ tail: String,
        in content: String,
        lastBlockHasTextOwner: Bool
    ) -> Bool {
        guard !tail.isEmpty else { return false }
        let start = String.Index(
            utf16Offset: content.utf16.count - tail.utf16.count,
            in: content
        )
        if AssistantStreamingMarkdownSourceCommitter.isInsideCodeFence(
            in: content,
            at: start
        ) {
            return true
        }
        guard !lastBlockHasTextOwner else { return false }
        let lineStart = content[..<start].lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        return content[lineStart..<start].contains { !$0.isWhitespace }
    }

    /// Presentation-only preview for the replaceable literal lane: only the
    /// stable prose prefix of the active suffix. A possibly incomplete rich
    /// construct remains authoritative in `pendingLiteralTailStorage`; a
    /// renderable explicit formula is already owned by the primary ledger
    /// through a presentation-only closed copy, so only a genuinely
    /// unrenderable opener reaches this fallback. The exact
    /// pending suffix is intentionally not returned once a character capable
    /// of opening Markdown/TeX is reached. Formula source is never converted
    /// to ordinary Unicode text here.
    nonisolated static func eagerLiteralPreview(in source: String) -> String {
        // A held marker (`*`, `  - `, `1.`) is not previewed, nor is an
        // ellipsis for it: `  - ` drew `  …` under a list (2026-10-09 scan).
        let source = AssistantStreamingMarkdownSourceCommitter
            .incompleteTrailingMarkupBoundary(in: source)
            .map {
                String(source[..<AssistantStreamingMarkdownSourceCommitter
                    .heldTailBoundary(in: source, keeping: $0)])
            } ?? source
        // Nor a held link destination: only that hold leaves a tail that
        // starts at `]` (`unfinishedLinkDestinationBoundary`).
        guard !source.isEmpty,
              source.first != "]",
              !source.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" }) else {
            return ""
        }

        let fallbackPrefix = literalFallbackSafePrefix(in: source)
        guard fallbackPrefix != source else {
            // A held half emoji lands in this tail; previewing it would paint
            // the black `⚠` the hold exists to keep off screen.
            return AssistantStreamingMarkdownSourceCommitter
                .incompleteEmojiBoundary(in: source)
                .map { String(source[..<$0]) }
                ?? source
        }

        // Nor a marker the safe prefix ends in: `   - ` before a held formula
        // drew `   …` (2026-10-09 scan).
        let safePrefix = AssistantStreamingMarkdownSourceCommitter
            .incompleteTrailingMarkupBoundary(in: fallbackPrefix)
            .map { String(fallbackPrefix[..<$0]) } ?? fallbackPrefix
        guard !safePrefix.isEmpty,
              !safePrefix.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" }) else {
            return ""
        }

        if safePrefix.last?.isWhitespace == true {
            return safePrefix + "…"
        }
        return safePrefix + " …"
    }

    /// Extracts a formula only when the rich committer has already selected
    /// its opener as the active unsafe boundary. This is not another formula
    /// classifier: ordinary TeX and parentheses never enter this path.
    nonisolated static func pendingMathPresentation(
        in source: String,
        ownerUTF16Offset: Int = 0
    ) -> AssistantPendingMathPresentation? {
        guard !source.isEmpty else { return nil }
        let safePrefix = literalFallbackSafePrefix(in: source)
        let unsafeTail = String(source.dropFirst(safePrefix.count))

        guard let parts = pendingMathParts(in: unsafeTail) else {
            return nil
        }

        if parts.kind == .inline, parts.body.contains("\n") {
            return nil
        }
        // `$1` (and a padded `$ 1 `) is held until its next character says
        // formula or price; a closed preview would paint math glyphs that
        // `$1 美元` then takes back.
        // A word, `$cwnd`, is held the same way: `$path and` turns out to be
        // prose, and its preview would be taken back.
        if parts.kind == .inline,
           parts.openingDelimiter == "$" {
            let body = parts.body.trimmingCharacters(in: .whitespaces)
            if AssistantMarkdownTransportNormalizer.isPotentialPlainNumberList(body)
                || AssistantMarkdownTransportNormalizer
                    .isPotentialSpacedIntegerList(body)
                || (body.count > 1 && body.allSatisfy { $0.isASCII && $0.isLetter }) {
                return nil
            }
        }
        if parts.kind == .display,
           AssistantMarkdownTransportNormalizer
            .containsDisplayMathRecoveryBoundary(parts.body) {
            return nil
        }

        return AssistantPendingMathPresentation(
            kind: parts.kind,
            openingDelimiter: parts.openingDelimiter,
            closingDelimiter: parts.closingDelimiter,
            leadingLiteralText: safePrefix,
            latex: parts.body,
            ownerUTF16Offset: ownerUTF16Offset + safePrefix.utf16.count
        )
    }

    /// Re-enters only a formula owner that this session has already painted.
    /// The generic unclosed-dollar classifier deliberately stops at its small
    /// safety budget so a stray `$` cannot retain unlimited prose. Once the
    /// exact opener has produced a SwiftMath attachment, however, crossing
    /// that budget must not revoke its ownership and expose raw Markdown.
    nonisolated static func pendingMathPresentation(
        in source: String,
        establishedOwnerUTF16Offset: Int?
    ) -> AssistantPendingMathPresentation? {
        guard let establishedOwnerUTF16Offset,
              let ownerTail = sourceSuffix(
                in: source,
                utf16Offset: establishedOwnerUTF16Offset
              ),
              let parts = pendingMathParts(in: ownerTail) else {
            return nil
        }
        if parts.kind == .inline, parts.body.contains("\n") {
            return nil
        }
        if parts.kind == .display,
           AssistantMarkdownTransportNormalizer
            .containsDisplayMathRecoveryBoundary(parts.body) {
            return nil
        }
        return AssistantPendingMathPresentation(
            kind: parts.kind,
            openingDelimiter: parts.openingDelimiter,
            closingDelimiter: parts.closingDelimiter,
            leadingLiteralText: "",
            latex: parts.body,
            ownerUTF16Offset: establishedOwnerUTF16Offset
        )
    }

    nonisolated static func sourceSuffix(
        in source: String,
        utf16Offset: Int
    ) -> String? {
        guard utf16Offset >= 0 else { return nil }
        let utf16 = source.utf16
        guard let utf16Index = utf16.index(
            utf16.startIndex,
            offsetBy: utf16Offset,
            limitedBy: utf16.endIndex
        ), let sourceIndex = String.Index(utf16Index, within: source) else {
            return nil
        }
        return String(source[sourceIndex...])
    }

    nonisolated static func sourcePrefix(
        in source: String,
        utf16Offset: Int
    ) -> String? {
        guard let suffix = sourceSuffix(
            in: source,
            utf16Offset: utf16Offset
        ) else { return nil }
        return String(source.dropLast(suffix.count))
    }

    private nonisolated struct PendingMathParts {
        let kind: AssistantPendingMathPresentation.Kind
        let openingDelimiter: String
        let closingDelimiter: String
        let body: String
    }

    nonisolated private static func pendingMathParts(
        in source: String
    ) -> PendingMathParts? {
        if let explicit = explicitPendingMathParts(in: source) {
            return explicit
        }
        if source.hasPrefix("$$") {
            return dollarPendingMathParts(
                in: source,
                kind: .display,
                delimiterLength: 2
            )
        }
        if source.hasPrefix("$") {
            return dollarPendingMathParts(
                in: source,
                kind: .inline,
                delimiterLength: 1
            )
        }
        return nil
    }

    /// Provider adapters may preserve more than one escaping slash before an
    /// explicit `(` / `[` opener. The committer already treats that complete
    /// slash run as one owner; pending presentation must use the same boundary
    /// rather than falling back to an ellipsis for double-escaped streams.
    nonisolated private static func explicitPendingMathParts(
        in source: String
    ) -> PendingMathParts? {
        var marker = source.startIndex
        var slashCount = 0
        while marker < source.endIndex, source[marker] == "\\" {
            slashCount += 1
            marker = source.index(after: marker)
        }
        guard slashCount > 0, marker < source.endIndex else { return nil }
        let kind: AssistantPendingMathPresentation.Kind
        if source[marker] == "(" {
            kind = .inline
        } else if source[marker] == "[" {
            kind = .display
        } else {
            return nil
        }
        let bodyStart = source.index(after: marker)
        let closer = kind == .inline ? #"\)"# : #"\]"#
        guard source[bodyStart...].range(of: closer) == nil else { return nil }
        return PendingMathParts(
            kind: kind,
            openingDelimiter: String(source[..<bodyStart]),
            closingDelimiter: closer,
            body: String(source[bodyStart...])
        )
    }

    nonisolated private static func dollarPendingMathParts(
        in source: String,
        kind: AssistantPendingMathPresentation.Kind,
        delimiterLength: Int
    ) -> PendingMathParts? {
        let bodyStart = source.index(
            source.startIndex,
            offsetBy: delimiterLength
        )
        var index = bodyStart
        var consecutiveSlashes = 0
        while index < source.endIndex {
            let character = source[index]
            if character == "\\" {
                consecutiveSlashes += 1
                index = source.index(after: index)
                continue
            }
            let isEscaped = consecutiveSlashes % 2 == 1
            consecutiveSlashes = 0
            if character == "$", !isEscaped {
                var runEnd = index
                var runCount = 0
                while runEnd < source.endIndex, source[runEnd] == "$" {
                    runCount += 1
                    runEnd = source.index(after: runEnd)
                }
                let matches = delimiterLength == 2
                    ? runCount >= 2
                    : runCount == 1
                if matches {
                    return nil
                }
                index = runEnd
                continue
            }
            index = source.index(after: index)
        }
        return PendingMathParts(
            kind: kind,
            openingDelimiter: String(source[..<bodyStart]),
            closingDelimiter: delimiterLength == 2 ? "$$" : "$",
            body: String(source[bodyStart...])
        )
    }

    /// Exact parser-unsafe suffix, independent from the presentation cursor.
    /// A renderable formula may be represented by the primary ledger while it
    /// remains syntactically open in provider source, so this value is parser
    /// state rather than a second display lane.
    /// - Parameter committedPrefix: `committedPrefix(of: content, isFinal:
    ///   false)` when the caller already has it.
    nonisolated private static func pendingSourceTail(
        in content: String,
        isFinal: Bool,
        committedPrefix: String? = nil
    ) -> String {
        guard !isFinal else { return "" }
        let safePrefix = committedPrefix
            ?? AssistantStreamingMarkdownSourceCommitter
                .committedPrefix(of: content, isFinal: false)
        return AssistantStreamingMarkdownSourceCommitter.remainder(
            of: content,
            afterCommittedPrefix: safePrefix
        )
    }

    /// Returns the longest prefix that cannot be reinterpreted as a rich
    /// Markdown construct by a later byte.
    ///
    /// This is deliberately a presentation-only filter. It never edits the
    /// authoritative source and it never advances `appliedTransport`. A
    /// structural suffix therefore remains available to preparation and to
    /// the synchronous terminal commit. This conservative filter is used only
    /// by the sealed-block compatibility policy.
    nonisolated static func literalFallbackSafePrefix(
        in source: String
    ) -> String {
        guard !source.isEmpty else { return "" }

        var lineStart = source.startIndex
        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]

            if character == "\n" {
                lineStart = source.index(after: index)
                index = lineStart
                continue
            }

            // Math delimiters and TeX control sequences must never be exposed
            // by the literal lane. A plain parenthesis is intentionally not a
            // boundary; treating it as one caused the historical pause at
            // `w_1(` followed by a catch-up burst.
            if character == "$" || character == "\\" || character == "`" {
                return String(source[..<index])
            }

            let isAtLineIndent = source[lineStart..<index]
                .allSatisfy { $0 == " " || $0 == "\t" }
            if isAtLineIndent {
                let remainder = source[index...]
                if remainder.hasPrefix("|")
                    || remainder.hasPrefix("# ")
                    || remainder.hasPrefix("## ")
                    || remainder.hasPrefix("### ")
                    || remainder.range(
                        of: #"^(?:-{3,}|_{3,}|\*{3,})[ \t]*(?:\n|$)"#,
                        options: .regularExpression
                    ) != nil
                    || remainder.hasPrefix("> ")
                    || remainder.hasPrefix("- ")
                    || remainder.hasPrefix("+ ")
                    || remainder.hasPrefix("* ")
                    || remainder.range(
                        of: #"^\d+[.)]\s"#,
                        options: .regularExpression
                    ) != nil {
                    return String(source[..<index])
                }
            }

            // Inline constructs can change font metrics or replace their
            // source with an attachment once their closer arrives. Keep the
            // opener and everything after it in the rich lane.
            let remainder = source[index...]
            if remainder.hasPrefix("**")
                || remainder.hasPrefix("__")
                || remainder.hasPrefix("![") {
                return String(source[..<index])
            }

            index = source.index(after: index)
        }
        return source
    }

    nonisolated private static func richProjection(
        for content: String,
        isFinal: Bool,
        establishedPendingMathOwnerUTF16Offset: Int? = nil,
        committedPrefix: String? = nil,
        previewsUnfinishedDisplayMath: Bool = true
    ) -> AssistantStreamingMarkdownSourceCommitter.CommittedSource {
        AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: content,
                isFinal: isFinal,
                establishedPendingMathOwnerUTF16Offset:
                    establishedPendingMathOwnerUTF16Offset,
                committedPrefix: committedPrefix,
                previewsUnfinishedDisplayMath: previewsUnfinishedDisplayMath
            )
    }
}

/// Reference identity for one visible Markdown block.
///
/// Updating the session's value array for every streamed token invalidated all
/// previously completed block views. Even though their IDs were equal, their
/// Markdown pipelines and TextKit fitting passes could run again while the
/// active tail changed. A reference block publishes only its own appended
/// source, so frozen siblings never participate in tail updates.
@MainActor
final class AssistantStreamingMarkdownRenderBlock: ObservableObject, Identifiable {
    fileprivate struct PreparedUpdate {
        fileprivate let markdown: String
        fileprivate let render: StandaloneRender
    }

    let id: String
    let presentationMode: AssistantMarkdownPresentationMode
    let parseEngine: AssistantMarkdownParseEngine
    let listDepth: Int
    let stableUnorderedList: AssistantStreamingUnorderedListModel?
    let stableOrderedList: AssistantStreamingOrderedListModel?
    let stableQuote: AssistantStreamingQuoteModel?
    let stableCode: AssistantStreamingCodeModel?
    let stableTable: AssistantStreamingTableModel?
    let stableText: AssistantStreamingMarkdownTextModel?
    /// A thematic break. Before this existed every `---` in an answer
    /// instantiated `AssistantFormattedTextView`, the whole document renderer,
    /// to draw a one point line -- measured at 20 of the 217 blocks a fully
    /// expanded page mounts, growing with the content.
    let stableDivider: Bool
    /// Cached from the one canonical render performed at block creation. The
    /// stack can therefore choose heading-aware spacing without reparsing on
    /// every SwiftUI body pass.
    let spacingRole: AssistantMarkdownBlockSpacingRole
    private(set) var markdown: String
    @Published private(set) var fallbackMarkdown: String

    init(_ item: AssistantStreamingMarkdownRenderItem) {
        let stableModels = Self.makeStableModels(
            markdown: item.markdown,
            presentationMode: item.presentationMode,
            parseEngine: item.parseEngine,
            listDepth: item.listDepth
        )
        self.id = item.id
        self.presentationMode = item.presentationMode
        self.parseEngine = item.parseEngine
        self.listDepth = item.listDepth
        self.stableUnorderedList = stableModels.unorderedList
        self.stableOrderedList = stableModels.orderedList
        self.stableQuote = stableModels.quote
        self.stableCode = stableModels.code
        self.stableTable = stableModels.table
        self.stableText = stableModels.text
        self.stableDivider = stableModels.isDivider
        if stableModels.isDivider {
            self.spacingRole = .divider
        } else if let text = stableModels.text {
            self.spacingRole = AssistantMarkdownBlockSpacingResolver.role(
                for: text.attributedText
            )
        } else {
            self.spacingRole = .content
        }
        self.markdown = item.markdown
        self.fallbackMarkdown = item.markdown
    }

    var renderItem: AssistantStreamingMarkdownRenderItem {
        AssistantStreamingMarkdownRenderItem(
            id: id,
            markdown: markdown,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            listDepth: listDepth
        )
    }

    fileprivate func prepareMarkdownUpdate(_ markdown: String) -> PreparedUpdate? {
        guard markdown != self.markdown else { return nil }
        guard AssistantStreamingMarkdownSourceCommitter
                .isAppendOnlyRevision(from: self.markdown, to: markdown)
                || AssistantStreamingMarkdownSourceCommitter
                    .isBoundedMutableTailRevision(
                        from: self.markdown,
                        to: markdown
                    ) else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return nil
        }
        guard let render = Self.standaloneRender(
            markdown: markdown,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            listDepth: listDepth,
            // Mid-stream revision: this exact markdown is superseded by the
            // next token batch and never asked for again.
            storesResult: false
        ) else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return nil
        }

        let canApply: Bool
        switch render {
        case .unorderedList(let items):
            canApply = stableUnorderedList?.canUpdate(with: items) == true
        case .orderedList(let items):
            canApply = stableOrderedList?.canUpdate(with: items) == true
        case .quote(let lines):
            canApply = stableQuote?.canUpdate(with: lines) == true
        case .code(let language, let code):
            canApply = stableCode?.canUpdate(language: language, code: code) == true
        case .text(let attributedText):
            // `spacingRole` is fixed at creation. A paragraph that becomes a
            // heading in place -- a Setext `===` underline arriving -- would
            // otherwise keep content spacing for as long as it stays mounted,
            // and differ from the same answer reopened. Rebuilding the owner
            // is what any other change of block shape already does.
            canApply = stableText?.canUpdate(with: attributedText) == true
                && AssistantMarkdownBlockSpacingResolver.role(
                    for: attributedText
                ) == spacingRole
        case .table(let table):
            canApply = stableTable?.canUpdate(with: table) == true
        case .divider:
            // Rejecting is what already happened here: a thematic break used
            // to produce no standalone render at all, so the guard above
            // turned it away and the block was rebuilt. It has no content to
            // update in place, and the streaming path is not where to go
            // looking for a saving.
            canApply = false
        }
        guard canApply else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return nil
        }
        return PreparedUpdate(markdown: markdown, render: render)
    }

    @discardableResult
    fileprivate func applyPreparedUpdate(_ prepared: PreparedUpdate) -> Bool {
        var didChangeVisibleContent = false
        switch prepared.render {
        case .unorderedList(let items):
            didChangeVisibleContent = stableUnorderedList?.update(with: items) == true
        case .orderedList(let items):
            didChangeVisibleContent = stableOrderedList?.update(with: items) == true
        case .quote(let lines):
            didChangeVisibleContent = stableQuote?.update(with: lines) == true
        case .code(let language, let code):
            didChangeVisibleContent = stableCode?.update(
                language: language,
                code: code
            ) == true
            stableCode?.updateIsClosed(
                !AssistantMarkdownCodeFenceScanner
                    .endsInsideFence(prepared.markdown)
            )
        case .text(let attributedText):
            didChangeVisibleContent = stableText?.update(with: attributedText) == true
                || didChangeVisibleContent
        case .divider:
            // Unreachable: `canApply` never admits one.
            didChangeVisibleContent = false
        case .table(let table):
            didChangeVisibleContent = stableTable?.update(with: table) == true
                || didChangeVisibleContent
        }
        self.markdown = prepared.markdown
        return didChangeVisibleContent
    }

    private struct StableModels {
        let unorderedList: AssistantStreamingUnorderedListModel?
        let orderedList: AssistantStreamingOrderedListModel?
        let quote: AssistantStreamingQuoteModel?
        let code: AssistantStreamingCodeModel?
        let table: AssistantStreamingTableModel?
        let text: AssistantStreamingMarkdownTextModel?
        /// A thematic break carries nothing, so it needs no model -- only a
        /// mark saying the block view may draw the rule itself.
        var isDivider = false
    }

    fileprivate enum StandaloneRender {
        case text(NSAttributedString)
        case unorderedList([AssistantUnorderedListRenderItem])
        case orderedList([AssistantOrderedListRenderItem])
        case quote([AssistantQuoteRenderLine])
        case code(language: String?, code: String)
        case table(AssistantMarkdownTableRenderModel)
        case divider
    }

    /// Classify one block from a single canonical parse. Previously every
    /// source append rendered the same Markdown independently as text, list,
    /// and table candidates. Besides tripling parser work, that kept the main
    /// actor busy long enough for already-received provider chunks to appear
    /// stalled and then catch up together.
    /// - Parameter storesResult: whether this render is worth caching. A block
    ///   being created is: the same markdown is asked for again every time the
    ///   message is re-mounted from history. A block being *updated* mid-stream
    ///   is not -- its markdown is still growing, so every revision is a
    ///   different cache key that nothing will ever ask for again, and storing
    ///   them evicts the entries that would be. Measured at 37.5 such inserts
    ///   per second of streaming, with zero hits across an entire answer.
    private static func standaloneRender(
        markdown: String,
        presentationMode: AssistantMarkdownPresentationMode,
        parseEngine: AssistantMarkdownParseEngine,
        listDepth: Int,
        storesResult: Bool
    ) -> StandaloneRender? {
        let sections = AssistantMarkdownPipeline.renderSections(
            from: markdown,
            usesCompletionLayout: false,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            storesResult: storesResult
        )
        guard sections.count == 1 else { return nil }
        switch sections[0] {
        case .text(let attributedText):
            return .text(attributedText)
        case .unorderedList(let items):
            guard listDepth > 0 else { return .unorderedList(items) }
            return .unorderedList(items.map { item in
                AssistantUnorderedListRenderItem(
                    content: item.content,
                    indentationLevel: item.indentationLevel + listDepth,
                    taskState: item.taskState,
                    presentation: item.presentation
                )
            })
        case .orderedList(let items):
            guard listDepth > 0 else { return .orderedList(items) }
            return .orderedList(items.map { item in
                AssistantOrderedListRenderItem(
                    number: item.number,
                    content: item.content,
                    indentationLevel: item.indentationLevel + listDepth
                )
            })
        case .quote(let lines):
            return .quote(lines)
        case .code(let language, let code):
            return .code(language: language, code: code)
        case .table(let table):
            return .table(table)
        case .divider:
            return .divider
        case .displayMath:
            return nil
        }
    }

    private static func makeStableModels(
        markdown: String,
        presentationMode: AssistantMarkdownPresentationMode,
        parseEngine: AssistantMarkdownParseEngine,
        listDepth: Int
    ) -> StableModels {
        switch standaloneRender(
            markdown: markdown,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            listDepth: listDepth,
            // A newly mounted block is asked for again on every later
            // re-mount of this message, so it is worth keeping.
            storesResult: true
        ) {
        case .text(let attributedText):
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: nil,
                code: nil,
                table: nil,
                text: AssistantStreamingMarkdownTextModel(
                    attributedText: attributedText
                )
            )
        case .unorderedList(let items):
            return StableModels(
                unorderedList: AssistantStreamingUnorderedListModel(items: items),
                orderedList: nil,
                quote: nil,
                code: nil,
                table: nil,
                text: nil
            )
        case .orderedList(let items):
            return StableModels(
                unorderedList: nil,
                orderedList: AssistantStreamingOrderedListModel(items: items),
                quote: nil,
                code: nil,
                table: nil,
                text: nil
            )
        case .quote(let lines):
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: AssistantStreamingQuoteModel(lines: lines),
                code: nil,
                table: nil,
                text: nil
            )
        case .code(let language, let code):
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: nil,
                code: AssistantStreamingCodeModel(
                    language: language,
                    code: code,
                    isClosed: !AssistantMarkdownCodeFenceScanner
                        .endsInsideFence(markdown)
                ),
                table: nil,
                text: nil
            )
        case .table(let table):
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: nil,
                code: nil,
                table: AssistantStreamingTableModel(table: table),
                text: nil
            )
        case .divider:
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: nil,
                code: nil,
                table: nil,
                text: nil,
                isDivider: true
            )
        case nil:
            return StableModels(
                unorderedList: nil,
                orderedList: nil,
                quote: nil,
                code: nil,
                table: nil,
                text: nil
            )
        }
    }
}
