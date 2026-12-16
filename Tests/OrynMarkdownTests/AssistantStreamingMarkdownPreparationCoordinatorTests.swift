import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

@MainActor
struct AssistantStreamingMarkdownPreparationCoordinatorTests {
    @Test
    func workerSchedulesRenderCacheWarmWithoutBlockingPreparedFormulaSource() async throws {
        let probe = PreparationCacheWarmProbe()
        let worker = AssistantStreamingMarkdownPreparationWorker(
            renderCacheWarmer: { source in
                probe.record(
                    source.committedContent,
                    isMainThread: Thread.isMainThread
                )
            }
        )
        let request = AssistantStreamingMarkdownPreparationRequest(
            revision: 1,
            content: #"结果为 \(u_(d)\)。"#,
            isFinal: false
        )

        let prepared = try #require(await worker.prepare(request))
        await probe.waitUntilCount(1)

        #expect(probe.values == [prepared.committedContent])
        #expect(probe.allExecutionsWereOffMainThread)
    }

    @Test
    func workerOwnsGrowingUnfinishedFormulaWithTypesetPreview() async throws {
        let worker = AssistantStreamingMarkdownPreparationWorker(
            renderCacheWarmer: { _ in }
        )
        let first = AssistantStreamingMarkdownPreparationRequest(
            revision: 1,
            content: "前文。\n\n\\[\nX",
            isFinal: false
        )
        let second = AssistantStreamingMarkdownPreparationRequest(
            revision: 2,
            content: "前文。\n\n\\[\nX^T X",
            isFinal: false
        )

        let firstPrepared = try #require(await worker.prepare(first))
        let secondPrepared = try #require(await worker.prepare(second))

        #expect(firstPrepared.committedTransport == first.content)
        #expect(secondPrepared.committedTransport == second.content)
        #expect(firstPrepared.committedContent.hasSuffix(#"\[X\]"#))
        #expect(secondPrepared.committedContent.hasSuffix(#"\[X^T X\]"#))

        let completed = AssistantStreamingMarkdownPreparationRequest(
            revision: 3,
            content: "前文。\n\n\\[\nX^T X = C\n\\]\n后文。",
            isFinal: false
        )
        let completedPrepared = try #require(await worker.prepare(completed))
        #expect(completedPrepared.committedTransport == completed.content)
        #expect(completedPrepared.committedContent.contains("X^T X = C"))

        let proseAppend = AssistantStreamingMarkdownPreparationRequest(
            revision: 4,
            content: completed.content + "继续普通说明。",
            isFinal: false
        )
        let prosePrepared = try #require(await worker.prepare(proseAppend))
        #expect(prosePrepared.committedTransport == proseAppend.content)
        #expect(prosePrepared.committedContent.contains("继续普通说明。"))
    }

    @Test
    func workerNeverWarmsTheFormulaCacheForOrdinaryStreamingProse() async throws {
        let probe = PreparationCacheWarmProbe()
        let worker = AssistantStreamingMarkdownPreparationWorker(
            renderCacheWarmer: { source in
                probe.record(
                    source.committedContent,
                    isMainThread: Thread.isMainThread
                )
            }
        )

        for (revision, content) in [
            "这是一段",
            "这是一段持续增长的",
            "这是一段持续增长的普通 Markdown 正文。",
        ].enumerated() {
            let request = AssistantStreamingMarkdownPreparationRequest(
                revision: UInt64(revision + 1),
                content: content,
                isFinal: false
            )
            _ = try #require(await worker.prepare(request))
        }

        #expect(probe.values.isEmpty)
    }

    @Test
    func workerWarmsEveryChangedBlockWhenACoalescedSuffixContainsMath() async throws {
        let worker = AssistantStreamingMarkdownPreparationWorker(
            renderCacheWarmer: { _ in }
        )
        let initial = AssistantStreamingMarkdownPreparationRequest(
            revision: 1,
            content: "开头。",
            isFinal: false
        )
        _ = try #require(await worker.prepare(initial))

        let coalesced = AssistantStreamingMarkdownPreparationRequest(
            revision: 2,
            content: #"""
开头。

公式为 \(C = X^T X\)。

第一段后续。

第二段后续。

第三段后续。
"""#,
            isFinal: false
        )
        let prepared = try #require(await worker.prepare(coalesced))

        #expect(
            prepared.markdownBlocksRequiringRenderCacheWarm.contains {
                $0.contains(#"\(C = X^T X\)"#)
            }
        )
        #expect(
            prepared.markdownBlocksRequiringRenderCacheWarm.contains {
                $0.contains("第三段后续")
            }
        )
    }

    @Test
    func workerMatchesSynchronousPreparation() async throws {
        let worker = AssistantStreamingMarkdownPreparationWorker()
        let request = AssistantStreamingMarkdownPreparationRequest(
            revision: 1,
            content: """
            ### 已完成<br>

            普通文本。

            正在生成 **未闭合
            """,
            isFinal: false
        )

        let preparedResult = await worker.prepare(request)
        let prepared = try #require(preparedResult)
        let expectedCommit = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: request.content,
                isFinal: request.isFinal
            )
        let expectedTransport = expectedCommit.transport
        let expectedContent = expectedCommit.presentation
        let expectedSnapshot = AssistantStreamingMarkdownSnapshotBuilder
            .snapshot(from: expectedContent)

        #expect(prepared.request == request)
        #expect(prepared.committedTransport == expectedTransport)
        #expect(prepared.committedContent == expectedContent)
        #expect(prepared.snapshot == expectedSnapshot)
    }

    @Test
    func visibleRunningPrefixSkipsSupersededUnseenRevisions() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<UInt64>.makeStream(
            bufferingPolicy: .unbounded
        )
        defer { appliedChannel.continuation.finish() }
        var appliedRevisions: [UInt64] = []
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                MainActor.preconditionIsolated()
                appliedRevisions.append(prepared.request.revision)
                appliedChannel.continuation.yield(prepared.request.revision)
                return .accepted(didChangeVisibleContent: true)
            }
        )

        let firstRevision = coordinator.submit(
            content: "Hello",
            isFinal: false
        )
        await preparationGate.waitUntilStarted(firstRevision)

        _ = coordinator.submit(
            content: "Hello, w",
            isFinal: false
        )
        let latestRevision = coordinator.submit(
            content: "Hello, world",
            isFinal: false
        )

        let startedWhileFirstWasRunning =
            await preparationGate.startedRevisionOrder
        #expect(startedWhileFirstWasRunning == [firstRevision])

        await preparationGate.release(firstRevision)
        await preparationGate.waitUntilStarted(latestRevision)
        await preparationGate.release(latestRevision)

        var observedRevisions: [UInt64] = []
        while observedRevisions.last != latestRevision {
            let nextRevision = await appliedIterator.next()
            let revision = try #require(nextRevision)
            observedRevisions.append(revision)
        }

        #expect(observedRevisions == [
            firstRevision,
            latestRevision,
        ])
        #expect(appliedRevisions == observedRevisions)
        let allStartedRevisions = await preparationGate.startedRevisionOrder
        #expect(allStartedRevisions == observedRevisions)
    }

    @Test
    func formulaCloserDoesNotCreateASecondPresentationCheckpoint() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<UInt64>.makeStream(
            bufferingPolicy: .unbounded
        )
        defer { appliedChannel.continuation.finish() }
        var appliedRevisions: [UInt64] = []
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                appliedRevisions.append(prepared.request.revision)
                appliedChannel.continuation.yield(prepared.request.revision)
                return .accepted(didChangeVisibleContent: true)
            }
        )

        let opening = coordinator.submit(
            content: #"寻找单位向量 \(w_1"#,
            isFinal: false
        )
        await preparationGate.waitUntilStarted(opening)

        let invisibleGrowth = coordinator.submit(
            content: #"寻找单位向量 \(w_1^T w_1"#,
            isFinal: false
        )
        let closer = coordinator.submit(
            content: #"寻找单位向量 \(w_1^T w_1 = 1\)"#,
            isFinal: false
        )
        let laterProse = coordinator.submit(
            content: #"寻找单位向量 \(w_1^T w_1 = 1\)，随后继续推导。"#,
            isFinal: false
        )

        await preparationGate.release(opening)
        await preparationGate.waitUntilStarted(laterProse)
        await preparationGate.release(laterProse)

        var observed: [UInt64] = []
        while observed.last != laterProse {
            observed.append(try #require(await appliedIterator.next()))
        }
        #expect(observed == [opening, laterProse])
        #expect(appliedRevisions == observed)
        let started = await preparationGate.startedRevisionOrder
        #expect(started == observed)
        #expect(!started.contains(invisibleGrowth))
        #expect(!started.contains(closer))
    }

    @Test
    func invisibleRunningPrefixesJumpDirectlyToTheLatestCloser() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        var appliedRevisions: [UInt64] = []
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                appliedRevisions.append(prepared.request.revision)
                return .accepted(didChangeVisibleContent: false)
            }
        )

        let first = coordinator.submit(content: #"\[X"#, isFinal: false)
        await preparationGate.waitUntilStarted(first)
        let middle = coordinator.submit(content: #"\[X^T"#, isFinal: false)
        let latest = coordinator.submit(content: #"\[X^T X"#, isFinal: false)

        await preparationGate.release(first)
        await preparationGate.waitUntilStarted(latest)
        let started = await preparationGate.startedRevisionOrder
        #expect(started == [first, latest])
        #expect(!started.contains(middle))
        await preparationGate.release(latest)
        await preparationGate.waitUntilReturned(latest)
        #expect(appliedRevisions == [first, latest])
    }

    @Test
    func nonPrefixRunningRevisionIsDroppedBeforeLatestPendingApplies() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<UInt64>.makeStream(
            bufferingPolicy: .unbounded
        )
        defer { appliedChannel.continuation.finish() }
        var appliedRevisions: [UInt64] = []
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                MainActor.preconditionIsolated()
                appliedRevisions.append(prepared.request.revision)
                appliedChannel.continuation.yield(prepared.request.revision)
                return .accepted(didChangeVisibleContent: true)
            }
        )

        let firstRevision = coordinator.submit(
            content: "旧答案",
            isFinal: false
        )
        await preparationGate.waitUntilStarted(firstRevision)

        let latestRevision = coordinator.submit(
            content: "全新的标题",
            isFinal: false
        )
        await preparationGate.release(firstRevision)
        await preparationGate.waitUntilStarted(latestRevision)
        await preparationGate.release(latestRevision)

        var observedRevisions: [UInt64] = []
        while observedRevisions.last != latestRevision {
            let nextRevision = await appliedIterator.next()
            let revision = try #require(nextRevision)
            observedRevisions.append(revision)
        }

        #expect(observedRevisions == [latestRevision])
        #expect(appliedRevisions == observedRevisions)
    }

    @Test
    func sameContentPendingFinalRevisionAppliesAsTerminalBarrier() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<
            AssistantStreamingMarkdownPreparedSource
        >.makeStream(bufferingPolicy: .unbounded)
        defer { appliedChannel.continuation.finish() }
        var appliedSources: [AssistantStreamingMarkdownPreparedSource] = []
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                MainActor.preconditionIsolated()
                appliedSources.append(prepared)
                appliedChannel.continuation.yield(prepared)
                return .accepted(didChangeVisibleContent: true)
            }
        )
        let content = "已经显示。 **尚未闭合"

        let streamingRevision = coordinator.submit(
            content: content,
            isFinal: false
        )
        await preparationGate.waitUntilStarted(streamingRevision)

        let finalRevision = coordinator.submit(
            content: content,
            isFinal: true
        )
        await preparationGate.release(streamingRevision)
        await preparationGate.waitUntilStarted(finalRevision)
        await preparationGate.release(finalRevision)

        var observedSources: [AssistantStreamingMarkdownPreparedSource] = []
        while observedSources.last?.request.revision != finalRevision {
            let nextSource = await appliedIterator.next()
            let source = try #require(nextSource)
            observedSources.append(source)
        }

        #expect(
            observedSources.map(\.request.revision)
                == [streamingRevision, finalRevision]
        )
        #expect(appliedSources == observedSources)

        let finalPrepared = try #require(observedSources.last)
        #expect(finalPrepared.request.revision == finalRevision)
        #expect(finalPrepared.request.isFinal)
        #expect(finalPrepared.request.content == content)
    }

    @Test
    func terminalBarrierSupersedesQueuedUnseenPrefixes() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<UInt64>.makeStream(
            bufferingPolicy: .unbounded
        )
        defer { appliedChannel.continuation.finish() }
        var appliedRevisions: [UInt64] = []
        var completedPrefixCount = 0
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                appliedRevisions.append(prepared.request.revision)
                appliedChannel.continuation.yield(prepared.request.revision)
                return .accepted(didChangeVisibleContent: true)
            }
        )

        let running = coordinator.submit(
            content: "前缀",
            isFinal: false
        )
        await preparationGate.waitUntilStarted(running)

        let middle = coordinator.submit(
            content: "前缀与中间正文",
            isFinal: false,
            completion: { _ in completedPrefixCount += 1 }
        )
        let laterMiddle = coordinator.submit(
            content: "前缀与中间正文以及公式",
            isFinal: false,
            completion: { _ in completedPrefixCount += 1 }
        )
        let final = coordinator.submit(
            content: "前缀与中间正文以及公式。",
            isFinal: true
        )

        await preparationGate.release(running)
        await preparationGate.waitUntilStarted(final)
        await preparationGate.release(final)

        var observed: [UInt64] = []
        while observed.last != final {
            let revision = try #require(await appliedIterator.next())
            observed.append(revision)
        }

        let started = await preparationGate.startedRevisionOrder
        #expect(started == [running, final])
        #expect(!started.contains(middle))
        #expect(!started.contains(laterMiddle))
        #expect(appliedRevisions == [running, final])
        #expect(completedPrefixCount == 2)
    }

    @Test
    func terminalBacklogPublishesTheSameCompleteDocumentAsRestart() async throws {
        let initial = "### PCA\n\n第 1 段。"
        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        var growing = initial
        for index in 2...80 {
            growing += "\n\n第 \(index) 段继续说明主成分。"
            session.scheduleUpdate(content: growing, isFinal: false)
        }
        let terminal = growing + #"""


最终解释率为
\[
\frac{\sum_{j=1}^{d}\lambda_j}{\sum_{j=1}^{p}\lambda_j}
\]

总结已经完整输出。
"""#
        let terminalCompletion = AsyncStream<Bool>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        defer { terminalCompletion.continuation.finish() }
        var completionIterator = terminalCompletion.stream.makeAsyncIterator()

        session.scheduleUpdate(
            content: terminal,
            isFinal: true,
            completion: { result in
                terminalCompletion.continuation.yield(
                    result.didAcceptRevision && result.matchesLatestRequest
                )
            }
        )
        let terminalApplied = await completionIterator.next()
        #expect(terminalApplied == true)

        let restored = AssistantStreamingMarkdownRenderSession(
            content: terminal,
            isFinal: true
        )
        #expect(session.renderItems == restored.renderItems)
        #expect(
            session.renderItems.map(\.markdown)
                .joined(separator: "\n\n")
                .contains("总结已经完整输出。")
        )
    }

    @Test
    func acceptedUnfinishedFormulaRevisionPaintsAClosedCopyWithoutAPlaceholder() async throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "前文。",
            isFinal: false
        )
        let completionChannel = AsyncStream<
            AssistantStreamingMarkdownApplicationResult
        >.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { completionChannel.continuation.finish() }
        var iterator = completionChannel.stream.makeAsyncIterator()

        session.scheduleUpdate(
            content: "前文。\n\n\\[X",
            isFinal: false,
            completion: { result in
                completionChannel.continuation.yield(result)
            }
        )
        let result = try #require(await iterator.next())

        #expect(result.didAcceptRevision)
        #expect(result.matchesLatestRequest)
        let visibleSource = session.renderItems.map(\.markdown).joined()
        #expect(visibleSource.contains("前文。"))
        #expect(!visibleSource.contains("…"))
        // Never the raw unclosed opener: the ledger holds a closed copy.
        #expect(visibleSource.hasSuffix(#"\[X\]"#))
        #expect(session.pendingLiteralTail == "\\[X")
        #expect(session.displayablePendingLiteralTail.isEmpty)
    }

    @Test
    func cancelDropsRunningAndPendingSourcesBeforeANewSubmission() async throws {
        let preparationGate = ControlledMarkdownPreparationGate()
        let appliedChannel = AsyncStream<UInt64>.makeStream(
            bufferingPolicy: .unbounded
        )
        defer { appliedChannel.continuation.finish() }
        var appliedRevisions: [UInt64] = []
        var appliedIterator = appliedChannel.stream.makeAsyncIterator()
        let coordinator = AssistantStreamingMarkdownPreparationCoordinator(
            prepare: { request in
                guard !Task.isCancelled else { return nil }
                return await preparationGate.prepare(request)
            },
            apply: { prepared in
                MainActor.preconditionIsolated()
                appliedRevisions.append(prepared.request.revision)
                appliedChannel.continuation.yield(prepared.request.revision)
                return .accepted(didChangeVisibleContent: true)
            }
        )

        let runningRevision = coordinator.submit(
            content: "取消前仍在准备",
            isFinal: false
        )
        await preparationGate.waitUntilStarted(runningRevision)

        let pendingRevision = coordinator.submit(
            content: "取消前的等待请求",
            isFinal: false
        )

        coordinator.cancel()

        let postCancelRevision = coordinator.submit(
            content: "取消后的新请求",
            isFinal: true
        )
        await preparationGate.release(runningRevision)
        await preparationGate.waitUntilStarted(postCancelRevision)
        await preparationGate.release(postCancelRevision)

        var observedRevisions: [UInt64] = []
        while observedRevisions.last != postCancelRevision {
            let nextRevision = await appliedIterator.next()
            let revision = try #require(nextRevision)
            observedRevisions.append(revision)
        }

        let startedRevisions = await preparationGate.startedRevisionOrder
        #expect(!startedRevisions.contains(pendingRevision))
        #expect(!appliedRevisions.contains(runningRevision))
        #expect(!appliedRevisions.contains(pendingRevision))
        #expect(observedRevisions == [postCancelRevision])
        #expect(appliedRevisions == observedRevisions)
    }

    @Test
    func renderLedgerRejectsVisibleTextAfterCommittedSourceRevision() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let initialItems = ledger.renderItems(
            for: "Hello",
            isFinal: true
        )
        let initialItem = try #require(initialItems.first)
        #expect(initialItems.count == 1)
        #expect(initialItem.markdown == "Hello")

        let pendingItems = ledger.renderItems(
            for: "#",
            isFinal: false
        )
        #expect(pendingItems.count == 1)
        #expect(pendingItems.first?.id == initialItem.id)
        #expect(pendingItems.first?.markdown == "Hello")

        let revisedItems = ledger.renderItems(
            for: "# 新标题",
            isFinal: false
        )
        let revisedItem = try #require(revisedItems.first)
        #expect(revisedItems.count == 1)
        #expect(revisedItem.markdown == "Hello")
        #expect(revisedItem.id == initialItem.id)
    }
}

private nonisolated final class PreparationCacheWarmProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedValues: [String] = []
    private var mainThreadObservations: [Bool] = []

    var values: [String] {
        lock.withLock { recordedValues }
    }

    var allExecutionsWereOffMainThread: Bool {
        lock.withLock {
            !mainThreadObservations.isEmpty
                && mainThreadObservations.allSatisfy { !$0 }
        }
    }

    func waitUntilCount(_ expectedCount: Int) async {
        for _ in 0..<1_000 {
            if values.count >= expectedCount { return }
            await Task.yield()
        }
    }

    func record(_ value: String, isMainThread: Bool) {
        lock.withLock {
            recordedValues.append(value)
            mainThreadObservations.append(isMainThread)
        }
    }
}

private actor ControlledMarkdownPreparationGate {
    typealias PreparedSource = AssistantStreamingMarkdownPreparedSource

    private var requests: [
        UInt64: AssistantStreamingMarkdownPreparationRequest
    ] = [:]
    private var resultContinuations: [
        UInt64: CheckedContinuation<PreparedSource?, Never>
    ] = [:]
    private var startedRevisions: Set<UInt64> = []
    private(set) var startedRevisionOrder: [UInt64] = []
    private var returnedRevisions: Set<UInt64> = []
    private var startedWaiters: [
        UInt64: [CheckedContinuation<Void, Never>]
    ] = [:]
    private var returnedWaiters: [
        UInt64: [CheckedContinuation<Void, Never>]
    ] = [:]

    func prepare(
        _ request: AssistantStreamingMarkdownPreparationRequest
    ) async -> PreparedSource? {
        precondition(requests[request.revision] == nil)
        requests[request.revision] = request
        markStarted(request.revision)

        let prepared = await withCheckedContinuation { continuation in
            resultContinuations[request.revision] = continuation
        }

        markReturned(request.revision)
        return prepared
    }

    func waitUntilStarted(_ revision: UInt64) async {
        guard !startedRevisions.contains(revision) else { return }
        await withCheckedContinuation { continuation in
            startedWaiters[revision, default: []].append(continuation)
        }
    }

    func waitUntilReturned(_ revision: UInt64) async {
        guard !returnedRevisions.contains(revision) else { return }
        await withCheckedContinuation { continuation in
            returnedWaiters[revision, default: []].append(continuation)
        }
    }

    func release(_ revision: UInt64) {
        guard let request = requests[revision],
              let continuation = resultContinuations.removeValue(
                  forKey: revision
              ) else {
            preconditionFailure("Revision \(revision) was released before preparation started.")
        }

        continuation.resume(returning: PreparedSource(
            request: request,
            committedTransport: request.content,
            committedContent: request.content,
            snapshot: AssistantStreamingMarkdownSnapshot(
                frozenMarkdown: nil,
                activeMarkdown: request.content
            )
        ))
    }

    private func markStarted(_ revision: UInt64) {
        startedRevisions.insert(revision)
        startedRevisionOrder.append(revision)
        let waiters = startedWaiters.removeValue(forKey: revision) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func markReturned(_ revision: UInt64) {
        returnedRevisions.insert(revision)
        let waiters = returnedWaiters.removeValue(forKey: revision) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }
}
