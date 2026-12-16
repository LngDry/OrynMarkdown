#if DEBUG || ORYN_PERF_DRIVER
import Foundation

/// Device instrumentation: how many Markdown text views an
/// open builds and what they cost. Sampling gives time, not call counts, and
/// BUILD -- the largest segment of opening a conversation -- has no frame
/// commit of its own, so the counters are the only way to see the shape of it.
///
/// `ORYN_MD_TEXTVIEW=nopool` turns `AssistantMarkdownTextViewPool` off so the
/// pool can be A/B-ed inside one binary. Anything else, including not setting
/// it, is the shipped path.
@MainActor
@_spi(OrynHost) public enum AssistantMarkdownTextViewInstrumentation {
    public static let isPoolDisabled =
        ProcessInfo.processInfo.environment["ORYN_MD_TEXTVIEW"] == "nopool"

    /// `ORYN_MD_BLOCKS=<n>` mounts only the last n blocks of each answer --
    /// the end is what an open shows, since it lands at the newest message.
    /// Not a feature: the answer is genuinely truncated. It is the only way to
    /// measure what BUILD costs *per block*, i.e. what mounting just the
    /// visible part of a page would buy (BUILD tracks the
    /// number of text views, not the amount of content).
    static let sectionLimit: Int? = ProcessInfo.processInfo
        .environment["ORYN_MD_BLOCKS"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }

    /// `ORYN_MD_TURNS=<n>` mounts only the last n messages of the thread, by
    /// clamping the page window. `ORYN_MD_BLOCKS` truncates each message on
    /// its own, so a thread whose blocks are spread over many turns keeps all
    /// of them; this is the conversation-wide lever, and the one the real page
    /// budget (`ChatHistoryLoadWindowResolver.pageWindow`) already pulls.
    static let turnLimit: Int? = ProcessInfo.processInfo
        .environment["ORYN_MD_TURNS"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }

    public static func clampedFirstVisibleIndex(_ index: Int, messageCount: Int) -> Int {
        guard let turnLimit else { return index }
        return max(index, messageCount - turnLimit)
    }

    static func limited<Item>(_ items: [Item]) -> [Item] {
        guard let sectionLimit else { return items }
        return Array(items.suffix(sectionLimit))
    }

    private(set) static var created = 0
    private(set) static var reused = 0
    private(set) static var nanoseconds: UInt64 = 0

    /// Two clock reads per view. At the counts involved (tens per open) that
    /// is far below the 1 ms sampling floor these numbers explain.
    static func begin() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func end(_ start: UInt64) {
        nanoseconds &+= DispatchTime.now().uptimeNanoseconds &- start
    }

    static func countCreation() {
        created += 1
    }

    static func countReuse() {
        reused += 1
    }

    public static func reset() {
        created = 0
        reused = 0
        nanoseconds = 0
    }

    public static func snapshot() -> (created: Int, reused: Int, microseconds: Int) {
        (created, reused, Int(nanoseconds / 1_000))
    }
}
#endif
