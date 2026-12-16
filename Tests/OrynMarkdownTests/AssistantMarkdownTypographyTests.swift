import CoreText
import Foundation
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// The typography choices from a survey of other renderers
/// that are pinned to a measured reason rather than taste.
struct AssistantMarkdownTypographyTests {
    /// The font Core Text actually draws `text` with, after cascading.
    private func drawingFont(_ font: UIFont, for text: String) -> CTFont {
        CTFontCreateForString(
            font as CTFont,
            text as CFString,
            CFRange(location: 0, length: (text as NSString).length)
        )
    }

    private func weight(_ font: CTFont) -> CGFloat {
        let traits = CTFontCopyTraits(font) as NSDictionary
        return (traits[kCTFontWeightTrait] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    private func name(_ font: CTFont) -> String {
        CTFontCopyPostScriptName(font) as String
    }

    /// Italic alone was invisible in Chinese: the CJK fallback has no italic
    /// face, so `*高性能*` drew with exactly the body text's font. Emphasis
    /// must now draw Chinese with a different, heavier face.
    @Test
    func emphasisIsVisibleInChinese() {
        let body = AssistantMarkdownStyle.bodyUIFont
        let emphasis = AssistantMarkdownStyle.italicUIFont(matching: body)
        let bodyChinese = drawingFont(body, for: "高性能")
        let emphasisChinese = drawingFont(emphasis, for: "高性能")

        #expect(name(emphasisChinese) != name(bodyChinese))
        #expect(weight(emphasisChinese) >= UIFont.Weight.medium.rawValue - 0.01)
        // Latin keeps its italic.
        #expect(
            CTFontGetSymbolicTraits(drawingFont(emphasis, for: "Speed"))
                .contains(.traitItalic)
        )
    }

    /// Rebuilding the medium face through the text style must not scale the
    /// size a second time.
    @Test
    func emphasisKeepsTheBodySize() {
        let body = AssistantMarkdownStyle.bodyUIFont
        #expect(
            abs(AssistantMarkdownStyle.italicUIFont(matching: body).pointSize - body.pointSize)
                < 0.01
        )
    }

    /// End to end through the renderer, on the fixture's own wording.
    @Test
    func renderedChineseEmphasisDiffersFromTheSurroundingText() throws {
        let line = AssistantMarkdownAttributedTextRenderer.renderBodyLine([
            .text("这是"),
            .emphasis("高性能"),
            .text("的实现")
        ])
        let string = line.string as NSString
        let plain = try #require(
            line.attribute(.font, at: string.range(of: "这是").location, effectiveRange: nil) as? UIFont
        )
        let emphasised = try #require(
            line.attribute(.font, at: string.range(of: "高性能").location, effectiveRange: nil) as? UIFont
        )
        #expect(
            name(drawingFont(emphasised, for: "高性能"))
                != name(drawingFont(plain, for: "这是"))
        )
    }

    /// Emphasis inside strong text stays at least as heavy as the strong text.
    @Test
    func strongEmphasisKeepsItsWeight() {
        let strong = UIFont.systemFont(ofSize: 17, weight: .semibold)
        let emphasis = AssistantMarkdownStyle.italicUIFont(matching: strong)
        #expect(
            weight(drawingFont(emphasis, for: "Speed"))
                >= UIFont.Weight.semibold.rawValue - 0.01
        )
        #expect(emphasis.fontDescriptor.symbolicTraits.contains(.traitItalic))
    }

    /// Quotes are upright: an italic quote leaned only its Latin words.
    @Test
    func quotesAreUpright() {
        #expect(
            !AssistantMarkdownStyle.quoteUIFont.fontDescriptor.symbolicTraits
                .contains(.traitItalic)
        )
    }

    /// Providers use H2 through H4 for the same semantic job. Their choice of
    /// marker depth must not make the title smaller than body copy.
    @Test
    func nonPrimaryHeadingsShareOneBodySizedSemiboldFace() throws {
        let bodySize = AssistantMarkdownStyle.bodyUIFont.pointSize
        for level in 2...6 {
            let rendered = AssistantMarkdownAttributedTextRenderer.render([
                .heading(level: level, text: "标题")
            ])
            let font = try #require(
                rendered.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            )
            #expect(abs(font.pointSize - bodySize) < 0.01)
            #expect(weight(drawingFont(font, for: "标题")) >= UIFont.Weight.semibold.rawValue - 0.01)
        }
    }

    /// These are visual distances between block bounds. The divider adds its
    /// own 6 pt padding, making its visible line 24 pt from adjacent content.
    @Test
    func interBlockSpacingMatchesTheMeasuredReadingRhythm() {
        #expect(
            AssistantMarkdownBlockSpacingResolver.spacing(
                after: .content,
                before: .content
            ) == 15
        )
        #expect(
            AssistantMarkdownBlockSpacingResolver.spacing(
                after: .content,
                before: .heading
            ) == 24
        )
        #expect(
            AssistantMarkdownBlockSpacingResolver.spacing(
                after: .heading,
                before: .content
            ) == 8
        )
        // `## A` directly followed by `### B`: one title group.
        #expect(
            AssistantMarkdownBlockSpacingResolver.spacing(
                after: .heading,
                before: .heading
            ) == 12
        )
        #expect(
            AssistantMarkdownBlockSpacingResolver.spacing(
                after: .content,
                before: .divider
            ) + AssistantMarkdownStyle.dividerVerticalPadding == 24
        )
    }

    /// TextKit omits paragraph spacing at the outer edge of a standalone text
    /// view, but the paragraph style still lets the block stack identify a
    /// heading without a second Markdown parse.
    @Test
    func renderedHeadingCarriesSpacingRoleMetadata() {
        let heading = AssistantMarkdownAttributedTextRenderer.render([
            .heading(level: 3, text: "标题")
        ])
        let paragraph = AssistantMarkdownAttributedTextRenderer.render([
            .paragraph([.text("正文")])
        ])

        #expect(AssistantMarkdownBlockSpacingResolver.role(for: heading) == .heading)
        #expect(AssistantMarkdownBlockSpacingResolver.role(for: paragraph) == .content)
    }

    /// The production ledger creates one stable object per block. Its cached
    /// role must follow that real split, including the divider fast path.
    @Test @MainActor
    func stableRenderBlocksCarryTheirSpacingRoles() {
        let items = AssistantStreamingMarkdownRenderLedger().renderItems(
            for: "正文\n\n### 标题\n\n---\n\n下一段",
            isFinal: true
        )
        let roles = items.map {
            AssistantStreamingMarkdownRenderBlock($0).spacingRole
        }

        #expect(roles == [.content, .heading, .divider, .content])
    }

    /// A role is cached when its block is created, so a streamed block whose
    /// shape turns into a heading in place must be rebuilt: a Setext title is
    /// a paragraph until its `===` underline arrives. Streamed one character
    /// at a time, every block must end with the role the same answer gets
    /// when it is opened again.
    @Test @MainActor
    func streamedBlocksEndWithTheRolesOfTheReopenedAnswer() async {
        let documents = [
            "标题行\n===\n\n正文",
            "前言。\n\n## 小节\n\n### 子节\n\n正文。\n\n---\n\n结尾。"
        ]
        for document in documents {
            let reopened = AssistantStreamingMarkdownRenderSession(
                content: document,
                isFinal: true
            )
            let characters = Array(document)
            let streamed = AssistantStreamingMarkdownRenderSession(
                content: String(characters.prefix(1)),
                isFinal: false
            )
            for end in 2...characters.count {
                let prefix = String(characters.prefix(end))
                _ = await withCheckedContinuation { continuation in
                    streamed.scheduleUpdate(
                        content: prefix,
                        isFinal: false,
                        completion: { continuation.resume(returning: $0) }
                    )
                }
            }
            streamed.update(content: document, isFinal: true)

            #expect(
                streamed.renderBlocks.map(\.spacingRole)
                    == reopened.renderBlocks.map(\.spacingRole),
                "\(document)"
            )
        }
        #expect(
            AssistantStreamingMarkdownRenderSession(
                content: "标题行\n===\n\n正文",
                isFinal: true
            ).renderBlocks.map(\.spacingRole) == [.heading, .content]
        )
    }
}
