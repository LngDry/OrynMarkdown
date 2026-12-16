import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// Fenced code blocks follow CommonMark's fence rules everywhere the source
/// is cut into lines.
@MainActor
struct AssistantMarkdownFenceRuleTests {
    typealias Scanner = AssistantMarkdownLexicalScanner

    @Test
    func aBlockClosesOnlyOnItsOwnCharacterAtLeastAsLong() {
        var fence = Scanner.FenceTracker()
        let lines = ["````markdown", "```bash", "```", "~~~~", "`````"]
        let fenceLines = lines.map { fence.isFence($0) }
        #expect(fenceLines == [true, false, false, false, true])
        #expect(!fence.isInsideCodeFence)
    }

    @Test
    func anInfoStringLineInsideABlockIsCodeButAGluedLineCloses() {
        let fence = Scanner.Fence(character: "`", length: 3)
        #expect(!Scanner.closes("```python 这一行不是结束围栏", fence))
        #expect(!Scanner.closes("```c++", fence))
        #expect(Scanner.closes("```", fence))
        #expect(Scanner.closes("```   ", fence))
        // A closer glued to the next line; the GFM source repair splits it.
        #expect(Scanner.closes("```#### 资源管理", fence))
    }

    @Test
    func aBacktickRunWithABacktickAfterItOnTheLineOpensNothing() {
        #expect(Scanner.openingFence("```print()``` 是一个函数。") == nil)
        #expect(Scanner.openingFence("~~~ `x`")?.length == 3)
        #expect(Scanner.openingFence("````markdown")?.length == 4)
        #expect(Scanner.openingFence("``") == nil)
    }

    @Test
    func aFourBacktickFenceKeepsTheFencesItQuotes() throws {
        let answer = try fixture("fence-longer-fence-quotes-shorter-ones")
        let blocks = settledBlocks(answer)
        #expect(blocks.count == 3)
        let code = try #require(blocks[1].stableCode)
        #expect(code.code.contains("```bash\nnpm install\n```"))
        #expect(code.code.hasSuffix("说明文字。"))
        #expect(blocks[2].stableText?.attributedText.string == "后文。")
    }

    @Test
    func anInfoStringLineDoesNotCloseTheBlock() throws {
        let answer = try fixture("fence-info-string-line-stays-code")
        let blocks = settledBlocks(answer)
        #expect(blocks.count == 3)
        let code = try #require(blocks[1].stableCode)
        #expect(code.code.contains("```python 这一行不是结束围栏\n正文第三行"))
        #expect(blocks[2].stableText?.attributedText.string == "后文。")
    }

    @Test
    func aCodeSpanAtALineStartKeepsEveryBlockOnItsModel() throws {
        let answer = try fixture("fence-code-span-at-line-start")
        let blocks = settledBlocks(answer)
        #expect(blocks.count == 2)
        #expect(blocks.allSatisfy { $0.stableText != nil })
        #expect(blocks[1].stableText?.attributedText.string == "下一段。")
    }

    /// The glued-fence repair before the GFM parse keeps to the same rules:
    /// a fence run in the middle of a line is a fence only where nothing
    /// else could be meant.
    @Test
    func gluedFenceRepairLeavesMidLineRunsThatAreNotFencesAlone() {
        let normalize = AssistantMarkdownControlNormalizer.normalizeForGFM
        let codeWithFenceString = "```python\nprint(\"```\")\nx = 1\n```"
        #expect(normalize(codeWithFenceString) == codeWithFenceString)
        let prose = "输入 ```python 开始一个代码块。\n\n用 ~~~ 分隔。"
        #expect(normalize(prose) == prose)
        #expect(normalize("示例```python\nprint(1)\n```")
            == "示例\n```python\nprint(1)\n```")
        #expect(normalize("```cpp\nint a;}```\n后文")
            == "```cpp\nint a;}\n```\n后文")
    }

    @Test
    func aFenceInsideAQuoteIsCodeAndLeavesNoQuoteMarkersBehind() throws {
        let answer = try fixture("fence-inside-a-quote")
        #expect(AssistantMarkdownControlNormalizer.normalizeForGFM("> ```python\n> print(1)\n> ```")
            == "> ```python\n> print(1)\n> ```")
        let blocks = settledBlocks(answer)
        let codes = blocks.compactMap(\.stableCode).map(\.code)
        #expect(codes == ["print(1)", "code here"])
        let quoteText = blocks.compactMap(\.stableQuote)
            .flatMap(\.lines).map(\.content.attributedText.string)
        #expect(quoteText == ["说明：", "1. 第一项", "第一项的第二段", "2. 第二项"])
        #expect(blocks.compactMap(\.stableText).map(\.attributedText.string) == ["后文。"])
    }

    @Test
    func aListItemsFenceAfterABlankLineLosesTheItemsIndentation() throws {
        let answer = try fixture("fence-in-a-list-item-after-a-blank-line")
        let blocks = settledBlocks(answer)
        let codes = blocks.compactMap(\.stableCode)
        #expect(codes.map(\.code) == ["npm install\n  --save-dev"])
        // Without a blank line the fence stays under its item, untouched.
        let attached = "1. 第一步\n   ```bash\n   npm install\n   ```"
        #expect(AssistantMarkdownTransportNormalizer.dedentingFencedCodeAfterBlankLines(attached) == attached)
    }

    @Test
    func fourBacktickFencesKeepTheirWholeLanguage() {
        #expect(AssistantMarkdownCodeFenceScanner.language(from: "````python") == "python")
    }

    // MARK: - Helpers

    private func fixture(_ name: String) throws -> String {
        try #require(
            MarkdownCorpusFixture.answers.first { $0.name == name }
        ).markdown
    }

    /// Streams the answer three characters at a time and checks that it
    /// settles exactly as it reopens.
    private func settledBlocks(
        _ markdown: String
    ) -> [AssistantStreamingMarkdownRenderBlock] {
        let reopened = AssistantStreamingMarkdownRenderSession(
            content: markdown,
            isFinal: true
        )
        let characters = Array(markdown)
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        var count = 0
        while count < characters.count {
            count = min(characters.count, count + 3)
            session.update(
                content: String(characters[0..<count]),
                isFinal: false
            )
            #expect(session.didAcceptLastLedgerRevision)
        }
        session.update(content: markdown, isFinal: true)
        #expect(!session.didRebuildLastFinalRevision)
        #expect(
            session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
                == reopened.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
        )
        return reopened.renderBlocks
    }
}
