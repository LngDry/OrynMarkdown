import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

struct AssistantMarkdownNormalizedSourceDiskCacheTests {
    @Test
    func missingEntryReturnsNil() {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)

        #expect(cache.normalizedContent(forSourceContent: "never written") == nil)
    }

    @Test
    func writtenEntryRoundTripsIncludingNonASCIIContent() async throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)
        let source = "# 标题\n\nSome **bold** text with emoji 🎉 and `code`."
        let normalized = "normalized-form"

        cache.insert(normalized, forSourceContent: source)
        try await waitUntil {
            cache.normalizedContent(forSourceContent: source) != nil
        }

        #expect(cache.normalizedContent(forSourceContent: source) == normalized)
    }

    @Test
    func insertReturnsImmediatelyRegardlessOfContentSize() {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)
        let large = String(repeating: "x", count: 200_000)

        let clock = ContinuousClock()
        let elapsed = clock.measure {
            cache.insert(large, forSourceContent: "large-source")
        }

        #expect(elapsed < .milliseconds(20))
    }

    @Test
    func differentSourcesNeverCollideOnLookup() async throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)

        cache.insert("normalized-a", forSourceContent: "source a")
        cache.insert("normalized-b", forSourceContent: "source b")
        try await waitUntil {
            cache.normalizedContent(forSourceContent: "source a") != nil
                && cache.normalizedContent(forSourceContent: "source b") != nil
        }

        #expect(cache.normalizedContent(forSourceContent: "source a") == "normalized-a")
        #expect(cache.normalizedContent(forSourceContent: "source b") == "normalized-b")
    }

    @Test
    func reconcileRemovesOnlyEntriesForSourcesNoLongerPresent() async throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)

        cache.insert("normalized-kept", forSourceContent: "kept message")
        cache.insert("normalized-removed", forSourceContent: "removed message")
        try await waitUntil {
            cache.normalizedContent(forSourceContent: "kept message") != nil
                && cache.normalizedContent(forSourceContent: "removed message") != nil
        }

        try cache.reconcile(validSourceContents: ["kept message"])

        #expect(cache.normalizedContent(forSourceContent: "kept message") == "normalized-kept")
        #expect(cache.normalizedContent(forSourceContent: "removed message") == nil)
    }

    /// The integration point that actually matters: calling the cached
    /// entry point twice with the same content must produce byte-for-byte
    /// identical parse results, whether the second call is served from the
    /// disk cache or (if the write hasn't landed yet) recomputed fresh. This
    /// is the regression the whole "most cautious approach" bar exists for
    /// -- the cache must be provably invisible to parser behavior.
    @Test
    func cachedNormalizationDoesNotChangeParseResult() async throws {
        let content = """
        ## Result

        - First
        - Second

        | A | B |
        | - | - |
        | 1 | 2 |

        ```swift
        print("ready")
        ```

        \\[ x^2 + y^2 = z^2 \\]
        """

        let first = AssistantMarkdownParseRouter.parseCommittedPresentation(content)
        // Give the fire-and-forget disk write from the first call a moment
        // to land, so the second call is exercising the cache-hit path, not
        // coincidentally racing it.
        try await Task.sleep(for: .milliseconds(200))
        let second = AssistantMarkdownParseRouter.parseCommittedPresentation(content)

        #expect(first == second)
        #expect(first.engine == second.engine)
    }

    /// A cacheVersion bump left the old directory behind forever: seven
    /// earlier versions held 125 MB on a 16 Pro next to the current 7 MB.
    @Test
    func maintenanceRemovesEarlierVersionsAndTrimsTheOldestEntries() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appending(path: "markdown-pipeline-v1-old/ab/entry.json")
        try FileManager.default.createDirectory(
            at: old.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(count: 1_000).write(to: old)
        let current = root.appending(
            path: AssistantMarkdownPipeline.cacheVersion,
            directoryHint: .isDirectory
        )
        var written: [URL] = []
        for index in 0..<4 {
            let url = current.appending(path: "c\(index)/entry-\(index).json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(count: 100).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(index * 60))],
                ofItemAtPath: url.path
            )
            written.append(url)
        }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)
        // Limits count what the files take on disk: whole blocks, not the
        // 100 bytes written.
        let block = try diskSize(of: written[0])
        let oldSize = try diskSize(of: old)

        let removed = cache.performMaintenance(
            maximumByteCount: block * 7 / 2,
            trimmedByteCount: block * 2
        )

        #expect(!FileManager.default.fileExists(
            atPath: root.appending(path: "markdown-pipeline-v1-old").path
        ))
        #expect(written.map { FileManager.default.fileExists(atPath: $0.path) }
            == [false, false, true, true])
        #expect(removed == oldSize + 2 * block)
    }

    /// Entries average ~280 bytes, so the byte limit alone let the cache
    /// reach ~190,000 files; past the entry limit the oldest go too.
    @Test
    func maintenanceTrimsTheOldestPastTheEntryLimit() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = root.appending(
            path: AssistantMarkdownPipeline.cacheVersion,
            directoryHint: .isDirectory
        )
        var written: [URL] = []
        for index in 0..<5 {
            let url = current.appending(path: "c\(index)/entry-\(index).json")
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(count: 10).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(index * 60))],
                ofItemAtPath: url.path
            )
            written.append(url)
        }
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)

        cache.performMaintenance(maximumEntryCount: 4, trimmedEntryCount: 2)

        #expect(written.map { FileManager.default.fileExists(atPath: $0.path) }
            == [false, false, false, true, true])
    }

    @Test
    func maintenanceLeavesACacheUnderTheLimitAlone() throws {
        let root = makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root
            .appending(path: AssistantMarkdownPipeline.cacheVersion)
            .appending(path: "aa/entry.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(count: 100).write(to: url)
        let cache = AssistantMarkdownNormalizedSourceDiskCache(rootDirectory: root)

        // A 100-byte entry takes a block on disk; 1 MB is well over that.
        #expect(cache.performMaintenance(
            maximumByteCount: 1_000_000, trimmedByteCount: 500_000
        ) == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    private func diskSize(of url: URL) throws -> Int64 {
        let values = try url.resourceValues(
            forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]
        )
        return Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }

    private func makeTemporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appending(
                path: "AssistantMarkdownNormalizedSourceDiskCacheTests-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            guard clock.now < deadline else {
                Issue.record("Condition did not become true within \(timeout)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
