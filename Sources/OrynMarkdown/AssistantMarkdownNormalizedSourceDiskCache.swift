import CryptoKit
import Foundation
import Synchronization

/// A pure-cache, content-addressed disk store for the output of
/// `AssistantMarkdownParseRouter`'s transport-normalization step.
///
/// The normalizer chain it memoizes
/// (`AssistantMarkdownTransportNormalizer` + `AssistantMarkdownTableNormalizer`
/// + `AssistantMarkdownControlNormalizer`) is several full-text scans over
/// the source string. Its result is a plain, unstyled `String` -- no
/// `NSAttributedString`, no font, no color, no Dynamic Type or color-scheme
/// dependency -- so unlike a rendered section cache, this entry can never go
/// stale relative to the user's display environment. It only ever needs
/// invalidating when the normalizer's own logic changes, which is exactly
/// what namespacing by `AssistantMarkdownPipeline.cacheVersion` gives for
/// free: a version bump makes every old entry unreachable rather than wrong.
///
/// Deliberately excluded from every backup/restore allowlist in
/// `StorageBackupService` -- it is a pure function of an assistant message's
/// own persisted `content`, which is already backed up, so this cache never
/// needs its own coverage.
@_spi(OrynHost) public nonisolated struct AssistantMarkdownNormalizedSourceDiskCache: Sendable {
    /// Stored alongside the normalized string so a hash collision between
    /// two different messages can never serve one message's normalized
    /// output for another's source -- the same collision guard used by
    /// `AssistantMarkdownRenderSectionBox` and
    /// `AssistantCompletedMarkdownPreRenderPlanBox` for their in-memory
    /// caches.
    private struct Entry: Codable {
        let sourceContent: String
        let normalizedContent: String
    }

    /// Upper bound for the current version's entries. Entries are written
    /// per block created during streaming as well as per message, so the
    /// count grows faster than the history (one earlier version, which also
    /// wrote every streamed revision, held 17,746 files). Trimming removes
    /// the least recently written first.
    ///
    /// Bytes are what the entries take on disk, not their content: an entry
    /// averages ~280 bytes but takes a 4 KB block, so a 50 MB content limit
    /// let the cache grow to ~190,000 files and ~750 MB before trimming
    /// (16 Pro, 12-04). The entry count bounds the cost of walking it (the
    /// storage screen, this maintenance) whatever the entries' sizes.
    public static let maximumByteCount: Int64 = 50 * 1_024 * 1_024
    public static let trimmedByteCount: Int64 = 40 * 1_024 * 1_024
    public static let maximumEntryCount = 10_000
    public static let trimmedEntryCount = 8_000

    private let cacheRoot: URL
    private let rootDirectory: URL
    private var fileManager: FileManager { .default }

    /// Where `init()` keeps the cache. The host sets it once at launch,
    /// before anything renders (Oryn: `ApplicationStorageLayout`'s
    /// `normalizedMarkdownDirectory`, which its storage screen and backups
    /// also know about). Setting it is also what turns the cache on: a host
    /// that never sets it gets no disk cache from the renderer
    /// (`hostConfigured` is nil), so the package writes nothing to disk
    /// unless asked. `init()` itself still falls
    /// back to `Caches/NormalizedMarkdown`: everything here can be rebuilt.
    public static var defaultRootDirectory: URL {
        configuredRootDirectory.withLock { $0 } ?? fallbackRootDirectory
    }

    public static func setDefaultRootDirectory(_ directory: URL) {
        configuredRootDirectory.withLock { $0 = directory }
    }

    /// The cache the renderer reads and writes: the one the host turned on
    /// with `setDefaultRootDirectory(_:)`, or none.
    nonisolated static var hostConfigured: Self? {
        configuredRootDirectory.withLock { $0 }.map { Self(rootDirectory: $0) }
    }

    private static let configuredRootDirectory = Mutex<URL?>(nil)
    private static let fallbackRootDirectory = URL.cachesDirectory.appending(
        path: "NormalizedMarkdown",
        directoryHint: .isDirectory
    )

    public init(rootDirectory: URL = Self.defaultRootDirectory) {
        self.cacheRoot = rootDirectory.standardizedFileURL
        self.rootDirectory = rootDirectory
            .appending(
                path: AssistantMarkdownPipeline.cacheVersion,
                directoryHint: .isDirectory
            )
            .standardizedFileURL
    }

    /// Returns the previously-computed normalized form of `sourceContent`,
    /// or nil on a cache miss (including a hash-collision guard failure,
    /// which is treated identically to a miss: the caller recomputes).
    func normalizedContent(forSourceContent sourceContent: String) -> String? {
        let url = fileURL(forSourceContent: sourceContent)
        guard let data = try? Data(
            contentsOf: url,
            options: [.mappedIfSafe]
        ) else { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.sourceContent == sourceContent else {
            return nil
        }
        return entry.normalizedContent
    }

    /// Fire-and-forget by design: this normalizer runs on both the history
    /// cold-start path and the live streaming path, where only a block being
    /// created comes here -- a streamed update of a block (`storesResult:
    /// false`) neither reads nor writes, since its growing source is never
    /// asked for again (before that it was one file per
    /// streamed revision or more). Neither caller may be blocked on a disk
    /// write, so this schedules the write on a detached background task and
    /// returns immediately.
    func insert(_ normalizedContent: String, forSourceContent sourceContent: String) {
        guard !sourceContent.isEmpty else { return }
        let url = fileURL(forSourceContent: sourceContent)
        let fileManager = self.fileManager
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(
                Entry(
                    sourceContent: sourceContent,
                    normalizedContent: normalizedContent
                )
            ) else { return }
            try? fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Deletes every cached entry whose source is not in
    /// `validSourceContents`. Unlike the image thumbnail cache, this is not
    /// wired into a startup maintenance pass: entries are tiny (message text,
    /// not image bytes) and self-isolating by `cacheVersion`, so an orphaned
    /// entry left behind by a deleted message costs bytes, not correctness.
    /// Exposed for a future maintenance pass or explicit storage-health
    /// cleanup rather than solved eagerly here.
    func reconcile(validSourceContents: Set<String>) throws {
        let validKeys = Set(
            validSourceContents.map(Self.cacheKey(forSourceContent:))
        )
        guard let enumerator = fileManager.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey]
            ))?.isRegularFile == true else { continue }
            let key = fileURL.deletingPathExtension().lastPathComponent
            guard !validKeys.contains(key) else { continue }
            try? fileManager.removeItem(at: fileURL)
        }
    }

    /// Bounded upkeep for launch maintenance. A `cacheVersion` bump made the
    /// old directory unreachable but never removed it: on a 16 Pro, seven
    /// earlier versions held 125 MB next to the current 7 MB. Removes every
    /// other version, then trims the current one, oldest first, to
    /// `trimmedByteCount` and `trimmedEntryCount` once it passes either
    /// maximum. Returns the bytes on disk removed.
    @discardableResult
    public func performMaintenance(
        maximumByteCount: Int64 = Self.maximumByteCount,
        trimmedByteCount: Int64 = Self.trimmedByteCount,
        maximumEntryCount: Int = Self.maximumEntryCount,
        trimmedEntryCount: Int = Self.trimmedEntryCount
    ) -> Int64 {
        var removed: Int64 = 0
        let currentVersion = rootDirectory.lastPathComponent
        if let versions = try? fileManager.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: nil
        ) {
            for version in versions
            where version.lastPathComponent != currentVersion {
                removed += Self.byteCount(of: version)
                try? fileManager.removeItem(at: version)
            }
        }

        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .fileSizeKey,
            .totalFileAllocatedSizeKey,
            .contentModificationDateKey
        ]
        guard let enumerator = fileManager.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return removed }
        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = Self.diskSize(values)
            total += size
            entries.append((
                url,
                size,
                values.contentModificationDate ?? .distantPast
            ))
        }
        var count = entries.count
        guard total > maximumByteCount || count > maximumEntryCount else { return removed }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard total > trimmedByteCount || count > trimmedEntryCount else { break }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                total -= entry.size
                count -= 1
                removed += entry.size
            }
        }
        return removed
    }

    /// Removes every entry of every version.
    public func removeAll() throws {
        guard fileManager.fileExists(atPath: cacheRoot.path) else { return }
        try fileManager.removeItem(at: cacheRoot)
    }

    private static func byteCount(of root: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys)
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: keys),
               values.isRegularFile == true {
                total += diskSize(values)
            }
        }
        return total
    }

    /// What a file takes on disk: whole blocks, so a 280-byte entry counts
    /// as 4 KB. Its content length when the volume doesn't say.
    private static func diskSize(_ values: URLResourceValues) -> Int64 {
        Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
    }

    private func fileURL(forSourceContent sourceContent: String) -> URL {
        let key = Self.cacheKey(forSourceContent: sourceContent)
        return rootDirectory
            .appending(
                path: String(key.prefix(2)),
                directoryHint: .isDirectory
            )
            .appending(path: "\(key).json", directoryHint: .notDirectory)
    }

    /// Lowercase hex SHA-256 of the UTF-8 source: the file name, so it must
    /// not change between releases or every entry becomes unreachable.
    private static func cacheKey(forSourceContent sourceContent: String) -> String {
        SHA256.hash(data: Data(sourceContent.utf8)).map {
            String(format: "%02x", $0)
        }.joined()
    }
}
