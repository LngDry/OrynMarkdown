import Foundation
@_spi(OrynHost) @testable import OrynMarkdown
import Testing

/// Nothing painted while an answer streams is taken back. Each source has
/// the shape of a place where a frame showed something the answer did not
/// end with: a lone `*` before italics, a `$` before a formula, a star left
/// by a formula inside bold, an indented `\[` in a list item. Every frame of
/// a one-character stream and of every two-chunk split must be the start of
/// the final text, with display formulas both previewed and held.
@MainActor
struct AssistantStreamingRetractionTests {
    static let sources: [String] = [
        // A lone `*` opening italics.
        #"The rule it keeps: *"pay only for what you use"* and nothing more."#,
        "**Smith, J. (2020).**  \n*Journal of Examples*, 12(3).",
        "> **Brown, A. (1901).**  \n> *The Philosophical Review*, 2.",
        "He did not use the term *principal component analysis* there.",
        "系列文章\n\n---\n\n*本报告基于最新版本整理*。",
        "every sequence has a limit *inside* $X$. How fast is it?",
        // A `$` opening a formula that starts like a price or a list.
        "a constant $0 < q < 1$ such that it holds.",
        "a constant $0 \\le k < 1$ such that it holds.",
        "允许为 $0$ 或 $+\\infty$），比值形式为",
        "若周期是 $2L$，则基频变为",
        "和不超过 $2n$。主定理也是",
        "such that for all $x, y \\in X$, the inequality holds.",
        // A star inside a formula, in bold or before italics.
        "4. **证明 $x^*$ 是不动点：** 压缩映射是连续的。",
        "7. 对新样本 \\(x_*\\)，其低维坐标为 *投影后的向量*。",
        "the point \\(x^*\\) is *fixed* under $T$.",
        // An indented display formula in a list item.
        "- **根判别式**  \n\n  \\[\n  \\limsup_{n\\to\\infty}\\sqrt[n]{|a_n|}\n  \\]\n\n  若极限为 $0$，则收敛。",
        "- **比判别式**  \n\n  若  \n\n  \\[\n  L=\\lim_{n\\to\\infty}\\left|\\frac{a_{n+1}}{a_n}\\right|\n  \\]\n\n  则收敛半径",
        // Prices and stars that are not markup stay visible as they come.
        "It costs $5 per month, or $50 a year.",
        "价格是 $100 美元，另付 $20。",
        "Compute 3*4 = 12 here, and 2 * 5 = 10.",
    ]

    static func normalized(_ text: String) -> String {
        String(text.filter {
            !$0.isWhitespace && $0 != "\u{200B}" && $0 != "\u{2060}" && $0 != "\u{FEFF}"
        })
    }

    static func visible(_ session: AssistantStreamingMarkdownRenderSession) -> String {
        session.renderBlocks.map(block).joined(separator: "\n") + session.displayablePendingLiteralTail
    }

    static func block(_ block: AssistantStreamingMarkdownRenderBlock) -> String {
        if let code = block.stableCode { return code.code }
        if let table = block.stableTable {
            return (table.headers.map { $0.attributedText.string }
                + table.rows.flatMap { row in
                    [row.title.attributedText.string] + row.fields.map { $0.value.attributedText.string }
                }).joined()
        }
        if let list = block.stableUnorderedList { return list.items.map { $0.content.string }.joined(separator: "\n") }
        if let list = block.stableOrderedList { return list.items.map { $0.content.attributedText.string }.joined(separator: "\n") }
        if let quote = block.stableQuote { return quote.lines.map { $0.content.attributedText.string }.joined(separator: "\n") }
        if block.stableDivider { return "—" }
        if let text = block.stableText { return text.attributedText.string }
        return AssistantMarkdownPipeline.renderSectionItems(
            from: block.fallbackMarkdown,
            usesCompletionLayout: false,
            presentationMode: block.presentationMode,
            parseEngine: block.parseEngine
        ).map { section($0.section) }.joined(separator: "\n")
    }

    static func section(_ section: AssistantMarkdownRenderSection) -> String {
        switch section {
        case .text(let text): return text.string
        case .displayMath: return "\u{FFFC}"
        case .unorderedList(let items): return items.map { $0.content.string }.joined(separator: "\n")
        case .orderedList(let items): return items.map { $0.content.string }.joined(separator: "\n")
        case .quote(let lines): return lines.map { $0.content.string }.joined(separator: "\n")
        case .divider: return "—"
        case .code(_, let code): return code
        case .table(let table):
            return (table.headers.map(\.string)
                + table.rows.flatMap { [$0.title.string] + $0.fields.map { $0.value.string } })
                .joined()
        }
    }

    /// Every frame that is not the start of the final text, as
    /// "source | split | shown".
    static func retractions(previews: Bool) async -> [String] {
        var found: [String] = []
        for source in sources {
            let characters = Array(source)
            let finalSession = AssistantStreamingMarkdownRenderSession(
                content: source, isFinal: true, previewsUnfinishedDisplayMath: previews
            )
            let final = normalized(visible(finalSession))
            // One character a step.
            let session = AssistantStreamingMarkdownRenderSession(
                content: "", isFinal: false, previewsUnfinishedDisplayMath: previews
            )
            for count in 1...characters.count {
                session.update(content: String(characters.prefix(count)), isFinal: false)
                let shown = normalized(visible(session))
                if !final.hasPrefix(shown) {
                    found.append("\(source.prefix(24)) | 1-step @\(count) | \(shown.suffix(16)) | final \(final.prefix(40))")
                    break
                }
            }
            // Every two-chunk split.
            for a in 1..<characters.count {
                await Task.yield()
                for b in (a + 1)...characters.count {
                    let split = AssistantStreamingMarkdownRenderSession(
                        content: String(characters.prefix(a)), isFinal: false,
                        previewsUnfinishedDisplayMath: previews
                    )
                    split.update(content: String(characters.prefix(b)), isFinal: false)
                    let shown = normalized(visible(split))
                    if !final.hasPrefix(shown) {
                        found.append("\(source.prefix(24)) | \(a)->\(b) | \(shown.suffix(16)) | final \(final.prefix(40))")
                    }
                }
            }
        }
        return found
    }

    @Test(arguments: [true, false])
    func streamedTextOnlyGrows(previews: Bool) async {
        let found = await Self.retractions(previews: previews)
        var bySource: [String: (count: Int, first: String)] = [:]
        for line in found {
            let key = String(line.prefix(24))
            bySource[key, default: (0, line)].count += 1
        }
        for (key, value) in bySource.sorted(by: { $0.key < $1.key }) {
            print("RETRACT[\(previews)] \(value.count)x \(key) :: \(value.first)")
        }
        #expect(found.isEmpty, "\(found.count) frames taken back")
    }
}
