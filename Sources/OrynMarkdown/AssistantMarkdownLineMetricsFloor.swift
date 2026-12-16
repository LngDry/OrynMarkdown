import UIKit

/// Gives a line that holds only formulas the height and baseline of a prose
/// line in the same paragraph.
///
/// TextKit 1 sizes an attachment glyph by its image alone; the font on the
/// attachment character does not raise the line to that font's ascent. A
/// formula that wrapped to the start of a line therefore sat on a short line
/// (`\lambda` alone: 13 pt against 22 pt), and when the prose after it arrived
/// the line grew and the formula moved down 3-9 pt (device recordings,
/// 2026-10-08/09). Lines with any text keep TextKit's own metrics; this only
/// lifts a formulas-only line to a reference prose line, laid out with the
/// formula's own font and paragraph style.
///
/// A line that starts with inline code is lifted the same way, to a line of
/// the text around the code: the code face is shorter, and when the prose
/// after `std::function` or `Entity.h` arrived the line grew and moved down
/// 1 pt (2026-10-09 layout scan, about 230 frames).
///
/// A line with an inline formula taller than its text keeps the text's
/// height when the formula reaches past it by no more than
/// `formulaOverflowAllowance`: the formula is drawn at its full size and
/// reaches into the gap between the lines, as TeX lets a box use the
/// interline glue before it spreads the lines. The line grew
/// instead, and when the formula arrived every glyph on it moved down
/// (2026-10-09 layout scan: about 300 frames, most of them 1-3 pt). In the
/// phone library 214 of 3,637 inline formulas reach above their line, 164
/// of them by at most 3 pt; a `∫` or `∑` with stacked limits reaches 6-12
/// pt and still grows its line. Drawing them a little smaller instead gave
/// formulas side by side different sizes (user decision, 2026-10-09).
///
/// Every layout that stands in for the text view's has to install it
/// (`install(on:)`), or a measured line and the drawn one would differ.
nonisolated final class AssistantMarkdownLineMetricsFloor: NSObject, NSLayoutManagerDelegate,
    @unchecked Sendable {
    static let shared = AssistantMarkdownLineMetricsFloor()

    static func install(on layoutManager: NSLayoutManager) {
        layoutManager.delegate = shared
    }

    /// A prose line's baseline below its fragment's top, and the used height.
    private struct ReferenceLine {
        let baseline: CGFloat
        let usedHeight: CGFloat
    }

    private let lock = NSLock()
    private var references: [ReferenceKey: ReferenceLine] = [:]

    private struct ReferenceKey: Hashable {
        let font: UIFont
        let paragraphStyle: NSParagraphStyle?
        let sample: String
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard let storage = layoutManager.textStorage else { return false }
        let characters = layoutManager.characterRange(
            forGlyphRange: glyphRange,
            actualGlyphRange: nil
        )
        let overflowed = overflowFormulasIntoLineSpacing(
            layoutManager: layoutManager,
            storage: storage,
            characters: characters,
            glyphRange: glyphRange,
            textContainer: textContainer,
            lineFragmentRect: lineFragmentRect,
            lineFragmentUsedRect: lineFragmentUsedRect,
            baselineOffset: baselineOffset
        )
        guard let font = Self.formulasOnlyFont(in: storage, characters: characters)
                ?? Self.leadingInlineCodeBaseFont(in: storage, characters: characters),
              let reference = reference(
                for: font,
                paragraphStyle: storage.attribute(
                    .paragraphStyle,
                    at: characters.location,
                    effectiveRange: nil
                ) as? NSParagraphStyle
              ) else {
            return overflowed
        }

        var changed = overflowed
        let above = reference.baseline - baselineOffset.pointee
        if above > 0 {
            baselineOffset.pointee += above
            lineFragmentRect.pointee.size.height += above
            lineFragmentUsedRect.pointee.size.height += above
            changed = true
        }
        let below = (reference.usedHeight - reference.baseline)
            - (lineFragmentUsedRect.pointee.height - baselineOffset.pointee)
        if below > 0 {
            lineFragmentRect.pointee.size.height += below
            lineFragmentUsedRect.pointee.size.height += below
            changed = true
        }
        return changed
    }

    /// How far an inline formula may reach past the text of its line
    /// before the line grows. Text lines are 2.8 pt apart at the default
    /// size (the line spacing) and a CJK glyph's ink leaves about 2 pt of
    /// its own line box empty above and more below, so 3 pt reaches no
    /// neighbouring glyph.
    static let formulaOverflowAllowance: CGFloat = 3

    /// Space kept between two formulas on neighbouring lines that both
    /// reach into the gap between them.
    static let formulaOverflowClearance: CGFloat = 1

    /// How far the inline formulas of a line reach above and below its
    /// baseline, as drawn.
    private static func inlineFormulaExtents(
        in storage: NSTextStorage,
        characters: NSRange,
        textContainer: NSTextContainer,
        lineFragment: CGRect
    ) -> (ascent: CGFloat, descent: CGFloat)? {
        guard characters.length > 0 else { return nil }
        var extents: (ascent: CGFloat, descent: CGFloat)?
        storage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
            guard let attachment = value as? NSTextAttachment,
                  storage.attribute(
                    .assistantMathAlternativeText,
                    at: range.location,
                    effectiveRange: nil
                  ) != nil else { return }
            for index in range.location..<NSMaxRange(range) {
                let bounds = attachment.attachmentBounds(
                    for: textContainer,
                    proposedLineFragment: lineFragment,
                    glyphPosition: .zero,
                    characterIndex: index
                )
                extents = (
                    max(extents?.ascent ?? 0, bounds.maxY),
                    max(extents?.descent ?? 0, -bounds.minY)
                )
            }
        }
        return extents
    }

    /// How far the text of a line reaches above and below its baseline,
    /// leaving the formulas out: for every font on it, a prose line's
    /// baseline, and the descent of a line of Latin text or of CJK, whichever
    /// is less. A CJK line's descent includes its font's leading, which a
    /// line followed by another replaces with the line spacing (17 pt: 4.1 pt
    /// of descent, then 4.5 pt of spacing, against 5.8 pt on a last line).
    private func textExtents(
        in storage: NSTextStorage,
        characters: NSRange
    ) -> (ascent: CGFloat, descent: CGFloat)? {
        var extents: (ascent: CGFloat, descent: CGFloat)?
        storage.enumerateAttributes(in: characters) { attributes, _, _ in
            guard attributes[.attachment] == nil,
                  let font = attributes[.font] as? UIFont,
                  let line = proseLine(
                    for: font,
                    paragraphStyle: attributes[.paragraphStyle] as? NSParagraphStyle
                  ) else { return }
            extents = (
                max(extents?.ascent ?? 0, line.ascent),
                max(extents?.descent ?? 0, line.descent)
            )
        }
        return extents
    }

    private func proseLine(
        for font: UIFont,
        paragraphStyle: NSParagraphStyle?
    ) -> (ascent: CGFloat, descent: CGFloat)? {
        guard let mixed = reference(for: font, paragraphStyle: paragraphStyle) else {
            return nil
        }
        let descents = ["中", "A"].compactMap {
            reference(for: font, paragraphStyle: paragraphStyle, sample: $0)
        }.map { $0.usedHeight - $0.baseline }
        return (mixed.baseline, descents.min() ?? mixed.usedHeight - mixed.baseline)
    }

    /// Gives a line whose inline formula is taller than its text the text's
    /// height, the formula reaching into the line spacing, as far as the
    /// spacing has room for it: `lineSpacing` less
    /// `formulaOverflowClearance`, and above, less what a formula of the
    /// line before already reaches into it. Past that the line grows by the
    /// rest only.
    private func overflowFormulasIntoLineSpacing(
        layoutManager: NSLayoutManager,
        storage: NSTextStorage,
        characters: NSRange,
        glyphRange: NSRange,
        textContainer: NSTextContainer,
        lineFragmentRect: UnsafeMutablePointer<CGRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<CGRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>
    ) -> Bool {
        let ink = Self.formulaInkBottoms(of: layoutManager)
        ink.bottoms[NSMaxRange(glyphRange)] = nil
        guard let formulas = Self.inlineFormulaExtents(
                in: storage,
                characters: characters,
                textContainer: textContainer,
                lineFragment: lineFragmentRect.pointee
              ) else { return false }
        let paragraphStyle = storage.attribute(
            .paragraphStyle,
            at: characters.location,
            effectiveRange: nil
        ) as? NSParagraphStyle
        let font = storage.attribute(.font, at: characters.location, effectiveRange: nil) as? UIFont
        // A line of formulas alone has the prose line of their font.
        guard let text = textExtents(in: storage, characters: characters)
                ?? font.flatMap({ proseLine(for: $0, paragraphStyle: paragraphStyle) }) else {
            return false
        }
        let allowance = Self.formulaOverflowAllowance

        var changed = false
        // What the typesetter gave the line beyond its tallest glyph -- a
        // paragraph's spacing before it -- stays.
        let baseline = baselineOffset.pointee
        if formulas.ascent > text.ascent {
            let extra = max(0, baseline - max(text.ascent, formulas.ascent))
            var target = max(text.ascent, formulas.ascent - allowance)
            // Clear of what a formula of the line before reaches down to,
            // as recorded when that line was laid out: asking the layout
            // manager for it from here re-enters the layout under way.
            if let inkBottom = Self.formulaInkBottoms(of: layoutManager)
                .bottoms[glyphRange.location] {
                target = max(
                    target,
                    formulas.ascent + inkBottom + Self.formulaOverflowClearance
                        - lineFragmentRect.pointee.minY - extra
                )
            }
            let cut = baseline - (extra + target)
            if cut > 0 {
                baselineOffset.pointee -= cut
                lineFragmentRect.pointee.size.height -= cut
                lineFragmentUsedRect.pointee.size.height -= cut
                changed = true
            }
        }
        // Below, the line's own spacing follows its glyphs in its rect.
        let descent = lineFragmentUsedRect.pointee.height - baselineOffset.pointee
        if formulas.descent > text.descent {
            let cut = min(
                allowance,
                formulas.descent - text.descent,
                descent - text.descent
            )
            if cut > 0 {
                lineFragmentRect.pointee.size.height -= cut
                lineFragmentUsedRect.pointee.size.height -= cut
                changed = true
            }
        }
        // Recorded even inside the line's own rect: its spacing is the gap a
        // formula on the next line reaches up into.
        ink.bottoms[NSMaxRange(glyphRange)] = lineFragmentRect.pointee.minY
            + baselineOffset.pointee + formulas.descent
        return changed
    }

    /// Where the formulas of a laid-out line reach below its used rect, by
    /// the glyph index the next line starts at. Layout runs forward from
    /// the first changed line, so the line before any line being laid out
    /// has its entry up to date; every line sets or clears its own.
    private final class FormulaInkBottoms {
        var bottoms: [Int: CGFloat] = [:]
    }

    nonisolated(unsafe) private static var formulaInkBottomsKey: UInt8 = 0

    private static func formulaInkBottoms(of layoutManager: NSLayoutManager) -> FormulaInkBottoms {
        if let existing = objc_getAssociatedObject(layoutManager, &formulaInkBottomsKey)
            as? FormulaInkBottoms {
            return existing
        }
        let created = FormulaInkBottoms()
        objc_setAssociatedObject(
            layoutManager,
            &formulaInkBottomsKey,
            created,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
        return created
    }

    /// The font of the line's first formula when the line holds nothing but
    /// formulas and white space; `nil` for any line with text.
    private static func formulasOnlyFont(
        in storage: NSTextStorage,
        characters: NSRange
    ) -> UIFont? {
        guard characters.length > 0 else { return nil }
        let string = storage.string as NSString
        var font: UIFont?
        for index in characters.location..<NSMaxRange(characters) {
            let unit = string.character(at: index)
            if unit == 0xFFFC,
               storage.attribute(.attachment, at: index, effectiveRange: nil) != nil {
                if font == nil {
                    font = storage.attribute(.font, at: index, effectiveRange: nil) as? UIFont
                    if font == nil { return nil }
                }
                continue
            }
            guard let scalar = Unicode.Scalar(unit),
                  scalar.properties.isWhitespace else {
                return nil
            }
        }
        return font
    }

    /// The font of the text around the code when the line's first visible
    /// character is inline code.
    private static func leadingInlineCodeBaseFont(
        in storage: NSTextStorage,
        characters: NSRange
    ) -> UIFont? {
        let string = storage.string as NSString
        for index in characters.location..<NSMaxRange(characters) {
            guard let scalar = Unicode.Scalar(string.character(at: index)),
                  scalar.properties.isWhitespace else {
                return storage.attribute(
                    .assistantInlineCodeBaseFont,
                    at: index,
                    effectiveRange: nil
                ) as? UIFont
            }
        }
        return nil
    }

    private func reference(
        for font: UIFont,
        paragraphStyle: NSParagraphStyle?,
        sample: String = "中 A"
    ) -> ReferenceLine? {
        let key = ReferenceKey(font: font, paragraphStyle: paragraphStyle, sample: sample)
        if let cached = lock.withLock({ references[key] }) { return cached }

        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if let paragraphStyle { attributes[.paragraphStyle] = paragraphStyle }
        // A CJK and a Latin glyph: a prose line takes the CJK fallback's
        // ascent and the system font's descent when it mixes the two, as most
        // lines of these answers do. A line of one script is no taller, so the
        // text arriving after the formula never lifts its line.
        let storage = NSTextStorage(string: sample, attributes: attributes)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: CGSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        guard layoutManager.numberOfGlyphs > 0 else { return nil }
        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
        let line = ReferenceLine(
            baseline: layoutManager.location(forGlyphAt: 0).y,
            usedHeight: used.height
        )
        lock.withLock { references[key] = line }
        return line
    }
}
