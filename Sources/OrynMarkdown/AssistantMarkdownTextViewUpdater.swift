import Combine
import SwiftUI
import UIKit

// Applying text to a mounted text view: the bounded TextKit patch, width
// and height stability, layout invalidation, and the view and container
// classes the factory makes.

@MainActor
enum AssistantMarkdownTextViewUpdater {
    /// The fade mode across a patch that is not a pure append -- most
    /// often a restyle, the tail of a bold span or a code span closing,
    /// which replaces it with the same characters and the new ones after.
    /// Text whose characters did not change keeps fading on its clock, new
    /// characters fade in like an append, and only characters that did
    /// change are drawn as they are. Ending every fade from the patch on
    /// drew a restyled line and its new words at once while the words
    /// before it were still fading (user, 2026-10-15).
    private static func revealPatched(
        _ patch: AssistantMarkdownAttributedTextUpdate.StreamingTailPatch,
        replacing previous: NSAttributedString,
        in textView: UITextView,
        coordinator: AssistantMarkdownTextViewCoordinator
    ) {
        let location = patch.replacementRange.location
        let old = (previous.string as NSString).substring(with: patch.replacementRange) as NSString
        let new = patch.replacement.string as NSString
        var kept = 0
        let limit = min(old.length, new.length)
        while kept < limit, old.character(at: kept) == new.character(at: kept) {
            kept += 1
        }
        coordinator.finishReveal(from: location + kept)
        let fresh = max(kept, old.length)
        if new.length > fresh {
            coordinator.revealAppended(
                NSRange(location: location + fresh, length: new.length - fresh),
                in: textView
            )
        }
    }

    static func apply(
        _ attributedText: NSAttributedString,
        to textView: UITextView,
        coordinator: AssistantMarkdownTextViewCoordinator,
        updatePolicy: AssistantMarkdownTextUpdatePolicy = .protectedRichText
    ) {
        let measuredWidth = coordinator.measuredWidth
        let previousHeight = coordinator.measuredHeight
#if DEBUG
        laps = probeLabel.map(AssistantMarkdownTextViewUpdateLaps.init)
        defer {
            laps?.finish(displayLength: textView.textStorage.length)
            laps = nil
        }
#endif
        UIView.performWithoutAnimation {
            let currentSource = coordinator.sourceAttributedText
                ?? textView.attributedText
                ?? NSAttributedString(string: "")
            let patch = AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
                current: currentSource,
                next: attributedText
            )
            lap("patch")
            if let patch {
                if patch.replacementRange.length > 0
                    || patch.replacement.length > 0 {
                    let isPureSourceAppend = patch.replacementRange.length == 0
                        && patch.replacementRange.location == currentSource.length
                    var painted: PaintedTail?
                    var appended: NSRange?
                    if updatePolicy == .protectedRichText, isPureSourceAppend {
                        painted = paintedTail(of: textView)
                        // Frozen U+2028 separators exist only before the live
                        // final visual line, so a true source append is also a
                        // display append. Keep the mounted prefix untouched.
                        // Reinstalling the source here used to emit a full
                        // TextStorage edit from offset zero and recreate every
                        // inline-math attachment, forcing text/formula lines
                        // above the cursor to lay out again on every token.
                        textView.textStorage.append(patch.replacement)
                        appended = NSRange(
                            location: currentSource.length,
                            length: patch.replacement.length
                        )
                    } else {
                        // Presentation-only frozen line separators make display
                        // offsets differ from source offsets. Restore the exact
                        // source before applying a source-range patch, then freeze
                        // completed lines again after the bounded tail settles.
                        var displayRange = patch.replacementRange
                        if updatePolicy == .protectedRichText {
                            displayRange.location += coordinator.resetFrozenLineLayout(
                                in: textView,
                                keepingBreaksBefore: patch.replacementRange.location
                            )
                        }
                        textView.textStorage.replaceCharacters(
                            in: displayRange,
                            with: patch.replacement
                        )
                    }
                    coordinator.recordAppliedSource(attributedText)
                    lap("storage")
                    if updatePolicy == .protectedRichText,
                       let measuredWidth,
                       measuredWidth > 0 {
                        freezeCompletedVisualLines(
                            in: textView,
                            width: measuredWidth,
                            coordinator: coordinator,
                            keeping: painted
                        )
                        lap("freeze")
                    }
                    // After the freeze, so the new text's separators are
                    // known when it is mapped to glyphs.
                    if let appended {
                        coordinator.revealAppended(appended, in: textView)
                    } else {
                        revealPatched(
                            patch,
                            replacing: currentSource,
                            in: textView,
                            coordinator: coordinator
                        )
                    }
                }
            } else if updatePolicy == .replaceableLiteralTail {
                // A sealed Markdown boundary moves an already visible prefix
                // out of this literal lane. Keep the UIView identity stable
                // and replace only its storage; SwiftUI must not destroy and
                // recreate a growing Text subtree for that transfer.
                coordinator.finishReveal()
                textView.textStorage.setAttributedString(attributedText)
                coordinator.installInitialSource(attributedText)
            } else {
                // The render model has already enforced the bounded mutable
                // tail contract before publishing this value. SwiftUI may
                // nevertheless coalesce several of those accepted revisions
                // into one `updateUIView` call. In particular, skipping the
                // small raw-TeX -> attachment transition and then receiving a
                // long prose suffix can no longer be expressed as one bounded
                // patch from this UITextView's older cursor.
                //
                // Rejecting again here permanently stranded the mounted view:
                // its coordinator cursor stayed old while the render model
                // kept advancing (and producing haptics), so every later
                // revision was rejected for the same reason. Converge this
                // downstream cache to the authoritative model in place. This
                // rare recovery may remeasure the active block once, but it
                // cannot lose content or hold the rest of the answer.
                coordinator.finishReveal()
                coordinator.resetFrozenLineLayout(in: textView)
                textView.textStorage.setAttributedString(attributedText)
                coordinator.installInitialSource(attributedText)
                AssistantMarkdownRenderDiagnostics.recordPlainTextRecovery()
                if let measuredWidth, measuredWidth > 0 {
                    freezeCompletedVisualLines(
                        in: textView,
                        width: measuredWidth,
                        coordinator: coordinator
                    )
                }
            }

            guard let measuredWidth, measuredWidth > 0 else {
                textView.invalidateIntrinsicContentSize()
                return
            }

            let fittedHeight = fittingHeight(
                for: textView,
                width: measuredWidth
            )
            lap("fit")
            let nextHeight = coordinator.recordMeasurement(
                width: measuredWidth,
                height: fittedHeight,
                contentSizeCategory: textView.traitCollection
                    .preferredContentSizeCategory
            )
            if AssistantMarkdownTextLayoutInvalidationPolicy.shouldInvalidate(
                previousHeight: previousHeight,
                nextHeight: nextHeight
            ) {
                textView.invalidateIntrinsicContentSize()
            }
            lap("invalidate")
        }
    }

#if DEBUG
    /// Set by a probed `MarkdownSelectableTextView` for the length of one
    /// update; `apply` then times its steps.
    static var probeLabel: String?
    private static var laps: AssistantMarkdownTextViewUpdateLaps?
#endif

    private static func lap(_ step: String) {
#if DEBUG
        laps?.lap(step)
#endif
    }

    /// TextKit is allowed to lay out the mutable tail once. Every completed
    /// visual line is then sealed with a presentation-only line separator, so
    /// later suffixes cannot move glyphs that the user has already read.
    /// What was on screen before an append: the display length, and where
    /// its last visual line started.
    struct PaintedTail {
        let length: Int
        let lineStart: Int
    }

    private static func freezeCompletedVisualLines(
        in textView: UITextView,
        width: CGFloat,
        coordinator: AssistantMarkdownTextViewCoordinator,
        keeping painted: PaintedTail? = nil
    ) {
        guard textView.textStorage.length > 0 else { return }
        let horizontalInsets = textView.textContainerInset.left
            + textView.textContainerInset.right
        textView.textContainer.size = CGSize(
            width: max(1, width - horizontalInsets),
            height: CGFloat.greatestFiniteMagnitude
        )
        lap("freeze.size")
        let layoutManager = textView.layoutManager
        layoutManager.ensureLayout(for: textView.textContainer)
        lap("freeze.layout")
        if let painted {
            keepPaintedTailOnItsLine(painted, in: textView, coordinator: coordinator)
        }
        let glyphRange = layoutManager.glyphRange(for: textView.textContainer)
        guard glyphRange.length > 0 else { return }

        // Lines before the settled offset were frozen or hard-broken by an
        // earlier pass and a pure append cannot reflow them. Walking them
        // again made every streamed token cost the whole text (2026-09-26:
        // the expanded reasoning view, 44 ms per update).
        let settledLength = freezeScanStartsAtSettledLine
            ? min(coordinator.settledDisplayLength, textView.textStorage.length - 1)
            : 0
        let scanStart = layoutManager.glyphIndexForCharacter(at: settledLength)
        let scanRange = NSRange(
            location: scanStart,
            length: NSMaxRange(glyphRange) - scanStart
        )
        var lineCharacterRanges: [NSRange] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: scanRange
        ) { _, _, _, lineGlyphRange, _ in
            lineCharacterRanges.append(
                layoutManager.characterRange(
                    forGlyphRange: lineGlyphRange,
                    actualGlyphRange: nil
                )
            )
        }
#if DEBUG
        if let probeLabel {
            AssistantMarkdownDebugProbes.count(
                "\(probeLabel)/scannedLines",
                by: lineCharacterRanges.count
            )
        }
#endif
        lap("freeze.scan")
        guard let lastLine = lineCharacterRanges.last else { return }
        guard lineCharacterRanges.count > 1 else {
            coordinator.recordSettledDisplayLength(lastLine.location)
            return
        }

        let storageString = textView.textStorage.string as NSString
        var displayOffsets: [Int] = []
        for range in lineCharacterRanges.dropLast() {
            let displayOffset = NSMaxRange(range)
            guard displayOffset > 0,
                  displayOffset < storageString.length else {
                continue
            }
            let preceding = storageString.character(at: displayOffset - 1)
            if preceding == 0x0A || preceding == 0x0D || preceding == 0x2028 {
                continue
            }
            displayOffsets.append(displayOffset)
        }

        for displayOffset in displayOffsets.sorted(by: >) {
            let sourceOffset = coordinator.sourceOffset(forDisplayOffset: displayOffset)
            var attributes = textView.textStorage.attributes(
                at: max(0, min(displayOffset - 1, textView.textStorage.length - 1)),
                effectiveRange: nil
            )
            if attributes[.attachment] != nil,
               displayOffset < textView.textStorage.length {
                attributes = textView.textStorage.attributes(
                    at: displayOffset,
                    effectiveRange: nil
                )
            }
            // A presentation-only line separator must never itself become a
            // second formula glyph. When a visual line ended at an inline
            // attachment, copying all preceding attributes also copied the
            // attachment and its alternative text onto U+2028, changing that
            // line's height during the next layout pass.
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .assistantMathAlternativeText)
            textView.textStorage.insert(
                NSAttributedString(string: "\u{2028}", attributes: attributes),
                at: displayOffset
            )
            coordinator.recordFrozenSourceLineBreak(at: sourceOffset)
        }
        // Every separator went in before the last line's start.
        coordinator.recordSettledDisplayLength(
            lastLine.location + displayOffsets.count
        )
        lap("freeze.insert")
        layoutManager.ensureLayout(for: textView.textContainer)
    }

    /// An append can also move what is already on the last line: the end of
    /// a line that was full enough wraps with the text after it -- `优化`
    /// went down when `，` came (a line may not start with it), `数）` when
    /// `，` came -- and the glyphs the reader had just seen jumped to the
    /// next line (2026-10-09 layout scan). Break the line where the painted
    /// text ended, as `freezeCompletedVisualLines` does for completed lines,
    /// so the new text starts the next line instead. The painted text fitted
    /// on its line, so the break keeps it exactly where it was; the cost is a
    /// `，` or `）` at the start of a line until the answer is reopened.
    /// Where the last painted line starts, read from the layout itself: the
    /// settled offset is only where the next freeze pass starts walking, and
    /// read as the line's start it once broke a line that had not moved
    /// (`or` / ` AppArmor,`, 2026-10-09 comparison images).
    private static func paintedTail(of textView: UITextView) -> PaintedTail? {
        let length = textView.textStorage.length
        guard length > 0 else { return nil }
        let layoutManager = textView.layoutManager
        layoutManager.ensureLayout(for: textView.textContainer)
        var lineGlyphs = NSRange()
        layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: length - 1),
            effectiveRange: &lineGlyphs
        )
        return PaintedTail(
            length: length,
            lineStart: layoutManager.characterIndexForGlyph(at: lineGlyphs.location)
        )
    }

    private static func keepPaintedTailOnItsLine(
        _ painted: PaintedTail,
        in textView: UITextView,
        coordinator: AssistantMarkdownTextViewCoordinator
    ) {
        let storage = textView.textStorage
        guard painted.length > 0,
              painted.length < storage.length,
              painted.lineStart < painted.length else {
            return
        }
        let string = storage.string as NSString
        let lastPainted = string.character(at: painted.length - 1)
        guard lastPainted != 0x0A, lastPainted != 0x0D, lastPainted != 0x2028 else { return }
        // Not inside a Latin word: broken there, `AppArm` and `or` stayed on
        // two lines for good. The word wraps whole instead.
        func isWordUnit(_ unit: unichar) -> Bool {
            (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit)
                || (0x61...0x7A).contains(unit) || unit == 0x5F
        }
        if isWordUnit(lastPainted), isWordUnit(string.character(at: painted.length)) {
            return
        }
        let layoutManager = textView.layoutManager
        var lineGlyphs = NSRange()
        layoutManager.lineFragmentRect(
            forGlyphAt: layoutManager.glyphIndexForCharacter(at: painted.length - 1),
            effectiveRange: &lineGlyphs
        )
        let lineStart = layoutManager.characterIndexForGlyph(at: lineGlyphs.location)
        guard lineStart > painted.lineStart else { return }
        // Spaces the append starts with stay at the end of the line, where
        // a wrap leaves them, instead of indenting the next one.
        var breakOffset = painted.length
        while breakOffset < storage.length,
              string.character(at: breakOffset) == 0x20 || string.character(at: breakOffset) == 0x09 {
            breakOffset += 1
        }
        guard breakOffset < storage.length else { return }
        var attributes = storage.attributes(at: painted.length - 1, effectiveRange: nil)
        attributes.removeValue(forKey: .attachment)
        attributes.removeValue(forKey: .assistantMathAlternativeText)
        let sourceOffset = coordinator.sourceOffset(forDisplayOffset: breakOffset)
        storage.insert(
            NSAttributedString(string: "\u{2028}", attributes: attributes),
            at: breakOffset
        )
        coordinator.recordFrozenSourceLineBreak(at: sourceOffset)
        layoutManager.ensureLayout(for: textView.textContainer)
    }

    /// Tests turn this off to compare against walking every line.
    static var freezeScanStartsAtSettledLine = true

    static func fittingHeight(
        for textView: UITextView,
        width: CGFloat
    ) -> CGFloat {
        let horizontalInsets = textView.textContainerInset.left
            + textView.textContainerInset.right
        let verticalInsets = textView.textContainerInset.top
            + textView.textContainerInset.bottom
        let containerWidth = max(1, width - horizontalInsets)

        // `UITextView.sizeThatFits` can report the previous TextKit 2 layout
        // during the same transaction in which streaming text was appended.
        // Drive the explicit TextKit 1 layout manager synchronously instead so
        // SwiftUI never receives a stale height that clips the final lines.
        let requiredContainerSize = CGSize(
            width: containerWidth,
            height: CGFloat.greatestFiniteMagnitude
        )
        if textView.textContainer.size != requiredContainerSize {
            textView.textContainer.size = requiredContainerSize
        }
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        let usedHeight = textView.layoutManager.usedRect(
            for: textView.textContainer
        ).height
        // Leave one physical-point guard for fractional descenders and the
        // final line fragment. Returning the exact rounded usedRect can clip
        // the last row on some Dynamic Type / display-scale combinations.
        return ceil(usedHeight + verticalInsets) + 1
    }
}

enum AssistantMarkdownTextWidthStabilityPolicy {
    /// Tiny proposal changes can come from fractional safe-area and glass
    /// compositing passes. Letting those fractions become a new text-container
    /// width makes an already visible CJK/Latin paragraph wrap again.
    // Glass/safe-area compositing normally produces only sub-point proposal
    // noise. A wide tolerance can keep a text container several points wider
    // than its actual SwiftUI frame, clipping the trailing glyphs instead of
    // laying them out. Preserve only genuine fractional jitter.
    nonisolated static let jitterTolerance: CGFloat = 1.5

    /// Below this, a width cannot be real message content -- it is either
    /// `pixelAligned`'s own sentinel for a non-finite/non-positive proposal,
    /// or (confirmed on-device) SwiftUI's layout machinery probing a cell
    /// before its real container width has propagated. Treating either
    /// direction of the swap around such a value as a genuine width change
    /// makes a single reflow pay for a full relayout twice: once for the
    /// throwaway probe, once for the real width right behind it. On a real
    /// device this pairing accounted for roughly half of all triggered
    /// relayouts in a long-history open+scroll session.
    nonisolated static let minimumPlausibleContentWidth: CGFloat = 44

    nonisolated static func isDegenerate(_ width: CGFloat) -> Bool {
        width < minimumPlausibleContentWidth
    }

    nonisolated static func pixelAligned(_ width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else {
            return 1
        }
        // Keep this independent of UIScreen so it remains deterministic in
        // tests and in windows that can move between displays.
        let precision: CGFloat = 64
        return (width * precision).rounded(.down) / precision
    }

    nonisolated static func shouldKeepExistingWidth(
        _ existingWidth: CGFloat,
        for proposedWidth: CGFloat
    ) -> Bool {
        // A degenerate proposal is a throwaway probe: keep whatever the
        // existing width already is (real or not -- if it's also
        // degenerate, this changes nothing).
        if isDegenerate(proposedWidth) {
            return true
        }
        // The existing width was itself a throwaway probe with nothing
        // legitimate to preserve; adopt the real proposal now on offer.
        if isDegenerate(existingWidth) {
            return false
        }
        return abs(existingWidth - proposedWidth) <= jitterTolerance
    }
}

/// Keeps one mounted rich TextKit block monotonic in height while its source
/// is still receiving append-only refinements.
///
/// Inline formulas share a line fragment with prose. As a provisional formula
/// becomes wider, SwiftMath may scale the attachment down or TextKit may move
/// the mutable last line, so the block's natural height can briefly decrease
/// before following prose grows it again. The chat correctly follows the live
/// bottom, but those negative then positive content-size deltas look like a
/// page bounce. Preserve the greatest measured height for the current column
/// width; glyphs and formulas still update in place, and only the few points
/// that would otherwise disappear remain reserved.
nonisolated struct AssistantMarkdownTextHeightStabilizer {
    private static let widthEpochTolerance =
        AssistantMarkdownTextWidthStabilityPolicy.jitterTolerance

    private struct Reservation {
        var width: CGFloat
        var height: CGFloat
    }

    private var reservations: [Reservation] = []

    mutating func stabilizedHeight(
        _ proposedHeight: CGFloat,
        availableWidth: CGFloat
    ) -> CGFloat {
        guard proposedHeight.isFinite,
              proposedHeight > 0,
              availableWidth.isFinite,
              availableWidth > 0 else {
            return proposedHeight
        }

        if let index = reservations.firstIndex(where: {
            abs($0.width - availableWidth) <= Self.widthEpochTolerance
        }) {
            reservations[index].height = max(
                reservations[index].height,
                ceil(proposedHeight)
            )
            return reservations[index].height
        }

        let height = ceil(proposedHeight)
        reservations.append(
            Reservation(width: availableWidth, height: height)
        )
        return height
    }

    mutating func reset() {
        reservations.removeAll(keepingCapacity: true)
    }
}

enum AssistantMarkdownTextLayoutInvalidationPolicy {
    /// Appending glyphs to an existing TextKit storage already redraws the
    /// affected glyph range. Invalidating SwiftUI's intrinsic layout when the
    /// measured height is unchanged only makes every ancestor participate in
    /// another layout pass, which is visible as a flash in long responses.
    nonisolated static func shouldInvalidate(
        previousHeight: CGFloat?,
        nextHeight: CGFloat
    ) -> Bool {
        guard let previousHeight else {
            return true
        }
        return previousHeight != nextHeight
    }
}

/// The text view that mounts Markdown prose.
///
/// While an answer streams, every completed visual line is sealed with a
/// presentation-only U+2028 (`freezeCompletedVisualLines`), and a mounted view
/// keeps them after the stream ends. Copying a selection carried them into
/// other apps as hard line breaks where the view happened to wrap. A formula is
/// an attachment, and copying it left nothing of it.
/// Copy the matching source text instead, formulas as LaTeX,
/// through a throwaway text view so UIKit still writes its usual rich and
/// plain representations. Layout is not touched.
final class AssistantMarkdownTextView: UITextView {
    override func copy(_ sender: Any?) {
        guard let written = writtenSelection, written.length > 0 else {
            super.copy(sender)
            return
        }
        let proxy = UITextView()
        proxy.isEditable = false
        proxy.attributedText = written
        proxy.selectedRange = NSRange(location: 0, length: written.length)
        proxy.copy(sender)
    }

    /// The selection as it is copied; nil when that is what it shows.
    var writtenSelection: NSAttributedString? {
        guard selectedRange.location != NSNotFound, selectedRange.length > 0 else { return nil }
        let source = (delegate as? AssistantMarkdownTextViewCoordinator)?
            .sourceSelection(forDisplayRange: selectedRange)
        return AssistantSwiftMathInlineAttachmentRenderer.writingFormulas(
            in: source ?? textStorage.attributedSubstring(from: selectedRange)
        ) ?? source
    }

    /// A read-only text view keeps its selected range after it resigns, and
    /// UIKit makes it first responder again on a later single tap on it --
    /// which brought the old selection back, handles and all, after the
    /// reader had tapped elsewhere to dismiss it (device trace, 2026-10-28).
    /// Dismissed is gone, as it is when SwiftUI dismantles the view.
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, selectedRange.length > 0 {
            selectedTextRange = nil
        }
        return resigned
    }
}

/// A text container that is never shorter than its text.
///
/// A scroll-disabled `UITextView` sets its container to its own bounds
/// whenever its frame changes, `heightTracksTextView` or not, and the updater
/// sets the height back to unbounded before it freezes or measures. Each of
/// those geometry changes makes TextKit lay out the whole text again, so a
/// streamed answer paid for its full length every time it grew a line:
/// 7 ms per update at 2,400 characters of expanded reasoning on the 16 Pro,
/// 23 ms at 35,000. Only the width is taken; laying out
/// beyond the bounds is what the updater asks for anyway.
final class AssistantUnboundedTextContainer: NSTextContainer {
    override var size: CGSize {
        get { super.size }
        set {
            let unbounded = CGSize(
                width: newValue.width,
                height: CGFloat.greatestFiniteMagnitude
            )
            guard unbounded != super.size else { return }
            super.size = unbounded
        }
    }
}

enum AssistantMarkdownTextViewFactory {
    /// A representable can be laid out before its first `updateUIView` call.
    /// Installing the rendered content during creation prevents a transient
    /// empty/small text view when SwiftUI rebuilds a Markdown section.
    @MainActor
    static func makeTextView(
        attributedText: NSAttributedString
    ) -> UITextView {
        // Explicitly opt into TextKit 1. Its NSLayoutManager performs true
        // append-range invalidation, while the default TextKit 2 UITextView can
        // reconsider line fragments much earlier in the current paragraph on
        // every streamed token. That paragraph-wide reflow is the visible
        // line-wrap flash reported by the user.
        let textStorage = NSTextStorage()
        // Draws fading text with extra transparency, and otherwise is
        // NSLayoutManager (`AssistantMarkdownReveal`).
        let layoutManager = AssistantMarkdownRevealLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        AssistantMarkdownLineMetricsFloor.install(on: layoutManager)
        textStorage.addLayoutManager(layoutManager)

        let textContainer = AssistantUnboundedTextContainer(
            size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        // SwiftUI asks the representable for a fitting size before assigning
        // its final bounds. If TextKit also tracks those transient bounds it
        // can overwrite the explicit proposal width with zero or a stale
        // width, producing a second wrap after the view appears. The updater
        // owns the container width explicitly instead.
        textContainer.widthTracksTextView = false
        textContainer.heightTracksTextView = false
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = AssistantMarkdownTextView(frame: .zero, textContainer: textContainer)
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        // A UITextView is a UIScrollView, and it builds its scroll indicators
        // each time it moves into a window even with scrolling off, where they
        // can never show. Opening a conversation moves every block's view in,
        // so this was ~9% of the mount commit: without them the mount fell by
        // 2-31 ms per open on the 16 Pro.
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        // Empty: the renderer already styles links (text colour, faint
        // underline); UIKit's default would repaint them in the tint blue.
        textView.linkTextAttributes = [:]
        let verticalSafetyInset = AssistantMarkdownStyle
            .textContainerVerticalSafetyInset
        textView.textContainerInset = UIEdgeInsets(
            top: verticalSafetyInset,
            left: 0,
            bottom: verticalSafetyInset,
            right: 0
        )
        // UITextView inherits UIScrollView's clipping behavior. The safety
        // inset handles measured bounds; disabling clipping also protects an
        // unusually tall inline attachment from losing an antialiased edge.
        textView.clipsToBounds = false
        textView.textContainer.lineFragmentPadding = 0
        textView.adjustsFontForContentSizeCategory = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)
        textView.attributedText = attributedText
        return textView
    }
}

enum AssistantMarkdownAttributedTextUpdate {
    nonisolated struct StreamingTailPatch {
        let replacementRange: NSRange
        let replacement: NSAttributedString
    }

    /// Returns the suffix when the next render is a true attributed prefix
    /// extension. Appending through NSTextStorage preserves the existing
    /// glyph/layout tree and avoids blinking the whole card for every token.
    nonisolated static func appendableSuffix(
        current: NSAttributedString,
        next: NSAttributedString
    ) -> NSAttributedString? {
        guard next.length >= current.length else {
            return nil
        }

        let prefix = next.attributedSubstring(
            from: NSRange(location: 0, length: current.length)
        )
        guard prefix.isEqual(to: current) else {
            return nil
        }

        return next.attributedSubstring(
            from: NSRange(
                location: current.length,
                length: next.length - current.length
            )
        )
    }

    /// Computes the one revision that live Markdown is allowed to make: a
    /// replacement inside the bounded active tail. Markdown/TeX parsers often
    /// render `(`, `$`, `\\(`, or an unfinished command as literal text and
    /// then replace that literal suffix with styled glyphs or an attachment
    /// when the closer arrives. Treating that refinement as an append rejects
    /// every later update and leaves the UI parked at the opener.
    ///
    /// The attributed prefix is compared as well as the characters, so no
    /// painted font, color, link, or attachment before the returned range can
    /// change. Completely unrelated short strings are not interchangeable:
    /// an existing nonempty value must retain at least one attributed
    /// character of identity.
    nonisolated static func streamingMutableTailPatch(
        current: NSAttributedString,
        next: NSAttributedString,
        maximumChangedUTF16Length: Int = AssistantStreamingMarkdownSourceCommitter
            .maximumMutableTailCharacterCount,
        requiresSharedPrefix: Bool = true
    ) -> StreamingTailPatch? {
        guard !current.isEqual(to: next) else {
            return StreamingTailPatch(
                replacementRange: NSRange(location: current.length, length: 0),
                replacement: NSAttributedString(string: "")
            )
        }

        if let suffix = appendableSuffix(current: current, next: next) {
            return StreamingTailPatch(
                replacementRange: NSRange(location: current.length, length: 0),
                replacement: suffix
            )
        }

        let currentCharacters = Array(current.string)
        let nextCharacters = Array(next.string)
        var commonPlainUTF16Length = 0
        for (currentCharacter, nextCharacter) in zip(
            currentCharacters,
            nextCharacters
        ) {
            guard currentCharacter == nextCharacter else { break }
            commonPlainUTF16Length += String(currentCharacter).utf16.count
        }

        var commonUTF16Length = 0
        for (currentCharacter, nextCharacter) in zip(
            currentCharacters,
            nextCharacters
        ) {
            guard currentCharacter == nextCharacter else { break }
            let characterLength = String(currentCharacter).utf16.count
            let characterRange = NSRange(
                location: commonUTF16Length,
                length: characterLength
            )
            guard current.attributedSubstring(from: characterRange).isEqual(
                to: next.attributedSubstring(from: characterRange)
            ) else {
                break
            }
            commonUTF16Length += characterLength
        }

        guard !requiresSharedPrefix || current.length == 0
                || commonPlainUTF16Length > 0 else {
            return nil
        }
        let currentChangedLength = current.length - commonUTF16Length
        let nextChangedLength = next.length - commonUTF16Length
        guard currentChangedLength <= maximumChangedUTF16Length,
              nextChangedLength <= maximumChangedUTF16Length else {
            return nil
        }

        return StreamingTailPatch(
            replacementRange: NSRange(
                location: commonUTF16Length,
                length: currentChangedLength
            ),
            replacement: next.attributedSubstring(
                from: NSRange(
                    location: commonUTF16Length,
                    length: nextChangedLength
                )
            )
        )
    }
}
