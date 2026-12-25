import Foundation
import UIKit

nonisolated enum AssistantMarkdownRenderSection {
    case text(NSAttributedString)
    case displayMath(latex: String, fallback: AssistantDisplayMathFallbackText)
    case unorderedList([AssistantUnorderedListRenderItem])
    case orderedList([AssistantOrderedListRenderItem])
    case quote([AssistantQuoteRenderLine])
    case divider
    case code(language: String?, code: String)
    case table(AssistantMarkdownTableRenderModel)
}

/// A display formula's Unicode text: what shows when SwiftMath cannot draw
/// it, and what VoiceOver reads. Built on first use, once.
///
/// It used to be built with the section. Writing matrices, scripts and
/// fractions out as Unicode is most of what a streamed display formula
/// costs, and the formula being written is a new section on every token, so
/// it ran on the main thread for text almost never shown: 375 of 700 ms of
/// the long main-thread stretches in a Release formula answer on the 16 Pro.
nonisolated final class AssistantDisplayMathFallbackText: @unchecked Sendable {
    let latex: String
    private let lock = NSLock()
    private var rendered: NSAttributedString?

    init(latex: String) {
        self.latex = latex
    }

    var attributedText: NSAttributedString {
        lock.lock()
        defer { lock.unlock() }
        if let rendered {
            return rendered
        }
        let text = AssistantMarkdownAttributedTextRenderer.renderDisplayMath(latex)
        rendered = text
        return text
    }

    var isBuilt: Bool {
        lock.lock()
        defer { lock.unlock() }
        return rendered != nil
    }

    var string: String {
        attributedText.string
    }
}

nonisolated struct AssistantMarkdownRenderSectionItem: Identifiable {
    let id: String
    let section: AssistantMarkdownRenderSection
    let spacingRole: AssistantMarkdownBlockSpacingRole
}

nonisolated struct AssistantOrderedListRenderItem {
    let number: Int
    let content: NSAttributedString
    let indentationLevel: Int
}

nonisolated struct AssistantUnorderedListRenderItem {
    let content: NSAttributedString
    let indentationLevel: Int
    let taskState: AssistantMarkdownTaskState?
    let presentation: AssistantUnorderedListItemPresentation
}

/// A root list row together with the semantically nested rows that belong to
/// it. Markdown represents card bodies and their child bullets in one flat
/// array plus indentation. Keeping that flat representation in the view made
/// child rows escape the rounded card and appear as an unrelated dot list.
nonisolated struct AssistantUnorderedListRenderGroup {
    let root: AssistantUnorderedListRenderItem
    let descendants: [AssistantUnorderedListRenderItem]

    var rendersCardContainer: Bool {
        switch root.presentation {
        case .fieldCard, .plainCard, .sectionLabel:
            return true
        case .bullet:
            return false
        }
    }
}

enum AssistantUnorderedListRenderGroupResolver {
    nonisolated static func groups(
        from items: [AssistantUnorderedListRenderItem]
    ) -> [AssistantUnorderedListRenderGroup] {
        var result: [AssistantUnorderedListRenderGroup] = []
        var index = 0

        while index < items.count {
            let root = items[index]
            var end = index + 1
            while end < items.count,
                  items[end].indentationLevel > root.indentationLevel {
                end += 1
            }

            result.append(
                AssistantUnorderedListRenderGroup(
                    root: root,
                    descendants: Array(items[(index + 1)..<end])
                )
            )
            index = end
        }

        return result
    }
}

nonisolated enum AssistantUnorderedListItemPresentation {
    case bullet
    case plainCard
    case sectionLabel(String)
    case fieldCard(label: String, value: NSAttributedString)
}

nonisolated struct AssistantQuoteRenderLine {
    let content: NSAttributedString
    let indentationLevel: Int
}

nonisolated struct AssistantMarkdownTableRenderModel {
    let headers: [NSAttributedString]
    let rows: [AssistantMarkdownTableRenderRow]
    /// Only the comparison layout has columns; empty otherwise.
    let columns: AssistantComparisonTableColumns
    /// What the table was drawn from, for copying it.
    let source: AssistantMarkdownSettledTable

    var usesComparisonLayout: Bool {
        Self.usesComparisonLayout(columnCount: headers.count)
    }

    /// Header width is stable as soon as the table divider arrives. Do not
    /// let a partially streamed data row switch the entire card between
    /// comparison and field layouts.
    ///
    /// Only this layout has columns, so only it follows the divider's
    /// alignment; a two-column table is a list of labelled fields.
    static func usesComparisonLayout(columnCount: Int) -> Bool {
        columnCount >= 3
    }
}

nonisolated struct AssistantMarkdownTableRenderRow {
    let title: NSAttributedString
    let fields: [AssistantMarkdownTableRenderField]
}

nonisolated struct AssistantMarkdownTableRenderField {
    let label: String?
    let value: NSAttributedString
}

nonisolated final class AssistantMarkdownRenderSectionBox {
    /// The exact source the cache key's fingerprint was computed from.
    /// Required because the key itself is only a fingerprint: this lets a
    /// lookup confirm it isn't serving another message's blocks on a hash
    /// collision.
    let content: String
    let items: [AssistantMarkdownRenderSectionItem]

    var sections: [AssistantMarkdownRenderSection] {
        items.map(\.section)
    }

    nonisolated init(content: String, items: [AssistantMarkdownRenderSectionItem]) {
        self.content = content
        self.items = items
    }
}

final class AssistantMarkdownRenderCache {
    nonisolated static let shared = AssistantMarkdownRenderCache()

    nonisolated(unsafe) private let cache = NSCache<NSString, AssistantMarkdownRenderSectionBox>()

    nonisolated private init() {
        // One entry per *block*, not per message: `standaloneRender` renders a
        // single render block through this same cache, so a 190-block answer
        // alone overflowed the old 160-entry limit and evicted every other
        // page -- and then its own later blocks evicted its earlier ones. A
        // device trace of ordinary history browsing recorded 2,026 evicted
        // misses against only 493 distinct contents: each one re-parsed about
        // four times.
        //
        // The cost limit was never the binding constraint (264 KB evicted
        // against a 5 MB budget), so the count is what had to move. It is not
        // removed outright because `cost` counts source bytes while an entry
        // holds parsed attributed strings, which are far larger -- the count
        // limit is the backstop for that under-accounting.
        cache.countLimit = 2_000
        cache.totalCostLimit = 5_000_000
    }

    nonisolated func sections(
        forNormalizedContent content: String,
        usesCompletionLayout: Bool,
        presentationMode: AssistantMarkdownPresentationMode,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        storesResult: Bool = true
    ) -> [AssistantMarkdownRenderSection] {
        sectionItems(
            forNormalizedContent: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine,
            storesResult: storesResult
        ).map(\.section)
    }

    /// - Parameter storesResult: whether a computed result is worth keeping.
    ///   Pass `false` for content that is still growing: a streaming block is
    ///   re-rendered on every revision, and since the markdown grows, each
    ///   revision is a different string and so a different key. Those entries
    ///   are never read back -- the next revision asks for a different one --
    ///   yet they evict entries that would be. Measured: one
    ///   streamed answer produced 1,113 parses; storing all of them filled the
    ///   2,000-entry cache in under two answers, and storing only the block
    ///   creations (43) takes about forty-seven.
    ///
    ///   Those 43 are not themselves useful: a block is created holding
    ///   whatever partial markdown it had at that moment, which is superseded
    ///   too. What makes the cache earn its keep is the *history* mount, where
    ///   a fresh session creates every block from the message's final content
    ///   and stores that. So a streamed answer now contributes ~43 dead
    ///   entries instead of ~1,113, and the first later re-open of it pays one
    ///   miss per block before hitting from then on.
    ///
    ///   The same goes for the normalized source's disk cache underneath:
    ///   `false` neither reads nor writes it.
    nonisolated func sectionItems(
        forNormalizedContent content: String,
        usesCompletionLayout: Bool,
        presentationMode: AssistantMarkdownPresentationMode,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        storesResult: Bool = true
    ) -> [AssistantMarkdownRenderSectionItem] {
        let key = AssistantMarkdownPipeline.cacheKey(
            forNormalizedContent: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine
        )
        if let cached = cache.object(forKey: key), cached.content == content {
            return cached.items
        }

        let blocks = AssistantMarkdownPipeline.parseCommittedPresentationBlocks(
            from: content,
            parseEngine: parseEngine,
            usesDiskCache: storesResult
        )
        let completionBlocks = usesCompletionLayout && presentationMode == .completed
            ? AssistantMarkdownCompletionBlockNormalizer.normalize(blocks)
            : blocks
        let items = AssistantMarkdownRenderSectionBuilder.sectionItems(
            from: AssistantMarkdownPresentationPlanner.plan(
                completionBlocks,
                mode: usesCompletionLayout ? presentationMode : .streaming
            )
        )
        if storesResult {
            cache.setObject(
                AssistantMarkdownRenderSectionBox(content: content, items: items),
                forKey: key,
                cost: content.utf8.count
            )
        }
        return items
    }

}

enum AssistantMarkdownRenderSectionBuilder {
    nonisolated static func sections(from blocks: [AssistantMarkdownBlock]) -> [AssistantMarkdownRenderSection] {
        sectionItems(from: blocks).map(\.section)
    }

    nonisolated static func sectionItems(
        from blocks: [AssistantMarkdownBlock]
    ) -> [AssistantMarkdownRenderSectionItem] {
        var items: [AssistantMarkdownRenderSectionItem] = []
        var occurrenceCounts: [String: Int] = [:]

        for block in blocks {
            let section = section(from: block)
            let baseID = "\(stableFingerprint(for: block)):\(kindName(for: section))"
            let occurrence = occurrenceCounts[baseID, default: 0]
            occurrenceCounts[baseID] = occurrence + 1
            items.append(AssistantMarkdownRenderSectionItem(
                id: "\(baseID):\(occurrence)",
                section: section,
                spacingRole: spacingRole(for: block)
            ))
        }

        return items
    }

    nonisolated private static func spacingRole(
        for block: AssistantMarkdownBlock
    ) -> AssistantMarkdownBlockSpacingRole {
        switch block {
        case .heading, .richHeading:
            return .heading
        case .divider:
            return .divider
        default:
            return .content
        }
    }

    nonisolated private static func section(
        from block: AssistantMarkdownBlock
    ) -> AssistantMarkdownRenderSection {
        switch block {
            case .unorderedList(let items):
                let renderItems = items.map { item in
                    let content = AssistantMarkdownAttributedTextRenderer.renderListBodyLine(item.content)
                    return AssistantUnorderedListRenderItem(
                        content: content,
                        indentationLevel: item.indentationLevel,
                        taskState: item.taskState,
                        presentation: AssistantUnorderedListItemPresentationResolver.resolve(
                            content: content,
                            taskState: item.taskState
                        )
                    )
                }
                return .unorderedList(
                    AssistantUnorderedListCardRunResolver.normalize(renderItems)
                )
            case .orderedList(let items):
                return .orderedList(items.map { item in
                    AssistantOrderedListRenderItem(
                        number: item.number,
                        content: AssistantMarkdownAttributedTextRenderer.renderListBodyLine(item.content),
                        indentationLevel: item.indentationLevel
                    )
                })
            case .displayMath(let latex):
                return .displayMath(
                    latex: latex,
                    fallback: AssistantDisplayMathFallbackText(latex: latex)
                )
            case .quote(let lines):
                return .quote(lines.map { line in
                    AssistantQuoteRenderLine(
                        content: AssistantMarkdownAttributedTextRenderer.renderQuoteLine(line.content),
                        indentationLevel: line.indentationLevel
                    )
                })
            case .divider:
                return .divider
            case .code(let language, let code):
                return .code(language: language, code: code)
            case .table(let table):
                return .table(tableRenderModel(from: table))
            default:
                return .text(AssistantMarkdownAttributedTextRenderer.render([block]))
            }
    }

    nonisolated private static func kindName(
        for section: AssistantMarkdownRenderSection
    ) -> String {
        switch section {
        case .text: "text"
        case .displayMath: "display-math"
        case .unorderedList: "unordered-list"
        case .orderedList: "ordered-list"
        case .quote: "quote"
        case .divider: "divider"
        case .code: "code"
        case .table: "table"
        }
    }

    nonisolated private static func stableFingerprint(
        for block: AssistantMarkdownBlock
    ) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in String(reflecting: block).utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    nonisolated private static func tableRenderModel(
        from table: AssistantMarkdownTable
    ) -> AssistantMarkdownTableRenderModel {
        let columnCount = max(
            table.headers.count,
            table.rows.map(\.cells.count).max() ?? 0
        )
        let paddedHeaders = (0..<columnCount).map { index -> [AssistantMarkdownInline] in
            table.headers.indices.contains(index) ? table.headers[index] : []
        }

        func textAlignment(ofColumn column: Int) -> NSTextAlignment {
            guard AssistantMarkdownTableRenderModel
                    .usesComparisonLayout(columnCount: columnCount),
                  table.columnAlignments.indices.contains(column) else {
                return .natural
            }
            switch table.columnAlignments[column] {
            case .center: return .center
            case .right: return .right
            case .left, nil: return .natural
            }
        }

        let headers = paddedHeaders.enumerated().map { column, header in
            AssistantMarkdownAttributedTextRenderer.renderTableTitleLine(
                header,
                alignment: textAlignment(ofColumn: column)
            )
        }

        return AssistantMarkdownTableRenderModel(
            headers: headers,
            rows: table.rows.map { row in
                let paddedCells = (0..<columnCount).map { index -> [AssistantMarkdownInline] in
                    row.cells.indices.contains(index) ? row.cells[index] : []
                }
                let titleCell = paddedCells.first ?? []
                let fields = paddedCells.dropFirst().enumerated().map { offset, cell in
                    let headerIndex = offset + 1
                    let headerText = AssistantMarkdownInlineParser.renderText(
                        paddedHeaders[headerIndex]
                    )
                    return AssistantMarkdownTableRenderField(
                        label: headerText.isEmpty ? nil : headerText,
                        value: AssistantMarkdownAttributedTextRenderer.renderTableFieldLine(
                            cell,
                            alignment: textAlignment(ofColumn: headerIndex)
                        )
                    )
                }

                return AssistantMarkdownTableRenderRow(
                    title: AssistantMarkdownAttributedTextRenderer.renderTableTitleLine(
                        titleCell,
                        alignment: textAlignment(ofColumn: 0)
                    ),
                    fields: fields
                )
            },
            columns: AssistantMarkdownTableRenderModel
                .usesComparisonLayout(columnCount: columnCount)
                ? AssistantComparisonTableColumns(
                    headers: headers,
                    alignments: headers.indices.map(textAlignment(ofColumn:))
                )
                : AssistantComparisonTableColumns(columns: []),
            source: AssistantMarkdownSettledTable(table)
        )
    }
}

/// Markdown list syntax has one stable visual owner: the list itself.
///
/// Earlier versions inferred cards from `- **Label:** value`. That guess could
/// not remain append-only: later siblings could turn an already-visible bullet
/// run into cards, and nested rows produced a card/bullet mixture inside one
/// outline. Keep the compatibility resolver as a single canonicalization
/// point, but never promote Markdown list items to another container type.
enum AssistantUnorderedListCardRunResolver {
    nonisolated static func normalize(
        _ items: [AssistantUnorderedListRenderItem]
    ) -> [AssistantUnorderedListRenderItem] {
        return items.map { item in
            AssistantUnorderedListRenderItem(
                content: item.content,
                indentationLevel: item.indentationLevel,
                taskState: item.taskState,
                presentation: .bullet
            )
        }
    }
}

enum AssistantUnorderedListItemPresentationResolver {
    nonisolated static func resolve(
        content: NSAttributedString,
        taskState: AssistantMarkdownTaskState?
    ) -> AssistantUnorderedListItemPresentation {
        guard taskState == nil,
              let emphasizedRange = leadingEmphasizedRange(in: content) else {
            return .bullet
        }

        guard let separatorRange = explicitLabelSeparatorRange(
            in: content,
            emphasizedRange: emphasizedRange
        ) else {
            return .bullet
        }

        let source = content.string as NSString
        let emphasizedLabel = source.substring(with: emphasizedRange)
        let label = emphasizedLabel
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "：:")
            ))
        guard isFieldLabel(label) else {
            return .bullet
        }

        let valueStart = NSMaxRange(separatorRange)
        let valueRange = NSRange(
            location: valueStart,
            length: max(0, content.length - valueStart)
        )
        let value = trimmedAttributedSubstring(content, range: valueRange)
        guard value.length > 0 else {
            // A label without a value is still a Markdown list item. Removing
            // its marker turns ordinary outlines into a stack of fake
            // headings and changes the document hierarchy.
            return .bullet
        }

        return .fieldCard(label: label, value: value)
    }

    /// A card is an opt-in extension, not a guess based on later prose. Accept
    /// only `**label：** value` or `**label**：value`; a colon farther into the
    /// narrative must leave the row as an ordinary Markdown bullet.
    nonisolated private static func explicitLabelSeparatorRange(
        in content: NSAttributedString,
        emphasizedRange: NSRange
    ) -> NSRange? {
        let source = content.string as NSString
        let emphasizedText = source.substring(with: emphasizedRange) as NSString
        if emphasizedText.length > 0 {
            let lastLocation = emphasizedText.length - 1
            let lastCharacter = emphasizedText.character(at: lastLocation)
            if lastCharacter == 58 || lastCharacter == 0xFF1A {
                return NSRange(
                    location: emphasizedRange.location + lastLocation,
                    length: 1
                )
            }
        }

        var location = NSMaxRange(emphasizedRange)
        while location < source.length,
              let scalar = UnicodeScalar(source.character(at: location)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            location += 1
        }
        guard location < source.length else { return nil }
        let character = source.character(at: location)
        guard character == 58 || character == 0xFF1A else { return nil }
        return NSRange(location: location, length: 1)
    }

    nonisolated private static func leadingEmphasizedRange(
        in content: NSAttributedString
    ) -> NSRange? {
        guard content.length > 0 else {
            return nil
        }

        let source = content.string as NSString
        var firstContentLocation = 0
        // A UTF-16 surrogate (📌, 𝑥) is no `UnicodeScalar` and never
        // whitespace; stop there instead of unwrapping it.
        while firstContentLocation < source.length,
              let scalar = UnicodeScalar(source.character(at: firstContentLocation)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            firstContentLocation += 1
        }
        guard firstContentLocation < source.length else {
            return nil
        }

        // A strong span can hold several font runs (its CJK characters are
        // pinned to their own fallback face), so take the whole marked span.
        var strongRange = NSRange(location: 0, length: 0)
        if content.attribute(
            .assistantStrongSpan,
            at: firstContentLocation,
            longestEffectiveRange: &strongRange,
            in: NSRange(location: 0, length: content.length)
        ) != nil {
            return strongRange
        }

        var effectiveRange = NSRange(location: 0, length: 0)
        guard let font = content.attribute(
            .font,
            at: firstContentLocation,
            effectiveRange: &effectiveRange
        ) as? UIFont,
        isEmphasizedFont(font) else {
            return nil
        }

        return effectiveRange
    }

    nonisolated private static func isEmphasizedFont(_ font: UIFont) -> Bool {
        // Emphasis is relative to the list body. With iOS Bold Text on, body
        // text itself resolves to `.SFUI-Semibold`, and its name alone made a
        // plain `注意事项：` row read as a bold label.
        // Strong spans are recognized by
        // `.assistantStrongSpan` before this check is reached.
        if font.fontName == AssistantMarkdownStyle.bodyUIFont.fontName {
            return false
        }
        if font.fontDescriptor.symbolicTraits.contains(.traitBold) {
            return true
        }

        let fontName = font.fontName.lowercased()
        let strongFontName = AssistantMarkdownStyle.listStrongUIFont.fontName.lowercased()
        return fontName == strongFontName
            || fontName.contains("medium")
            || fontName.contains("semibold")
            || fontName.contains("bold")
            || fontName.contains("heavy")
    }

    nonisolated private static func isFieldLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 32 else {
            return false
        }

        let lowercased = label.lowercased()
        guard !lowercased.hasPrefix("http"),
              !label.contains("://"),
              !containsDisallowedFieldLabelPunctuation(label) else {
            return false
        }
        return true
    }

    /// A short English alias is common in model output, for example
    /// `思维链推理 (Chain-of-Thought, CoT)`. Its comma is part of the label,
    /// not evidence that the list item is narrative prose. Keep punctuation
    /// strict at the top level while allowing commas inside balanced aliases.
    nonisolated private static func containsDisallowedFieldLabelPunctuation(
        _ label: String
    ) -> Bool {
        var closingDelimiters: [Character] = []

        for character in label {
            switch character {
            case "(":
                closingDelimiters.append(")")
            case "（":
                closingDelimiters.append("）")
            case "[":
                closingDelimiters.append("]")
            case "【":
                closingDelimiters.append("】")
            case ")", "）", "]", "】":
                guard closingDelimiters.last == character else {
                    return true
                }
                closingDelimiters.removeLast()
            case "，", ",":
                if closingDelimiters.isEmpty {
                    return true
                }
            case "。", "！", "？", "!", "?", "；", ";", "\n":
                return true
            default:
                continue
            }
        }

        return !closingDelimiters.isEmpty
    }

    nonisolated private static func trimmedAttributedSubstring(
        _ content: NSAttributedString,
        range: NSRange
    ) -> NSAttributedString {
        guard range.length > 0 else {
            return NSAttributedString()
        }

        let source = content.string as NSString
        let rawValue = source.substring(with: range) as NSString
        let trimmedValue = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedValue.isEmpty else {
            return NSAttributedString()
        }
        let trimmedRange = rawValue.range(of: trimmedValue)

        return content.attributedSubstring(
            from: NSRange(
                location: range.location + trimmedRange.location,
                length: trimmedRange.length
            )
        )
    }
}
