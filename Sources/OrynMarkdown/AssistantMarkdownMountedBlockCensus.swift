#if DEBUG
import Foundation

/// How many Markdown blocks are mounted right now, summed over every block
/// stack that is on screen.
///
/// Counted rather than derived, because the question is what SwiftUI is
/// actually holding. Per-frame cost tracks view-graph nodes, and inside a page
/// the node count is the block count -- but the fold's budget is denominated in
/// characters, and a block runs from a 25pt heading to a 228pt paragraph, so
/// 6,000 characters can be ten blocks or two hundred. This column is what makes
/// that ratio visible in a real conversation.
@MainActor
@_spi(OrynHost) public final class AssistantMarkdownMountedBlockCensus {
    public static let shared = AssistantMarkdownMountedBlockCensus()

    /// The chat page's geometry trace reads the census, so it records under
    /// the same switch (`ChatMatrixGeometryTrace.isEnabled`).
    let isEnabled = ProcessInfo.processInfo
        .environment["ORYN_GEOMETRY_TRACE"] == "1"
    private var talliesByStack: [UUID: AssistantMarkdownBlockKindTally] = [:]

    private init() {}

    public var tally: AssistantMarkdownBlockKindTally {
        talliesByStack.values.reduce(into: AssistantMarkdownBlockKindTally()) {
            $0.add($1)
        }
    }

    func report(_ tally: AssistantMarkdownBlockKindTally, for stack: UUID) {
        guard isEnabled else { return }
        talliesByStack[stack] = tally
    }

    func retire(_ stack: UUID) {
        talliesByStack.removeValue(forKey: stack)
    }
}

/// The mounted blocks split by what each one renders as.
///
/// The question this answers: consecutive plain-text blocks are one
/// `MarkdownSelectableTextView`, one SwiftUI node and one `ForEach` element
/// each, and merging a run of them into a single attributed string would cut
/// the node count without changing a pixel. Whether that is worth doing depends
/// entirely on how much of a real document is plain text, which nobody has
/// counted. A list contributes its rows too, since each row is its own element.
@_spi(OrynHost) public struct AssistantMarkdownBlockKindTally: Equatable {
    var text = 0
    /// Text blocks whose predecessor is also a text block -- which is exactly
    /// the number of nodes a merge would remove, rather than a guess derived
    /// from how many text blocks there are. The ratio cannot answer this: 124
    /// text blocks among 93 others save 122 nodes if the others are clustered
    /// and none at all if they alternate.
    var mergeableText = 0
    var longestTextRun = 0
    var lists = 0
    var listRows = 0
    var rule = 0
    var quote = 0
    var code = 0
    var table = 0
    var fallback = 0
    /// What the blocks that reach `AssistantFormattedTextView` -- the 2,097
    /// line renderer, a whole Markdown pipeline per block -- actually are.
    var fallbackHeading = 0
    var fallbackMath = 0
    var fallbackImage = 0
    var fallbackRule = 0
    var fallbackOther = 0

    var blocks: Int {
        text + lists + rule + quote + code + table + fallback
    }

    mutating func add(_ other: AssistantMarkdownBlockKindTally) {
        text += other.text
        mergeableText += other.mergeableText
        longestTextRun = max(longestTextRun, other.longestTextRun)
        lists += other.lists
        listRows += other.listRows
        rule += other.rule
        quote += other.quote
        code += other.code
        table += other.table
        fallback += other.fallback
        fallbackHeading += other.fallbackHeading
        fallbackMath += other.fallbackMath
        fallbackImage += other.fallbackImage
        fallbackRule += other.fallbackRule
        fallbackOther += other.fallbackOther
    }

    /// `t` text with `m` of them mergeable and `run` the longest run, `l`
    /// lists and their rows, `c` code, `q` quote, `tb` table, `f` fallback
    /// split into heading / math / image / rule / other.
    public var summary: String {
        "blocks=\(blocks) t=\(text) m=\(mergeableText) run=\(longestTextRun)"
            + " l=\(lists)/\(listRows)r hr=\(rule) c=\(code) q=\(quote)"
            + " tb=\(table)"
            + " f=\(fallback)(h\(fallbackHeading) x\(fallbackMath)"
            + " i\(fallbackImage) r\(fallbackRule) o\(fallbackOther))"
    }
}
#endif
