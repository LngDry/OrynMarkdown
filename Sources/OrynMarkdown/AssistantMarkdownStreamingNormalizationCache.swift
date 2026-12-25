import Foundation
import OSLog

/// Transport normalization for streaming revisions, without re-normalizing
/// the whole answer on every revision.
///
/// Both the session projection and the ledger normalized the full text of
/// every streamed revision, so a revision's main-thread cost grew with the
/// answer: about 1.8 ms per thousand characters on the 16 Pro, 30 ms a
/// revision at 16k characters. A streamed answer only grows, so this keeps
/// the normalized form of a prefix that ends at a blank line and normalizes
/// only what follows it.
///
/// The twelve passes of `AssistantMarkdownTransportNormalizer` are not
/// changed, and nothing here reasons about them. A prefix is kept only when
///
/// - it ends at a blank line, the whole next line has arrived and starts at
///   column zero (a pass may read that line: a bare `1.` is dropped when a
///   bullet follows), that line ends any list before it (a fence or a display
///   formula does not, and an item after it may still be nested), and no code
///   fence, `$$`, `\[`, `\(` or `\begin` is
///   open in it, and
/// - normalizing the whole text, as before, produced exactly the normalized
///   tail after the normalized prefix, byte for byte, at the revision that
///   keeps it.
///
/// Anything else normalizes the whole text, which is the old behaviour. The
/// final revision never comes here, so a completed answer and a reopen are
/// normalized exactly as before.
nonisolated enum AssistantMarkdownStreamingNormalizationCache {
    enum Variant: Hashable, Sendable {
        /// `normalizeAppendOnlyTailPreservingMarkdownDelimiters`: the session
        /// projection, without delimiter-free formula inference.
        case appendOnlyTail
        /// `normalizePreservingMarkdownDelimiters`: the ledger's pass.
        case preservingDelimiters
    }

    /// How far the tail may grow past the kept prefix before a longer prefix
    /// is tried, in UTF-8 bytes (about 1,400 CJK or 4,000 Latin characters).
    /// Each attempt normalizes the whole text once, as every revision did.
    static let advanceThresholdBytes = 4_096

    private struct Entry {
        let variant: Variant
        let rawPrefix: String
        let normalizedPrefix: String
        var lastUse: UInt64
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var entries: [Entry] = []
        var clock: UInt64 = 0
        /// Content length at the last attempt that found or kept nothing,
        /// so a failing text is not retried on every revision.
        var lastFailedAttemptBytes: [Variant: Int] = [:]
        var reuses = 0
        var advances = 0
        var refusedAdvances = 0
        var mismatches = 0
    }

    private static let storage = Storage()
    private static let capacity = 8

    static func normalize(_ content: String, variant: Variant) -> String {
        let kept = longestKeptPrefix(of: content, variant: variant)
        let keptBytes = kept?.rawPrefix.utf8.count ?? 0
        let tail = keptBytes == 0 ? content : suffix(of: content, afterUTF8Offset: keptBytes)
        let normalized: String
        if let kept {
            normalized = kept.normalizedPrefix + base(tail, variant: variant)
            storage.lock.withLock { storage.reuses += 1 }
        } else {
            normalized = base(content, variant: variant)
        }

        guard tail.utf8.count >= advanceThresholdBytes,
              shouldAttempt(contentBytes: content.utf8.count, variant: variant) else {
            return verifiedInDebug(normalized, content: content, variant: variant)
        }
        guard let cut = candidateCut(in: content, after: keptBytes) else {
            recordFailedAttempt(contentBytes: content.utf8.count, variant: variant)
            return verifiedInDebug(normalized, content: content, variant: variant)
        }
        // Keep a longer prefix only if the whole-text normalization -- the
        // old per-revision result, returned for this revision -- ends with
        // the normalized new tail.
        let whole = kept == nil ? normalized : base(content, variant: variant)
        let newTail = base(suffix(of: content, afterUTF8Offset: cut), variant: variant)
        guard AssistantMarkdownUTF8.hasSuffix(whole, newTail) else {
            storage.lock.withLock { storage.refusedAdvances += 1 }
            recordFailedAttempt(contentBytes: content.utf8.count, variant: variant)
            return whole
        }
        let normalizedPrefix = String(
            decoding: whole.utf8.prefix(whole.utf8.count - newTail.utf8.count),
            as: UTF8.self
        )
        store(Entry(
            variant: variant,
            rawPrefix: String(decoding: content.utf8.prefix(cut), as: UTF8.self),
            normalizedPrefix: normalizedPrefix,
            lastUse: 0
        ))
        return whole
    }

    // MARK: - Kept prefixes

    private static func shouldAttempt(contentBytes: Int, variant: Variant) -> Bool {
        storage.lock.withLock {
            guard let failed = storage.lastFailedAttemptBytes[variant] else { return true }
            return contentBytes < failed || contentBytes >= failed + 1_024
        }
    }

    private static func recordFailedAttempt(contentBytes: Int, variant: Variant) {
        storage.lock.withLock {
            storage.lastFailedAttemptBytes[variant] = contentBytes
        }
    }

    private static func longestKeptPrefix(
        of content: String,
        variant: Variant
    ) -> Entry? {
        storage.lock.withLock {
            var best: Int?
            for index in storage.entries.indices {
                let entry = storage.entries[index]
                guard entry.variant == variant,
                      entry.rawPrefix.utf8.count <= content.utf8.count,
                      best.map({ entry.rawPrefix.utf8.count > storage.entries[$0].rawPrefix.utf8.count }) ?? true,
                      AssistantMarkdownUTF8.hasPrefix(content, entry.rawPrefix) else {
                    continue
                }
                best = index
            }
            guard let best else { return nil }
            storage.clock += 1
            storage.entries[best].lastUse = storage.clock
            return storage.entries[best]
        }
    }

    private static func store(_ entry: Entry) {
        storage.lock.withLock {
            storage.clock += 1
            var entry = entry
            entry.lastUse = storage.clock
            // A longer prefix of the same text replaces the one it extends.
            storage.entries.removeAll { existing in
                existing.variant == entry.variant
                    && AssistantMarkdownUTF8.hasPrefix(entry.rawPrefix, existing.rawPrefix)
            }
            if storage.entries.count >= capacity,
               let oldest = storage.entries.indices.min(by: {
                   storage.entries[$0].lastUse < storage.entries[$1].lastUse
               }) {
                storage.entries.remove(at: oldest)
            }
            storage.entries.append(entry)
            storage.advances += 1
        }
    }

    // MARK: - Where a prefix may end

    /// The UTF-8 offset just past the last blank line whose whole next line
    /// has arrived, starts at column zero and follows a prefix with nothing
    /// open; nil when none of the last four such lines past `minimum` does.
    static func candidateCut(in content: String, after minimum: Int) -> Int? {
        let bytes = Array(content.utf8)
        var index = bytes.count - 1
        var tried = 0
        while index > minimum + 1, tried < 4 {
            // `index` is the first byte of a line whose previous line is blank.
            if bytes[index - 1] == 0x0A, bytes[index - 2] == 0x0A,
               bytes[index] != 0x0A, bytes[index] != 0x20, bytes[index] != 0x09,
               !AssistantMarkdownTransportNormalizer.mayBelongToItemFromTheMargin(
                   String(decoding: bytes[index...].prefix(3), as: UTF8.self)
               ),
               bytes[index...].contains(0x0A) {
                tried += 1
                let prefix = String(decoding: bytes[..<index], as: UTF8.self)
                if isClosed(prefix) { return index }
            }
            index -= 1
        }
        return nil
    }

    /// No code fence, display formula, `\(` or environment is open at the
    /// end of `prefix`, counting only outside code fences.
    static func isClosed(_ prefix: String) -> Bool {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var dollarPairs = 0
        var balance = [0, 0, 0]
        for line in prefix.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) || fence.isInsideCodeFence { continue }
            // `\\[4pt]` is a TeX line break with spacing, not `\[`.
            let line = line.replacingOccurrences(of: #"\\"#, with: "")
            dollarPairs += line.components(separatedBy: "$$").count - 1
            balance[0] += occurrences(of: #"\["#, in: line) - occurrences(of: #"\]"#, in: line)
            balance[1] += occurrences(of: #"\("#, in: line) - occurrences(of: #"\)"#, in: line)
            balance[2] += occurrences(of: #"\begin{"#, in: line) - occurrences(of: #"\end{"#, in: line)
        }
        return !fence.isInsideCodeFence
            && dollarPairs.isMultiple(of: 2)
            && balance.allSatisfy { $0 == 0 }
    }

    private static func occurrences(of needle: String, in line: String) -> Int {
        line.components(separatedBy: needle).count - 1
    }

    private static func suffix(of content: String, afterUTF8Offset offset: Int) -> String {
        String(decoding: content.utf8.dropFirst(offset), as: UTF8.self)
    }

    private static func base(_ content: String, variant: Variant) -> String {
        switch variant {
        case .appendOnlyTail:
            AssistantMarkdownTransportNormalizer
                .normalizeAppendOnlyTailPreservingMarkdownDelimiters(content)
        case .preservingDelimiters:
            AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(content)
        }
    }

    // MARK: - Diagnostics

    struct Counters: Equatable {
        let reuses: Int
        let advances: Int
        let refusedAdvances: Int
        /// Only counted while `verifiesEveryRevision` is on.
        let mismatches: Int
    }

    static var counters: Counters {
        storage.lock.withLock {
            Counters(
                reuses: storage.reuses,
                advances: storage.advances,
                refusedAdvances: storage.refusedAdvances,
                mismatches: storage.mismatches
            )
        }
    }

    #if DEBUG
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "LLMClient",
        category: "MarkdownRender"
    )
    /// Also normalize the whole text on every revision, count and log any
    /// difference and return the whole. Tests turn it on; a Debug build on a
    /// device turns it on with `ORYN_MD_NORMALIZATION_CHECK=1` for a soak.
    nonisolated(unsafe) static var verifiesEveryRevision =
        ProcessInfo.processInfo.environment["ORYN_MD_NORMALIZATION_CHECK"] == "1"
    #endif

    private static func verifiedInDebug(
        _ normalized: String,
        content: String,
        variant: Variant
    ) -> String {
        #if DEBUG
        if verifiesEveryRevision {
            let whole = base(content, variant: variant)
            if !AssistantMarkdownUTF8.isEqual(whole, normalized) {
                storage.lock.withLock { storage.mismatches += 1 }
                logger.fault("Incremental normalization differed from the whole text (\(content.utf8.count, privacy: .public) bytes); returning the whole.")
                return whole
            }
        }
        #endif
        return normalized
    }
}
