import Foundation

/// Per-phase main-thread time of one streamed Markdown revision, for
/// `AssistantMarkdownStreamingBench`.
///
/// Off unless the bench switches it on; outside `DEBUG || ORYN_PERF_DRIVER`
/// `measure` is only a call of its body. Only the main thread records: the
/// preparation worker runs the same ledger in the background, and its time is
/// not what a revision costs the frame.
nonisolated enum AssistantMarkdownStreamingPhaseClock {
    enum Phase: String, CaseIterable {
        /// The one `committedPrefix` of the revision.
        case committedPrefix
        /// The session's live projection (`singleOwnerLiveCommittedSource`).
        case projection
        /// `pendingSourceTail` and the pending formula in `update`.
        case literalTail
        /// The ledger's own normalization (`mutableTailCommittedSource`).
        case ledgerNormalization
        /// Frozen and active blocks of the committed source.
        case snapshot
        /// Structural and table segments of every block, and their parser.
        case candidates
        /// Matching candidates against the visible items.
        case reconcile
        /// Rendering the changed blocks (`prepareMarkdownUpdate`).
        case blockRender
        /// Creating new block owners.
        case blockCreate
        /// Handing prepared renders to the models.
        case blockApply
        /// `publishProjection`.
        case publish
    }

    #if DEBUG || ORYN_PERF_DRIVER
    nonisolated(unsafe) static var isEnabled = false
    nonisolated(unsafe) private static var totals: [Phase: Duration] = [:]

    @inline(__always)
    static func measure<T>(_ phase: Phase, _ body: () throws -> T) rethrows -> T {
        guard isEnabled, Thread.isMainThread else { return try body() }
        let clock = ContinuousClock()
        let start = clock.now
        defer { totals[phase, default: .zero] += clock.now - start }
        return try body()
    }

    /// The accumulated time per phase since the last call, and a reset.
    static func drain() -> [Phase: Duration] {
        defer { totals.removeAll(keepingCapacity: true) }
        return totals
    }
    #else
    @inline(__always)
    static func measure<T>(_ phase: Phase, _ body: () throws -> T) rethrows -> T {
        try body()
    }
    #endif
}
