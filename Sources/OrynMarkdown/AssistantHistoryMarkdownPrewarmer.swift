import Darwin
import Foundation

nonisolated struct AssistantCompletedMarkdownPreRenderPlan: Equatable, Sendable {
    let items: [AssistantStreamingMarkdownRenderItem]
}

nonisolated final class AssistantCompletedMarkdownPreRenderPlanBox {
    let content: String
    let plan: AssistantCompletedMarkdownPreRenderPlan

    init(content: String, plan: AssistantCompletedMarkdownPreRenderPlan) {
        self.content = content
        self.plan = plan
    }
}

/// A synchronous, bounded handoff between the background prewarmer and the
/// MainActor render-session initializer. `NSCache` supplies thread-safe lookup
/// and automatic memory-pressure eviction; the box keeps the full source so a
/// fingerprint collision can never display another response's render plan.
nonisolated final class AssistantCompletedMarkdownPreRenderPlanCache {
    static let shared = AssistantCompletedMarkdownPreRenderPlanCache()

    nonisolated(unsafe) private let cache =
        NSCache<NSString, AssistantCompletedMarkdownPreRenderPlanBox>()

    init(
        countLimit: Int = 96,
        totalCostLimit: Int = 4_000_000
    ) {
        cache.countLimit = max(1, countLimit)
        cache.totalCostLimit = max(1, totalCostLimit)
    }

    func plan(for content: String) -> AssistantCompletedMarkdownPreRenderPlan? {
        let key = cacheKey(for: content)
        guard let box = cache.object(forKey: key),
              box.content == content else {
            return nil
        }
        return box.plan
    }

    func insert(
        _ plan: AssistantCompletedMarkdownPreRenderPlan,
        for content: String
    ) {
        guard !content.isEmpty else { return }
        cache.setObject(
            AssistantCompletedMarkdownPreRenderPlanBox(
                content: content,
                plan: plan
            ),
            forKey: cacheKey(for: content),
            cost: content.utf8.count
        )
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private func cacheKey(for content: String) -> NSString {
        var fingerprint: UInt64 = 14_695_981_039_346_656_037
        for byte in content.utf8 {
            fingerprint ^= UInt64(byte)
            fingerprint &*= 1_099_511_628_211
        }
        return "\(AssistantMarkdownPipeline.cacheVersion):completed-plan-v1:\(content.utf8.count):\(String(fingerprint, radix: 16))" as NSString
    }
}

/// Keeps speculative Markdown work off the main thread. Only pure source
/// values and immutable render plans cross this actor boundary. UIKit views
/// and TextKit measurement remain on MainActor.
///
/// Per-content work (`buildPlan` + `warmSections`) runs in a detached task,
/// not inline in an actor-isolated method body. Previously the whole batch
/// ran synchronously between one `await` and the next, so the actor stayed
/// busy -- unavailable to any other caller -- for the full duration of every
/// message in a batch, back to back. A user tapping a different conversation
/// while a speculative sidebar batch was mid-flight had its own
/// `prepareVisibleTail` call queue behind that entire batch, not just the one
/// message actually in flight. Moving the expensive part into a detached
/// task means each `await` on it frees the actor for other callers, so at
/// worst a new request waits for the one message currently building, not the
/// rest of somebody else's batch. `inFlight` deduplicates a content string
/// requested by two overlapping callers (e.g. the just-opened thread is also
/// one of the speculatively-warmed recent threads) so it is built once.
@_spi(OrynHost) public actor AssistantHistoryMarkdownPrewarmer {
    typealias PlanBuilder = @Sendable (
        String
    ) -> AssistantCompletedMarkdownPreRenderPlan
    typealias SectionWarmer = @Sendable (
        AssistantCompletedMarkdownPreRenderPlan
    ) -> Void
    typealias ExecutionProbe = @Sendable (Bool) -> Void

    public static let shared = AssistantHistoryMarkdownPrewarmer()

    private let cache: AssistantCompletedMarkdownPreRenderPlanCache
    private let buildPlan: PlanBuilder
    private let warmSections: SectionWarmer
    private let executionProbe: ExecutionProbe
    private var inFlight: [
        String: Task<AssistantCompletedMarkdownPreRenderPlan?, Never>
    ] = [:]

    init(
        cache: AssistantCompletedMarkdownPreRenderPlanCache = .shared,
        buildPlan: @escaping PlanBuilder = { content in
            let ledger = AssistantStreamingMarkdownRenderLedger()
            return AssistantCompletedMarkdownPreRenderPlan(
                items: ledger.renderItems(for: content, isFinal: true)
            )
        },
        warmSections: @escaping SectionWarmer = { plan in
            for item in plan.items {
                guard !Task.isCancelled else { return }
                let sections = AssistantMarkdownPipeline.renderSectionItems(
                    from: item.markdown,
                    usesCompletionLayout: false,
                    presentationMode: item.presentationMode,
                    parseEngine: item.parseEngine
                )
                for section in sections {
                    guard !Task.isCancelled else { return }
                    guard case .displayMath(let latex, _) = section.section else {
                        continue
                    }
                    // Fill the exact image cache consumed by the mounted
                    // display view while this worker is still off-main. This
                    // changes no renderer or pixels; it only removes parsing
                    // and rasterization from the first history frame.
                    _ = AssistantSwiftMathDisplayValidator.renderedImage(
                        latex,
                        pointSize: AssistantMarkdownAttributedTextRenderer
                            .displayMathBasePointSize
                    )
                }
            }
        },
        executionProbe: @escaping ExecutionProbe = { _ in }
    ) {
        self.cache = cache
        self.buildPlan = buildPlan
        self.warmSections = warmSections
        self.executionProbe = executionProbe
    }

    /// Content items are still visited in order, one at a time -- this method
    /// does not itself parallelize a batch. What changed is that each item's
    /// actual work happens in a detached task, so the `await` on it is a real
    /// suspension point: another caller's actor call (a different batch, or a
    /// single urgent content) can run during that wait instead of queuing
    /// behind every remaining item in this one.
    public func prepare(contents: [String]) async {
        executionProbe(pthread_main_np() != 0)
        for content in contents {
            guard !Task.isCancelled else { return }
            await prepareOne(content)
        }
    }

    private func prepareOne(_ content: String) async {
        guard cache.plan(for: content) == nil else { return }

        let task: Task<AssistantCompletedMarkdownPreRenderPlan?, Never>
        if let existingTask = inFlight[content] {
            task = existingTask
        } else {
            let buildPlan = self.buildPlan
            let warmSections = self.warmSections
            let newTask = Task<
                AssistantCompletedMarkdownPreRenderPlan?, Never
            >.detached(
                priority: Task.currentPriority
            ) {
                guard !Task.isCancelled else { return nil }
                let plan = buildPlan(content)
                guard !Task.isCancelled else { return nil }
                warmSections(plan)
                guard !Task.isCancelled else { return nil }
                return plan
            }
            inFlight[content] = newTask
            task = newTask
        }

        let plan = await task.value
        inFlight[content] = nil
        if let plan {
            cache.insert(plan, for: content)
        }
    }
}
