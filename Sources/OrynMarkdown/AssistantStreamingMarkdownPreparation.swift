import Darwin
import Foundation
import UIKit

nonisolated struct AssistantStreamingMarkdownPreparationRequest: Equatable, Sendable {
    let revision: UInt64
    let content: String
    let isFinal: Bool
}

nonisolated struct AssistantStreamingMarkdownPreparedSource: Equatable, Sendable {
    let request: AssistantStreamingMarkdownPreparationRequest
    /// Exact provider bytes owned by `committedContent`. Keeping the transport
    /// cursor beside the normalized presentation prevents the MainActor ledger
    /// from reconstructing a different cursor at the terminal boundary.
    let committedTransport: String
    let committedContent: String
    let snapshot: AssistantStreamingMarkdownSnapshot
    /// Every changed block that can own a newly committed formula. This list
    /// is computed incrementally by the worker; the warmer must not guess that
    /// the formula is necessarily in only the final two blocks after pending
    /// provider revisions have been coalesced.
    let markdownBlocksRequiringRenderCacheWarm: [String]

    init(
        request: AssistantStreamingMarkdownPreparationRequest,
        committedTransport: String,
        committedContent: String,
        snapshot: AssistantStreamingMarkdownSnapshot,
        markdownBlocksRequiringRenderCacheWarm: [String] = []
    ) {
        self.request = request
        self.committedTransport = committedTransport
        self.committedContent = committedContent
        self.snapshot = snapshot
        self.markdownBlocksRequiringRenderCacheWarm =
            markdownBlocksRequiringRenderCacheWarm
    }
}

/// Separates transport acceptance from an observable presentation append.
/// Receiving a newer source revision is not itself a visual event: an open
/// formula, emphasis span, or code delimiter can legitimately leave the
/// committed presentation unchanged for several provider chunks.
nonisolated struct AssistantStreamingMarkdownApplicationResult:
    Equatable,
    Sendable
{
    let didAcceptRevision: Bool
    let didChangeVisibleContent: Bool
    let matchesLatestRequest: Bool

    static let rejected = Self(
        didAcceptRevision: false,
        didChangeVisibleContent: false,
        matchesLatestRequest: false
    )

    static func accepted(
        didChangeVisibleContent: Bool,
        matchesLatestRequest: Bool = true
    ) -> Self {
        Self(
            didAcceptRevision: true,
            didChangeVisibleContent: didChangeVisibleContent,
            matchesLatestRequest: matchesLatestRequest
        )
    }
}

/// Primes the exact render-cache entries that the MainActor ledger will ask
/// for when a newly closed formula becomes visible. SwiftMath's first parse,
/// inline image creation, and display validation are substantially more
/// expensive than a cache lookup; doing that work in `body` stalls incoming
/// visual commits and makes queued text arrive in one burst.
nonisolated enum AssistantStreamingMarkdownRenderCacheWarmer {
    static func warm(_ preparedSource: AssistantStreamingMarkdownPreparedSource) {
        guard !Task.isCancelled else { return }
        for markdown in preparedSource.markdownBlocksRequiringRenderCacheWarm {
            guard !Task.isCancelled else { return }
            guard mayContainMath(markdown) else { continue }
            let markdown = AssistantMarkdownControlNormalizer
                .rebaseListBlockForIndependentParsing(markdown)
            let parseEngine = AssistantMarkdownParseRouter
                .parseCommittedPresentation(markdown)
                .engine
            let blocks = AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
                from: markdown,
                parseEngine: parseEngine
            )
            for block in blocks {
                warm(block)
                guard !Task.isCancelled else { return }
            }
        }
    }

    private static func mayContainMath(_ markdown: String) -> Bool {
        markdown.contains("$")
            || markdown.contains(#"\("#)
            || markdown.contains(#"\["#)
            || markdown.contains(
                AssistantMarkdownTransportNormalizer.mathOpenMarker
            )
            || markdown.contains(
                AssistantMarkdownTransportNormalizer.displayMathOpenMarker
            )
    }

    /// Cache warming must not build the complete render-section tree. That
    /// path formats every prose run and recreates list/table models merely to
    /// discover one formula, turning a small tail append into work
    /// proportional to the whole block. Walk the already parsed AST and touch
    /// only formula leaves instead.
    private static func warm(_ block: AssistantMarkdownBlock) {
        switch block {
        case .displayMath(let latex):
            _ = AssistantSwiftMathDisplayValidator.canRender(
                latex,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize
            )
        case .richHeading(_, let content), .paragraph(let content):
            warm(content)
        case .unorderedList(let items):
            items.forEach { warm($0.content) }
        case .orderedList(let items):
            items.forEach { warm($0.content) }
        case .quote(let lines):
            lines.forEach { warm($0.content) }
        case .table(let table):
            table.headers.forEach(warm)
            table.rows.forEach { row in row.cells.forEach(warm) }
        case .heading, .recoveryText, .divider, .code:
            break
        }
    }

    private static func warm(_ segments: [AssistantMarkdownInline]) {
        for segment in segments {
            guard !Task.isCancelled else { return }
            switch segment {
            case .inlineMath(let latex):
                AssistantSwiftMathInlineAttachmentRenderer.warm(
                    latex: latex,
                    baseFont: AssistantMarkdownStyle.bodyUIFont,
                    color: .label
                )
            case .displayMath(let latex):
                _ = AssistantSwiftMathDisplayValidator.canRender(
                    latex,
                    pointSize: AssistantMarkdownAttributedTextRenderer
                        .displayMathBasePointSize
                )
            case .strongChildren(let children),
                 .emphasisChildren(let children),
                 .strikethroughChildren(let children),
                 .linkChildren(let children, _):
                warm(children)
            case .text, .strong, .emphasis, .strikethrough, .inlineCode, .link:
                break
            }
        }
    }
}

/// Serial, per-message owner for streaming Markdown preparation. Only source
/// values cross this actor boundary; immutable attributed output and math
/// images are installed in thread-safe bounded caches for the MainActor to
/// consume without repeating the expensive first render.
actor AssistantStreamingMarkdownPreparationWorker {
    typealias ExecutionProbe = @Sendable (Bool) -> Void
    typealias RenderCacheWarmer = @Sendable (
        AssistantStreamingMarkdownPreparedSource
    ) -> Void

    private var snapshotCache = AssistantStreamingMarkdownSnapshotCache()
    private var cachedCommittedTransport = ""
    private var cachedCommittedContent = ""
    private var cachedIsFinal = false
    private var cachedSnapshot: AssistantStreamingMarkdownSnapshot?
    private let executionProbe: ExecutionProbe
    private let renderCacheWarmScheduler: AssistantStreamingMarkdownRenderCacheWarmScheduler

    init(
        executionProbe: @escaping ExecutionProbe = { _ in },
        renderCacheWarmer: @escaping RenderCacheWarmer = {
            AssistantStreamingMarkdownRenderCacheWarmer.warm($0)
        }
    ) {
        self.executionProbe = executionProbe
        self.renderCacheWarmScheduler = AssistantStreamingMarkdownRenderCacheWarmScheduler(
            renderCacheWarmer: renderCacheWarmer
        )
    }

    func prepare(
        _ request: AssistantStreamingMarkdownPreparationRequest
    ) async -> AssistantStreamingMarkdownPreparedSource? {
        executionProbe(pthread_main_np() != 0)
        guard !Task.isCancelled else { return nil }

        let committed = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: request.content,
                isFinal: request.isFinal
            )
        let committedTransport = committed.transport
        let committedContent = committed.presentation
        guard !Task.isCancelled else { return nil }

        let requiresRenderCacheWarm = Self.requiresRenderCacheWarm(
            previousContent: cachedCommittedContent,
            committedContent: committedContent,
            previousWasFinal: cachedIsFinal,
            requestIsFinal: request.isFinal
        )

        if !cachedCommittedContent.isEmpty,
           !committedContent.hasPrefix(cachedCommittedContent) {
            snapshotCache = AssistantStreamingMarkdownSnapshotCache()
            cachedSnapshot = nil
        }

        let previousSnapshot = cachedSnapshot
        let snapshot = snapshotCache.snapshot(for: committedContent)
        let markdownBlocksRequiringRenderCacheWarm = requiresRenderCacheWarm
            ? Self.changedMarkdownBlocks(
                from: previousSnapshot,
                to: snapshot
            )
            : []
        cachedCommittedTransport = committedTransport
        cachedCommittedContent = committedContent
        cachedIsFinal = request.isFinal
        cachedSnapshot = snapshot
        guard !Task.isCancelled else { return nil }

        let preparedSource = AssistantStreamingMarkdownPreparedSource(
            request: request,
            committedTransport: committedTransport,
            committedContent: committedContent,
            snapshot: snapshot,
            markdownBlocksRequiringRenderCacheWarm:
                markdownBlocksRequiringRenderCacheWarm
        )
        if requiresRenderCacheWarm {
            // Cache population is an optimization, never a source-acceptance
            // or visibility barrier. Keep it on an independent newest-value
            // lane so a complex SwiftMath raster cannot hold later prose in
            // the preparation worker.
            Task { [renderCacheWarmScheduler] in
                await renderCacheWarmScheduler.submit(preparedSource)
            }
        }
        guard !Task.isCancelled else { return nil }
        return preparedSource
    }

    /// Source visibility never waits behind SwiftMath cache work. This check
    /// only decides whether a newly accepted suffix should warm rich-render
    /// caches in the background; it has no role in source acceptance.
    private nonisolated static func requiresRenderCacheWarm(
        previousContent: String,
        committedContent: String,
        previousWasFinal: Bool,
        requestIsFinal: Bool
    ) -> Bool {
        guard committedContent != previousContent
                || requestIsFinal != previousWasFinal else {
            return false
        }
        guard committedContent.hasPrefix(previousContent) else {
            return containsNewMathPresentation(in: committedContent)
        }

        let suffix = committedContent.dropFirst(previousContent.count)
        return containsNewMathPresentation(in: suffix)
    }

    private nonisolated static func containsNewMathPresentation<
        S: StringProtocol
    >(in source: S) -> Bool {
        let value = String(source)
        if value.contains("$")
            || value.contains(#"\("#)
            || value.contains(#"\["#)
            || value.contains(AssistantMarkdownTransportNormalizer.mathOpenMarker)
            || value.contains(AssistantMarkdownTransportNormalizer.displayMathOpenMarker) {
            return true
        }

        // Bare TeX is accepted only through the renderer's strict command
        // allow-list. Matching the same command prefixes here is intentionally
        // cheap and may produce an occasional harmless extra warm, but never a
        // missed first formula render on the main actor.
        let commandSignals = [
            #"\frac"#, #"\dfrac"#, #"\tfrac"#, #"\sqrt"#,
            #"\sum"#, #"\prod"#, #"\lambda"#, #"\Lambda"#,
            #"\sigma"#, #"\Sigma"#, #"\mathbf"#, #"\mathbb"#,
            #"\widetilde"#, #"\tilde"#, #"\hat"#, #"\bar"#,
            #"\operatorname"#, #"\begin{"#
        ]
        return commandSignals.contains(where: value.contains)
    }

    /// Return the complete changed suffix of the snapshot. Limiting warm-up to
    /// `lastFrozen + active` misses equations when a fast stream advances by
    /// several Markdown blocks while one preparation is in flight; those
    /// misses fall back to synchronous main-thread rasterization and look like
    /// a frozen answer. The longest-common-prefix comparison remains O(number
    /// of changed blocks) for normal append-only traffic.
    private nonisolated static func changedMarkdownBlocks(
        from previous: AssistantStreamingMarkdownSnapshot?,
        to current: AssistantStreamingMarkdownSnapshot
    ) -> [String] {
        let currentBlocks = markdownBlocks(in: current)
        guard let previous else { return currentBlocks }
        let previousBlocks = markdownBlocks(in: previous)
        var commonCount = 0
        let maximumCommonCount = min(
            previousBlocks.count,
            currentBlocks.count
        )
        while commonCount < maximumCommonCount,
              previousBlocks[commonCount] == currentBlocks[commonCount] {
            commonCount += 1
        }
        return Array(currentBlocks.dropFirst(commonCount))
    }

    private nonisolated static func markdownBlocks(
        in snapshot: AssistantStreamingMarkdownSnapshot
    ) -> [String] {
        var blocks = snapshot.frozenMarkdownBlocks
        if !snapshot.activeMarkdown.isEmpty {
            blocks.append(snapshot.activeMarkdown)
        }
        return blocks
    }
}

/// Serializes optional SwiftMath cache work independently from source
/// preparation. Only the newest not-yet-started cumulative request is useful;
/// visibility never waits for this actor.
actor AssistantStreamingMarkdownRenderCacheWarmScheduler {
    typealias RenderCacheWarmer = @Sendable (
        AssistantStreamingMarkdownPreparedSource
    ) -> Void

    private let renderCacheWarmer: RenderCacheWarmer
    private var pendingSource: AssistantStreamingMarkdownPreparedSource?
    private var isDraining = false

    init(renderCacheWarmer: @escaping RenderCacheWarmer) {
        self.renderCacheWarmer = renderCacheWarmer
    }

    func submit(_ source: AssistantStreamingMarkdownPreparedSource) {
        pendingSource = source
        guard !isDraining else { return }
        isDraining = true
        Task { drain() }
    }

    private func drain() {
        while let source = pendingSource {
            pendingSource = nil
            guard !Task.isCancelled else { break }
            renderCacheWarmer(source)
        }
        isDraining = false
    }
}

/// Runs at most one Markdown preparation at a time and coalesces only the
/// not-yet-started request. Source visibility does not depend on this queue:
/// the render session exposes every unprepared suffix literally. The queue is
/// therefore free to optimize parser throughput without inventing delimiter
/// checkpoints or withholding provider progress.
@MainActor
final class AssistantStreamingMarkdownPreparationCoordinator {
    typealias Prepare = @Sendable (
        AssistantStreamingMarkdownPreparationRequest
    ) async -> AssistantStreamingMarkdownPreparedSource?
    typealias Apply = @MainActor (
        AssistantStreamingMarkdownPreparedSource
    ) -> AssistantStreamingMarkdownApplicationResult
    typealias Completion = @MainActor @Sendable (
        AssistantStreamingMarkdownApplicationResult
    ) -> Void

    private struct Submission {
        let request: AssistantStreamingMarkdownPreparationRequest
        let completion: Completion
    }

    private let prepare: Prepare
    private let apply: Apply
    private var activeTask: Task<Void, Never>?
    private var queuedSubmission: Submission?
    private var latestRequest: AssistantStreamingMarkdownPreparationRequest?
    private var latestRevision: UInt64 = 0
    private var lifecycleRevision: UInt64 = 0
    private var activeTaskRevision: UInt64 = 0

    convenience init(
        worker: AssistantStreamingMarkdownPreparationWorker,
        apply: @escaping Apply
    ) {
        self.init(
            prepare: { request in
                await worker.prepare(request)
            },
            apply: apply
        )
    }

    init(
        prepare: @escaping Prepare,
        apply: @escaping Apply
    ) {
        self.prepare = prepare
        self.apply = apply
    }

    deinit {
        activeTask?.cancel()
    }

    @discardableResult
    func submit(
        content: String,
        isFinal: Bool,
        completion: @escaping Completion = { _ in }
    ) -> UInt64 {
        latestRevision &+= 1
        let request = AssistantStreamingMarkdownPreparationRequest(
            revision: latestRevision,
            content: content,
            isFinal: isFinal
        )

        latestRequest = request
        let submission = Submission(
            request: request,
            completion: completion
        )
        if activeTask == nil {
            startPreparation(submission)
        } else {
            queuedSubmission?.completion(.rejected)
            queuedSubmission = submission
        }
        return request.revision
    }

    func cancel() {
        latestRevision &+= 1
        lifecycleRevision &+= 1
        latestRequest = nil
        queuedSubmission?.completion(.rejected)
        queuedSubmission = nil
        activeTaskRevision &+= 1
        activeTask?.cancel()
        activeTask = nil
    }

    private func startNextPreparationIfNeeded() {
        guard activeTask == nil else { return }
        guard let submission = queuedSubmission else { return }
        queuedSubmission = nil
        startPreparation(submission)
    }

    private func startPreparation(_ submission: Submission) {
        activeTaskRevision &+= 1
        let taskRevision = activeTaskRevision
        let lifecycleRevision = lifecycleRevision
        activeTask = Task { [prepare, weak self] in
            let prepared = await prepare(submission.request)
            guard let self else { return }
            self.finishPreparation(
                prepared,
                for: submission,
                taskRevision: taskRevision,
                lifecycleRevision: lifecycleRevision
            )
        }
    }

    private func finishPreparation(
        _ prepared: AssistantStreamingMarkdownPreparedSource?,
        for submission: Submission,
        taskRevision: UInt64,
        lifecycleRevision: UInt64
    ) {
        guard taskRevision == activeTaskRevision else { return }
        activeTask = nil

        guard lifecycleRevision == self.lifecycleRevision,
              !Task.isCancelled else {
            startNextPreparationIfNeeded()
            return
        }

        var applicationResult = AssistantStreamingMarkdownApplicationResult
            .rejected
        if let prepared,
           prepared.request == submission.request,
           canApply(submission.request) {
            applicationResult = apply(prepared)
        }
        // Acceptance releases preparation ownership only. Provider-source
        // visibility and haptics already advanced synchronously when the
        // request entered the session, so cache/parser completion cannot
        // create a second progress signal.
        submission.completion(applicationResult)

        startNextPreparationIfNeeded()
    }

    private func canApply(
        _ request: AssistantStreamingMarkdownPreparationRequest
    ) -> Bool {
        guard let latestRequest,
              request.revision <= latestRequest.revision else {
            return false
        }
        if request == latestRequest {
            return true
        }

        return !request.isFinal
            && latestRequest.content.hasPrefix(request.content)
    }
}
