import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

@MainActor
struct AssistantHistoryMarkdownPrewarmerTests {
    @Test
    func prewarmerRunsOffMainAndBuildsEachContentOnlyOnce() async throws {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache(
            countLimit: 8,
            totalCostLimit: 100_000
        )
        let probe = MarkdownPrewarmProbe()
        let prewarmer = AssistantHistoryMarkdownPrewarmer(
            cache: cache,
            buildPlan: { content in
                probe.recordBuild(content)
                return Self.plan(for: content)
            },
            warmSections: { plan in
                probe.recordWarm(plan.items.first?.markdown ?? "")
            },
            executionProbe: { isMainThread in
                probe.recordExecution(isMainThread: isMainThread)
            }
        )

        await prewarmer.prepare(contents: ["alpha", "alpha", "beta"])

        #expect(probe.buildInputs == ["alpha", "beta"])
        #expect(probe.warmInputs == ["alpha", "beta"])
        #expect(probe.executionObservations == [false])
        #expect(cache.plan(for: "alpha") == Self.plan(for: "alpha"))
        #expect(cache.plan(for: "beta") == Self.plan(for: "beta"))
    }

    @Test
    func cancelledPreparationNeverWarmsOrPublishesItsPlan() async {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache(
            countLimit: 8,
            totalCostLimit: 100_000
        )
        let probe = MarkdownPrewarmProbe()
        let prewarmer = AssistantHistoryMarkdownPrewarmer(
            cache: cache,
            buildPlan: { content in
                withUnsafeCurrentTask { task in
                    task?.cancel()
                }
                return Self.plan(for: content)
            },
            warmSections: { plan in
                probe.recordWarm(plan.items.first?.markdown ?? "")
            }
        )

        await Task {
            await prewarmer.prepare(contents: ["cancelled"])
        }.value

        #expect(probe.warmInputs.isEmpty)
        #expect(cache.plan(for: "cancelled") == nil)
    }

    @Test
    func cachedPlanRequiresTheExactSource() {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache(
            countLimit: 8,
            totalCostLimit: 100_000
        )
        cache.insert(Self.plan(for: "first"), for: "first")

        #expect(cache.plan(for: "first") == Self.plan(for: "first"))
        #expect(cache.plan(for: "second") == nil)
    }

    @Test
    func realPrewarmerProducesTheCanonicalCompletedPlan() async throws {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache(
            countLimit: 8,
            totalCostLimit: 100_000
        )
        let prewarmer = AssistantHistoryMarkdownPrewarmer(cache: cache)
        let content = """
        ## Result

        - First
        - Second

        ```swift
        print("ready")
        ```
        """

        await prewarmer.prepare(contents: [content])

        let prepared = try #require(cache.plan(for: content))
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let expected = AssistantCompletedMarkdownPreRenderPlan(
            items: ledger.renderItems(for: content, isFinal: true)
        )
        #expect(prepared == expected)
    }

    @Test
    func realPrewarmerFillsTheExactDisplayImageFastLane() async {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache(
            countLimit: 8,
            totalCostLimit: 100_000
        )
        let prewarmer = AssistantHistoryMarkdownPrewarmer(cache: cache)
        let uniqueSuffix = UUID().uuidString.replacingOccurrences(
            of: "-",
            with: ""
        )
        let latex = #"x_{"# + uniqueSuffix + "}=1"
        let content = "\\[\n" + latex + "\n\\]"
        let pointSize = AssistantMarkdownAttributedTextRenderer
            .displayMathBasePointSize

        #expect(
            !AssistantSwiftMathDisplayValidator.hasCachedExactSourceImage(
                latex,
                pointSize: pointSize
            )
        )
        await prewarmer.prepare(contents: [content])
        #expect(
            AssistantSwiftMathDisplayValidator.hasCachedExactSourceImage(
                latex,
                pointSize: pointSize
            )
        )
    }

    @Test
    func completedRenderSessionConsumesPreparedPlanWithoutRebuildingIdentity() {
        let cache = AssistantCompletedMarkdownPreRenderPlanCache.shared
        let content = "prepared session \(UUID().uuidString)"
        let plan = AssistantCompletedMarkdownPreRenderPlan(items: [
            AssistantStreamingMarkdownRenderItem(
                id: "prewarmed-stable-id",
                markdown: content,
                presentationMode: .completed,
                parseEngine: .gfm
            )
        ])
        cache.insert(plan, for: content)

        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: true
        )

        #expect(session.renderItems == plan.items)
    }

    nonisolated private static func plan(
        for content: String
    ) -> AssistantCompletedMarkdownPreRenderPlan {
        AssistantCompletedMarkdownPreRenderPlan(items: [
            AssistantStreamingMarkdownRenderItem(
                id: "block-0",
                markdown: content,
                presentationMode: .completed,
                parseEngine: .gfm
            )
        ])
    }

}

private nonisolated final class MarkdownPrewarmProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var storedBuildInputs: [String] = []
    private var storedWarmInputs: [String] = []
    private var storedExecutionObservations: [Bool] = []

    var buildInputs: [String] {
        lock.withLock { storedBuildInputs }
    }

    var warmInputs: [String] {
        lock.withLock { storedWarmInputs }
    }

    var executionObservations: [Bool] {
        lock.withLock { storedExecutionObservations }
    }

    func recordBuild(_ content: String) {
        lock.withLock { storedBuildInputs.append(content) }
    }

    func recordWarm(_ content: String) {
        lock.withLock { storedWarmInputs.append(content) }
    }

    func recordExecution(isMainThread: Bool) {
        lock.withLock {
            storedExecutionObservations.append(isMainThread)
        }
    }
}
