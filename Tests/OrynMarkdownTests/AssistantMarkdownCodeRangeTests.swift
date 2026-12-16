import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// The streaming committer holds an unclosed formula, and nothing inside
/// code. What counts as code is the lexical scanner's answer, not a private
/// backtick count of the committer's own.
@MainActor
struct AssistantMarkdownCodeRangeTests {
    typealias Scanner = AssistantMarkdownLexicalScanner
    typealias Committer = AssistantStreamingMarkdownSourceCommitter

    private func codeTexts(_ content: String) -> [String] {
        Scanner.codeRanges(in: content).map { String(content[$0]) }
    }

    @Test
    func fencedLinesAndClosedSpansAreCodeAndALoneBacktickIsText() {
        let content = """
        用 `` 符号和 `a$b` 两处。
        ```sh
        echo $HOME
        ```
        ~~~
        $$
        ~~~
        后文 \\`x` 结束
        """
        // A double backtick with no double closer on its line is text, so
        // the single-backtick span after it still pairs. Two blocks on
        // adjacent lines are one stretch of code.
        #expect(codeTexts(content) == [
            "`a$b`", "```sh\necho $HOME\n```\n~~~\n$$\n~~~",
        ])
        // Runs of equal length pair left to right, as CommonMark reads them.
        #expect(codeTexts("用 ` 符号和 `a` 两处") == ["` 符号和 `"])
        #expect(codeTexts("正文\n```py\nprint($x)") == ["```py\nprint($x)"])
        #expect(codeTexts("```\n$x\n```\n") == ["```\n$x\n```"])
        #expect(codeTexts("``未闭合的双反引号 $x$") == [])
        #expect(codeTexts("没有代码 $x$") == [])
    }

    /// The byte scan trims only ASCII spaces itself; a line led by another
    /// space is trimmed as characters, as `FenceTracker` is fed elsewhere.
    /// A bridged string gives the same ranges as a native one.
    @Test
    func aFenceLedByAWideSpaceAndABridgedStringReadTheSame() {
        let content = "正文\n\u{3000}```\n$$\n```\n\u{00A0}`a` 后文"
        let expected = ["\u{3000}```\n$$\n```", "`a`"]
        #expect(codeTexts(content) == expected)

        let bridged = NSMutableString(string: content) as String
        #expect(Scanner.codeRanges(in: bridged).map { String(bridged[$0]) } == expected)
    }

    @Test
    func aLoneBacktickNoLongerReleasesTheFormulasAfterIt() {
        let inline = "用 ` 符号，然后公式 $\\frac{a}{b"
        let inlinePrefix = Committer.committedPrefix(of: inline, isFinal: false)
        #expect(inlinePrefix.hasPrefix("用 ` 符号"))
        #expect(!inlinePrefix.contains("$"))

        let display = "单个 ` 反引号。\n\n$$\n\\int_0^1 x"
        let displayPrefix = Committer.committedPrefix(of: display, isFinal: false)
        #expect(displayPrefix.hasPrefix("单个 ` 反引号。"))
        #expect(!displayPrefix.contains("$$"))
    }

    @Test
    func dollarsInsideCodeAreStillNotHeld() {
        for content in [
            "代码 `$HOME` 和 `$PATH` 结束",
            "```sh\necho $$\n```\n后文",
            "~~~\n$$\n~~~\n后文",
            "``a ` $x b`` 之后",
        ] {
            #expect(
                Committer.committedPrefix(of: content, isFinal: false) == content,
                "\(content)"
            )
        }
    }
}
