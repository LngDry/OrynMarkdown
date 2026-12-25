import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// A streamed revision normalizes only the text after a kept prefix.
/// The contract is that this never changes a
/// single byte of what the whole-text normalization would have produced, on
/// the inputs the streaming path really passes: the session projection's
/// transport (with a closed copy of an unfinished formula) and the ledger's
/// normalized presentation.
@MainActor
struct AssistantMarkdownStreamingNormalizationCacheTests {
    /// Streams `markdown` through a real session in `step`-character
    /// revisions with every incremental result checked against the whole.
    static func streamVerified(_ markdown: String, step: Int = 3, from start: Int = 0) {
        let characters = Array(markdown)
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var count = start
        if start > 0 {
            session.update(content: String(characters[0..<start]), isFinal: false)
        }
        while count < characters.count {
            count = min(characters.count, count + step)
            session.update(content: String(characters[0..<count]), isFinal: false)
        }
        session.update(content: markdown, isFinal: true)
    }

    static var longDocument: String {
        MarkdownCorpusFixture.answers.map(\.markdown).joined(separator: "\n\n")
    }

    /// The fixtures are shapes that broke, several deliberately left open,
    /// so no prefix of them joined together may be kept. This one is shaped
    /// like a real long answer.
    static var wellFormedLongDocument: String {
        (1...24).map { section in
            """
            ## 第 \(section) 节

            这是第 \(section) 节的正文，包含行内公式 $x_\(section)^2 + y = 1$ 与 **加粗**。

            $$
            \\sum_{i=1}^{n} x_i = \(section)
            $$

            1. 第一步：说明 \\(a \\le b\\)。
            2. 第二步：比值 $\\frac{a}{b}$。

            ```swift
            let value = \(section)
            ```

            | 项 | 值 |
            | --- | --- |
            | a | \(section) |
            """
        }.joined(separator: "\n\n")
    }

    @Test
    func streamedRevisionsNormalizeExactlyAsTheWholeTextOnTheFixtures() async {
        AssistantMarkdownStreamingNormalizationCache.verifiesEveryRevision = true
        let before = AssistantMarkdownStreamingNormalizationCache.counters
        for answer in MarkdownCorpusFixture.answers {
            Self.streamVerified(answer.markdown)
            // Long on the main actor: let other tests' main-actor work run
            // between fixtures (see streamedConstructsOnlyAppend).
            await Task.yield()
        }
        Self.streamVerified(Self.longDocument, step: 17)
        await Task.yield()
        let afterFixtures = AssistantMarkdownStreamingNormalizationCache.counters
        #expect(afterFixtures.mismatches == before.mismatches)

        Self.streamVerified(Self.wellFormedLongDocument, step: 11)
        let after = AssistantMarkdownStreamingNormalizationCache.counters
        #expect(after.mismatches == before.mismatches)
        // Past the threshold several times over, so the cache must actually
        // have been used, not merely been harmless.
        #expect(after.advances > afterFixtures.advances)
        #expect(after.reuses > afterFixtures.reuses)
    }

    /// A normalization pass may read the line after a blank line: a bare
    /// `1.` is dropped once a bullet follows it. A prefix is only kept once
    /// that whole line has arrived, so the line growing from `-` to a bullet
    /// cannot leave a stale `1.` in a kept prefix.
    @Test
    func aPrefixIsNotKeptBeforeTheLineAfterItsBlankLineIsComplete() {
        AssistantMarkdownStreamingNormalizationCache.verifiesEveryRevision = true
        let before = AssistantMarkdownStreamingNormalizationCache.counters
        let filler = String(repeating: "这是一段足够长的正文，用来越过缓存的推进阈值。\n\n", count: 120)
        let markdown = filler + "1.\n\n- 第一项\n- 第二项\n\n后文。\n"
        for step in [1, 2, 3, 5] {
            Self.streamVerified(markdown, step: step, from: filler.count)
        }
        let whole = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(markdown)
        #expect(!whole.contains("1.\n\n- 第一项"))
        #expect(AssistantMarkdownStreamingNormalizationCache.counters.mismatches == before.mismatches)
    }

    /// A fence or a display formula at the margin does not end the list
    /// before it, so a tail that starts there would not know that the item
    /// after it is nested.
    @Test(arguments: ["```bash\nnpm i\n```", "$$\nx = 1\n$$", "\\[\nx = 1\n\\]"])
    func aPrefixDoesNotEndWhereAListMayGoOn(held: String) {
        AssistantMarkdownStreamingNormalizationCache.verifiesEveryRevision = true
        let before = AssistantMarkdownStreamingNormalizationCache.counters
        for count in 54...58 {
            let filler = String(repeating: "这是一段足够长的正文，用来越过缓存的推进阈值。\n\n", count: count)
            Self.streamVerified(
                filler + "1. 安装\n\n\(held)\n\n   - 第一种\n   - 第二种\n\n2. 运行\n",
                step: 2,
                from: filler.count
            )
        }
        #expect(AssistantMarkdownStreamingNormalizationCache.counters.mismatches == before.mismatches)
    }

    @Test
    func aCutNeverFallsInsideAnOpenFenceOrFormula() {
        #expect(!AssistantMarkdownStreamingNormalizationCache.isClosed("说明\n\n```swift\nlet a = 1\n\n"))
        #expect(!AssistantMarkdownStreamingNormalizationCache.isClosed("公式\n\n$$\nx = 1\n\n"))
        #expect(!AssistantMarkdownStreamingNormalizationCache.isClosed("公式\n\n\\[\nx = 1\n\n"))
        #expect(!AssistantMarkdownStreamingNormalizationCache.isClosed("矩阵 \\begin{pmatrix} a\n\n"))
        #expect(AssistantMarkdownStreamingNormalizationCache.isClosed("说明\n\n```swift\nlet a = \"$$\"\n```\n\n"))
        #expect(AssistantMarkdownStreamingNormalizationCache.isClosed("公式 $$x$$ 与 \\(y\\)。\n\n"))
        #expect(AssistantMarkdownStreamingNormalizationCache.isClosed("矩阵 $\\begin{pmatrix} a \\\\[4pt] b \\end{pmatrix}$\n\n"))
    }

    /// Real provider output from a copy of the phone's library, as the corpus
    /// harness takes it (`TEST_RUNNER_ORYN_MD_CORPUS`); skipped without one.
    @Test
    func streamedRevisionsNormalizeExactlyAsTheWholeTextOnTheExternalCorpus() throws {
        guard let corpusPath = ProcessInfo.processInfo.environment["ORYN_MD_CORPUS"] else {
            return
        }
        struct ExternalAnswer: Decodable {
            let markdown: String?
            let content: String?
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: corpusPath))
        let answers = try JSONDecoder().decode([ExternalAnswer].self, from: data)
            .map { ExternalCorpusText.answer(from: $0.markdown ?? $0.content ?? "") }
            .filter { !$0.isEmpty }
        AssistantMarkdownStreamingNormalizationCache.verifiesEveryRevision = true
        let before = AssistantMarkdownStreamingNormalizationCache.counters
        for answer in answers {
            Self.streamVerified(answer)
        }
        let after = AssistantMarkdownStreamingNormalizationCache.counters
        print("Normalization cache over \(answers.count) answers: reuses +\(after.reuses - before.reuses), advances +\(after.advances - before.advances), refused +\(after.refusedAdvances - before.refusedAdvances), mismatches +\(after.mismatches - before.mismatches)")
        #expect(after.mismatches == before.mismatches)
    }
}
