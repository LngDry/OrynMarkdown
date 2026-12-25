import Accelerate
import OrynSwiftMath
import SwiftUI
import UIKit

// Inline formulas as TextKit attachments: SwiftMath raster, image cache,
// baseline placement.

/// TextKit bridge used for a parser-confirmed inline formula.
///
/// Ordinary prose never enters this renderer.  Keeping the bridge at the
/// inline AST boundary is important for streaming: an unfinished formula uses
/// a presentation-only balanced copy in the same TextKit owner, and the real
/// closer later refines that attachment without a view handoff. Previously
/// inline math still used the legacy Unicode approximation, so `\sum`,
/// fractions, and combined scripts could be recognized correctly yet still be
/// laid out incorrectly.
nonisolated enum AssistantSwiftMathInlineAttachmentRenderer {
    private nonisolated final class CachedImageBox: NSObject, Sendable {
        let image: UIImage
        /// Distance from the image's bottom edge up to the formula's
        /// baseline, in points.
        let baselineFromBottom: CGFloat

        init(_ image: UIImage, baselineFromBottom: CGFloat) {
            self.image = image
            self.baselineFromBottom = baselineFromBottom
        }
    }

    /// Scales an unusually wide equation against the actual TextKit line
    /// fragment instead of guessing a device width.  The attachment remains a
    /// single stable glyph; only its own bounds change and ordinary characters
    /// retain their existing font and line-break metrics.
    private nonisolated final class InlineMathAttachment: NSTextAttachment {
        let naturalSize: CGSize
        let baselineFromBottom: CGFloat
        private let pixelScale: CGFloat
        private let renderIdentity: String
        /// What a copied selection says in the formula's place: its LaTeX
        /// with delimiters. Not part of the identity below: a mounted
        /// attachment is kept for a revision drawn the same, and what is
        /// drawn the same is the same formula.
        let source: String

        init(
            image: UIImage,
            baselineFromBottom: CGFloat,
            renderIdentity: String,
            source: String
        ) {
            self.source = source
            self.naturalSize = image.size
            self.baselineFromBottom = baselineFromBottom
            self.pixelScale = max(1, image.scale)
            self.renderIdentity = renderIdentity
            super.init(data: nil, ofType: nil)
            self.image = image
        }

        required init?(coder: NSCoder) {
            nil
        }

        /// The renderer creates a fresh attributed-string snapshot for each
        /// source revision. Treat attachments with identical native pixels
        /// and baseline metrics as the same attribute value so a later prose
        /// suffix remains a true append instead of replacing from the first
        /// inline formula onward.
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? InlineMathAttachment else {
                return false
            }
            return renderIdentity == other.renderIdentity
        }

        override var hash: Int {
            renderIdentity.hashValue
        }

        override func attachmentBounds(
            for textContainer: NSTextContainer?,
            proposedLineFragment lineFrag: CGRect,
            glyphPosition position: CGPoint,
            characterIndex charIndex: Int
        ) -> CGRect {
            _ = textContainer
            _ = position
            _ = charIndex
            let availableWidth = max(1, lineFrag.width)
            let scale = min(1, availableWidth / max(1, naturalSize.width))
            let size = CGSize(
                width: ceil(naturalSize.width * scale),
                height: ceil(naturalSize.height * scale)
            )
            // The formula's own baseline sits on the prose baseline, as TeX
            // sets it. Centring the image on cap height instead moved every
            // glyph already shown by half of each height change while an
            // unfinished formula streamed in (a superscript arriving pushed
            // the base down), and left a descender-free formula floating
            // above the line. Rounded to device pixels so the raster stays
            // sharp; the offset depends only on the formula, so it is stable.
            let baseline = (baselineFromBottom * scale * pixelScale)
                .rounded() / pixelScale
            return CGRect(
                x: 0,
                y: -baseline,
                width: size.width,
                height: size.height
            )
        }
    }

    /// This cache had no bound at all: it grew until the system issued a
    /// memory warning, which empties an `NSCache` wholesale and makes every
    /// visible formula rasterise again at once.
    ///
    /// Unlike `AssistantMarkdownRenderCache`, the cost here is exact rather
    /// than a proxy -- a decoded bitmap is width x height x scale^2 x 4 bytes
    /// -- so `totalCostLimit` can do the work and no count limit is needed.
    ///
    /// The limit is deliberately far above anything measured, because the
    /// measurement said these images are small: 44 rasterised formulas from a
    /// formula-heavy session came to 1 MB in total, the largest single one
    /// 106 KB, median 16 KB. Reaching 64 MB would take on the order of 2,000
    /// formulas. Read this as a backstop that should never fire rather than a
    /// budget being managed -- if it ever does fire, something has changed
    /// about formula sizes and the number should be re-derived, not raised
    /// reflexively. That sample covered inline math only; no large display
    /// formula (a matrix or tall fraction) appeared in it.
    private nonisolated(unsafe) static let imageCache: NSCache<
        NSString, CachedImageBox
    > = {
        let cache = NSCache<NSString, CachedImageBox>()
        cache.totalCostLimit = 64 * 1_048_576
        return cache
    }()

    /// Bytes the decoded bitmap occupies.
    nonisolated private static func imageCost(_ image: UIImage) -> Int {
        let pixelWidth = Int((image.size.width * image.scale).rounded(.up))
        let pixelHeight = Int((image.size.height * image.scale).rounded(.up))
        return max(1, pixelWidth * pixelHeight * 4)
    }

    /// The text a copy of `selection` holds: its formulas written as LaTeX,
    /// `$…$` or `$$…$$`. An attachment copied as it is becomes U+FFFC, which
    /// other apps show as an empty box or not at all. Nil when the selection
    /// has no formula.
    nonisolated static func writingFormulas(
        in selection: NSAttributedString
    ) -> NSAttributedString? {
        var formulas: [(range: NSRange, source: String)] = []
        selection.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: selection.length)
        ) { value, range, _ in
            guard let formula = value as? InlineMathAttachment else { return }
            // Equal neighbours are reported as one range.
            for offset in 0..<range.length {
                formulas.append((
                    NSRange(location: range.location + offset, length: 1),
                    formula.source
                ))
            }
        }
        guard !formulas.isEmpty else { return nil }

        let result = NSMutableAttributedString(attributedString: selection)
        for formula in formulas.reversed() {
            var attributes = result.attributes(at: formula.range.location, effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .assistantMathAlternativeText)
            result.replaceCharacters(
                in: formula.range,
                with: NSAttributedString(string: formula.source, attributes: attributes)
            )
        }
        return result
    }

    /// - Parameter isDisplay: the formula was written as a display formula
    ///   inside a line of text (a quote); it is typeset in display style.
    nonisolated static func renderAttributed(
        latex: String,
        isDisplay: Bool = false,
        baseFont: UIFont,
        color: UIColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let source = AssistantMarkdownFormulaText.source(latex, isDisplay: isDisplay)
        let latex = isDisplay ? #"\displaystyle "# + latex : latex
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
        guard !normalized.isEmpty else { return nil }

        guard let rendered = renderedImage(
            normalized: normalized,
            pointSize: max(10, baseFont.pointSize)
        ) else { return nil }

        // The raster is an alpha mask; TextKit tints it with this run's
        // `.foregroundColor` when it draws, so a dynamic `color` follows the
        // current appearance, as display math does.
        let attachment = InlineMathAttachment(
            image: rendered.image,
            baselineFromBottom: rendered.baselineFromBottom,
            renderIdentity: attachmentRenderIdentity(
                normalized: normalized,
                pointSize: max(10, baseFont.pointSize)
            ),
            source: source
        )
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttributes(
            [
                // TextKit gives the attachment character the line metrics of
                // its font. Without one it fell back to a 12 pt default, so a
                // formula that wrapped to the start of a line sat on a short
                // line that grew, moving the formula down 3-9 pt, when the
                // prose after it arrived.
                .font: baseFont,
                .paragraphStyle: paragraphStyle,
                .foregroundColor: color,
                .assistantMathAlternativeText:
                    AssistantMarkdownMathRenderer.renderUnicode(from: normalized)
            ],
            range: NSRange(location: 0, length: result.length)
        )
        return result
    }

    /// Populate the same immutable image cache consumed by `renderAttributed`
    /// without allocating TextKit attachments or paragraph models. The
    /// streaming preparation worker calls this off the main actor for newly
    /// closed inline formulas.
    nonisolated static func warm(
        latex: String,
        baseFont: UIFont,
        color: UIColor
    ) {
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
        guard !normalized.isEmpty else { return }
        _ = color
        _ = renderedImage(
            normalized: normalized,
            pointSize: max(10, baseFont.pointSize)
        )
    }

    /// Pending math uses the same immutable image cache as a completed inline
    /// attachment. This validates the presentation-only candidate and makes
    /// the subsequent TextKit attachment construction a cache hit.
    nonisolated static func canRender(
        latex: String,
        baseFont: UIFont,
        color: UIColor
    ) -> Bool {
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
        guard !normalized.isEmpty else { return false }
        _ = color
        return renderedImage(
            normalized: normalized,
            pointSize: max(10, baseFont.pointSize)
        ) != nil
    }

    /// `MathImage` rather than `MTMathImage`: it is the same typesetter and
    /// latin-modern font, and it also returns the display list's ascent and
    /// descent, which the baseline alignment needs. Its fonts come from
    /// SwiftMath's own `BundleManager`, which caches the CGFont, each size's
    /// CTFont and the math table behind a concurrent queue, so this does not
    /// bring back the per-formula font reloads `AssistantSwiftMathFont`
    /// exists to prevent, and it is safe from the preparation workers.
    ///
    /// Drawn in black and kept only as a template (alpha) image. SwiftMath
    /// resolves its text colour to a fixed `CGColor` when it draws, so a
    /// dynamic `.label` used to be baked in with whatever appearance was
    /// current -- on a background thread, always light -- and a cached or
    /// mounted formula kept that ink after the appearance changed: black on
    /// a dark background until relaunch. The colour
    /// is no longer part of the pixels or of the cache key.
    nonisolated private static func renderedImage(
        normalized: String,
        pointSize: CGFloat
    ) -> CachedImageBox? {
        let cacheKey = "\(normalized)|\(pointSize)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) {
            return cached
        }

#if DEBUG
        AssistantSwiftMathInputTrail.record(normalized, renderer: "inline \(pointSize)")
#endif
        // Before `parsing`: a registration waits for parses to finish.
        var renderer = MathImage(
            latex: AssistantSwiftMathCJKText.prepare(normalized),
            fontSize: pointSize,
            textColor: .black,
            labelMode: .text,
            textAlignment: .left
        )
        // Drawn with room on every side, then trimmed back to the list's
        // box plus whatever ink reaches past it (`trimmingPadding`).
        renderer.contentInsets = AssistantSwiftMathEdgeInk.padded(
            MTEdgeInsets(),
            sides: AssistantSwiftMathEdgeInk.sidePadding(pointSize: pointSize)
        )
        var (error, image, layout) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        // `MathImage` sizes the image to the list but centres a list shorter
        // than half the font size in a half-font-size box, which pushes it
        // out of the bottom of its own image: a lone `c`, `x` or `a` lost
        // 6-9% of its ink there. Pad it to that box and draw it again.
        if error == nil, let short = layout,
           let inset = AssistantSwiftMathShortListInset.inset(
               listHeight: short.ascent + short.descent,
               pointSize: pointSize
           ) {
            renderer.contentInsets = AssistantSwiftMathEdgeInk.padded(
                inset,
                sides: AssistantSwiftMathEdgeInk.sidePadding(pointSize: pointSize)
            )
            (error, image, layout) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        }
        guard error == nil,
              let padded = image,
              let layout,
              let trimmed = AssistantSwiftMathEdgeInk.trimmingPadding(
                  padded,
                  sides: AssistantSwiftMathEdgeInk.sidePadding(pointSize: pointSize)
              ),
              case let image = trimmed.image,
              image.size.width.isFinite,
              image.size.height.isFinite,
              image.size.width > 0,
              image.size.height > 0 else {
            return nil
        }
        // Where `MathImage` put the baseline: it centres a list shorter than
        // half the font size, and otherwise the list fills the (ceiled)
        // image height with its baseline `descent` above the bottom. The
        // symmetric padding above leaves both cases unchanged.
        let listHeight = max(layout.ascent + layout.descent, pointSize / 2)
        let baselineFromBottom = (padded.size.height - listHeight) / 2
            + layout.descent - trimmed.removedBottom
        let box = CachedImageBox(
            image.withRenderingMode(.alwaysTemplate),
            baselineFromBottom: baselineFromBottom
        )
        imageCache.setObject(box, forKey: cacheKey, cost: imageCost(image))
        return box
    }

    nonisolated private static func attachmentRenderIdentity(
        normalized: String,
        pointSize: CGFloat
    ) -> String {
        "\(normalized)|\(pointSize)"
    }
}
