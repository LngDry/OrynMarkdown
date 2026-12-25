import Foundation
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// A single line break inside a paragraph is drawn as a line break. It was a
/// space, which ran the text under a bold title into the title.
@MainActor
struct AssistantMarkdownSoftBreakTests {
    private static func text(_ session: AssistantStreamingMarkdownRenderSession) -> String {
        session.renderBlocks.map { block in
            if let list = block.stableUnorderedList {
                return list.items.map(\.content.string).joined(separator: "|")
            }
            if let list = block.stableOrderedList {
                return list.items.map(\.content.attributedText.string).joined(separator: "|")
            }
            if let quote = block.stableQuote {
                return quote.lines.map(\.content.attributedText.string).joined(separator: "|")
            }
            return block.stableText?.attributedText.string ?? "?"
        }.joined(separator: "¶")
    }

    /// Reopened and streamed one scalar at a time the text is `expected`,
    /// and nothing shown while streaming is taken back.
    private static func expectText(
        _ markdown: String,
        _ expected: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        #expect(text(reopened) == expected, sourceLocation: sourceLocation)

        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var prefix = String.UnicodeScalarView()
        var shown = ""
        for scalar in markdown.unicodeScalars {
            prefix.append(scalar)
            session.update(content: String(prefix), isFinal: false)
            let now = text(session)
            #expect(session.didAcceptLastLedgerRevision, "\(now)", sourceLocation: sourceLocation)
            #expect(now.hasPrefix(shown), "\(shown) -> \(now)", sourceLocation: sourceLocation)
            shown = now
        }
        session.update(content: markdown, isFinal: true)
        #expect(text(session) == expected, sourceLocation: sourceLocation)
    }

    @Test(arguments: [
        "第一行写到这里\n第二行接着写",
        "first line\nsecond line",
        "三行\n三行\n三行",
        "这里用\nSwift 写",
    ])
    func aLineBreakIsDrawn(markdown: String) {
        Self.expectText(markdown, markdown)
    }

    @Test func theBreakBesideInlineMarkup() {
        Self.expectText("**构建拉格朗日函数**\n引入辅助变量", "构建拉格朗日函数\n引入辅助变量")
        Self.expectText("前面\n**加粗**后面", "前面\n加粗后面")
        Self.expectText("前面**加粗**\n**也加粗**", "前面加粗\n也加粗")
        Self.expectText("**加粗写到\n第二行**后面", "加粗写到\n第二行后面")
        Self.expectText("见[说明](https://example.com)\n然后继续", "见说明\n然后继续")
        Self.expectText("调用`打开()`\n即可", "调用打开()\n即可")
    }

    /// A line break ends a bare link and a `$` that is a price, as the space
    /// that stood there did, also in the parser an item's unindented second
    /// line goes to.
    @Test func whatEndsAtALineBreak() {
        for markdown in [
            "官网：https://example.com/docs\n说明文字",
            "https://example.com/foo_bar?a=1&b=2\n第二行",
            "Price: $10/month\n$100/year",
            "月付$10/月\n年付$100/年",
        ] {
            Self.expectText(markdown, markdown)
            Self.expectText("- " + markdown, markdown)
            Self.expectText("1. " + markdown, markdown)
            Self.expectText("- " + markdown.replacingOccurrences(of: "\n", with: "\n  "), markdown)
            Self.expectText("> " + markdown.replacingOccurrences(of: "\n", with: "\n> "), markdown)
        }
    }

    @Test(arguments: [AssistantMarkdownParseEngine.gfm, .legacy])
    func aBareLinkGoesToItsOwnLineOnly(engine: AssistantMarkdownParseEngine) {
        for markdown in [
            "见 https://example.com/docs\n说明文字",
            "- 见 https://example.com/docs\n说明文字",
            "> 见 https://example.com/docs\n> 说明文字",
            "见 https://example.com/docs<br>说明文字",
        ] {
            let blocks = AssistantMarkdownParseRouter
                .parseCommittedPresentation(markdown, using: engine).blocks
            #expect("\(blocks)".contains(#"url: "https://example.com/docs")"#), "\(engine) \(blocks)")
        }
    }

    @Test func listsAndQuotesBreakTheSameWay() {
        Self.expectText("- **优点：**\n  迭代快\n- 第二项", "优点：\n迭代快|第二项")
        Self.expectText("1. 第一项写到这里\n   接着写\n   再写\n2. 第二项", "第一项写到这里\n接着写\n再写|第二项")
        Self.expectText("> 引用写到这里\n> 接着写", "引用写到这里\n接着写")
    }

    /// Two spaces or a backslash before the break ask for the same line break.
    @Test func aHardBreakIsOneLineBreak() {
        Self.expectText("第一行  \n第二行", "第一行\n第二行")
        Self.expectText("> 第一行  \n> 第二行", "第一行\n第二行")
    }

    /// The lines of one block stay closer to each other than to the next
    /// block; a list item's, than to the next item.
    @Test func brokenLinesStayTogether() throws {
        func gap(_ text: NSAttributedString) throws -> CGFloat {
            let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
            return try #require(style as? NSParagraphStyle).paragraphSpacing
        }
        let line = [AssistantMarkdownInline.text("标题\n正文")]
        let body = try gap(AssistantMarkdownAttributedTextRenderer.render([.paragraph(line)]))
        #expect(body == AssistantMarkdownStyle.lineBreakSpacing)
        #expect(body < AssistantMarkdownStyle.blockSpacing / 2)
        #expect(try gap(AssistantMarkdownAttributedTextRenderer.renderLiteralBody("标题\n正文")) == body)
        #expect(try gap(AssistantMarkdownAttributedTextRenderer.renderListBodyLine(line))
            < AssistantMarkdownStyle.listItemSpacing)

        let heading = AssistantMarkdownAttributedTextRenderer
            .render([.richHeading(level: 2, content: line)])
        #expect(try gap(heading) == body)
        #expect(AssistantMarkdownBlockSpacingResolver.role(for: heading) == .heading)
        let last = try #require(heading.attribute(
            .paragraphStyle, at: heading.length - 1, effectiveRange: nil
        ) as? NSParagraphStyle)
        #expect(last.paragraphSpacingBefore == 0)
        #expect(last.paragraphSpacing == AssistantMarkdownStyle.headingBottomSpacing)
    }

    /// The parser some repaired answers go to draws the same lines.
    @Test func bothParsersBreakLinesAlike() {
        for (markdown, expected) in [
            ("第一行\n第二行", "第一行\n第二行"),
            ("前面**加粗**\n后面", "前面加粗\n后面"),
            ("one\ntwo\nthree", "one\ntwo\nthree"),
            ("- 第一项\n  接着写\n  再写", "第一项\n接着写\n再写"),
            ("1. 第一项\n   接着写", "第一项\n接着写"),
            ("> 引用\n> 接着写", "引用\n接着写"),
            ("见 https://example.com/a\n接着写", "见 https://example.com/a\n接着写"),
            ("Price: $10/month\n$100/year", "Price: $10/month\n$100/year"),
            ("前面 ``code\nspan`` 后面", "前面 code span 后面"),
        ] {
            for engine in [AssistantMarkdownParseEngine.gfm, .legacy] {
                let blocks = AssistantMarkdownParseRouter
                    .parseCommittedPresentation(markdown, using: engine).blocks
                let text = blocks.map { block -> String in
                    switch block {
                    case .paragraph(let content): AssistantMarkdownInlineParser.renderText(content)
                    case .unorderedList(let items):
                        items.map { AssistantMarkdownInlineParser.renderText($0.content) }.joined()
                    case .orderedList(let items):
                        items.map { AssistantMarkdownInlineParser.renderText($0.content) }.joined()
                    case .quote(let lines):
                        lines.map { AssistantMarkdownInlineParser.renderText($0.content) }.joined(separator: "|")
                    default: "?"
                    }
                }.joined(separator: "¶")
                #expect(text == expected, "\(engine) \(markdown)")
            }
        }
    }
}
