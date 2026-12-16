import Testing
@_spi(OrynHost) @testable import OrynMarkdown

@Suite("Folded answer tail")
struct AssistantMarkdownFoldedTailTests {
    /// The tail is what the timeline opens on, so the budget is taken from the
    /// end backwards and the answer is never folded to nothing.
    @Test
    func theBudgetIsTakenFromTheEndBackwards() {
        // Four blocks of 100 characters, budget 250: the last three are shown.
        #expect(
            AssistantCompletedMarkdownLayoutPolicy.visibleTailStartIndex(
                blockLengths: [100, 100, 100, 100],
                characterBudget: 250
            ) == 1
        )
        // A budget larger than the answer shows all of it.
        #expect(
            AssistantCompletedMarkdownLayoutPolicy.visibleTailStartIndex(
                blockLengths: [100, 100],
                characterBudget: 5_000
            ) == 0
        )
        // One block always survives, however small the budget.
        #expect(
            AssistantCompletedMarkdownLayoutPolicy.visibleTailStartIndex(
                blockLengths: [100, 100, 100],
                characterBudget: 1
            ) == 2
        )
        #expect(
            AssistantCompletedMarkdownLayoutPolicy.visibleTailStartIndex(
                blockLengths: [],
                characterBudget: 5_000
            ) == 0
        )
    }
}
