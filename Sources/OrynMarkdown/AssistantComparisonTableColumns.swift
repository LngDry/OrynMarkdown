import SwiftUI
import Synchronization
import UIKit

/// The columns of a comparison table (three or more), and how wide each one
/// is drawn.
///
/// Everything here is known once the divider row is: the header, the
/// alignment and the card. The cells are not asked, so a streamed table has
/// its final widths before its first row, and a long value wraps.
nonisolated struct AssistantComparisonTableColumns: Equatable {
    struct Column: Equatable {
        /// `.right` holds numbers (`---:`), so it takes only their width.
        let alignment: NSTextAlignment
        /// The header on one line.
        let headerWidth: CGFloat
    }

    let columns: [Column]
    /// The first column holds short row names: the corner above them is blank
    /// and the headers are Chinese, so a name can wrap anywhere. In a narrow
    /// column a word like "Performance" would break in the middle.
    let namesRows: Bool

    /// A column's text; its cell pads that by `cellPadding` on both sides.
    static let textWidth: CGFloat = 148
    static let cellPadding: CGFloat = 8
    /// How far the other columns give way for the table to fit its card:
    /// further next to number columns, where fitting is the point.
    static let minimumTextWidthBesideNumbers: CGFloat = 88
    /// A column of row names, when the table is too wide for its card. Four
    /// Chinese characters fit on a line; a longer name wraps.
    static let rowNameTextWidth: CGFloat = 72
    static let minimumTextWidth: CGFloat = 112
    /// The same for a table that scrolls either way, so that the next header
    /// shows at the card's edge.
    static let minimumScrollingTextWidth: CGFloat = 104
    /// How much of that header shows: about a character and a half, under
    /// the fade.
    static let peek: CGFloat = 28
    static let fadeWidth: CGFloat = 32

    /// Room for a number like 24,500.00 or $1,999.00, whatever the text size;
    /// fours are the widest digits. A longer header gets its own width, up to
    /// `textWidth`.
    static var minimumNumberWidth: CGFloat {
        let number = NSAttributedString(
            string: "44,444.44",
            attributes: [.font: AssistantMarkdownStyle.bodyUIFont]
        )
        return ceil(number.size().width) + 1
    }

    /// The minimums are for the standard text size; larger text needs more.
    private static func minimum(_ width: CGFloat) -> CGFloat {
        min(textWidth, width * max(1, AssistantMarkdownStyle.bodyUIFont.pointSize / 17))
    }

    init(columns: [Column]) {
        self.columns = columns
        namesRows = false
    }

    init(headers: [NSAttributedString], alignments: [NSTextAlignment]) {
        columns = zip(headers, alignments).map { header, alignment in
            Column(alignment: alignment, headerWidth: ceil(header.size().width) + 1)
        }
        namesRows = headers.first?.string.allSatisfy(\.isWhitespace) == true
            && headers.contains {
                $0.string.unicodeScalars
                    .contains(where: AssistantMarkdownTransportNormalizer.isCJKScalar)
            }
    }

    /// Each column's text width in a card `cardWidth` wide.
    func textWidths(cardWidth: CGFloat) -> [CGFloat] {
        let minimumNumber = columns.contains { $0.alignment == .right }
            ? Self.minimumNumberWidth : 0
        let others = columns.count { $0.alignment != .right }
        // Row names give way first, to the text columns they are beside.
        let narrowsRowNames = namesRows && others > 1 && columns[0].alignment != .right
        let rowName = Self.minimum(Self.rowNameTextWidth)
        /// Number columns keep their width; the others share one.
        func widths(others: CGFloat, numbers: CGFloat = 0, rowName: CGFloat? = nil) -> [CGFloat] {
            columns.enumerated().map { index, column in
                if index == 0, let rowName { return rowName }
                return column.alignment == .right
                    ? min(Self.textWidth, max(minimumNumber, numbers, column.headerWidth))
                    : others
            }
        }
        func excess(_ widths: [CGFloat]) -> CGFloat {
            2 * AssistantMarkdownStyle.comparisonCellInsetFromCard
                + widths.reduce(0) { $0 + $1 + 2 * Self.cellPadding } - cardWidth
        }

        let natural = widths(others: Self.textWidth)
        let naturalExcess = excess(natural)
        if naturalExcess <= 0 {
            // Room to spare goes to the number columns, for longer numbers.
            guard others < columns.count else { return natural }
            return stride(from: Self.textWidth, to: minimumNumber, by: -1)
                .lazy
                .map { widths(others: Self.textWidth, numbers: $0) }
                .first { excess($0) <= 0 } ?? natural
        }
        guard others > 0 else { return natural }

        if narrowsRowNames {
            let excess = excess(widths(others: Self.textWidth, rowName: rowName))
            let fitted = floor(min(Self.textWidth, Self.textWidth - excess / CGFloat(others - 1)))
            if fitted >= Self.minimum(Self.minimumTextWidthBesideNumbers) {
                return widths(others: fitted, rowName: rowName)
            }
        }

        let fitted = floor(Self.textWidth - naturalExcess / CGFloat(others))
        let minimum = Self.minimum(
            others < columns.count ? Self.minimumTextWidthBesideNumbers : Self.minimumTextWidth
        )
        if fitted >= minimum { return widths(others: fitted) }

        // It scrolls. On a phone two columns fill the card to the point, and
        // the table reads as complete, so they give way until the next header
        // reaches in.
        func scrolling(rowName: CGFloat?) -> [CGFloat]? {
            stride(
                from: Self.textWidth, through: Self.minimum(Self.minimumScrollingTextWidth), by: -1
            )
                .lazy
                .map { widths(others: $0, rowName: rowName) }
                .first { nextHeaderShows($0, cardWidth: cardWidth) }
        }
        // Beside narrow row names a column may end on the card at every
        // width; then the names keep theirs, and the next header shows.
        return (narrowsRowNames ? scrolling(rowName: rowName) : nil)
            ?? scrolling(rowName: nil)
            ?? widths(others: Self.textWidth, rowName: narrowsRowNames ? rowName : nil)
    }

    /// Whether the first header not wholly before the fade reaches into it.
    /// A column that ends on the card does not count: its header can fade a
    /// little without telling of another column.
    private func nextHeaderShows(_ widths: [CGFloat], cardWidth: CGFloat) -> Bool {
        var start = AssistantMarkdownStyle.comparisonCellInsetFromCard + Self.cellPadding
        for (column, width) in zip(columns, widths) {
            let blank = max(0, width - column.headerWidth)
            let headerStart = switch column.alignment {
            case .right: start + blank
            case .center: start + blank / 2
            default: start
            }
            if start + width > cardWidth,
               headerStart + min(width, column.headerWidth) > cardWidth - Self.fadeWidth {
                return headerStart <= cardWidth - Self.peek
            }
            start += width + 2 * Self.cellPadding
        }
        return true
    }
}

/// How wide one mounted table's card is, set while the card is measured and
/// read by the cells inside its sideways scroll view.
///
/// A scroll view does not tell its content how wide it is, and
/// `containerRelativeFrame` answers a new table's first layout with the page
/// instead of the card: a streamed table came in with one line too many and
/// lost it in the next frame. The card is always measured before its cells,
/// so this is right in that first layout.
nonisolated final class AssistantComparisonTableCard: Sendable {
    private struct State {
        var cardWidth: CGFloat?
        /// The last answer: every cell of a table asks the same question.
        var columns: AssistantComparisonTableColumns?
        var textWidths: [CGFloat] = []
    }

    private let state = Mutex(State())

    func measured(cardWidth: CGFloat) {
        guard cardWidth.isFinite, cardWidth > 0 else { return }
        state.withLock { state in
            guard state.cardWidth != cardWidth else { return }
            state = State(cardWidth: cardWidth)
        }
    }

    func textWidth(
        ofColumn column: Int, in columns: AssistantComparisonTableColumns
    ) -> CGFloat {
        state.withLock { state in
            guard let cardWidth = state.cardWidth, columns.columns.indices.contains(column) else {
                return AssistantComparisonTableColumns.textWidth
            }
            if state.columns != columns {
                state.columns = columns
                state.textWidths = columns.textWidths(cardWidth: cardWidth)
            }
            return state.textWidths[column]
        }
    }
}

private struct AssistantComparisonTableCardLayout: Layout {
    let card: AssistantComparisonTableCard

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        card.measured(cardWidth: width)
        // SwiftUI keeps the cells' answers by what was proposed to them, and
        // the scroll view passes on the height but not the width. A stack
        // that first asks how narrow the table can get (an avatar beside the
        // answer) would leave the heights of that question here, a line
        // short. A height of its own for each width asks the cells again;
        // they do not use it.
        return subviews.first?.sizeThatFits(
            ProposedViewSize(width: width, height: 100_000 + width)
        ) ?? .zero
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        card.measured(cardWidth: bounds.width)
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct AssistantComparisonTableCellLayout: Layout {
    let table: AssistantComparisonTableCellContext
    let column: Int

    private func proposal() -> ProposedViewSize {
        ProposedViewSize(width: table.card.textWidth(ofColumn: column, in: table.columns), height: nil)
    }

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let text = self.proposal()
        return CGSize(
            width: text.width ?? 0,
            height: subviews.first?.sizeThatFits(text).height ?? 0
        )
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        subviews.first?.place(at: bounds.origin, proposal: self.proposal())
    }
}

/// One cell, as wide as its column.
struct AssistantComparisonTableCell<Text: View>: View {
    let column: Int
    let verticalPadding: CGFloat
    @ViewBuilder let text: Text
    @Environment(\.assistantComparisonTable) private var table

    var body: some View {
        if let table {
            AssistantComparisonTableCellLayout(table: table, column: column) {
                text
            }
            .padding(.horizontal, AssistantComparisonTableColumns.cellPadding)
            .padding(.vertical, verticalPadding)
        }
    }
}

/// What the cells are laid out with. `resizedCardWidth` is not read: it is
/// here so that a new card width asks the cells again, since SwiftUI keeps a
/// layout's answers until the layout itself changes.
private struct AssistantComparisonTableCellContext {
    let card: AssistantComparisonTableCard
    let columns: AssistantComparisonTableColumns
    let resizedCardWidth: CGFloat?
}

private extension EnvironmentValues {
    @Entry var assistantComparisonTable: AssistantComparisonTableCellContext?
}

/// The sideways scroll of a comparison table. While columns are left beyond
/// the card's trailing edge, the content fades out toward it (user, 12-22: a
/// third column went unnoticed); the fade goes as the end scrolls in.
struct AssistantComparisonTableScrollView<Content: View>: View {
    let columns: AssistantComparisonTableColumns
    @ViewBuilder let content: Content
    @State private var card = AssistantComparisonTableCard()
    @State private var resizedCardWidth: CGFloat?
    /// 0 at the end of the content, 1 with a fade's width or more beyond the
    /// edge; in steps, so a scroll does not redraw the mask at every point.
    @State private var hiddenShare: CGFloat = 0

    var body: some View {
        AssistantComparisonTableCardLayout(card: card) {
            ScrollView(.horizontal, showsIndicators: false) {
                content
                    .environment(\.assistantComparisonTable, AssistantComparisonTableCellContext(
                        card: card, columns: columns, resizedCardWidth: resizedCardWidth
                    ))
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                let hidden = geometry.contentSize.width - geometry.visibleRect.maxX
                // Half a point is rounding, not a column.
                guard hidden > 0.5 else { return 0 }
                let share = min(hidden / AssistantComparisonTableColumns.fadeWidth, 1)
                return (share * 16).rounded(.up) / 16
            } action: { _, share in
                hiddenShare = share
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { old, new in
            // The first layout was measured with its own width.
            if old != new { resizedCardWidth = new }
        }
        .mask {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(
                    colors: [.black, .black.opacity(1 - hiddenShare)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: AssistantComparisonTableColumns.fadeWidth)
            }
        }
    }
}
