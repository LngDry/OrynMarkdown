import Combine
import SwiftUI
import UIKit

// The text view a block mounts: the SwiftUI wrapper, its coordinator
// (delegate, links, selection) and the update policy it follows.

@MainActor
protocol AssistantMarkdownURLOpening: AnyObject {
    func open(_ url: URL)
}

@MainActor
final class SystemAssistantMarkdownURLOpener: AssistantMarkdownURLOpening {
    func open(_ url: URL) {
        UIApplication.shared.open(url)
    }
}

nonisolated enum AssistantMarkdownTextUpdatePolicy: Equatable, Sendable {
    /// Rich Markdown may only refine its bounded active suffix. Rejecting a
    /// wider replacement preserves the identity and layout of painted rich
    /// content.
    case protectedRichText

    /// The live literal lane is one stable TextKit owner whose source can be
    /// reset when a sealed prefix is promoted to rich Markdown. Appends still
    /// take the cheap NSTextStorage path; only that infrequent ownership
    /// transfer replaces the lane's complete source.
    case replaceableLiteralTail
}

@MainActor
/// Public only because `MarkdownSelectableTextView` is: a representable's
/// coordinator type and its delegate methods must be as visible as the view.
/// Nothing outside the package constructs or calls it.
@_spi(OrynHost) public final class AssistantMarkdownTextViewCoordinator: NSObject, UITextViewDelegate {
    private let urlOpener: AssistantMarkdownURLOpening
    private let updatePolicy: AssistantMarkdownTextUpdatePolicy
    private weak var observedTextView: UITextView?
    private weak var interactionStore:
        AssistantMarkdownTextInteractionStore?
    private var pendingTextUpdate: NSAttributedString?
    private(set) var sourceAttributedText: NSAttributedString?
    private var frozenSourceLineBreakOffsets: [Int] = []
    /// Display offset where the live tail's first visual line starts. Every
    /// line before it ends in a hard break or a frozen separator, so a pure
    /// append cannot move it and the next freeze pass starts here instead of
    /// walking the whole text again.
    private(set) var settledDisplayLength = 0
    private(set) var measuredWidth: CGFloat?
    private(set) var measuredHeight: CGFloat?
    private var sourceRevision = 0
    private var measuredSourceRevision: Int?
    private var measuredContentSizeCategory: UIContentSizeCategory?
    private var heightStabilizer = AssistantMarkdownTextHeightStabilizer()
    private(set) var isSelectionInteractionActive = false
    /// The table the text is a cell of; nil outside one.
    weak var tableCopySource: (any AssistantMarkdownTableCopySource)?
    /// Set while this view belongs to a streaming answer and new text fades
    /// in (`AssistantMarkdownReveal`).
    private var revealScope: AssistantMarkdownRevealScope?
    private var revealAnimator: AssistantMarkdownRevealAnimator?

    var hasPendingTextUpdate: Bool {
        pendingTextUpdate != nil
    }

    init(
        urlOpener: AssistantMarkdownURLOpening,
        updatePolicy: AssistantMarkdownTextUpdatePolicy = .protectedRichText
    ) {
        self.urlOpener = urlOpener
        self.updatePolicy = updatePolicy
    }

    @discardableResult
    func recordMeasurement(
        width: CGFloat,
        height: CGFloat,
        contentSizeCategory: UIContentSizeCategory? = nil
    ) -> CGFloat {
        if let previousCategory = measuredContentSizeCategory,
           let contentSizeCategory,
           previousCategory != contentSizeCategory {
            // Dynamic Type is a real layout epoch. A reservation made with
            // the old font metrics must not constrain the new typography.
            heightStabilizer.reset()
        }
        let measuredHeight = switch updatePolicy {
        case .protectedRichText:
            heightStabilizer.stabilizedHeight(
                height,
                availableWidth: width
            )
        case .replaceableLiteralTail:
            // The literal lane is deliberately replaceable when its source is
            // promoted into a rich block. Keeping its old height would leave
            // a second, empty reservation beneath the promoted content.
            height
        }
        measuredWidth = width
        self.measuredHeight = measuredHeight
        measuredSourceRevision = sourceRevision
        measuredContentSizeCategory = contentSizeCategory
        return measuredHeight
    }

    func installInitialSource(_ source: NSAttributedString) {
        sourceAttributedText = source
        frozenSourceLineBreakOffsets.removeAll(keepingCapacity: true)
        settledDisplayLength = 0
        invalidateMeasurementForSourceChange()
    }

    func recordAppliedSource(_ source: NSAttributedString) {
        sourceAttributedText = source
        invalidateMeasurementForSourceChange()
    }

    func cachedMeasuredHeight(
        for width: CGFloat,
        contentSizeCategory: UIContentSizeCategory? = nil
    ) -> CGFloat? {
        guard measuredSourceRevision == sourceRevision,
              measuredWidth == width,
              measuredContentSizeCategory == contentSizeCategory else {
            return nil
        }
        return measuredHeight
    }

    private func invalidateMeasurementForSourceChange() {
        sourceRevision &+= 1
        measuredSourceRevision = nil
    }

    func recordSettledDisplayLength(_ length: Int) {
        settledDisplayLength = length
    }

    func recordFrozenSourceLineBreak(at offset: Int) {
        guard offset > 0,
              sourceAttributedText.map({ offset < $0.length }) == true,
              !frozenSourceLineBreakOffsets.contains(offset) else {
            return
        }
        frozenSourceLineBreakOffsets.append(offset)
        frozenSourceLineBreakOffsets.sort()
    }

    func sourceOffset(forDisplayOffset displayOffset: Int) -> Int {
        var sourceOffset = displayOffset
        for breakOffset in frozenSourceLineBreakOffsets {
            if breakOffset <= sourceOffset {
                sourceOffset -= 1
            } else {
                break
            }
        }
        return max(0, sourceOffset)
    }

    /// The source text behind a displayed selection, without the frozen
    /// U+2028 separators; nil when none are mounted and the display already
    /// is the source.
    ///
    /// The k-th frozen break (sorted) sits at display index `offset + k`, so
    /// a display boundary maps to itself minus the separators strictly
    /// before it. Unlike `sourceOffset(forDisplayOffset:)`, which serves the
    /// insertion walk, this is exact when a boundary lands on a separator.
    func sourceSelection(forDisplayRange range: NSRange) -> NSAttributedString? {
        guard !frozenSourceLineBreakOffsets.isEmpty,
              let sourceAttributedText,
              range.location != NSNotFound else {
            return nil
        }
        func sourceBoundary(_ displayOffset: Int) -> Int {
            let separatorsBefore = frozenSourceLineBreakOffsets.enumerated()
                .filter { $0.element + $0.offset < displayOffset }
                .count
            return min(sourceAttributedText.length, max(0, displayOffset - separatorsBefore))
        }
        let start = sourceBoundary(range.location)
        let end = max(start, sourceBoundary(NSMaxRange(range)))
        return sourceAttributedText.attributedSubstring(
            from: NSRange(location: start, length: end - start)
        )
    }

    /// Where `sourceRange` is drawn: each source character moves up by the
    /// frozen separators at or before its offset, the k-th of which sits at
    /// display index `offset + k`. A separator frozen inside the range is
    /// inside the display range too.
    func displayRange(forSourceRange sourceRange: NSRange) -> NSRange {
        guard sourceRange.length > 0 else { return sourceRange }
        func display(_ offset: Int) -> Int {
            offset + frozenSourceLineBreakOffsets.prefix { $0 <= offset }.count
        }
        let start = display(sourceRange.location)
        let end = display(NSMaxRange(sourceRange) - 1) + 1
        return NSRange(location: start, length: end - start)
    }

    // MARK: Reveal

    /// Joins `scope` when the view is mounted: the text the reader has not
    /// seen yet fades in, and so does every later append. Mounted with a
    /// part that is fading in (`AssistantMarkdownRevealOnAppear`), a table
    /// row or a list item, the text it starts with fades with that part.
    func beginReveal(
        scope: AssistantMarkdownRevealScope?,
        containerStart: CFTimeInterval? = nil,
        in textView: UITextView,
        now: CFTimeInterval = CACurrentMediaTime()
    ) {
        guard let scope,
              updatePolicy == .protectedRichText,
              AssistantMarkdownReveal.timing != nil,
              let sourceAttributedText else {
            revealScope = nil
            return
        }
        revealScope = scope
        guard !AssistantMarkdownRevealOnAppear.appearsWithContainer(containerStart, now: now) else {
            return
        }
        let source = sourceAttributedText.string as NSString
        let shown = scope.shownLength(of: source)
        guard shown < source.length else { return }
        reveal(NSRange(location: shown, length: source.length - shown), in: textView)
    }

    /// Fades in `sourceRange`, text just appended to the source.
    func revealAppended(_ sourceRange: NSRange, in textView: UITextView) {
        guard revealScope != nil else { return }
        reveal(sourceRange, in: textView)
    }

    /// The setting is read per batch, so changing it applies to the next
    /// text that arrives.
    private func reveal(_ sourceRange: NSRange, in textView: UITextView) {
        guard let timing = AssistantMarkdownReveal.timing,
              let sourceAttributedText else { return }
        if revealAnimator == nil {
            revealAnimator = AssistantMarkdownRevealAnimator(textView: textView) { [weak self] range in
                self?.displayRange(forSourceRange: range) ?? range
            }
        }
        let groups = AssistantMarkdownReveal.wordGroups(
            in: sourceAttributedText.string as NSString,
            range: sourceRange
        )
        revealAnimator?.reveal(groups, timing: timing)
    }

    /// An edit at `sourceOffset` replaced what fades from there on.
    func finishReveal(from sourceOffset: Int) {
        revealAnimator?.finish(from: sourceOffset)
    }

    func finishReveal() {
        revealAnimator?.finishAll()
    }

    /// Before the view leaves: everything opaque, and what it showed is
    /// recorded so a later mount does not fade it again.
    func endReveal() {
        revealAnimator?.finishAll()
        if let revealScope, let sourceAttributedText {
            revealScope.recordShown(sourceAttributedText.string as NSString)
        }
        revealScope = nil
    }

    func resetFrozenLineLayout(in textView: UITextView) {
        // Any edit that is not a pure append may reach back before the
        // settled line, so the next freeze pass walks from the top.
        settledDisplayLength = 0
        guard let sourceAttributedText else { return }
        // The display storage differs from the source by exactly the frozen
        // breaks -- that offset arithmetic is what `sourceOffset(forDisplayOffset:)`
        // encodes. With none recorded the two are already identical, so the
        // rewrite below replaces the storage with itself. It is not needed to
        // invalidate layout either: `fittingHeight` sets the container size and
        // drives `ensureLayout` itself.
        //
        // This is not a rare case. A device trace of conversation switching
        // measured 677 resets, every one of them with nothing frozen, because
        // a degenerate width proposal gets recorded as a real measurement and
        // the next genuine width then reads as a container-width change.
        guard !frozenSourceLineBreakOffsets.isEmpty else { return }
        frozenSourceLineBreakOffsets.removeAll(keepingCapacity: true)
        textView.textStorage.setAttributedString(sourceAttributedText)
    }

    /// `resetFrozenLineLayout(in:)` for an edit at `sourceOffset`: the frozen
    /// breaks before it stay, so the lines above the edited one keep where
    /// they were painted. Restoring every break made a link's closing --
    /// its destination arriving, one attribute changing -- lay the whole
    /// paragraph out again from its source, and lines that had been kept
    /// on screen (`keepPaintedTailOnItsLine`) re-wrapped (2026-10-09 layout
    /// scan). Returns how many breaks stay, all of them before the edit.
    @discardableResult
    func resetFrozenLineLayout(
        in textView: UITextView,
        keepingBreaksBefore sourceOffset: Int
    ) -> Int {
        settledDisplayLength = 0
        let kept = frozenSourceLineBreakOffsets.filter { $0 < sourceOffset }
        guard kept.count < frozenSourceLineBreakOffsets.count,
              let sourceAttributedText else {
            return kept.count
        }
        frozenSourceLineBreakOffsets = kept
        let display = NSMutableAttributedString(attributedString: sourceAttributedText)
        for offset in kept.reversed() {
            var attributes = display.attributes(at: max(0, offset - 1), effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .assistantMathAlternativeText)
            display.insert(NSAttributedString(string: "\u{2028}", attributes: attributes), at: offset)
        }
        textView.textStorage.setAttributedString(display)
        return kept.count
    }

    func stableMeasurementWidth(for proposedWidth: CGFloat) -> CGFloat {
        let alignedWidth = AssistantMarkdownTextWidthStabilityPolicy.pixelAligned(
            proposedWidth
        )
        guard let measuredWidth,
              AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
                  measuredWidth,
                  for: alignedWidth
              ) else {
            return alignedWidth
        }
        return measuredWidth
    }

    func observe(_ textView: UITextView) {
        observedTextView = textView
    }

    func attachInteractionStore(
        _ store: AssistantMarkdownTextInteractionStore?,
        to textView: UITextView
    ) {
        guard interactionStore !== store else {
            store?.register(textView)
            return
        }
        if let observedTextView {
            interactionStore?.unregister(observedTextView)
        }
        interactionStore = store
        store?.register(textView)
    }

    func detachInteractionStore(from textView: UITextView) {
        interactionStore?.unregister(textView)
        interactionStore = nil
    }

    @discardableResult
    func stagePendingTextUpdate(
        _ attributedText: NSAttributedString,
        whileSelecting: Bool
    ) -> Bool {
        guard whileSelecting else {
            return false
        }
        pendingTextUpdate = attributedText
        return true
    }

    func consumePendingTextUpdate() -> NSAttributedString? {
        defer { pendingTextUpdate = nil }
        return pendingTextUpdate
    }

    @discardableResult
    func openURL(_ url: URL) -> Bool {
        urlOpener.open(url)
        return false
    }

    public func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        guard case .link(let url) = textItem.content else {
            return defaultAction
        }

        return UIAction { [weak self] _ in
            self?.openURL(url)
        }
    }

    public func textView(
        _ textView: UITextView,
        editMenuForTextIn range: NSRange,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        // Nil shows the system's own menu.
        tableCopySource.map {
            AssistantMarkdownCopyMenu.menu(for: $0, suggestedActions: suggestedActions)
        }
    }

    public func textViewDidBeginEditing(_ textView: UITextView) {
        isSelectionInteractionActive = true
    }

    public func textViewDidChangeSelection(_ textView: UITextView) {
        isSelectionInteractionActive = textView.isFirstResponder
        // Selected text is drawn as it is.
        if textView.selectedRange.length > 0 {
            finishReveal()
        }
    }

    public func textViewDidEndEditing(_ textView: UITextView) {
        isSelectionInteractionActive = false
        flushPendingTextUpdate()
    }

    private func flushPendingTextUpdate() {
        guard let textView = observedTextView,
              let pendingTextUpdate = consumePendingTextUpdate(),
              sourceAttributedText?.isEqual(to: pendingTextUpdate) != true else {
            return
        }
        AssistantMarkdownTextViewUpdater.apply(
            pendingTextUpdate,
            to: textView,
            coordinator: self,
            updatePolicy: updatePolicy
        )
    }
}

@_spi(OrynHost) public struct MarkdownSelectableTextView: UIViewRepresentable {
    @Environment(\.assistantMarkdownTextInteractionStore)
    private var interactionStore
    @Environment(\.assistantMarkdownRevealScope)
    private var revealScope
    @Environment(\.assistantMarkdownRevealContainerStart)
    private var revealContainerStart
    @Environment(\.assistantMarkdownTableCopySource)
    private var tableCopySource
#if DEBUG
    @Environment(\.freezeProbeLabel) private var probeLabel
#endif

    let attributedText: NSAttributedString
    let updatePolicy: AssistantMarkdownTextUpdatePolicy

    init(
        attributedText: NSAttributedString,
        updatePolicy: AssistantMarkdownTextUpdatePolicy = .protectedRichText
    ) {
        self.attributedText = attributedText
        self.updatePolicy = updatePolicy
    }

    /// Selectable rich text outside a Markdown answer (Oryn: the expanded
    /// reasoning), with the answer text's update rules.
    public init(attributedText: NSAttributedString) {
        self.init(attributedText: attributedText, updatePolicy: .protectedRichText)
    }

    public func makeCoordinator() -> AssistantMarkdownTextViewCoordinator {
        AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener(),
            updatePolicy: updatePolicy
        )
    }

    public func makeUIView(context: Context) -> UITextView {
#if DEBUG
        // How many text views an open builds, and what they cost.
        let started = AssistantMarkdownTextViewInstrumentation.begin()
        defer { AssistantMarkdownTextViewInstrumentation.end(started) }
#endif
        let textView = AssistantMarkdownTextViewPool.borrow(
            attributedText: attributedText
        )
        textView.delegate = context.coordinator
        context.coordinator.observe(textView)
        context.coordinator.tableCopySource = tableCopySource
        context.coordinator.attachInteractionStore(
            interactionStore,
            to: textView
        )
        context.coordinator.installInitialSource(attributedText)
        context.coordinator.beginReveal(
            scope: revealScope,
            containerStart: revealContainerStart,
            in: textView
        )
        return textView
    }

    public func updateUIView(_ textView: UITextView, context: Context) {
#if DEBUG
        if let probeLabel {
            AssistantMarkdownTextViewUpdater.probeLabel = probeLabel
            defer { AssistantMarkdownTextViewUpdater.probeLabel = nil }
            AssistantMarkdownDebugProbes.timed("\(probeLabel)Update") {
                updateTextView(textView, context: context)
            }
            return
        }
#endif
        updateTextView(textView, context: context)
    }

    private func updateTextView(_ textView: UITextView, context: Context) {
        if textView.delegate !== context.coordinator {
            textView.delegate = context.coordinator
        }
        context.coordinator.observe(textView)
        context.coordinator.tableCopySource = tableCopySource
        context.coordinator.attachInteractionStore(
            interactionStore,
            to: textView
        )

        let isSelecting = textView.isFirstResponder
            || context.coordinator.isSelectionInteractionActive
        if context.coordinator.stagePendingTextUpdate(
            attributedText,
            whileSelecting: isSelecting
        ) {
            return
        }
        _ = context.coordinator.consumePendingTextUpdate()

        guard context.coordinator.sourceAttributedText?.isEqual(to: attributedText) != true else {
            return
        }
        AssistantMarkdownTextViewUpdater.apply(
            attributedText,
            to: textView,
            coordinator: context.coordinator,
            updatePolicy: updatePolicy
        )
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? 320
        let alignedWidth = AssistantMarkdownTextWidthStabilityPolicy.pixelAligned(proposedWidth)
        // Nothing measured yet and the proposal is degenerate: this is
        // SwiftUI probing the cell before a real container width has
        // propagated. Answering costs a full TextKit layout in a one-point
        // container -- every glyph on its own line -- for a height that
        // describes nothing, and `recordMeasurement` would then store the
        // sentinel as this view's measured width, so the genuine width behind
        // it reads as a container-width change. Decline instead; the real
        // proposal follows immediately.
        //
        // Deliberately narrow: once a real width has been measured,
        // `stableMeasurementWidth` already keeps it against a degenerate
        // proposal, so this only covers the first pass.
        if context.coordinator.measuredWidth == nil,
           AssistantMarkdownTextWidthStabilityPolicy.isDegenerate(alignedWidth) {
            return nil
        }
        if let measuredWidth = context.coordinator.measuredWidth,
           !AssistantMarkdownTextWidthStabilityPolicy.shouldKeepExistingWidth(
               measuredWidth,
               for: alignedWidth
           ) {
            // A real container-width change (rotation, split view, Dynamic Type)
            // is an explicit reflow event. Remove presentation-only frozen line
            // breaks before measuring at the new width.
            context.coordinator.resetFrozenLineLayout(in: uiView)
        }
        let width = context.coordinator.stableMeasurementWidth(for: proposedWidth)
        let contentSizeCategory = uiView.traitCollection
            .preferredContentSizeCategory
        if let height = context.coordinator.cachedMeasuredHeight(
            for: width,
            contentSizeCategory: contentSizeCategory
        ) {
            return CGSize(width: width, height: height)
        }
#if DEBUG
        let fittedHeight = probeLabel.map { label in
            AssistantMarkdownDebugProbes.timed("\(label)Fit") {
                AssistantMarkdownTextViewUpdater.fittingHeight(for: uiView, width: width)
            }
        } ?? AssistantMarkdownTextViewUpdater.fittingHeight(for: uiView, width: width)
#else
        let fittedHeight = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: uiView,
            width: width
        )
#endif
        let height = context.coordinator.recordMeasurement(
            width: width,
            height: fittedHeight,
            contentSizeCategory: contentSizeCategory
        )
        return CGSize(width: width, height: height)
    }

    public static func dismantleUIView(
        _ uiView: UITextView,
        coordinator: AssistantMarkdownTextViewCoordinator
    ) {
        // A block leaving the virtualized LazyVStack
        // is torn down while its selection can still be live. UIKit resolves a
        // pending edit menu or selection drag against the selection's own view,
        // which by then has no window -- "UIPreviewTarget requires that the
        // container view is in a window".
        uiView.selectedTextRange = nil
        coordinator.endReveal()
        coordinator.detachInteractionStore(from: uiView)
        AssistantMarkdownTextViewPool.give(back: uiView)
    }
}
