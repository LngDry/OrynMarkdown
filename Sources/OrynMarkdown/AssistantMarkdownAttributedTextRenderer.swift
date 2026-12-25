import CoreText
import UIKit

extension NSAttributedString.Key {
    /// Covers one Markdown strong span. Its characters may carry several font
    /// runs (see `markStrongSpan`), so anything that needs the span itself --
    /// list label detection -- reads this instead of a font's effective range.
    nonisolated static let assistantStrongSpan = NSAttributedString.Key(
        "com.oryn.assistant-strong-span"
    )

    /// On inline code: the font of the text around it, which sizes a line
    /// that starts with the code (`AssistantMarkdownLineMetricsFloor`).
    nonisolated static let assistantInlineCodeBaseFont = NSAttributedString.Key(
        "com.oryn.assistant-inline-code-base-font"
    )
}

enum AssistantMarkdownAttributedTextRenderer {
    nonisolated static let displayMathBasePointSize: CGFloat = 18

    /// Pinned fallback faces by face and size; see `pinnedFallbackFont`.
    nonisolated(unsafe) private static let pinnedFallbackCache = NSCache<NSString, UIFont>()

    /// Returns the text a person sees, replacing TextKit attachment markers
    /// with the deterministic Unicode fallback stored by the math renderer.
    nonisolated static func visibleString(
        _ attributedText: NSAttributedString
    ) -> String {
        guard attributedText.length > 0 else { return "" }

        var result = ""
        let fullRange = NSRange(location: 0, length: attributedText.length)
        attributedText.enumerateAttribute(
            .assistantMathAlternativeText,
            in: fullRange
        ) { value, range, _ in
            if let alternative = value as? String {
                result.append(alternative)
            } else {
                result.append(
                    attributedText.attributedSubstring(from: range).string
                )
            }
        }
        return result
    }

    nonisolated static func render(_ blocks: [AssistantMarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()

        for (index, block) in blocks.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "\n"))
            }
            append(block, to: result)
        }

        return result
    }

    nonisolated static func renderBodyLine(_ line: [AssistantMarkdownInline]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        appendInline(
            line,
            to: result,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            baseColor: .label,
            strongFont: AssistantMarkdownStyle.semiboldUIFont(matching: AssistantMarkdownStyle.bodyUIFont),
            paragraphStyle: bodyParagraphStyle()
        )
        return result
    }

    /// Renders the not-yet-sealed provider suffix with the same typography as
    /// an ordinary Markdown paragraph, without interpreting any Markdown.
    /// Keeping paragraph metrics identical prevents a one-frame height change
    /// when that suffix is later promoted into the rich document.
    nonisolated static func renderLiteralBody(_ text: String) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: attributes(
                font: AssistantMarkdownStyle.bodyUIFont,
                color: .label,
                paragraphStyle: bodyParagraphStyle()
            )
        )
    }

    nonisolated static func renderListBodyLine(_ line: [AssistantMarkdownInline]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        appendInline(
            line,
            to: result,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            baseColor: .label,
            strongFont: AssistantMarkdownStyle.listStrongUIFont,
            paragraphStyle: bodyParagraphStyle(
                lineBreakSpacing: AssistantMarkdownStyle.listLineBreakSpacing
            )
        )
        return result
    }

    nonisolated static func renderQuoteLine(_ line: [AssistantMarkdownInline]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        appendInline(
            line,
            to: result,
            baseFont: AssistantMarkdownStyle.quoteUIFont,
            baseColor: UIColor.label.withAlphaComponent(AssistantMarkdownStyle.quoteTextOpacity),
            strongFont: AssistantMarkdownStyle.quoteUIFont,
            paragraphStyle: quoteParagraphStyle()
        )
        return result
    }

    nonisolated static func renderTableTitleLine(
        _ line: [AssistantMarkdownInline],
        alignment: NSTextAlignment = .natural
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let style = paragraphStyle(lineSpacing: AssistantMarkdownStyle.bodyLineSpacing)
        style.alignment = alignment
        appendInline(
            emphasized(line),
            to: result,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            baseColor: .label,
            strongFont: AssistantMarkdownStyle.semiboldUIFont(matching: AssistantMarkdownStyle.bodyUIFont),
            paragraphStyle: style
        )
        return result
    }

    nonisolated static func renderTableFieldLine(
        _ line: [AssistantMarkdownInline],
        alignment: NSTextAlignment = .natural
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let style = paragraphStyle(lineSpacing: AssistantMarkdownStyle.bodyLineSpacing)
        style.alignment = alignment
        appendInline(
            line,
            to: result,
            baseFont: AssistantMarkdownStyle.bodyUIFont,
            baseColor: .label,
            strongFont: AssistantMarkdownStyle.listStrongUIFont,
            paragraphStyle: style
        )
        return result
    }

    nonisolated static func renderDisplayMath(
        _ latex: String,
        pointSize: CGFloat = displayMathBasePointSize
    ) -> NSAttributedString {
        let style = paragraphStyle(
            lineSpacing: 2,
            paragraphSpacingBefore: 0,
            paragraphSpacing: 0
        )
        style.alignment = .center
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: UIFont.systemFont(
                ofSize: pointSize,
                weight: .regular
            )
        )
        return AssistantMarkdownMathRenderer.renderAttributed(
            from: latex,
            baseFont: font,
            color: .label,
            paragraphStyle: style
        )
    }

    nonisolated private static func append(_ block: AssistantMarkdownBlock, to result: NSMutableAttributedString) {
        let start = result.length
        switch block {
        case .heading(let level, let text):
            appendInline(
                [.text(text)],
                to: result,
                baseFont: headingFont(for: level),
                baseColor: .label,
                strongFont: headingFont(for: level),
                paragraphStyle: paragraphStyle(
                    lineSpacing: AssistantMarkdownStyle.bodyLineSpacing,
                    paragraphSpacingBefore: headingTopPadding(for: level),
                    paragraphSpacing: AssistantMarkdownStyle.headingBottomSpacing
                )
            )
            keepHeadingLinesTogether(in: result, from: start)
        case .richHeading(let level, let content):
            appendInline(
                content,
                to: result,
                baseFont: headingFont(for: level),
                baseColor: .label,
                strongFont: headingFont(for: level),
                paragraphStyle: paragraphStyle(
                    lineSpacing: AssistantMarkdownStyle.bodyLineSpacing,
                    paragraphSpacingBefore: headingTopPadding(for: level),
                    paragraphSpacing: AssistantMarkdownStyle.headingBottomSpacing
                )
            )
            keepHeadingLinesTogether(in: result, from: start)
        case .paragraph(let segments):
            appendInline(
                segments,
                to: result,
                baseFont: AssistantMarkdownStyle.bodyUIFont,
                baseColor: .label,
                strongFont: AssistantMarkdownStyle.semiboldUIFont(matching: AssistantMarkdownStyle.bodyUIFont),
                paragraphStyle: bodyParagraphStyle()
            )
        case .recoveryText(let text):
            result.append(NSAttributedString(
                string: text,
                attributes: attributes(
                    font: AssistantMarkdownStyle.bodyUIFont,
                    color: .label,
                    paragraphStyle: bodyParagraphStyle()
                )
            ))
        case .displayMath(let latex):
            result.append(renderDisplayMath(latex))
        case .unorderedList(let items):
            for (index, item) in items.enumerated() {
                if index > 0 {
                    result.append(NSAttributedString(string: "\n"))
                }
                result.append(renderBodyLine(item.content))
            }
        case .orderedList(let items):
            for (index, item) in items.enumerated() {
                if index > 0 {
                    result.append(NSAttributedString(string: "\n"))
                }
                result.append(renderListBodyLine(item.content))
            }
        case .quote(let lines):
            for (index, line) in lines.enumerated() {
                if index > 0 {
                    result.append(NSAttributedString(string: "\n"))
                }
                result.append(renderQuoteLine(line.content))
            }
        case .divider, .code, .table:
            break
        }
    }

    nonisolated private static func emphasized(_ segments: [AssistantMarkdownInline]) -> [AssistantMarkdownInline] {
        segments.map { segment in
            switch segment {
            case .text(let text):
                return .strong(text)
            case .inlineCode:
                // A card title is bold throughout, code included.
                return .strongChildren([segment])
            case .strong, .emphasis, .strikethrough, .link,
                 .strongChildren, .emphasisChildren, .strikethroughChildren,
                 .linkChildren, .inlineMath, .displayMath:
                return segment
            }
        }
    }

    nonisolated private static func appendInline(
        _ segments: [AssistantMarkdownInline],
        to result: NSMutableAttributedString,
        baseFont: UIFont,
        baseColor: UIColor,
        strongFont: UIFont,
        paragraphStyle: NSParagraphStyle,
        mathBaseFont inheritedMathBaseFont: UIFont? = nil
    ) {
        // Markdown emphasis may contain a formula as only part of its
        // children (`**特征值分解：S = WΛW^T**`). Prose inherits the nested
        // font, but a SwiftMath attachment must keep the paragraph's original
        // point size and weight. Carry that root font separately through every
        // recursive formatting container.
        let mathBaseFont = inheritedMathBaseFont ?? baseFont
        for segment in segments {
            switch segment {
            case .text(let text):
                // Streaming providers can momentarily leave a complete `**strong**`
                // span inside a plain-text AST segment. Recover it at the display
                // boundary so markup controls never leak into the conversation.
                let recoveredSegments = text.contains("**")
                    ? AssistantMarkdownInlineParser.parse(text)
                    : [.text(text)]
                if recoveredSegments != [.text(text)] {
                    appendInline(
                        recoveredSegments,
                        to: result,
                        baseFont: baseFont,
                        baseColor: baseColor,
                        strongFont: strongFont,
                        paragraphStyle: paragraphStyle,
                        mathBaseFont: mathBaseFont
                    )
                    continue
                }
                result.append(NSAttributedString(
                    string: text,
                    attributes: attributes(font: baseFont, color: baseColor, paragraphStyle: paragraphStyle)
                ))
            case .strong(let text):
                let start = result.length
                result.append(NSAttributedString(
                    string: text,
                    attributes: attributes(
                        font: strongFont,
                        color: baseColor,
                        paragraphStyle: paragraphStyle
                    )
                ))
                markStrongSpan(in: result, from: start, strongFont: strongFont, baseFont: baseFont)
            case .emphasis(let text):
                result.append(NSAttributedString(
                    string: text,
                    attributes: attributes(
                        font: AssistantMarkdownStyle.italicUIFont(matching: baseFont),
                        color: baseColor,
                        paragraphStyle: paragraphStyle
                    )
                ))
            case .strikethrough(let text):
                var strikethroughAttributes = attributes(
                    font: baseFont,
                    color: baseColor,
                    paragraphStyle: paragraphStyle
                )
                strikethroughAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                strikethroughAttributes[.strikethroughColor] = baseColor.withAlphaComponent(0.52)
                result.append(NSAttributedString(string: text, attributes: strikethroughAttributes))
            case .inlineCode(let text):
                var codeAttributes = attributes(
                    font: AssistantMarkdownStyle.inlineCodeUIFont(matching: baseFont),
                    color: UIColor.label.withAlphaComponent(0.70),
                    paragraphStyle: paragraphStyle
                )
                codeAttributes[.assistantInlineCodeBaseFont] = baseFont
                result.append(NSAttributedString(string: text, attributes: codeAttributes))
            case .link(let text, let url):
                // The text's own colour and a faint underline, not the
                // accent blue (user, 2026-10-05).
                var linkAttributes = attributes(
                    font: AssistantMarkdownStyle.mediumUIFont(matching: baseFont),
                    color: baseColor,
                    paragraphStyle: paragraphStyle
                )
                linkAttributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                linkAttributes[.underlineColor] = baseColor.withAlphaComponent(
                    AssistantMarkdownStyle.linkUnderlineAlpha
                )
                linkAttributes[.link] = URL(string: url)
                result.append(NSAttributedString(string: text, attributes: linkAttributes))
            case .strongChildren(let children):
                let start = result.length
                appendInline(
                    children,
                    to: result,
                    baseFont: strongFont,
                    baseColor: baseColor,
                    strongFont: strongFont,
                    paragraphStyle: paragraphStyle,
                    mathBaseFont: mathBaseFont
                )
                markStrongSpan(in: result, from: start, strongFont: strongFont, baseFont: baseFont)
            case .emphasisChildren(let children):
                let italicBase = AssistantMarkdownStyle.italicUIFont(matching: baseFont)
                let italicStrong = AssistantMarkdownStyle.italicUIFont(matching: strongFont)
                appendInline(
                    children,
                    to: result,
                    baseFont: italicBase,
                    baseColor: baseColor,
                    strongFont: italicStrong,
                    paragraphStyle: paragraphStyle,
                    mathBaseFont: mathBaseFont
                )
            case .strikethroughChildren(let children):
                let start = result.length
                appendInline(
                    children,
                    to: result,
                    baseFont: baseFont,
                    baseColor: baseColor,
                    strongFont: strongFont,
                    paragraphStyle: paragraphStyle,
                    mathBaseFont: mathBaseFont
                )
                let range = NSRange(location: start, length: result.length - start)
                result.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: baseColor.withAlphaComponent(0.52)
                ], range: range)
            case .linkChildren(let children, let url):
                let start = result.length
                appendInline(
                    children,
                    to: result,
                    baseFont: baseFont,
                    baseColor: baseColor,
                    strongFont: strongFont,
                    paragraphStyle: paragraphStyle,
                    mathBaseFont: mathBaseFont
                )
                let range = NSRange(location: start, length: result.length - start)
                var linkAttributes: [NSAttributedString.Key: Any] = [
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: baseColor.withAlphaComponent(
                        AssistantMarkdownStyle.linkUnderlineAlpha
                    )
                ]
                if let destination = URL(string: url) {
                    linkAttributes[.link] = destination
                }
                result.addAttributes(linkAttributes, range: range)
            case .inlineMath(let latex):
                if let nativeMath = AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                    latex: latex,
                    baseFont: mathBaseFont,
                    color: baseColor,
                    paragraphStyle: paragraphStyle
                ) {
                    result.append(nativeMath)
                } else {
                    // SwiftMath rejects malformed source instead of drawing a
                    // partial formula. Keep the established readable fallback
                    // for that formula only; prose never changes render path.
                    AssistantMarkdownRenderDiagnostics.recordInvalidFormula()
                    result.append(AssistantMarkdownMathRenderer.renderAttributed(
                        from: latex,
                        baseFont: mathBaseFont,
                        color: baseColor,
                        paragraphStyle: paragraphStyle
                    ))
                }
            case .displayMath(let latex):
                // Display math inside a text run: a quote line holding
                // `\[ … \]`. It was always drawn as Unicode.
                // Typeset it in display style through the same attachment an
                // inline formula uses, which also shrinks a wide one to the
                // line; only a formula SwiftMath rejects stays Unicode.
                if let nativeMath = AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                    latex: latex,
                    isDisplay: true,
                    baseFont: mathBaseFont,
                    color: baseColor,
                    paragraphStyle: paragraphStyle
                ) {
                    result.append(nativeMath)
                } else {
                    AssistantMarkdownRenderDiagnostics.recordInvalidFormula()
                    result.append(AssistantMarkdownMathRenderer.renderAttributed(
                        from: latex,
                        baseFont: mathBaseFont,
                        color: baseColor,
                        paragraphStyle: paragraphStyle
                    ))
                }
            }
        }
    }

    /// Marks the strong span appended since `start` and, when the strong font
    /// differs from the surrounding text, pins the characters it does not
    /// cover to the fallback face CoreText picks for that font.
    ///
    /// TextKit 1 otherwise reuses the previous character's fallback for a
    /// bold run that directly follows CJK prose. With iOS Bold Text on, that
    /// is the body's PingFang Semibold, so the bold span drew at body weight;
    /// its own fallback is PingFang Heavy. Without Bold Text the pinned face
    /// is the one TextKit picks anyway. Pinning splits the span's font runs,
    /// which is why the span is also marked as a whole.
    nonisolated private static func markStrongSpan(
        in result: NSMutableAttributedString,
        from start: Int,
        strongFont: UIFont,
        baseFont: UIFont
    ) {
        let span = NSRange(location: start, length: result.length - start)
        guard span.length > 0 else { return }
        result.addAttribute(.assistantStrongSpan, value: true, range: span)
        // Headings and quotes use one font for both; nothing to tell apart.
        guard !strongFont.isEqual(baseFont) else { return }

        let source = result.string as NSString
        var uncovered: [NSRange] = []
        result.enumerateAttribute(.font, in: span) { value, runRange, _ in
            guard let font = value as? UIFont, font.isEqual(strongFont),
                  !covers(font, runRange, in: source) else {
                return
            }
            var pending: Int?
            var end = runRange.location
            source.enumerateSubstrings(
                in: runRange,
                options: [.byComposedCharacterSequences, .substringNotRequired]
            ) { _, characterRange, _, _ in
                if covers(font, characterRange, in: source) {
                    if let pendingStart = pending {
                        uncovered.append(NSRange(location: pendingStart, length: characterRange.location - pendingStart))
                        pending = nil
                    }
                } else if pending == nil {
                    pending = characterRange.location
                }
                end = NSMaxRange(characterRange)
            }
            if let pendingStart = pending {
                uncovered.append(NSRange(location: pendingStart, length: end - pendingStart))
            }
        }
        for range in uncovered {
            if let pinned = pinnedFallbackFont(for: strongFont, in: source, range: range) {
                result.addAttribute(.font, value: pinned, range: range)
            }
        }
    }

    nonisolated private static func covers(
        _ font: UIFont,
        _ range: NSRange,
        in source: NSString
    ) -> Bool {
        var characters = [UniChar](repeating: 0, count: range.length)
        source.getCharacters(&characters, range: range)
        var glyphs = [CGGlyph](repeating: 0, count: range.length)
        return CTFontGetGlyphsForCharacters(font as CTFont, characters, &glyphs, range.length)
    }

    /// The face CoreText falls back to for `range` under `font`, re-scaled
    /// through the same body metrics as the strong fonts so that a live
    /// content size change moves the pinned characters with their span.
    nonisolated private static func pinnedFallbackFont(
        for font: UIFont,
        in source: NSString,
        range: NSRange
    ) -> UIFont? {
        let face = CTFontCreateForString(
            font as CTFont,
            source as CFString,
            CFRange(location: range.location, length: range.length)
        ) as UIFont
        guard face.fontName != font.fontName else { return nil }
        let key = "\(face.fontName)|\(face.pointSize)" as NSString
        if let cached = pinnedFallbackCache.object(forKey: key) {
            return cached
        }
        let metrics = UIFontMetrics(forTextStyle: .body)
        let pinned = metrics.scaledFont(for: UIFont(
            descriptor: face.fontDescriptor,
            size: face.pointSize / metrics.scaledValue(for: 1)
        ))
        pinnedFallbackCache.setObject(pinned, forKey: key)
        return pinned
    }

    nonisolated private static func attributes(
        font: UIFont,
        color: UIColor,
        paragraphStyle: NSParagraphStyle,
        backgroundColor: UIColor? = nil
    ) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        if let backgroundColor {
            attributes[.backgroundColor] = backgroundColor
        }
        return attributes
    }

    nonisolated private static func paragraphStyle(
        lineSpacing: CGFloat,
        paragraphSpacingBefore: CGFloat = 0,
        paragraphSpacing: CGFloat = AssistantMarkdownStyle.blockSpacing
    ) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacingBefore = paragraphSpacingBefore
        style.paragraphSpacing = paragraphSpacing
        style.lineBreakMode = AssistantMarkdownStyle.stableLineBreakMode
        style.lineBreakStrategy = AssistantMarkdownStyle.stableLineBreakStrategy
        return style
    }

    /// Every block has a text view of its own, so the only paragraph ends in
    /// it are line breaks; the gap to the next block is the stack's.
    nonisolated private static func bodyParagraphStyle(
        lineBreakSpacing: CGFloat = AssistantMarkdownStyle.lineBreakSpacing
    ) -> NSMutableParagraphStyle {
        paragraphStyle(
            lineSpacing: AssistantMarkdownStyle.bodyLineSpacing,
            paragraphSpacing: lineBreakSpacing
        )
    }

    nonisolated private static func quoteParagraphStyle() -> NSMutableParagraphStyle {
        paragraphStyle(
            lineSpacing: AssistantMarkdownStyle.bodyLineSpacing,
            paragraphSpacing: AssistantMarkdownStyle.quoteLineSpacing
        )
    }

    /// The lines of one heading are as close as the lines of a paragraph.
    /// The first keeps its spacing before, which marks a heading.
    nonisolated private static func keepHeadingLinesTogether(
        in result: NSMutableAttributedString,
        from start: Int
    ) {
        let text = result.string as NSString
        var line = text.paragraphRange(for: NSRange(location: start, length: 0))
        while line.length > 0, NSMaxRange(line) < result.length {
            let next = text.paragraphRange(for: NSRange(location: NSMaxRange(line), length: 0))
            restyleLines(of: result, in: line) {
                $0.paragraphSpacing = AssistantMarkdownStyle.lineBreakSpacing
            }
            restyleLines(of: result, in: next) { $0.paragraphSpacingBefore = 0 }
            line = next
        }
    }

    nonisolated private static func restyleLines(
        of result: NSMutableAttributedString,
        in range: NSRange,
        _ change: (NSMutableParagraphStyle) -> Void
    ) {
        guard range.length > 0,
              let style = (result.attribute(
                  .paragraphStyle, at: range.location, effectiveRange: nil
              ) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        change(style)
        result.addAttribute(.paragraphStyle, value: style, range: range)
    }

    nonisolated private static func headingTopPadding(for _: Int) -> CGFloat {
        // A heading owns a standalone text view, where TextKit drops this edge
        // spacing; the block-stack resolver supplies the 24 pt. Above zero, it
        // marks the text as a heading for `role(for:)`.
        AssistantMarkdownStyle.headingTopSpacing
            - AssistantMarkdownStyle.blockSpacing
    }

    nonisolated private static func headingFont(for level: Int) -> UIFont {
        switch level {
        case 1:
            AssistantMarkdownStyle.headingUIFont(textStyle: .title3)
        default:
            // Providers disagree about whether a section title is H2, H3 or
            // H4. Give every non-H1 heading the same body-sized semibold face
            // so that provider syntax does not determine visual prominence.
            AssistantMarkdownStyle.headingUIFont(textStyle: .headline)
        }
    }
}
