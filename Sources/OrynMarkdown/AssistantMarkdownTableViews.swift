import Combine
import SwiftUI
import UIKit

// Table blocks, completed and streaming: the card, the comparison table and
// its row cards and fields.

struct AssistantTableCardView: View {
    let table: AssistantMarkdownTableRenderModel

    var body: some View {
        Group {
            if table.usesComparisonLayout {
                AssistantComparisonTableView(table: table)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                        AssistantTableRowCard(row: row)
                    }
                }
                .padding(.vertical, AssistantMarkdownStyle.tableGlassEdgeVerticalPadding)
                .assistantTableGlassCard()
            }
        }
        .environment(\.assistantMarkdownTableCopySource, table.source)
    }
}

struct AssistantStreamingTableCardView: View {
    @ObservedObject var model: AssistantStreamingTableModel

    var body: some View {
        Group {
            if model.usesComparisonLayout {
                AssistantStreamingComparisonTableView(model: model)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.rows) { row in
                        AssistantStreamingTableRowCard(row: row)
                    }
                }
                .padding(.vertical, AssistantMarkdownStyle.tableGlassEdgeVerticalPadding)
                .assistantTableGlassCard()
            }
        }
        .environment(\.assistantMarkdownTableCopySource, model)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AssistantStreamingComparisonTableView: View {
    @ObservedObject var model: AssistantStreamingTableModel

    var body: some View {
        AssistantComparisonTableScrollView(columns: model.columns) {
            VStack(alignment: .leading, spacing: 0) {
                headerRow
                Divider()
                    .opacity(AssistantMarkdownStyle.dividerOpacity)

                ForEach(Array(model.rows.enumerated()), id: \.offset) { index, row in
                    AssistantStreamingComparisonTableRow(row: row)
                        .assistantMarkdownRevealsOnAppear("row.\(index)")
                    if index < model.rows.count - 1 {
                        Divider().opacity(0.16)
                            .assistantMarkdownRevealsOnAppear("rule.\(index)")
                    }
                }
            }
            .padding(.horizontal, AssistantMarkdownStyle.comparisonCellInsetFromCard)
            .padding(.vertical, AssistantMarkdownStyle.tableGlassEdgeVerticalPadding)
        }
        .assistantTableGlassCard()
        .assistantMarkdownRevealsOnAppear("table")
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(model.headers.enumerated()), id: \.offset) { column, header in
                AssistantComparisonTableCell(column: column, verticalPadding: 7) {
                    AssistantStreamingTableTextView(model: header)
                }
            }
        }
    }
}

private struct AssistantStreamingComparisonTableRow: View {
    @ObservedObject var row: AssistantStreamingTableRowModel

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            AssistantComparisonTableCell(column: 0, verticalPadding: 9) {
                AssistantStreamingTableTextView(model: row.title)
            }

            ForEach(Array(row.fields.enumerated()), id: \.element.id) { offset, field in
                AssistantComparisonTableCell(column: offset + 1, verticalPadding: 9) {
                    AssistantStreamingTableTextView(model: field.value)
                }
            }
        }
    }
}

private struct AssistantStreamingTableRowCard: View {
    @ObservedObject var row: AssistantStreamingTableRowModel

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableRowSpacing) {
            AssistantStreamingTableTextView(model: row.title)
            ForEach(row.fields) { field in
                AssistantStreamingTableFieldView(field: field)
            }
        }
        .padding(.horizontal, AssistantMarkdownStyle.tableGlassHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.tableGlassRowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .assistantMarkdownRevealsOnAppear("row.\(row.id)")
        .assistantMarkdownRevealBlock("row.\(row.id)")
    }
}

private struct AssistantStreamingTableFieldView: View {
    @ObservedObject var field: AssistantStreamingTableFieldModel

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableFieldSpacing) {
            if let label = field.label {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            AssistantStreamingTableTextView(model: field.value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .assistantMarkdownRevealsOnAppear("field.\(field.id)")
    }
}

private struct AssistantStreamingTableTextView: View {
    @ObservedObject var model: AssistantStreamingMarkdownTextModel

    var body: some View {
        MarkdownSelectableTextView(attributedText: model.attributedText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
    }
}

private struct AssistantComparisonTableView: View {
    let table: AssistantMarkdownTableRenderModel

    var body: some View {
        AssistantComparisonTableScrollView(columns: table.columns) {
            VStack(alignment: .leading, spacing: 0) {
                row(table.headers, isHeader: true)
                Divider()
                    .opacity(AssistantMarkdownStyle.dividerOpacity)

                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, tableRow in
                    row(values(for: tableRow), isHeader: false)
                    if index < table.rows.count - 1 {
                        Divider()
                            .opacity(0.16)
                    }
                }
            }
            .padding(.horizontal, AssistantMarkdownStyle.comparisonCellInsetFromCard)
            .padding(.vertical, AssistantMarkdownStyle.tableGlassEdgeVerticalPadding)
        }
        .assistantTableGlassCard()
    }

    private func row(_ cells: [NSAttributedString], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                AssistantComparisonTableCell(column: column, verticalPadding: isHeader ? 7 : 9) {
                    MarkdownSelectableTextView(attributedText: cell)
                }
            }
        }
    }

    private func values(for row: AssistantMarkdownTableRenderRow) -> [NSAttributedString] {
        [row.title] + row.fields.map(\.value)
    }
}

private struct AssistantTableRowCard: View {
    let row: AssistantMarkdownTableRenderRow

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableRowSpacing) {
            NativeMarkdownTextView(attributedText: row.title)

            ForEach(Array(row.fields.enumerated()), id: \.offset) { _, field in
                AssistantTableFieldView(field: field)
            }
        }
        .padding(.horizontal, AssistantMarkdownStyle.tableGlassHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.tableGlassRowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    func assistantTableGlassCard() -> some View {
        assistantMarkdownGlassCard(
            cornerRadius: AssistantMarkdownStyle.tableGlassCornerRadius,
            fallbackOpacity: AssistantMarkdownStyle.tableCardBackgroundOpacity
        )
    }
}

private struct AssistantTableFieldView: View {
    let field: AssistantMarkdownTableRenderField

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableFieldSpacing) {
            if let label = field.label {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            NativeMarkdownTextView(attributedText: field.value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
