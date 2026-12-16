import Accelerate
import OrynSwiftMath
import SwiftUI
import UIKit

// Display formula rasters: validation, edge-ink trimming, short-list inset,
// and the `\boxed` frame SwiftMath does not draw.

/// Cached preflight for block equations. MTMathUILabel can accept malformed
/// LaTeX while drawing no glyphs, so a nonempty source is not sufficient to
/// choose the native view.
/// SwiftMath's image renderers size the image to the list's own height but
/// place a list shorter than half the font size as if the box were that
/// tall, so the glyphs sit partly below the image and are cut off. Equal
/// top and bottom insets that bring the box up to half the font size put
/// the whole list inside it, still centred where SwiftMath meant it to be.
/// The extra half point keeps the antialiased edge off the image border:
/// `MTMathImage` does not round its size up, so without it the display
/// renderer still lost 1-2% of a lone `c`.
nonisolated enum AssistantSwiftMathShortListInset {
    nonisolated static let edgeMargin: CGFloat = 0.5

    nonisolated static func inset(
        listHeight: CGFloat,
        pointSize: CGFloat
    ) -> MTEdgeInsets? {
        let shortfall = pointSize / 2 - listHeight
        guard listHeight.isFinite, shortfall > 0 else { return nil }
        let padding = shortfall / 2 + edgeMargin
        return MTEdgeInsets(top: padding, left: 0, bottom: padding, right: 0)
    }
}

/// SwiftMath sizes its image from the display list's ascent and descent,
/// which come from font metrics, not from the ink. Some glyphs reach past
/// them: the denominator of `\frac{d}{dx}` and `\frac{dy}{dt}` lost its bottom
/// row of pixels (2026-09-24). `AssistantSwiftMathShortListInset`
/// covered only lists shorter than half the font size. When an edge row of a
/// display image carries ink, draw it again with `padding` more room above
/// and below, and keep that only if it has more ink -- that is, the first
/// image was cut. A formula that merely touches an edge keeps its exact size.
/// Two points is a whole number of pixels at 2x and 3x, so an uncut formula
/// shifted by it has exactly the same ink.
///
/// Display math only. Inline formulas lose at most a pixel or two of a
/// parenthesis tip (`[a,b]`'s bracket feet, 11 pixels, is the worst seen),
/// and padding them makes their line of prose taller (22.0 -> 22.5 pt with
/// `O(1)`, 25 pt with an inline fraction), which costs more than it fixes.
nonisolated enum AssistantSwiftMathEdgeInk {
    nonisolated static let padding: CGFloat = 2

    nonisolated static func padded(
        _ insets: MTEdgeInsets,
        sides: CGFloat = 0
    ) -> MTEdgeInsets {
        MTEdgeInsets(
            top: insets.top + padding,
            left: insets.left + sides,
            bottom: insets.bottom + padding,
            right: insets.right + sides
        )
    }

    /// Room left and right of an inline formula. SwiftMath's width is the
    /// sum of advances, and an italic glyph leans past its own: the crossbar
    /// of a lone `$T$` lost its right end (2026-10-03). Latin
    /// Modern's largest italic overhang is about 0.15 em; a quarter em in
    /// whole points covers it at every text size.
    nonisolated static func sidePadding(pointSize: CGFloat) -> CGFloat {
        ceil(pointSize / 4)
    }

    /// More total alpha by at least one opaque pixel.
    nonisolated static func hasMoreInk(_ image: UIImage, than other: UIImage) -> Bool {
        guard let ink = totalAlpha(image), let otherInk = totalAlpha(other) else {
            return false
        }
        return ink > otherInk + 255
    }

    nonisolated static func totalAlpha(_ image: UIImage) -> Int? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(
                cgImage,
                in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
            )
            return true
        }
        guard drawn else { return nil }
        // Vectorised: a streamed display formula is a new image on every
        // token, and summing it byte by byte in Swift took 375 of 891 ms of
        // main thread in the first two seconds of a formula answer on the
        // 16 Pro's debug build. Doubles hold the sum
        // exactly.
        let pixelCount = width * height
        var alphas = [Double](repeating: 0, count: pixelCount)
        var sum = 0.0
        pixels.withUnsafeBufferPointer { bytes in
            alphas.withUnsafeMutableBufferPointer { values in
                vDSP_vfltu8D(
                    bytes.baseAddress! + 3, 4,
                    values.baseAddress!, 1,
                    vDSP_Length(pixelCount)
                )
                vDSP_sveD(values.baseAddress!, 1, &sum, vDSP_Length(pixelCount))
            }
        }
        return Int(sum)
    }

    /// An inline image drawn with `padding` above and below and `sides` left
    /// and right, cut back to the list's own box plus any ink past it, and how
    /// many points the cut took off the bottom. SwiftMath sizes the box from
    /// font metrics; a sum's `n=0` and the `n` of `a_n` reach a pixel or two
    /// below it, and losing that faint antialiased row flattened their bottoms
    /// (2026-10-01). Cutting to the ink, not keeping the whole padding, grows a
    /// line of prose only by what the formula really draws.
    nonisolated static func trimmingPadding(
        _ image: UIImage,
        sides: CGFloat = 0
    ) -> (image: UIImage, removedBottom: CGFloat)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        let paddingRows = Int((padding * image.scale).rounded())
        let paddingColumns = Int((sides * image.scale).rounded())
        guard width > 2 * paddingColumns, height > 2 * paddingRows else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(
                cgImage,
                in: CGRect(x: 0, y: 0, width: width, height: height)
            )
            return true
        }
        guard drawn else { return nil }
        // Rows are stored top-down.
        func hasInk(_ row: Int) -> Bool {
            stride(from: row * width * 4 + 3, to: (row + 1) * width * 4, by: 4)
                .contains { pixels[$0] > 0 }
        }
        func columnHasInk(_ column: Int) -> Bool {
            stride(from: column * 4 + 3, to: pixels.count, by: width * 4)
                .contains { pixels[$0] > 0 }
        }
        let top = (0..<paddingRows).first(where: hasInk) ?? paddingRows
        let boxBottom = height - paddingRows - 1
        let bottom = (boxBottom + 1..<height).last(where: hasInk) ?? boxBottom
        let left = (0..<paddingColumns).first(where: columnHasInk) ?? paddingColumns
        let boxRight = width - paddingColumns - 1
        let right = (boxRight + 1..<width).last(where: columnHasInk) ?? boxRight
        guard let cropped = cgImage.cropping(to: CGRect(
            x: left,
            y: top,
            width: right - left + 1,
            height: bottom - top + 1
        )) else {
            return nil
        }
        return (
            UIImage(cgImage: cropped, scale: image.scale, orientation: .up),
            CGFloat(height - 1 - bottom) / image.scale
        )
    }

    /// Whether the first or last pixel row has a pixel above 10% alpha.
    nonisolated static func touchesTopOrBottom(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage,
              cgImage.width > 0,
              cgImage.height > 1 else {
            return false
        }
        return rowHasInk(cgImage, fromTop: true)
            || rowHasInk(cgImage, fromTop: false)
    }

    nonisolated private static func rowHasInk(
        _ cgImage: CGImage,
        fromTop: Bool
    ) -> Bool {
        let width = cgImage.width
        var row = [UInt8](repeating: 0, count: width * 4)
        let drawn = row.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            // Core Graphics puts the image's bottom row at y = 0; shift the
            // image down by all but one row to land its top row there.
            let offset = fromTop ? -CGFloat(cgImage.height - 1) : 0
            context.draw(
                cgImage,
                in: CGRect(
                    x: 0,
                    y: offset,
                    width: CGFloat(width),
                    height: CGFloat(cgImage.height)
                )
            )
            return true
        }
        guard drawn else { return false }
        return stride(from: 3, to: row.count, by: 4).contains { row[$0] > 25 }
    }
}

/// A display formula that is one `\boxed{…}`, optionally followed by a
/// punctuation mark: the usual final answer. SwiftMath has no `\boxed`, so
/// the transport normalizer unwraps it and the box was simply lost (13 such
/// answers in the phone corpus, 2026-10-02). Here the body is drawn as any
/// formula and the box is added around its image, with the punctuation
/// outside as LaTeX sets it. A box inside a larger formula (`x=\boxed{3}`)
/// is still only unwrapped.
nonisolated struct AssistantSwiftMathBoxedFormula: Equatable {
    let body: String
    let trailing: String

    init?(_ latex: String) {
        let characters = Array(latex.trimmingCharacters(in: .whitespacesAndNewlines))
        let command = Array(#"\boxed"#)
        guard characters.starts(with: command) else { return nil }
        var index = command.count
        while index < characters.count, characters[index].isWhitespace { index += 1 }
        guard index < characters.count, characters[index] == "{" else { return nil }
        let bodyStart = index + 1
        var depth = 1
        index = bodyStart
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { break }
            }
            index += 1
        }
        guard depth == 0, index < characters.count else { return nil }
        let body = String(characters[bodyStart..<index])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trailing = String(characters[(index + 1)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              trailing.isEmpty || (trailing.count == 1 && ".,;:。，；".contains(trailing)) else {
            return nil
        }
        self.body = body
        self.trailing = trailing
    }

    /// The box's padding and rule as fractions of the point size: 3 pt and
    /// 0.4 pt at LaTeX's 10 pt, with the rule kept at a pixel or more.
    nonisolated static let paddingRatio: CGFloat = 0.3
    nonisolated static let ruleRatio: CGFloat = 0.045

    /// `body` inside a box, then what `full` draws after it. `full` is the
    /// body with its punctuation, set as one formula so the mark sits on the
    /// body's baseline; its first `body`-width columns are the body itself.
    nonisolated static func compose(
        body: UIImage,
        full: UIImage,
        pointSize: CGFloat
    ) -> UIImage? {
        guard let fullPixels = full.cgImage,
              let bodyPixels = body.cgImage,
              bodyPixels.width <= fullPixels.width else {
            return nil
        }
        // Whole pixels throughout: a point-sized canvas rounds its pixel
        // width up and grew the image by a column.
        let scale = full.scale
        let padding = Int((pointSize * paddingRatio * scale).rounded())
        let rule = max(1, Int((pointSize * ruleRatio * scale).rounded()))
        let inset = padding + rule
        let bodyWidth = bodyPixels.width
        let tailWidth = fullPixels.width - bodyWidth
        let boxWidth = bodyWidth + 2 * inset
        let width = boxWidth + tailWidth
        let height = fullPixels.height + 2 * inset
        guard let bodyPart = fullPixels.cropping(to: CGRect(
                  x: 0, y: 0, width: bodyWidth, height: fullPixels.height
              )),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        // Core Graphics counts rows from the bottom; the box is symmetric.
        context.setFillColor(UIColor.black.cgColor)
        context.fill([
            CGRect(x: 0, y: 0, width: boxWidth, height: rule),
            CGRect(x: 0, y: height - rule, width: boxWidth, height: rule),
            CGRect(x: 0, y: 0, width: rule, height: height),
            CGRect(x: boxWidth - rule, y: 0, width: rule, height: height),
        ])
        context.draw(bodyPart, in: CGRect(
            x: inset, y: inset, width: bodyWidth, height: fullPixels.height
        ))
        if tailWidth > 0,
           let tailPart = fullPixels.cropping(to: CGRect(
               x: bodyWidth, y: 0, width: tailWidth, height: fullPixels.height
           )) {
            context.draw(tailPart, in: CGRect(
                x: boxWidth, y: inset, width: tailWidth, height: fullPixels.height
            ))
        }
        guard let composed = context.makeImage() else { return nil }
        let image = UIImage(cgImage: composed, scale: scale, orientation: .up)
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// A display formula's raster and where its baseline is in it.
nonisolated struct AssistantDisplayMathRaster: @unchecked Sendable {
    let image: UIImage
    /// Points from the image's top edge to the formula's baseline; `nil`
    /// for a formula placed from its top edge (rows, a boxed formula).
    let baselineFromTop: CGFloat?
}

nonisolated enum AssistantSwiftMathDisplayValidator {
    private nonisolated final class ValidationBox: NSObject, @unchecked Sendable {
        let raster: AssistantDisplayMathRaster
        var image: UIImage { raster.image }
        init(_ raster: AssistantDisplayMathRaster) { self.raster = raster }
    }

    private nonisolated final class CanonicalKeyBox: NSObject, @unchecked Sendable {
        let key: NSString
        init(_ key: NSString) { self.key = key }
    }

    private nonisolated(unsafe) static let cache = NSCache<NSString, ValidationBox>()
    /// The canonical cache deduplicates equivalent provider spellings. This
    /// raw-source index is the critical-path fast lane: history preparation
    /// and the mounted section use the same LaTeX bytes, so a warmed formula
    /// can return before normalization or regex work begins on MainActor.
    private nonisolated(unsafe) static let rawSourceCache: NSCache<
        NSString,
        CanonicalKeyBox
    > = {
        let cache = NSCache<NSString, CanonicalKeyBox>()
        cache.countLimit = 512
        return cache
    }()

    nonisolated static func canRender(_ latex: String, pointSize: CGFloat) -> Bool {
        renderedImage(latex, pointSize: pointSize) != nil
    }

    nonisolated static func hasCachedExactSourceImage(
        _ latex: String,
        pointSize: CGFloat
    ) -> Bool {
        guard let canonicalKey = rawSourceCache.object(
            forKey: rawCacheKey(latex, pointSize: pointSize)
        )?.key else {
            return false
        }
        return cache.object(forKey: canonicalKey) != nil
    }

    /// Returns the exact display image used by the UI. The preparation worker
    /// calls this before publishing a newly closed formula, so the main actor
    /// never repeats SwiftMath parsing or rasterization.
    nonisolated static func renderedImage(
        _ latex: String,
        pointSize: CGFloat
    ) -> UIImage? {
        renderedDisplay(latex, pointSize: pointSize)?.image
    }

    /// `renderedImage` with the baseline the view places it by
    /// (`AssistantDisplayMathPlacement`).
    nonisolated static func renderedDisplay(
        _ latex: String,
        pointSize: CGFloat
    ) -> AssistantDisplayMathRaster? {
        let rawKey = rawCacheKey(latex, pointSize: pointSize)
        if let canonicalKey = rawSourceCache.object(forKey: rawKey)?.key,
           let cached = cache.object(forKey: canonicalKey) {
            return cached.raster
        }
        if let boxed = AssistantSwiftMathBoxedFormula(latex) {
            return renderedBoxedImage(boxed, rawKey: rawKey, pointSize: pointSize)
                .map { AssistantDisplayMathRaster(image: $0, baselineFromTop: nil) }
        }
        let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
        guard !normalized.isEmpty else { return nil }
        let key = "\(normalized)|\(pointSize)" as NSString
        if let cached = cache.object(forKey: key) {
            rawSourceCache.setObject(CanonicalKeyBox(key), forKey: rawKey)
            return cached.raster
        }

#if DEBUG
        AssistantSwiftMathInputTrail.record(normalized, renderer: "display \(pointSize)")
#endif
        // Before `parsing`: a registration waits for parses to finish.
        let renderer = MTMathImage(
            latex: AssistantSwiftMathCJKText.prepare(normalized),
            fontSize: pointSize,
            textColor: .label,
            labelMode: .display,
            textAlignment: .center
        )
        renderer.font = AssistantSwiftMathFont.latinModern(size: pointSize)
        var (error, image) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        // Same clipping as the inline renderer. `MTMathImage` returns no
        // layout, but its image is exactly the list's height.
        if error == nil, let short = image,
           let inset = AssistantSwiftMathShortListInset.inset(
               listHeight: short.size.height,
               pointSize: pointSize
           ) {
            renderer.contentInsets = inset
            (error, image) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        }
        if error == nil, let drawn = image,
           AssistantSwiftMathEdgeInk.touchesTopOrBottom(drawn) {
            let natural = renderer.contentInsets
            renderer.contentInsets = AssistantSwiftMathEdgeInk.padded(natural)
            let padded = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
            if padded.0 == nil, let paddedImage = padded.1,
               AssistantSwiftMathEdgeInk.hasMoreInk(paddedImage, than: drawn) {
                (error, image) = padded
            } else {
                renderer.contentInsets = natural
            }
        }
        let isValid = error == nil
            && image?.size.width.isFinite == true
            && image?.size.height.isFinite == true
            && (image?.size.width ?? 0) > 0
            && (image?.size.height ?? 0) > 0
        guard isValid, let image else {
            // A failed raster is not an immutable parse result. UIKit image
            // creation can fail transiently under memory pressure or while a
            // background cache warm is drawing another provisional formula.
            // Caching nil made that one event permanently demote a valid,
            // already formatted equation to the Unicode/TextKit fallback.
            return nil
        }
        let raster = AssistantDisplayMathRaster(
            image: image.withRenderingMode(.alwaysTemplate),
            baselineFromTop: AssistantDisplayMathPlacement.baselineFromTop(
                normalized: normalized,
                pointSize: pointSize,
                imageHeight: image.size.height,
                insets: renderer.contentInsets
            )
        )
        cache.setObject(ValidationBox(raster), forKey: key)
        rawSourceCache.setObject(CanonicalKeyBox(key), forKey: rawKey)
        return raster
    }

    nonisolated private static func rawCacheKey(
        _ latex: String,
        pointSize: CGFloat
    ) -> NSString {
        "\(latex)|\(pointSize)" as NSString
    }

    /// A formula that is one `\boxed{…}`: its body is drawn as any formula
    /// and the box is added around that image (`AssistantSwiftMathBoxedFormula`).
    /// Cached under its own key, since `\boxed{X}` normalizes to plain `X`.
    nonisolated private static func renderedBoxedImage(
        _ boxed: AssistantSwiftMathBoxedFormula,
        rawKey: NSString,
        pointSize: CGFloat
    ) -> UIImage? {
        let key = "boxed|\(AssistantSwiftMathSourceNormalizer.normalize(boxed.body))|\(boxed.trailing)|\(pointSize)" as NSString
        if let cached = cache.object(forKey: key) {
            rawSourceCache.setObject(CanonicalKeyBox(key), forKey: rawKey)
            return cached.image
        }
        guard let body = renderedImage(boxed.body, pointSize: pointSize),
              let full = boxed.trailing.isEmpty
                ? body
                : renderedImage(boxed.body + boxed.trailing, pointSize: pointSize),
              let image = AssistantSwiftMathBoxedFormula.compose(
                  body: body,
                  full: full,
                  pointSize: pointSize
              ) else {
            return nil
        }
        cache.setObject(
            ValidationBox(AssistantDisplayMathRaster(image: image, baselineFromTop: nil)),
            forKey: key
        )
        rawSourceCache.setObject(CanonicalKeyBox(key), forKey: rawKey)
        return image
    }
}
