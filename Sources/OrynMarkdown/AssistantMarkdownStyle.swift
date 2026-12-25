import SwiftUI
import UIKit

@_spi(OrynHost) public enum AssistantMarkdownStyle {
    /// Default gap between two Markdown blocks. The old 10 pt made separate
    /// paragraphs look like wrapped lines; screenshot measurements put
    /// ChatGPT at about 24 pt, so Oryn uses the user-selected 15 pt middle
    /// ground. Heading and divider transitions are resolved separately below.
    nonisolated static let blockSpacing: CGFloat = 15
    nonisolated static let headingTopSpacing: CGFloat = 24
    nonisolated static let headingBottomSpacing: CGFloat = 8
    /// A heading directly under another (`## A` then `### B`): the pair reads
    /// as one title group, so neither the 24 pt section gap nor the 8 pt
    /// title-to-text gap is right.
    nonisolated static let headingToHeadingSpacing: CGFloat = 12
    /// TextKit math attachments and bold fallback fonts can extend a few
    /// physical points above/below the nominal line fragment. A zero-inset
    /// UITextView (which is also a clipping UIScrollView) can therefore shave
    /// off the top of the first visible row. Keep a small, fixed safety band;
    /// it is installed when the append-only section is created and never
    /// changes while streaming.
    nonisolated static let textContainerVerticalSafetyInset: CGFloat = 3
    nonisolated static let bodyLineSpacing: CGFloat = 4.5
    /// Between two lines of one paragraph that the source breaks. TextKit
    /// sees two paragraphs; with the block gap the text under a bold title
    /// stood as far from it as from the next paragraph. A quote has the same.
    nonisolated static let lineBreakSpacing: CGFloat = 6
    /// The same inside a list item, whose neighbours are only
    /// `listItemSpacing` away: its own lines stay closer than theirs.
    nonisolated static let listLineBreakSpacing: CGFloat = 0
    nonisolated static let listItemSpacing: CGFloat = 6
    nonisolated static let listMarkerSpacing: CGFloat = 7
    nonisolated static let listMarkerWidth: CGFloat = 10
    nonisolated static let orderedMarkerSpacing: CGFloat = 6
    nonisolated static let orderedListLeadingPadding: CGFloat = 0
    nonisolated static let orderedMarkerWidth: CGFloat = 18
    nonisolated static let quoteContentSpacing: CGFloat = 10
    nonisolated static let quoteLineSpacing: CGFloat = 6
    nonisolated static let quoteBarWidth: CGFloat = 2
    /// On the host's glass since 12-12, with the tables (user: "引用也换成
    /// 玻璃"); the room inside matches a table card's 18 pt side inset.
    nonisolated static let quoteHorizontalPadding: CGFloat = 18
    nonisolated static let quoteVerticalPadding: CGFloat = 14
    nonisolated static let quoteCornerRadius: CGFloat = 20
    nonisolated static let quoteBarOpacity = 0.24
    nonisolated static let quoteTextOpacity = 0.72
    nonisolated static let quoteBackgroundOpacity = 0.045
    nonisolated static let tableRowSpacing: CGFloat = 6
    nonisolated static let tableFieldSpacing: CGFloat = 2
    public nonisolated static let tableCardHorizontalPadding: CGFloat = 10
    public nonisolated static let tableCardVerticalPadding: CGFloat = 7
    public nonisolated static let tableCardCornerRadius: CGFloat = 13
    public nonisolated static let tableCardBackgroundOpacity = 0.028
    /// A table's one card (user, 12-12: "一张玻璃卡加细线"): the rows sit
    /// together on the host's glass (`assistantCodeBlockSurface`) instead of
    /// a flat grey card per row next to a glass code block. The hairlines
    /// went the same day ("隔线要不要直接去掉，只依靠行距分开"): every row
    /// opens with its semibold title, so the 24 pt between rows against 6 pt
    /// inside one keeps them apart (the spacing stayed: user, same day).
    nonisolated static let tableGlassCornerRadius: CGFloat = 24
    nonisolated static let tableGlassHorizontalPadding: CGFloat = 18
    nonisolated static let tableGlassRowVerticalPadding: CGFloat = 12
    nonisolated static let tableGlassEdgeVerticalPadding: CGFloat = 4
    /// A comparison table's cells pad themselves 8 pt; this brings their
    /// text to the card's 18 pt inset.
    nonisolated static let comparisonCellInsetFromCard: CGFloat = 10
    nonisolated static let singleRowTableHorizontalPadding: CGFloat = 8
    nonisolated static let singleRowTableVerticalPadding: CGFloat = 5
    nonisolated static let singleRowTableCornerRadius: CGFloat = 12
    nonisolated static let singleRowTableBackgroundOpacity = 0.014
    nonisolated static let dividerOpacity = 0.34
    /// Combined with the dedicated 18 pt divider gap, this puts 24 pt of visual air
    /// on either side of the one-point rule.
    nonisolated static let dividerVerticalPadding: CGFloat = 6
    /// A code block's card: its shape and room come from a black card tried
    /// on 2026-10-09 after a screenshot of another app; its colours are the
    /// table cards' fill and the label colour since 2026-10-10
    /// (`AssistantCodeBlockView.background(for:)`, user).
    nonisolated static let codeBlockCornerRadius: CGFloat = 30
    nonisolated static let codeBlockHorizontalPadding: CGFloat = 26
    /// Above the header and below the code, roomy as the card was. The
    /// header's 34 pt buttons and the gap under them made the top read wider
    /// than the bottom. Measured to the ink, the card now leaves about 26 pt
    /// above the header, 20 pt between it and the code and 34 pt under the
    /// last line (the code line's own descent adds about 9 pt): more below
    /// than above, so the card does not look top-heavy (user, 2026-10-09).
    nonisolated static let codeBlockTopPadding: CGFloat = 24
    nonisolated static let codeBlockBottomPadding: CGFloat = 25
    nonisolated static let codeHeaderSpacing: CGFloat = 9
    nonisolated static let codeBodySpacing: CGFloat = 16
    nonisolated static let codeLanguageOpticalVerticalOffset: CGFloat = -2
    nonisolated static let codeLanguageHorizontalPadding: CGFloat = 9
    nonisolated static let codeLanguageVerticalPadding: CGFloat = 5
    /// Preserve Latin words and code identifiers as readable units. The
    /// streaming source committer holds the unfinished Latin token at the
    /// mutable tail, so word wrapping cannot move an already-painted partial
    /// word to the next line when more letters arrive.
    nonisolated static let stableLineBreakMode: NSLineBreakMode = .byWordWrapping
    /// `standard` is intended for short UI labels and includes the push-out
    /// strategy. Push-out revisits earlier line endings as the paragraph grows
    /// to avoid an orphan on the current last line. That is desirable for a
    /// finished label, but it visibly reflows already-painted streaming prose.
    /// The ordinary word-wrapping mode remains unchanged; disabling additional
    /// paragraph-wide strategies makes an append affect only the mutable tail.
    public nonisolated static let stableLineBreakStrategy: NSParagraphStyle.LineBreakStrategy = []

    static let bodyFont = Font.body.weight(.regular)
    static let quoteFont = Font.callout.weight(.semibold).italic()
    static let inlineCodeFont = Font.system(.body, design: .monospaced).weight(.regular)
    /// The Dynamic Type-scaled `codeUIFont`. It was a fixed 13.5 pt, so at the
    /// largest accessibility size body text reached 53 pt while code stayed at
    /// 13.5 pt; the scaled font was already defined and simply unused.
    static let codeFont = Font(codeUIFont)
    /// Links keep the text colour and get an underline at this opacity of
    /// it, instead of the accent blue (user, 2026-10-05).
    nonisolated static let linkUnderlineAlpha: CGFloat = 0.35

    // These fonts are read once, at the text size the system had when they
    // were first used, and so are the render and formula caches keyed without
    // it. A text-size change made while the app runs takes effect after a
    // relaunch; that is the decided behaviour, not an oversight
    // (decided 2026-09-25).
    nonisolated static let bodyUIFont = UIFont.preferredFont(forTextStyle: .body)
    nonisolated static let listMarkerUIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
        for: UIFont.systemFont(ofSize: 16, weight: .regular)
    )
    nonisolated static let listStrongUIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
        for: UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
    )
    nonisolated static let orderedListMarkerUIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
        for: UIFont.systemFont(ofSize: 16, weight: .medium)
    )
    /// Upright, not italic. Italic reads as nothing in Chinese -- the CJK
    /// fallback has no italic face (see `italicUIFont(matching:)`) -- so a
    /// quote mixing Chinese and English leaned only its Latin words. Most
    /// renderers keep quotes upright and mark them with the bar and a softer
    /// colour instead (GitHub, Typora, Heti).
    nonisolated static let quoteUIFont = UIFontMetrics(forTextStyle: .callout).scaledFont(
        for: UIFont.systemFont(ofSize: 16, weight: .medium)
    )
    nonisolated static let inlineCodeUIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
        for: UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
    )
    /// Inline code in the weight of the text around it, at the body ratio of
    /// 16/17 of its size. The fixed 16 pt regular face made a heading or card
    /// title that is all code read lighter than the body text under it.
    /// Regular body-sized text keeps `inlineCodeUIFont`
    /// itself. Built like `atLeastMediumWeight`: a weight trait on a
    /// text-style font is ignored on iOS, and scaling through the base's text
    /// style keeps Dynamic Type live.
    nonisolated static func inlineCodeUIFont(matching font: UIFont) -> UIFont {
        let traits = font.fontDescriptor.object(forKey: .traits)
            as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        let weight = (traits[.weight] as? CGFloat)
            ?? UIFont.Weight.regular.rawValue
        if abs(weight - UIFont.Weight.regular.rawValue) < 0.01,
           font.pointSize == bodyUIFont.pointSize {
            return inlineCodeUIFont
        }
        func code(_ size: CGFloat) -> UIFont {
            .monospacedSystemFont(ofSize: size * 16 / 17, weight: UIFont.Weight(weight))
        }
        guard let style = (font.fontDescriptor.object(forKey: .textStyle)
            as? String).map(UIFont.TextStyle.init(rawValue:))
        else {
            return code(font.pointSize)
        }
        let metrics = UIFontMetrics(forTextStyle: style)
        return metrics.scaledFont(for: code(font.pointSize / metrics.scaledValue(for: 1)))
    }

    /// Medium, one step above the regular it was: white on the black card
    /// (user, 2026-10-09).
    nonisolated static let codeUIFont = UIFontMetrics(forTextStyle: .body).scaledFont(
        for: UIFont.monospacedSystemFont(ofSize: 13.5, weight: .medium)
    )

    nonisolated static func headingUIFont(textStyle: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: textStyle).scaledFont(
            for: UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: textStyle).pointSize, weight: .semibold)
        )
    }

    nonisolated static func semiboldUIFont(matching font: UIFont) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        )
    }

    nonisolated static func mediumUIFont(matching font: UIFont) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(
            for: UIFont.systemFont(ofSize: font.pointSize, weight: .medium)
        )
    }

    /// Emphasis: italic, and never lighter than medium.
    ///
    /// Italic alone does not show in Chinese. The system font's CJK fallback,
    /// PingFang, has no italic face and Core Text does not synthesise one, so
    /// `*高性能*` rendered exactly like body text: measured on the iOS
    /// simulator 2026-09-10, Latin became `.SFUI-RegularItalic` while the
    /// Chinese stayed `.PingFangUITextSC-Regular`. At medium the fallback
    /// follows -- `.SFUI-MediumItalic` and `.PingFangUITextSC-Medium`.
    /// Existing symbolic traits are kept, so strong emphasis stays bold.
    nonisolated static func italicUIFont(matching font: UIFont) -> UIFont {
        let weighted = atLeastMediumWeight(font)
        guard let descriptor = weighted.fontDescriptor.withSymbolicTraits(
            weighted.fontDescriptor.symbolicTraits.union(.traitItalic)
        ) else {
            return weighted
        }
        return UIFont(descriptor: descriptor, size: weighted.pointSize)
    }

    /// A text-style font -- from `preferredFont` or `UIFontMetrics` -- takes
    /// its face from the style and ignores an added weight trait: on iOS the
    /// trait left both SF and the PingFang fallback at Regular (the same trait
    /// did work in a macOS Core Text check, which is why this is measured on
    /// iOS). So the medium face is built from the system font and scaled
    /// through the same text style, which also keeps it adjusting live in
    /// `MarkdownSelectableTextView` (`adjustsFontForContentSizeCategory`).
    private nonisolated static func atLeastMediumWeight(_ font: UIFont) -> UIFont {
        let traits = font.fontDescriptor.object(forKey: .traits)
            as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        let weight = (traits[.weight] as? CGFloat)
            ?? UIFont.Weight.regular.rawValue
        guard weight < UIFont.Weight.medium.rawValue else { return font }

        let isMonospaced = font.fontDescriptor.symbolicTraits
            .contains(.traitMonoSpace)
        func medium(_ size: CGFloat) -> UIFont {
            isMonospaced
                ? .monospacedSystemFont(ofSize: size, weight: .medium)
                : .systemFont(ofSize: size, weight: .medium)
        }
        guard let style = (font.fontDescriptor.object(forKey: .textStyle)
            as? String).map(UIFont.TextStyle.init(rawValue:))
        else {
            return medium(font.pointSize)
        }
        let metrics = UIFontMetrics(forTextStyle: style)
        let unscaledSize = font.pointSize / metrics.scaledValue(for: 1)
        return metrics.scaledFont(for: medium(unscaledSize))
    }

    nonisolated static func orderedMarkerWidth(for number: Int) -> CGFloat {
        let digitCount = max(1, String(abs(number)).count)
        return orderedMarkerWidth + CGFloat(max(0, digitCount - 1)) * 9
    }

    /// Where a Markdown text block's first baseline sits below its top edge,
    /// derived from the paragraph font rather than from real layout.
    ///
    /// A list marker has to line up with the text beside it, and reading the
    /// laid-out line fragment would be the accurate way to do that. It would
    /// also couple the marker to inline formulas: `InlineMathAttachment`
    /// centres itself on cap height, so a formula taller than the text grows
    /// the first line fragment in both directions, and its size changes when a
    /// provisional raster is replaced or the container width rescales it. The
    /// marker would visibly move each time. Deriving the offset from the font
    /// keeps it still, matching the stability-over-pixel-truth choice already
    /// made for formula heights. The cost is a
    /// small error on a first line that does contain a tall formula.
    ///
    /// Scales with Dynamic Type on its own, since both terms do.
    nonisolated static func firstBaselineOffset(
        in attributedText: NSAttributedString
    ) -> CGFloat {
        let font = attributedText.length > 0
            ? attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            : nil
        return textContainerVerticalSafetyInset + (font ?? bodyUIFont).ascender
    }

    /// Where a list marker's first baseline sits: `firstBaselineOffset`, plus
    /// however far an inline formula on the first line pushes that line's
    /// baseline down.
    ///
    /// Since inline formulas sit on the prose baseline, a tall one -- a
    /// fraction such as `∂L/∂x_j` -- grows the first line upward and every
    /// glyph on it moves down with its baseline. A marker left at the
    /// font-derived offset then floated above the text (a bullet beside a
    /// partial derivative, 2026-09-24). Following the formula now moves the
    /// marker together with the text it labels; the jitter that choice guarded
    /// against came from the old cap-height centring, which grew the line both
    /// ways.
    ///
    /// Only the formulas' share is added, measured against the same first
    /// line with its attachments removed, so a line of prose -- bold, CJK
    /// fallback fonts and all -- gives exactly `firstBaselineOffset`.
    nonisolated static func listMarkerBaselineOffset(
        in attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        firstBaselineOffset(in: attributedText)
            + firstLineAttachmentBaselineShift(in: attributedText, width: width)
    }

    private nonisolated final class BaselineShiftBox {
        weak var text: NSAttributedString?
        let width: CGFloat
        let shift: CGFloat
        init(text: NSAttributedString, width: CGFloat, shift: CGFloat) {
            self.text = text
            self.width = width
            self.shift = shift
        }
    }

    private nonisolated final class BaselineShiftCache: @unchecked Sendable {
        let lock = NSLock()
        var boxes: [ObjectIdentifier: BaselineShiftBox] = [:]
        var bulletCenters: [ObjectIdentifier: BaselineShiftBox] = [:]
    }

    /// The middle of a line of body text's ink, above its baseline, as a
    /// share of the point size: 5.5 pt at 17 pt for CJK (measured on a
    /// rendered list, 2026-09-24).
    nonisolated static let textInkCenterRatio: CGFloat = 0.325
    /// The math axis -- where a fraction bar and `=` sit -- above the
    /// baseline, as a share of the formula's point size: Latin Modern Math's
    /// AxisHeight is 250 of 1000 units.
    nonisolated static let mathAxisRatio: CGFloat = 0.25

    /// Where a bullet's centre belongs, from the text view's top edge: the
    /// line the eye reads as the first line's middle.
    ///
    /// A bullet at a fixed height above the baseline sat 1.8 pt above the
    /// middle of a line of Chinese and below the fraction bar of a line that
    /// opens with `\frac{\partial L}{\partial x}` (2026-09-24). Centring on
    /// the whole first line's ink was no better: a deep subscript
    /// (`\partial x_j`) pulled that middle, and the bullet,
    /// below both the text and the fraction bar. The eye reads the text's
    /// middle, or on a line of formulas only the math axis, and ignores
    /// what reaches above or below them. So: a first line with any text
    /// centres on the text; one with formulas only, on the math axis. Both
    /// are measured from the first line's real baseline, laid out as the text
    /// view lays it out, since CJK fallback and formulas move it.
    nonisolated static func listBulletCenter(
        in attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        let fallback = textContainerVerticalSafetyInset + bodyUIFont.ascender
            - textInkCenterRatio * bodyUIFont.pointSize
        guard attributedText.length > 0, width.isFinite, width > 0 else { return fallback }
        let key = ObjectIdentifier(attributedText)
        let cached: CGFloat? = baselineShiftCache.lock.withLock {
            guard let box = baselineShiftCache.bulletCenters[key],
                  box.text === attributedText,
                  box.width == width else {
                return nil
            }
            return box.shift
        }
        if let cached { return cached }

        let storage = NSTextStorage(attributedString: attributedText)
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        AssistantMarkdownLineMetricsFloor.install(on: layoutManager)
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
        var glyphs = NSRange(location: 0, length: 0)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &glyphs)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let baseline = fragment.minY + lineBaseline(
            of: attributedText,
            characters: characters,
            fragment: fragment,
            layoutManager: layoutManager,
            container: container
        )

        var textFont: UIFont?
        var mathFont: UIFont?
        let string = attributedText.string as NSString
        attributedText.enumerateAttributes(in: characters) { attributes, range, stop in
            if attributes[.attachment] != nil {
                if mathFont == nil {
                    mathFont = attributes[.font] as? UIFont ?? bodyUIFont
                }
            } else if string.substring(with: range).contains(where: { !$0.isWhitespace }) {
                textFont = attributes[.font] as? UIFont ?? bodyUIFont
                stop.pointee = true
            }
        }
        let middle: CGFloat
        if let textFont {
            middle = -textInkCenterRatio * textFont.pointSize
        } else if let mathFont {
            middle = -mathAxisRatio * max(10, mathFont.pointSize)
        } else {
            middle = -textInkCenterRatio * bodyUIFont.pointSize
        }
        let result = textContainerVerticalSafetyInset + baseline + middle
        baselineShiftCache.lock.withLock {
            if baselineShiftCache.bulletCenters.count > 256 {
                baselineShiftCache.bulletCenters = baselineShiftCache.bulletCenters
                    .filter { $0.value.text != nil }
            }
            baselineShiftCache.bulletCenters[key] = BaselineShiftBox(
                text: attributedText,
                width: width,
                shift: result
            )
        }
        return result
    }

    private nonisolated static let baselineShiftCache = BaselineShiftCache()

    nonisolated static func firstLineAttachmentBaselineShift(
        in attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        guard attributedText.length > 0, width.isFinite, width > 0 else { return 0 }
        var hasAttachment = false
        attributedText.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: attributedText.length)
        ) { value, _, stop in
            if value != nil {
                hasAttachment = true
                stop.pointee = true
            }
        }
        guard hasAttachment else { return 0 }

        let key = ObjectIdentifier(attributedText)
        let cached: CGFloat? = baselineShiftCache.lock.withLock {
            guard let box = baselineShiftCache.boxes[key],
                  box.text === attributedText,
                  box.width == width else {
                return nil
            }
            return box.shift
        }
        if let cached { return cached }

        let line = firstLine(of: attributedText, width: width)
        var withoutFormulas = NSMutableAttributedString(
            attributedString: attributedText.attributedSubstring(from: line.characters)
        )
        var removed = false
        withoutFormulas.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: withoutFormulas.length),
            options: .reverse
        ) { value, range, _ in
            if value != nil {
                withoutFormulas.deleteCharacters(in: range)
                removed = true
            }
        }
        var shift: CGFloat = 0
        if removed {
            if withoutFormulas.length == 0 {
                // A first line that is only a formula: compare it with a line
                // of prose in the item's own paragraph style.
                var attributes = attributedText.attributes(at: 0, effectiveRange: nil)
                attributes.removeValue(forKey: .attachment)
                withoutFormulas = NSMutableAttributedString(string: "字", attributes: attributes)
                if attributes[.font] == nil {
                    withoutFormulas.addAttribute(
                        .font,
                        value: bodyUIFont,
                        range: NSRange(location: 0, length: 1)
                    )
                }
            }
            let prose = firstLine(of: withoutFormulas, width: .greatestFiniteMagnitude)
            shift = max(0, line.baseline - prose.baseline)
        }
        baselineShiftCache.lock.withLock {
            if baselineShiftCache.boxes.count > 256 {
                baselineShiftCache.boxes = baselineShiftCache.boxes
                    .filter { $0.value.text != nil }
            }
            baselineShiftCache.boxes[key] = BaselineShiftBox(
                text: attributedText,
                width: width,
                shift: shift
            )
        }
        return shift
    }

    /// The first line fragment of `text` laid out as
    /// `AssistantMarkdownTextViewFactory` lays it out (TextKit 1, no line
    /// fragment padding, the container as wide as the view): its characters
    /// and its baseline below the fragment's top.
    nonisolated private static func firstLine(
        of text: NSAttributedString,
        width: CGFloat
    ) -> (characters: NSRange, baseline: CGFloat) {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        AssistantMarkdownLineMetricsFloor.install(on: layoutManager)
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(
            size: CGSize(width: width, height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
        var glyphs = NSRange(location: 0, length: 0)
        let fragment = layoutManager.lineFragmentRect(
            forGlyphAt: 0,
            effectiveRange: &glyphs
        )
        let characters = layoutManager.characterRange(
            forGlyphRange: glyphs,
            actualGlyphRange: nil
        )
        return (
            characters,
            fragment.minY + lineBaseline(
                of: text,
                characters: characters,
                fragment: fragment,
                layoutManager: layoutManager,
                container: container
            )
        )
    }

    /// The baseline of a laid-out line, below its fragment's top. TextKit 1
    /// reports a text glyph's location on the baseline but an attachment
    /// glyph's at the attachment's bottom edge, so a line that opens with a
    /// formula would read its baseline one formula-descent too low. Use the
    /// first text glyph; on a line of formulas only, lift an attachment's
    /// location by its descent.
    nonisolated private static func lineBaseline(
        of text: NSAttributedString,
        characters: NSRange,
        fragment: CGRect,
        layoutManager: NSLayoutManager,
        container: NSTextContainer
    ) -> CGFloat {
        var attachmentBaseline: CGFloat?
        var textBaseline: CGFloat?
        text.enumerateAttribute(.attachment, in: characters) { value, range, stop in
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            let location = layoutManager.location(forGlyphAt: glyph)
            if let attachment = value as? NSTextAttachment {
                if attachmentBaseline == nil {
                    let bounds = attachment.attachmentBounds(
                        for: container,
                        proposedLineFragment: fragment,
                        glyphPosition: location,
                        characterIndex: range.location
                    )
                    attachmentBaseline = location.y + bounds.minY
                }
            } else {
                textBaseline = location.y
                stop.pointee = true
            }
        }
        return textBaseline ?? attachmentBaseline ?? layoutManager.location(forGlyphAt: 0).y
    }
}

/// Semantic roles needed only to choose the gap between existing render
/// blocks. This does not change parsing or add another owner for visible text.
nonisolated enum AssistantMarkdownBlockSpacingRole: Equatable, Sendable {
    case content
    case heading
    case divider
}

nonisolated enum AssistantMarkdownBlockSpacingResolver {
    private static let dividerExternalSpacing: CGFloat = 18

    /// Returns the layout gap between two block bounds. A divider already has
    /// 6 pt of internal vertical padding, so its external gap stays at 18 pt
    /// and the visible line-to-content distance becomes 24 pt.
    static func spacing(
        after previous: AssistantMarkdownBlockSpacingRole,
        before current: AssistantMarkdownBlockSpacingRole
    ) -> CGFloat {
        if previous == .divider || current == .divider {
            return dividerExternalSpacing
        }
        if previous == .heading && current == .heading {
            return AssistantMarkdownStyle.headingToHeadingSpacing
        }
        if current == .heading {
            return AssistantMarkdownStyle.headingTopSpacing
        }
        if previous == .heading {
            return AssistantMarkdownStyle.headingBottomSpacing
        }
        return AssistantMarkdownStyle.blockSpacing
    }

    /// Heading paragraph spacing is not included in TextKit's used rect when
    /// the heading is the first/last paragraph of its own text view. It is
    /// still reliable semantic metadata for classifying the already-rendered
    /// stable text block without parsing the Markdown a second time.
    static func role(for attributedText: NSAttributedString) -> AssistantMarkdownBlockSpacingRole {
        guard attributedText.length > 0,
              let style = attributedText.attribute(
                  .paragraphStyle,
                  at: 0,
                  effectiveRange: nil
              ) as? NSParagraphStyle,
              style.paragraphSpacingBefore > 0 else {
            return .content
        }
        return .heading
    }
}
