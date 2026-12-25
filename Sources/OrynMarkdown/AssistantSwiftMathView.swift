import Accelerate
import OrynSwiftMath
import SwiftUI
import UIKit

extension NSAttributedString.Key {
    /// Plain-text equivalent for a native inline-math attachment. TextKit's
    /// backing string contains only U+FFFC for attachments, so consumers such
    /// as accessibility, diagnostics, and regression tests need an explicit
    /// representation of the formula's visible content.
    nonisolated static let assistantMathAlternativeText = NSAttributedString.Key(
        "com.oryn.assistant-math-alternative-text"
    )
}

/// SwiftMath's math font, loaded once for the process.
///
/// Both renderers used to call `MTFontManager().font(withName:size:)`. That
/// builds a fresh manager with an empty cache, so every formula that missed
/// the image cache reloaded latin-modern from disk -- the .otf and its
/// math-table plist. Opening four formula-heavy threads for the first time
/// after launch spent 656 ms of CPU on those reloads against 461 ms on the
/// rasterisation itself.
///
/// `copy(withSize:)` produces exactly what `init(fontWithName:size:)` does at
/// that size, sharing only the immutable CGFont and plist dictionary; each
/// render still gets its own CTFont and math table, so nothing mutable is
/// shared between the preparation workers and the main actor.
nonisolated enum AssistantSwiftMathFont {
    private nonisolated(unsafe) static let base = MTFontManager().font(
        withName: MathFont.latinModernFont.rawValue,
        size: 20
    )

    static func latinModern(size: CGFloat) -> MTFont? {
        base?.copy(withSize: size)
    }
}

/// Native LaTeX typesetting for complete block equations.
///
/// The Markdown parser only creates this view after a display delimiter has
/// closed. Active prose and incomplete streaming math continue through the
/// existing stable TextKit ledger, so adding SwiftMath cannot reflow already
/// painted ordinary text.
struct AssistantSwiftMathView: UIViewRepresentable {
    @Environment(\.assistantMarkdownRevealScope)
    var revealScope

    let image: UIImage
    /// The formula's source: a live answer's new formula is unveiled once
    /// (`AssistantRevealingMathImageView`).
    var revealKey: String? = nil
    /// `AssistantDisplayMathRaster.baselineFromTop`.
    var baselineFromTop: CGFloat? = nil
    /// Whether the room left above the equation is matched below it
    /// (`AssistantStableMathImageView.balancesBottom`).
    var balancesBottom = true
    /// `AssistantStableMathImageView.keepsWrittenRoom`.
    var keepsWrittenRoom = false
    let accessibilityText: AssistantDisplayMathFallbackText
    /// The formula's LaTeX, for copying it.
    let latex: String
    let pointSize: CGFloat

    func makeUIView(context: Context) -> AssistantStableMathImageView {
        // A live answer's new equation is unveiled where it stays;
        // every other one is this view. The
        // setting is read here, like the text's per batch, so Instant or
        // Reduce Motion chosen mid-answer also stops the unveil.
        let imageView: AssistantStableMathImageView
        if let revealScope, let revealKey,
           AssistantMarkdownReveal.timing != nil,
           revealScope.claimFirstAppearance(of: "displayMath:\(revealKey)") {
            imageView = AssistantRevealingMathImageView()
        } else {
            imageView = AssistantStableMathImageView()
        }
        imageView.setContentHuggingPriority(.required, for: .vertical)
        imageView.setContentCompressionResistancePriority(.required, for: .vertical)
        configure(imageView)
        return imageView
    }

    func updateUIView(
        _ imageView: AssistantStableMathImageView,
        context: Context
    ) {
        configure(imageView)
    }

    private func configure(_ imageView: AssistantStableMathImageView) {
        // The mounted view owns the exact successful raster selected by its
        // render state. Reading the evictable global cache again here allowed
        // a memory-pressure eviction or transient background-render failure
        // to clear an already visible formula on a later SwiftUI layout pass.
        if imageView.image !== image {
            imageView.image = image
            imageView.place(
                baselineFromTop: baselineFromTop,
                reservedAscent: AssistantDisplayMathPlacement
                    .reservedAscent(pointSize: pointSize),
                reservedDescent: AssistantDisplayMathPlacement
                    .reservedDescent(pointSize: pointSize)
            )
            imageView.invalidateIntrinsicContentSize()
        }
        if imageView.balancesBottom != balancesBottom {
            imageView.balancesBottom = balancesBottom
            imageView.invalidateIntrinsicContentSize()
        }
        if imageView.keepsWrittenRoom != keepsWrittenRoom {
            imageView.keepsWrittenRoom = keepsWrittenRoom
            imageView.invalidateIntrinsicContentSize()
        }
        if imageView.accessibilityText !== accessibilityText {
            imageView.accessibilityText = accessibilityText
        }
        imageView.latex = latex
        imageView.isAccessibilityElement = true
    }

    /// The expensive TeX parse and rasterization happens in the preparation
    /// worker before this view is published. The main actor only reads the
    /// immutable cached image and performs constant-time size arithmetic. This
    /// prevents a complex equation from blocking token delivery and making the
    /// following prose appear in one catch-up burst.
    ///
    /// Only parsed display-math blocks instantiate this bridge. Ordinary
    /// TextKit paragraphs keep their existing width, wrapping, and append-only
    /// streaming behavior.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView imageView: AssistantStableMathImageView,
        context: Context
    ) -> CGSize? {
        configure(imageView)
        guard imageView.image != nil else {
            return CGSize(width: 1, height: ceil(pointSize * 1.35))
        }
        let intrinsicSize = imageView.rowSize
        guard intrinsicSize.width.isFinite,
              intrinsicSize.height.isFinite,
              intrinsicSize.width > 0,
              intrinsicSize.height > 0 else {
            return CGSize(width: 1, height: ceil(pointSize * 1.35))
        }

        if let availableWidth = proposal.width,
           let scale = AssistantDisplayMathFittingPolicy.scale(
               naturalWidth: intrinsicSize.width,
               availableWidth: availableWidth
           ), scale < 1 {
            let fittedSize = CGSize(
                width: ceil(intrinsicSize.width * scale),
                height: ceil(max(
                    intrinsicSize.height * scale,
                    pointSize * scale * 0.6
                ))
            )
            return imageView.stabilized(fittedSize, availableWidth: availableWidth)
        }

        let fittedSize = CGSize(
            width: ceil(intrinsicSize.width),
            height: ceil(max(intrinsicSize.height, pointSize * 0.6))
        )
        return imageView.stabilized(
            fittedSize,
            availableWidth: proposal.width
        )
    }
}

/// UIKit-owned layout memory for one mounted display equation.
///
/// A streaming equation often grows horizontally after its vertical structure
/// is already complete. The fitting policy then lowers its scale to keep it in
/// the message column. Returning that smaller aspect-ratio height made the
/// message row repeatedly shrink (45 -> 42 -> 40 pt in the reported PCA
/// stream), and the chat's intentional bottom anchor turned every shrink into
/// a visible page jump. Preserve the greatest fitted height for this mounted
/// formula while continuing to draw every new image at its exact aspect ratio.
/// The extra space is only the few points that would otherwise disappear; no
/// source, parser decision, image, or publication cadence changes.
///
/// It is not a `UIImageView`. The raster is a template image, and a
/// `UIImageView` showing a template image under a tint rebuilds a tinted
/// rendition through CoreImage whenever its traits change -- including every
/// move into a window -- while the main thread waits for it. Opening a thread
/// moves all its equations in at once: with 77 display equations the mount
/// commit spent 305 of its 423 ms blocked there, about 4 ms per equation.
/// Here the raster's alpha masks a `.label` background
/// instead. That is the same pixels -- a template image is drawn as its alpha
/// filled with the tint -- composited by Core Animation, and a light/dark
/// change only re-resolves one background colour.
///
/// `AssistantRevealingMathImageView` overrides `layoutRaster` to unveil a
/// live answer's new equation; this class is what every other one uses.
class AssistantStableMathImageView: UIView {
    private var heightStabilizer = AssistantDisplayMathHeightStabilizer()
    /// The equation's pixels, as a mask over the `.label` background.
    let glyphMask = CALayer()
    /// Unscaled room above the baseline for a baseline-placed equation
    /// (`AssistantDisplayMathPlacement`); `nil` hangs it from its top.
    private var topSpace: CGFloat?
    /// Unscaled distance from the row's top to the image's top.
    private var imageOffset: CGFloat = 0
    /// Unscaled height of the row down to the image's bottom edge.
    private var placedHeight: CGFloat = 0
    /// Unscaled room below the baseline while the equation is still being
    /// written: never less than `reservedDescent` or than any earlier frame
    /// of this equation needed.
    private var streamingDepth: CGFloat = 0
    /// Unscaled height of a row hung from its top (rows, `\boxed`) while
    /// the equation is written: the image plus `reservedDescent` of room
    /// below, refilled only when the image outgrows it. A row of a `cases`
    /// or a matrix that gained a superscript or a comma grew the whole
    /// equation by about 3 pt and pushed it up the bottom-anchored page
    /// (two recordings, 2026-10-08); now it grows into that room, and the
    /// equation only moves when a new row is taller than what is left.
    private var hungStreamingHeight: CGFloat = 0
    /// The answer's last section: settled, the row keeps the room it was
    /// written with when that is more than the settled room, so the end of
    /// the answer does not pull the page down (3 pt, 2026-10-08).
    /// A reopened answer computes the same room for its last equation.
    var keepsWrittenRoom = false {
        didSet {
            if keepsWrittenRoom != oldValue { setNeedsLayout() }
        }
    }
    /// Whether the equation can no longer change. Settled, the room the
    /// reserve leaves above the equation is repeated below it, so a short
    /// equation such as `E=mc^2` sits as far from the paragraph after it as
    /// from the one before (21.6 / 8.0 pt without it). Still being written,
    /// the row is the reserve above plus `streamingDepth` below, so a
    /// subscript, a denominator or a sum's lower limit lands in room that is
    /// already there instead of pushing the equation up the bottom-anchored
    /// page (1,558 pushes in the 2026-10-08 phone corpus).
    ///
    /// It is turned on when anything follows the equation or the answer
    /// ends. The row then changes to the settled height in the same frame
    /// the following block first appears, so nothing already drawn below
    /// it moves; the height memory starts over for the same reason.
    var balancesBottom = true {
        didSet {
            if balancesBottom != oldValue {
                heightStabilizer = AssistantDisplayMathHeightStabilizer()
                setNeedsLayout()
            }
        }
    }

    /// The unscaled row the image is placed in: the image itself when it
    /// hangs from its top.
    var rowSize: CGSize {
        guard let image else { return .zero }
        guard let topSpace else {
            let written = max(image.size.height, hungStreamingHeight)
            return CGSize(
                width: image.size.width,
                height: balancesBottom && !keepsWrittenRoom
                    ? image.size.height
                    : written
            )
        }
        let written = topSpace + streamingDepth
        let settled = placedHeight + imageOffset
        return CGSize(
            width: image.size.width,
            height: balancesBottom
                ? (keepsWrittenRoom ? max(settled, written) : settled)
                : written
        )
    }

    /// What VoiceOver reads, built only when it asks
    /// (`AssistantDisplayMathFallbackText`).
    var accessibilityText: AssistantDisplayMathFallbackText?

    override var accessibilityLabel: String? {
        get { accessibilityText?.string ?? super.accessibilityLabel }
        set { super.accessibilityLabel = newValue }
    }

    private(set) var copyInteraction: AssistantFormulaCopyInteraction?

    /// A streaming answer or a list that recycles its rows can take the
    /// formula away while its menu is open. UIKit would then resolve the menu
    /// against a view without a window, which it does not allow.
    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            copyInteraction?.dismissMenu()
        }
        super.willMove(toWindow: newWindow)
    }

    /// The formula's LaTeX, which a long press offers to copy.
    var latex = "" {
        didSet {
            guard latex != oldValue else { return }
            let written = AssistantMarkdownFormulaText.latex(latex)
            if let copyInteraction {
                copyInteraction.latex = written
            } else {
                copyInteraction = AssistantFormulaCopyInteraction(latex: written, view: self)
            }
        }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            copyInteraction.map { interaction in
                [UIAccessibilityCustomAction(name: AssistantFormulaCopyInteraction.title) { _ in
                    interaction.copyLatex()
                    return true
                }]
            } ?? super.accessibilityCustomActions
        }
        set { super.accessibilityCustomActions = newValue }
    }

    /// Only the alpha channel is read, as with a tinted template image.
    var image: UIImage? {
        didSet {
            guard image !== oldValue else { return }
            glyphMask.contents = image?.cgImage
            glyphMask.contentsScale = image?.scale ?? 1
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .label
        isOpaque = false
        accessibilityTraits = .image
        // Same placement as `UIImageView.contentMode = .scaleAspectFit`.
        glyphMask.contentsGravity = .resizeAspect
        // A new raster or bounds must not fade or slide: the stabilized
        // height logic above assumes each frame shows the exact new image.
        glyphMask.actions = [
            "contents": NSNull(),
            "contentsScale": NSNull(),
            "bounds": NSNull(),
            "position": NSNull()
        ]
        layer.mask = glyphMask
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: CGSize {
        image.map { _ in rowSize } ?? CGSize(
            width: UIView.noIntrinsicMetric,
            height: UIView.noIntrinsicMetric
        )
    }

    /// Places the current image in its row. The room above the baseline,
    /// and below it while the equation is written, only grows while this
    /// view shows one equation, so a later frame never pushes what an
    /// earlier one drew.
    func place(
        baselineFromTop: CGFloat?,
        reservedAscent: CGFloat,
        reservedDescent: CGFloat
    ) {
        guard let image else { return }
        guard let baselineFromTop else {
            topSpace = nil
            imageOffset = 0
            streamingDepth = 0
            if image.size.height > hungStreamingHeight {
                hungStreamingHeight = image.size.height + reservedDescent
            }
            setNeedsLayout()
            return
        }
        hungStreamingHeight = 0
        let row = AssistantDisplayMathPlacement.row(
            imageSize: image.size,
            baselineFromTop: baselineFromTop,
            reservedAscent: reservedAscent,
            previousTopSpace: topSpace ?? 0
        )
        topSpace = row.topSpace
        imageOffset = row.topSpace - baselineFromTop
        placedHeight = row.height
        streamingDepth = max(
            streamingDepth,
            reservedDescent,
            image.size.height - baselineFromTop
        )
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutRaster()
    }

    /// Places the raster in the bounds.
    func layoutRaster() {
        guard let image, image.size.width > 0 else {
            glyphMask.frame = bounds
            return
        }
        guard topSpace != nil else {
            // Hung from its top. While its row keeps room below
            // (`hungStreamingHeight`), the image stays at the top of the row
            // instead of being centred in it; otherwise it is placed as
            // before, aspect-fit in the bounds.
            let fit = min(
                bounds.width / image.size.width,
                bounds.height / max(1, image.size.height)
            )
            let height = image.size.height * fit
            let keepsRoomBelow = !balancesBottom || keepsWrittenRoom
            glyphMask.frame = keepsRoomBelow && height < bounds.height
                ? CGRect(x: 0, y: 0, width: bounds.width, height: height)
                : bounds
            return
        }
        // The row is scaled to the column as one piece: the image keeps its
        // aspect ratio and its offset scales with it.
        let scale = bounds.width / image.size.width
        glyphMask.frame = CGRect(
            x: 0,
            y: imageOffset * scale,
            width: bounds.width,
            height: image.size.height * scale
        )
    }

    func stabilized(
        _ fittedSize: CGSize,
        availableWidth: CGFloat?
    ) -> CGSize {
        CGSize(
            width: fittedSize.width,
            height: heightStabilizer.stabilizedHeight(
                fittedSize.height,
                availableWidth: availableWidth
            )
        )
    }
}

/// Pure policy separated from UIKit so the exact stream geometry can be
/// regression tested. SwiftUI can alternate bounded and unbounded proposals
/// while `ViewThatFits` remeasures an unchanged formula after lower text grows.
/// Those are measurement lanes, not real geometry epochs, so each lane keeps
/// its own reservation. A genuinely new column width (rotation/split view)
/// starts with its natural height; token-level image changes at an already
/// observed width may grow but never shrink the mounted row.
nonisolated struct AssistantDisplayMathHeightStabilizer {
    private static let widthEpochTolerance: CGFloat = 8

    private struct BoundedReservation {
        var availableWidth: CGFloat
        var height: CGFloat
    }

    private var boundedReservations: [BoundedReservation] = []
    private var unboundedReservedHeight: CGFloat = 0

    mutating func stabilizedHeight(
        _ proposedHeight: CGFloat,
        availableWidth: CGFloat?
    ) -> CGFloat {
        guard proposedHeight.isFinite, proposedHeight > 0 else {
            return proposedHeight
        }

        guard let availableWidth,
              availableWidth.isFinite,
              availableWidth > 0 else {
            unboundedReservedHeight = max(
                unboundedReservedHeight,
                ceil(proposedHeight)
            )
            return unboundedReservedHeight
        }

        if let index = boundedReservations.firstIndex(where: {
            abs($0.availableWidth - availableWidth)
                <= Self.widthEpochTolerance
        }) {
            boundedReservations[index].height = max(
                boundedReservations[index].height,
                ceil(proposedHeight)
            )
            return boundedReservations[index].height
        }

        let height = ceil(proposedHeight)
        boundedReservations.append(
            BoundedReservation(
                availableWidth: availableWidth,
                height: height
            )
        )
        return height
    }
}

/// Where a display equation sits in its row.
///
/// A streamed equation grows upward as well as downward: `\sum_{n=0}` gains
/// `^{\infty}`, `x =` gains a fraction. Hung from its top edge, every gain
/// above the baseline pushed the part already drawn down, and the page with
/// it -- 1,195 times in the 812 one-line display equations of the phone
/// corpus. A one-line equation is now placed by
/// its baseline, with at least the room a sum with both limits needs above
/// it, so most of that growth lands in space that is already there. The
/// room is the same when an answer is reopened, so a streamed row and a
/// reopened one have the same height.
///
/// Equations with rows (`\begin{…}`, `\\`) still hang from their top: a new
/// row grows a `cases` both ways around its centre, so no fixed room above
/// would hold it, and hung from the top its earlier rows stay where they are.
nonisolated enum AssistantDisplayMathPlacement {
    /// The baseline of an equation `MTMathImage` drew at `pointSize` with
    /// `insets` into an image `imageHeight` tall, or `nil` when it is placed
    /// from its top. `MTMathImage` does not report its layout, so the same
    /// typesetter runs once more through `MathImage`, which does; the image
    /// height is the check that both laid out the same list.
    nonisolated static func baselineFromTop(
        normalized: String,
        pointSize: CGFloat,
        imageHeight: CGFloat,
        insets: MTEdgeInsets
    ) -> CGFloat? {
        guard !hasRows(normalized),
              let layout = layout(of: normalized, pointSize: pointSize) else {
            return nil
        }
        let listHeight = layout.ascent + layout.descent
        guard abs(listHeight + insets.top + insets.bottom - imageHeight) < 0.5 else {
            return nil
        }
        // `MTMathImage` centres a list shorter than half the font size in a
        // box that tall; otherwise the baseline is `descent` above the
        // bottom inset.
        let boxHeight = max(listHeight, pointSize / 2)
        let baselineFromBottom = (listHeight - boxHeight) / 2
            + layout.descent + insets.bottom
        return imageHeight - baselineFromBottom
    }

    /// The room above the baseline every one-line equation gets: what
    /// `\sum_{n=0}^{\infty}` needs at this size, plus the room an image
    /// whose ink touches its edge is redrawn with (`AssistantSwiftMathEdgeInk`)
    /// -- 28.4 pt at 18 pt. Without that margin a padded frame of the same
    /// sum outgrew the room by 2 pt.
    nonisolated static func reservedAscent(pointSize: CGFloat) -> CGFloat {
        let key = NSNumber(value: Double(pointSize))
        if let cached = reservedAscentCache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }
        // A capital upper limit, `\sum_{n=0}^{N}`, outgrew this room by
        // about 1 pt (2026-10-09). Its raster's own baseline is
        // what the row is compared with, so that is the floor; the layout
        // ascent plus padding added 3 pt to every one-line equation instead.
        let ascent = max(
            (layout(of: #"\sum_{n=0}^{\infty}"#, pointSize: pointSize)?.ascent
                ?? pointSize * 1.47) + AssistantSwiftMathEdgeInk.padding,
            AssistantSwiftMathDisplayValidator
                .renderedDisplay(#"\sum_{n=0}^{N}"#, pointSize: pointSize)?
                .baselineFromTop ?? 0
        )
        reservedAscentCache.setObject(NSNumber(value: Double(ascent)), forKey: key)
        return ascent
    }

    nonisolated(unsafe) private static let reservedAscentCache = NSCache<NSNumber, NSNumber>()

    /// The room below the baseline a one-line equation gets while it is
    /// written: what the lower limit of `\sum_{n=0}^{\infty}` needs, with
    /// the same edge margin as `reservedAscent`. Settled, the row goes back
    /// to the room above repeated below (`balancesBottom`).
    nonisolated static func reservedDescent(pointSize: CGFloat) -> CGFloat {
        let key = NSNumber(value: Double(pointSize))
        if let cached = reservedDescentCache.object(forKey: key) {
            return CGFloat(cached.doubleValue)
        }
        let descent = (layout(of: #"\sum_{n=0}^{\infty}"#, pointSize: pointSize)?.descent
            ?? pointSize * 1.0) + AssistantSwiftMathEdgeInk.padding
        reservedDescentCache.setObject(NSNumber(value: Double(descent)), forKey: key)
        return descent
    }

    nonisolated(unsafe) private static let reservedDescentCache = NSCache<NSNumber, NSNumber>()

    nonisolated static func hasRows(_ latex: String) -> Bool {
        latex.contains(#"\begin"#) || latex.contains(#"\\"#)
    }

    nonisolated private static func layout(
        of normalized: String,
        pointSize: CGFloat
    ) -> MathImage.LayoutInfo? {
        var renderer = MathImage(
            latex: AssistantSwiftMathCJKText.prepare(normalized),
            fontSize: pointSize,
            textColor: .black,
            labelMode: .display,
            textAlignment: .center
        )
        let (error, _, layout) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        guard error == nil, let layout,
              layout.ascent.isFinite, layout.descent.isFinite else {
            return nil
        }
        return layout
    }

    /// The row for an image of `imageSize` whose baseline is
    /// `baselineFromTop` below its top: how much room is above the baseline
    /// (`topSpace`, never less than `reservedAscent` or than any earlier
    /// frame of this equation gave it) and the row's height, all unscaled.
    nonisolated static func row(
        imageSize: CGSize,
        baselineFromTop: CGFloat,
        reservedAscent: CGFloat,
        previousTopSpace: CGFloat
    ) -> (topSpace: CGFloat, height: CGFloat) {
        let topSpace = max(baselineFromTop, reservedAscent, previousTopSpace)
        return (topSpace, topSpace + imageSize.height - baselineFromTop)
    }
}

/// Fits moderately wide equations into the message column while keeping dense
/// expressions readable. Equations that would need more reduction retain
/// their natural size and use the existing horizontal scroll fallback.
nonisolated enum AssistantDisplayMathFittingPolicy {
    // A 21 pt display formula remains comfortably readable at 60% while this
    // is enough to keep common PCA trace/Frobenius identities fully visible.
    // More extreme equations still retain the horizontal-scroll fallback.
    static let minimumScale: CGFloat = 0.60

    static func scale(
        naturalWidth: CGFloat,
        availableWidth: CGFloat
    ) -> CGFloat? {
        guard naturalWidth.isFinite,
              availableWidth.isFinite,
              naturalWidth > 0,
              availableWidth > 0 else {
            return nil
        }
        let requiredScale = min(1, availableWidth / naturalWidth)
        return requiredScale >= minimumScale ? requiredScale : nil
    }
}
