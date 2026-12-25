import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// A web address written out in an answer is drawn, linked and copied as it
/// was written; cmark's typography is for prose.
@MainActor
struct AssistantMarkdownAddressTests {
    nonisolated static let addresses = [
        "https://github.com/a/b/compare/v1.2...v2.0",
        "https://example.com/x--2024",
        "https://example.com/foo--bar---baz",
        "https://youtu.be/abc-xyz--",
        "https://www.youtube.com/watch?v=dQw4_w9--Xc",
        "https://www.youtube.com/watch?v=x_1",
        "https://example.com/~user/a~b",
        "https://graph.microsoft.com/v1.0/users?$filter=a&$select=b_c&$top=5",
        "https://graph.microsoft.com/v1.0/users?$top=5&x_1=2",
        "https://docs.python.org/3/reference/datamodel.html#object.__init__",
        "https://example.com/pkg/__init__.py",
        "https://example.com/_next_/static_files",
        "https://en.wikipedia.org/wiki/Ohm's_law",
        "https://en.wikipedia.org/wiki/Bayes'_theorem",
        "https://en.wikipedia.org/wiki/Swift_(programming_language)",
        "http://xn--fiqs8s.com/a--b?c=1...2&d=_e_#f",
    ]

    @Test(arguments: addresses)
    func anAddressIsLinkedAsItWasWritten(address: String) {
        for template in [
            "见 @ 的说明", "见@，然后继续", "见（@）里", "见(@)和后面", "@",
            "**@** 后面", "*@* 后面", "- 见 @\n- 第二项", "1. 见 @\n2. 第二项",
            "> 见 @", "## 见 @", "| 名称 | 地址 |\n| --- | --- |\n| 甲 | @ |",
            "[@](@) 后面", "<@> 后面", "访问 @<br>第二行",
        ] {
            let markdown = template.replacingOccurrences(of: "@", with: address)
            let blocks = AssistantMarkdownParseRouter.parseCommittedPresentation(markdown, using: .gfm).blocks
            #expect("\(blocks)".contains("url: \(address.debugDescription))"), "\(markdown) → \(blocks)")
            let copy = AssistantMarkdownPlainText.string(from: markdown)
            #expect(copy.contains(address), "\(markdown) → \(copy)")
        }
    }

    /// `v1...` must not be drawn as `v1…` until `v2` follows.
    @Test(arguments: addresses)
    func anAddressOnlyGrowsWhileItIsWritten(address: String) {
        for markdown in [
            "见 \(address) 的说明", "- 见 \(address)，然后", "**\(address)** 后面",
            "| 名称 | 地址 |\n| --- | --- |\n| $x$ | \(address) |\n",
        ] {
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            var shown = ""
            for end in markdown.indices.dropFirst() {
                session.update(content: String(markdown[..<end]), isFinal: false)
                let next = Self.visibleText(session)
                #expect(next.hasPrefix(shown), "\(shown) → \(next)")
                shown = next
            }
            session.update(content: markdown, isFinal: true)
            #expect(Self.visibleText(session).contains(address))
        }
    }

    @Test func anAddressWithoutASchemeIsShownAsItWasWritten() {
        for address in ["github.com/a/b/compare/v1...v2", "www.example.com/x--2024", "ssh://git@example.com/x--2"] {
            #expect(Self.text("见 \(address) 的改动") == "见 \(address) 的改动")
        }
    }

    @Test func proseKeepsItsTypography() {
        Self.expect("等等...然后 a -- b，it's 'fine'", "等等…然后 a – b，it’s ‘fine’")
        Self.expect("https://example.com's page", "https://example.com’s page", link: "https://example.com")
        Self.expect("https://example.com... 等", "https://example.com… 等", link: "https://example.com")
        Self.expect("'https://example.com/a' 是地址", "‘https://example.com/a’ 是地址", link: "https://example.com/a")
        Self.expect("'见 https://example.com/a' 是地址", "‘见 https://example.com/a’ 是地址", link: "https://example.com/a")
        Self.expect("and/or...然后 a--b", "and/or…然后 a–b")
        // A typed stand-in is not an address's: the source is left alone.
        Self.expect("\u{F005F} https://example.com/a", "\u{F005F} https://example.com/a")
    }

    /// Emphasis around an address still closes, and what follows it is read
    /// as Markdown again.
    @Test func markupAroundAnAddress() {
        for (markdown, expected) in [
            ("_https://example.com/a_b_ 后面", "https://example.com/a_b 后面"),
            ("*_https://example.com/a_* 后面", "https://example.com/a 后面"),
            ("__见 https://example.com/a--b__ 后面", "见 https://example.com/a--b 后面"),
            ("**https://example.com/a--b**后面", "https://example.com/a--b后面"),
            ("~~https://example.com/a--b~~ 后面", "https://example.com/a--b 后面"),
            ("[甲](https://example.com/a)__乙__", "甲乙"),
            (#"https://example.com/a\_b\_c--d"#, "https://example.com/a_b_c--d"),
        ] {
            #expect(Self.text(markdown) == expected)
        }
        #expect(
            AssistantMarkdownPlainText.string(from: "|a|b|\n|---|---|\n|https://example.com/x--y|__乙__|")
                == "a\tb\nhttps://example.com/x--y\t乙"
        )
    }

    /// A formula in the Chinese text that runs on after an address is still
    /// one, and nothing in the address is.
    @Test func formulasBesideAnAddress() {
        for formula in [#"\(x, y_1 = 2\)"#, "$x, y_1 = 2$", "$x_1$"] {
            let markdown = "见 https://example.com/b中\(formula)后面"
            #expect(
                AssistantMarkdownTransportNormalizer.repairHighConfidenceUndelimitedInlineMath(markdown)
                    == markdown
            )
        }
        #expect(
            "\(AssistantGFMMarkdownAdapter.parse(AssistantMarkdownTransportNormalizer.normalizeForMarkdownParsing("见 https://example.com/b中\\(x\\)后面")))"
                .contains(#"url: "https://example.com/b中"), OrynMarkdown.AssistantMarkdownInline.inlineMath("x")"#)
        )
        #expect(
            AssistantMarkdownPlainText.string(from: #"[甲](https://example.com/A_\(b_c\)) 和 https://example.com/A_\(b_c\)"#)
                == "甲 (https://example.com/A_(b_c)) 和 https://example.com/A_(b_c)"
        )
        for (markdown, formula) in [
            (#"为 \(k = P.out/P.in\) 后"#, "k = P.out/P.in"),
            ("为 $P.out/P_{in}$ 后", "P.out/P_{in}"),
            (#"为 \(\href{https://example.com/b_c}{x}\) 后"#, #"\href{https://example.com/b_c}{x}"#),
        ] {
            #expect(
                AssistantGFMMarkdownAdapter.parse(AssistantMarkdownTransportNormalizer.normalizeForMarkdownParsing(markdown))
                    == [.paragraph([.text("为 "), .inlineMath(formula), .text(" 后")])]
            )
        }
        let address = "https://www.youtube.com/watch?v=x_1"
        #expect(
            AssistantMarkdownTransportNormalizer.repairHighConfidenceUndelimitedInlineMath(
                "见 \(address) ，其中 x_1 = 2。"
            ) == #"见 \#(address) ，其中 \(x_1 = 2\)。"#
        )
    }

    /// `️⃣` combines with whatever stands before it.
    @Test func aCombiningMarkAfterAnAddress() {
        for markdown in ["https://example.com/a2️⃣https://example.com/b", "见 https://example.com/1️⃣"] {
            #expect(AssistantMarkdownTransportNormalizer.normalizeForMarkdownParsing(markdown) == markdown)
        }
    }

    @Test func codeKeepsItsAddresses() {
        for code in ["https://example.com/v1...v2 a--b", "https://example.com/__init__ 'x'"] {
            #expect(AssistantGFMMarkdownAdapter.parse("```text\n\(code)\n```") == [
                .code(language: "text", content: code),
            ])
            #expect(AssistantGFMMarkdownAdapter.parse("    \(code)\n") == [.code(language: nil, content: code)])
            #expect(AssistantGFMMarkdownAdapter.parse("`\(code)`") == [.paragraph([.inlineCode(code)])])
        }
    }

    @Test func whereALinkEndsInChineseText() {
        for (markdown, link) in [
            ("见(https://example.com/a)和后面", "https://example.com/a"),
            ("(see https://example.com/a_(b).)", "https://example.com/a_(b)"),
            ("https://example.com/a...后面", "https://example.com/a"),
            ("https://example.com/a'后面", "https://example.com/a"),
            ("https://en.wikipedia.org/wiki/McDonald's.", "https://en.wikipedia.org/wiki/McDonald's"),
            ("https://zh.wikipedia.org/wiki/甲~乙 和 https://example.com/丙~丁", "https://zh.wikipedia.org/wiki/甲~乙"),
        ] {
            Self.expect(markdown, markdown, link: link)
        }
    }

    // MARK: -

    private static func expect(_ markdown: String, _ expected: String, link: String? = nil) {
        #expect(text(markdown) == expected)
        guard let link else { return }
        let blocks = AssistantMarkdownParseRouter.parseCommittedPresentation(markdown, using: .gfm).blocks
        #expect("\(blocks)".contains("url: \(link.debugDescription))"), "\(blocks)")
    }

    private static func text(_ markdown: String) -> String {
        AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownParseRouter.parseCommittedPresentation(markdown, using: .gfm).blocks
        ).string.trimmingCharacters(in: .newlines)
    }

    private static func visibleText(_ session: AssistantStreamingMarkdownRenderSession) -> String {
        session.renderBlocks.map { block in
            if let table = block.stableTable {
                let cells = table.rows.flatMap { [$0.title] + $0.fields.map(\.value) }
                return cells.map(\.attributedText.string).joined(separator: "\n")
            }
            return block.stableText?.attributedText.string
                ?? block.stableUnorderedList?.items.map(\.content.string).joined(separator: "\n")
                ?? ""
        }.joined(separator: "\n") + session.displayablePendingLiteralTail
    }
}
