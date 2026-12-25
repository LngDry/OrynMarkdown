import Combine
import Foundation
import SwiftUI

// The observable models a visible block mounts: lists, quotes, code,
// text and tables, each updated in place while its source only grows.

@MainActor
final class AssistantStreamingOrderedListModel: ObservableObject {
    @Published private(set) var items: [AssistantStreamingOrderedListItem]

    init(items: [AssistantOrderedListRenderItem]) {
        self.items = items.enumerated().map {
            AssistantStreamingOrderedListItem(offset: $0.offset, item: $0.element)
        }
    }

    func canUpdate(with nextItems: [AssistantOrderedListRenderItem]) -> Bool {
        for (offset, item) in nextItems.enumerated()
        where items.indices.contains(offset) {
            guard items[offset].canUpdate(with: item) else { return false }
        }
        return true
    }

    @discardableResult
    func update(with nextItems: [AssistantOrderedListRenderItem]) -> Bool {
        var reconciled = items
        var didChange = false
        for (offset, item) in nextItems.enumerated() {
            if reconciled.indices.contains(offset) {
                didChange = reconciled[offset].update(with: item) || didChange
            } else {
                reconciled.append(
                    AssistantStreamingOrderedListItem(offset: offset, item: item)
                )
                didChange = true
            }
        }
        if reconciled.count != items.count { items = reconciled }
        return didChange
    }
}

@MainActor
final class AssistantStreamingOrderedListItem: ObservableObject, Identifiable {
    let id: String
    let number: Int
    let indentationLevel: Int
    let content: AssistantStreamingMarkdownTextModel

    init(offset: Int, item: AssistantOrderedListRenderItem) {
        id = "assistant-streaming-ordered-item-\(offset)"
        number = item.number
        indentationLevel = item.indentationLevel
        content = AssistantStreamingMarkdownTextModel(attributedText: item.content)
    }

    func canUpdate(with item: AssistantOrderedListRenderItem) -> Bool {
        item.number == number
            && item.indentationLevel == indentationLevel
            && content.canUpdate(with: item.content)
    }

    @discardableResult
    func update(with item: AssistantOrderedListRenderItem) -> Bool {
        guard item.number == number,
              item.indentationLevel == indentationLevel else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        return content.update(with: item.content)
    }
}

@MainActor
final class AssistantStreamingQuoteModel: ObservableObject {
    @Published private(set) var lines: [AssistantStreamingQuoteLine]

    init(lines: [AssistantQuoteRenderLine]) {
        self.lines = lines.enumerated().map {
            AssistantStreamingQuoteLine(offset: $0.offset, line: $0.element)
        }
    }

    func canUpdate(with nextLines: [AssistantQuoteRenderLine]) -> Bool {
        for (offset, line) in nextLines.enumerated()
        where lines.indices.contains(offset) {
            guard lines[offset].canUpdate(with: line) else { return false }
        }
        return true
    }

    @discardableResult
    func update(with nextLines: [AssistantQuoteRenderLine]) -> Bool {
        var reconciled = lines
        var didChange = false
        for (offset, line) in nextLines.enumerated() {
            if reconciled.indices.contains(offset) {
                didChange = reconciled[offset].update(with: line) || didChange
            } else {
                reconciled.append(
                    AssistantStreamingQuoteLine(offset: offset, line: line)
                )
                didChange = true
            }
        }
        if reconciled.count != lines.count { lines = reconciled }
        return didChange
    }
}

@MainActor
final class AssistantStreamingQuoteLine: ObservableObject, Identifiable {
    let id: String
    let indentationLevel: Int
    let content: AssistantStreamingMarkdownTextModel

    init(offset: Int, line: AssistantQuoteRenderLine) {
        id = "assistant-streaming-quote-line-\(offset)"
        indentationLevel = line.indentationLevel
        content = AssistantStreamingMarkdownTextModel(attributedText: line.content)
    }

    func canUpdate(with line: AssistantQuoteRenderLine) -> Bool {
        line.indentationLevel == indentationLevel
            && content.canUpdate(with: line.content)
    }

    @discardableResult
    func update(with line: AssistantQuoteRenderLine) -> Bool {
        guard line.indentationLevel == indentationLevel else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        return content.update(with: line.content)
    }
}

/// Stable owner for a fenced code block. The language is fixed by the opening
/// fence; body bytes may only append. The code view uses horizontal scrolling
/// rather than wrapping, so appending a line cannot reflow any painted line.
@MainActor
final class AssistantStreamingCodeModel: ObservableObject {
    let language: String?
    @Published private(set) var code: String
    /// Whether the closing fence has arrived. The code does not change with
    /// it; a block the app draws itself does (`AssistantContentBlock`).
    @Published private(set) var isClosed: Bool

    init(language: String?, code: String, isClosed: Bool) {
        self.language = language
        self.code = code
        self.isClosed = isClosed
    }

    func updateIsClosed(_ isClosed: Bool) {
        guard isClosed != self.isClosed else { return }
        self.isClosed = isClosed
    }

    func canUpdate(language: String?, code: String) -> Bool {
        language == self.language
            && AssistantStreamingMarkdownSourceCommitter
                .isAppendOnlyRevision(from: self.code, to: code)
    }

    @discardableResult
    func update(language: String?, code: String) -> Bool {
        guard language == self.language,
              AssistantStreamingMarkdownSourceCommitter
                .isAppendOnlyRevision(from: self.code, to: code) else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        guard code != self.code else { return false }
        self.code = code
        return true
    }
}

/// Stable attributed owner for an ordinary streaming text block.
///
/// Publishing the block's Markdown source on every token forced SwiftUI to
/// rebuild its section tree and made TextKit measure an already completed
/// prefix again. This model normally publishes only a new suffix, but permits
/// a bounded replacement at the active tail when a Markdown/TeX closer changes
/// the interpretation of a few already visible characters. The backing
/// UITextView and every glyph before that patch retain their identity.
@MainActor
final class AssistantStreamingMarkdownTextModel: ObservableObject {
    @Published private(set) var attributedText: NSAttributedString

    /// A table cell is identified by its (row, field) coordinate for as long
    /// as the table's shape does not change, so it does not need the shared
    /// leading character that `streamingMutableTailPatch` otherwise requires
    /// to tell a refinement from an unrelated string. Ordinary text has no
    /// such coordinate and keeps the anchor. Measured over 143 real answers:
    /// 94 whole-table rebuilds became 0 with no change to any rendered frame.
    let allowsUnanchoredTailPatch: Bool

    init(
        attributedText: NSAttributedString,
        allowsUnanchoredTailPatch: Bool = false
    ) {
        self.attributedText = attributedText
        self.allowsUnanchoredTailPatch = allowsUnanchoredTailPatch
    }

    func canUpdate(with nextText: NSAttributedString) -> Bool {
        attributedText.isEqual(to: nextText)
            || AssistantMarkdownAttributedTextUpdate
                .streamingMutableTailPatch(
                    current: attributedText,
                    next: nextText,
                    requiresSharedPrefix: !allowsUnanchoredTailPatch
                ) != nil
    }

    @discardableResult
    func update(with nextText: NSAttributedString) -> Bool {
        guard !attributedText.isEqual(to: nextText) else {
            return false
        }

        guard AssistantMarkdownAttributedTextUpdate
            .streamingMutableTailPatch(
                current: attributedText,
                next: nextText,
                requiresSharedPrefix: !allowsUnanchoredTailPatch
            ) != nil else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        attributedText = nextText
        return true
    }
}

/// Stable reference graph for a streaming table. Once a complete header,
/// divider and first row make the table visible, existing rows and cells keep
/// their TextKit owners. Later transport chunks may append new rows, and may
/// revise a cell **in place** while the table's shape (header count, field
/// count per row) does not change: a Markdown marker arriving or closing in
/// the middle of a cell rewrites that cell's visible text, which is not an
/// append. The revision still goes through the bounded tail patch, so no
/// glyph before the patched range can change; only the shared-leading-
/// character anchor is waived, because the cell's (row, field) coordinate
/// already identifies it. Before this, such a cell forced the whole table
/// block to be rebuilt -- 94 times over 143 real answers.
/// The narrow exception does
/// not extend to any other component.
@MainActor
final class AssistantStreamingTableModel: ObservableObject, AssistantMarkdownTableCopySource {
    let headers: [AssistantStreamingMarkdownTextModel]
    let usesComparisonLayout: Bool
    /// Fixed with the header: the widths hold while the rows stream in.
    let columns: AssistantComparisonTableColumns
    @Published private(set) var rows: [AssistantStreamingTableRowModel]
    /// Not published: only a copy reads it.
    private(set) var copiedTable: AssistantMarkdownTable

    init(table: AssistantMarkdownTableRenderModel) {
        self.headers = table.headers.map {
            AssistantStreamingMarkdownTextModel(
                attributedText: $0,
                allowsUnanchoredTailPatch: true
            )
        }
        self.usesComparisonLayout = table.usesComparisonLayout
        self.columns = table.columns
        self.copiedTable = table.source.table
        self.rows = table.rows.enumerated().map { offset, row in
            AssistantStreamingTableRowModel(offset: offset, row: row)
        }
    }

    func canUpdate(with table: AssistantMarkdownTableRenderModel) -> Bool {
        guard table.headers.count == headers.count else { return false }
        for (model, header) in zip(headers, table.headers) {
            guard model.canUpdate(with: header) else { return false }
        }
        for (offset, row) in table.rows.enumerated()
        where rows.indices.contains(offset) {
            guard rows[offset].canUpdate(with: row) else { return false }
        }
        return true
    }

    @discardableResult
    func update(with table: AssistantMarkdownTableRenderModel) -> Bool {
        guard table.headers.count == headers.count else { return false }
        copiedTable = table.source.table
        var didChange = false
        for (model, header) in zip(headers, table.headers) {
            didChange = model.update(with: header) || didChange
        }

        var reconciled = rows
        for (offset, row) in table.rows.enumerated() {
            if reconciled.indices.contains(offset) {
                didChange = reconciled[offset].update(with: row) || didChange
            } else {
                reconciled.append(
                    AssistantStreamingTableRowModel(offset: offset, row: row)
                )
                didChange = true
            }
        }
        if reconciled.count != rows.count {
            rows = reconciled
        }
        return didChange
    }
}

@MainActor
final class AssistantStreamingTableRowModel: ObservableObject, Identifiable {
    let id: String
    let title: AssistantStreamingMarkdownTextModel
    let fields: [AssistantStreamingTableFieldModel]

    init(offset: Int, row: AssistantMarkdownTableRenderRow) {
        self.id = "assistant-streaming-table-row-\(offset)"
        self.title = AssistantStreamingMarkdownTextModel(
            attributedText: row.title,
            allowsUnanchoredTailPatch: true
        )
        self.fields = row.fields.enumerated().map { fieldOffset, field in
            AssistantStreamingTableFieldModel(
                rowOffset: offset,
                fieldOffset: fieldOffset,
                field: field
            )
        }
    }

    func canUpdate(with row: AssistantMarkdownTableRenderRow) -> Bool {
        guard row.fields.count == fields.count,
              title.canUpdate(with: row.title) else { return false }
        for (model, field) in zip(fields, row.fields) {
            guard model.canUpdate(with: field) else { return false }
        }
        return true
    }

    @discardableResult
    func update(with row: AssistantMarkdownTableRenderRow) -> Bool {
        guard row.fields.count == fields.count else { return false }
        var didChange = title.update(with: row.title)
        for (model, field) in zip(fields, row.fields) {
            didChange = model.update(with: field) || didChange
        }
        return didChange
    }
}

@MainActor
final class AssistantStreamingTableFieldModel: ObservableObject, Identifiable {
    let id: String
    let label: String?
    let value: AssistantStreamingMarkdownTextModel

    init(
        rowOffset: Int,
        fieldOffset: Int,
        field: AssistantMarkdownTableRenderField
    ) {
        self.id = "assistant-streaming-table-field-\(rowOffset)-\(fieldOffset)"
        self.label = field.label
        self.value = AssistantStreamingMarkdownTextModel(
            attributedText: field.value,
            allowsUnanchoredTailPatch: true
        )
    }

    func canUpdate(with field: AssistantMarkdownTableRenderField) -> Bool {
        field.label == label && value.canUpdate(with: field.value)
    }

    @discardableResult
    func update(with field: AssistantMarkdownTableRenderField) -> Bool {
        guard field.label == label else { return false }
        return value.update(with: field.value)
    }
}

/// Stable reference identity for a visible streaming unordered list.
///
/// The Markdown parser may reconsider an active list on every token. SwiftUI
/// must not receive those value-type presentation changes directly because a
/// field card would otherwise be replaced by a bullet (or vice versa). The
/// list publishes only structural additions; existing rows update themselves.
@MainActor
final class AssistantStreamingUnorderedListModel: ObservableObject {
    @Published private(set) var items: [AssistantStreamingUnorderedListItem]

    init(items: [AssistantUnorderedListRenderItem]) {
        self.items = items.enumerated().map { offset, item in
            AssistantStreamingUnorderedListItem(offset: offset, item: item)
        }
    }

    func canUpdate(with nextItems: [AssistantUnorderedListRenderItem]) -> Bool {
        for (offset, item) in nextItems.enumerated()
        where items.indices.contains(offset) {
            guard items[offset].canUpdate(with: item) else { return false }
        }
        return true
    }

    @discardableResult
    func update(with nextItems: [AssistantUnorderedListRenderItem]) -> Bool {
        // Visibility is one-way while streaming. A partial parse may
        // temporarily report fewer rows, but removing an already visible card
        // would make it disappear and then flash back on the next token.
        var reconciled = items
        reconciled.reserveCapacity(max(items.count, nextItems.count))
        var didChangeVisibleContent = false

        for (offset, nextItem) in nextItems.enumerated() {
            if reconciled.indices.contains(offset) {
                let existing = reconciled[offset]
                didChangeVisibleContent = existing.update(with: nextItem)
                    || didChangeVisibleContent
            } else {
                reconciled.append(
                    AssistantStreamingUnorderedListItem(
                        offset: offset,
                        item: nextItem
                    )
                )
                didChangeVisibleContent = true
            }
        }

        guard reconciled.count != items.count else {
            return didChangeVisibleContent
        }
        items = reconciled
        return true
    }
}

@MainActor
final class AssistantStreamingUnorderedListItem: ObservableObject, Identifiable {
    enum LockedPresentation: Equatable {
        case bullet
        case plainCard
        case sectionLabel(String)
        case fieldCard(String)
    }

    let id: String
    let indentationLevel: Int
    let taskState: AssistantMarkdownTaskState?
    @Published private(set) var lockedPresentation: LockedPresentation
    @Published private(set) var content: NSAttributedString

    var lockedLabel: String? {
        switch lockedPresentation {
        case .sectionLabel(let label), .fieldCard(let label):
            return label
        case .bullet, .plainCard:
            return nil
        }
    }

    init(offset: Int, item: AssistantUnorderedListRenderItem) {
        self.id = "assistant-streaming-list-item-\(offset)"
        self.indentationLevel = item.indentationLevel
        self.taskState = item.taskState

        switch item.presentation {
        case .bullet:
            self.lockedPresentation = .bullet
            self.content = item.content
        case .plainCard:
            self.lockedPresentation = .plainCard
            self.content = item.content
        case .sectionLabel(let label):
            self.lockedPresentation = .sectionLabel(label)
            self.content = item.content
        case .fieldCard(let label, let value):
            self.lockedPresentation = .fieldCard(label)
            self.content = value
        }
    }

    /// Level and task box are the row's shape, as number and level are an
    /// ordered row's. A revision that changes either is refused rather than
    /// absorbed: absorbing kept the level the row was created at, so a
    /// parser disagreement settled unlike the reopen.
    /// Refused on the active tail, the block is rebuilt at the new shape.
    private func hasSameShape(as item: AssistantUnorderedListRenderItem) -> Bool {
        item.indentationLevel == indentationLevel && item.taskState == taskState
    }

    func canUpdate(with item: AssistantUnorderedListRenderItem) -> Bool {
        guard hasSameShape(as: item) else { return false }
        let nextContent: NSAttributedString?
        switch (lockedPresentation, item.presentation) {
        case (.bullet, _), (.plainCard, _):
            nextContent = item.content
        case (.sectionLabel(let lockedLabel), .sectionLabel(let label))
            where lockedLabel == label:
            nextContent = item.content
        case (.fieldCard(let lockedLabel), .fieldCard(let label, let value))
            where lockedLabel == label:
            nextContent = value
        default:
            nextContent = nil
        }
        guard let nextContent else { return false }
        return content.isEqual(to: nextContent)
            || AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
                current: content,
                next: nextContent
            ) != nil
    }

    @discardableResult
    func update(with item: AssistantUnorderedListRenderItem) -> Bool {
        guard hasSameShape(as: item) else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        let nextContent: NSAttributedString?
        switch (lockedPresentation, item.presentation) {
        case (.bullet, _):
            // A visible bullet is immutable. Even if a later partial parse
            // guesses a card, retain the bullet container and its complete
            // attributed row; restart will use the same canonical parser and
            // normally never enter this disagreement path.
            nextContent = item.content
        case (.plainCard, _):
            nextContent = item.content
        case (.sectionLabel(let lockedLabel), .sectionLabel(let label))
            where lockedLabel == label:
            nextContent = item.content
        case (.fieldCard(let lockedLabel), .fieldCard(let label, let value))
            where lockedLabel == label:
            nextContent = value
        default:
            // A temporary parser disagreement cannot replace an already
            // visible row or revise its title. Wait for the matching semantic
            // shape to return on a later token.
            nextContent = nil
        }

        guard let nextContent else {
            AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
            return false
        }
        guard !content.isEqual(to: nextContent) else {
            return false
        }

        // Cards use the same bounded-tail contract as ordinary prose. A math
        // closer inside the last bullet may refine only that row's suffix;
        // titles, earlier rows, and the list container remain immutable.
        if AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
            current: content,
            next: nextContent
        ) != nil {
            content = nextContent
            return true
        }
        AssistantMarkdownRenderDiagnostics.recordRejectedVisibleReplacement()
        return false
    }
}
