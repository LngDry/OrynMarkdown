import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// `\r\n` and a lone `\r` end a line exactly as `\n` does.
@MainActor
struct AssistantMarkdownLineEndingTests {
    private static let unixAnswer = """
    第一段第一行，
    第一段第二行。

    - 甲
    - 乙

    | 列 | 值 |
    | --- | --- |
    | a | 1 |
    """

    @Test
    func crlfAndLoneCarriageReturnsRenderAsNewlines() {
        let expected = describe(AssistantStreamingMarkdownRenderSession(
            content: Self.unixAnswer,
            isFinal: true
        ))
        #expect(expected.count == 3)
        for ending in ["\r\n", "\r"] {
            let answer = Self.unixAnswer
                .replacingOccurrences(of: "\n", with: ending)
            let reopened = AssistantStreamingMarkdownRenderSession(
                content: answer,
                isFinal: true
            )
            #expect(describe(reopened) == expected)
        }
    }

    /// A provider can send the `\r` and the `\n` of one line ending in two
    /// chunks, so the stream is cut between scalars, not Characters (in
    /// Swift `\r\n` is one Character).
    @Test
    func aLineEndingSplitAcrossChunksStreamsLikeANewline() {
        let expected = describe(AssistantStreamingMarkdownRenderSession(
            content: Self.unixAnswer,
            isFinal: true
        ))
        let answer = Self.unixAnswer.replacingOccurrences(of: "\n", with: "\r\n")
        let scalars = Array(answer.unicodeScalars)
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        for count in stride(from: 1, to: scalars.count, by: 1) {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[0..<count])
            session.update(content: String(view), isFinal: false)
            #expect(session.didAcceptLastLedgerRevision)
        }
        session.update(content: answer, isFinal: true)
        #expect(!session.didRebuildLastFinalRevision)
        #expect(describe(session) == expected)
    }

    @Test
    func aManifestAndAPreparedPlanBuiltFromCRLFContentStillMatchIt() throws {
        let answer = Self.unixAnswer.replacingOccurrences(of: "\n", with: "\r\n")
        let manifest = try #require(
            AssistantMarkdownRenderManifestBuilder.make(for: answer)
        )
        #expect(
            AssistantMarkdownRenderManifestBuilder.renderItems(
                from: manifest,
                content: answer
            )?.count == 3
        )
    }

    private func describe(
        _ session: AssistantStreamingMarkdownRenderSession
    ) -> [String] {
        session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
    }
}
