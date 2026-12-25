import Foundation

struct AssistantMarkdownTableLine {
    let cells: [String]
    let isDivider: Bool
}

/// How a table cuts its rows into cells, read off its header and divider.
/// A blank cell is a cell: the header of a comparison table often starts with
/// one (`| | A | B |`). Only the divider has none, so it says how many columns
/// there are.
struct AssistantMarkdownTableShape: Equatable {
    let columnCount: Int
    /// `||A|B||`: a provider wrote the outer pipes twice, so the empty piece
    /// between the two is not a cell.
    let hasDoubledOuterPipes: Bool

    /// `nil` when `divider` is not a divider row.
    nonisolated init?(header: String, divider: String) {
        guard let columnCount = AssistantMarkdownTableLineScanner
            .dividerCells(in: divider)?.count else { return nil }
        let header = AssistantMarkdownTableLineScanner.enclosedCells(in: header)
        self.columnCount = columnCount
        hasDoubledOuterPipes = header.count > columnCount && header.first == ""
    }

    /// The shape of a table whose divider is missing. Nothing says whether
    /// `||A|B|` starts with a blank cell or a doubled pipe; it is read as the
    /// latter, which providers do write.
    nonisolated init(headerWithoutDivider header: String) {
        var cells = AssistantMarkdownTableLineScanner.enclosedCells(in: header)
        hasDoubledOuterPipes = cells.first == ""
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        columnCount = cells.count
    }

    /// The cells of one of the table's rows, blank ones included. Blank cells
    /// at the edges are dropped only when the row has more than the table has
    /// columns.
    nonisolated func cells(in row: String) -> [String] {
        var cells = AssistantMarkdownTableLineScanner.enclosedCells(in: row)
        if hasDoubledOuterPipes, cells.first == "" { cells.removeFirst() }
        cells = cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        while cells.count > columnCount, cells.last == "" { cells.removeLast() }
        while cells.count > columnCount, cells.first == "" { cells.removeFirst() }
        return cells
    }

    /// How many of the pieces `rawCells` cuts a row into come before its
    /// first column.
    nonisolated func piecesBeforeFirstColumn(in row: String) -> Int {
        let row = row.trimmingCharacters(in: .whitespaces)
        guard row.hasPrefix("|") else { return 0 }
        return hasDoubledOuterPipes && row.hasPrefix("||") ? 2 : 1
    }
}

enum AssistantMarkdownTableLineScanner {
    nonisolated static func tableLine(from line: String) -> AssistantMarkdownTableLine? {
        guard line.hasPrefix("|") else { return nil }
        if let divider = dividerCells(in: line) {
            return AssistantMarkdownTableLine(cells: divider, isDivider: true)
        }

        var cells = enclosedCells(in: line)
        // Doubled outer pipes; a blank cell the table normalizer has been
        // through holds spaces.
        if cells.first == "" { cells.removeFirst() }
        if cells.last == "" { cells.removeLast() }
        guard cells.count >= 2 else { return nil }
        return AssistantMarkdownTableLine(
            // The cells as GFM reads them: an escaped pipe is a literal `|`.
            cells: cells.map {
                $0.replacingOccurrences(of: "\\|", with: "|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            },
            isDivider: false
        )
    }

    /// What the line's outer pipes enclose, cut at the pipes between cells
    /// and not trimmed. Either outer pipe may be missing.
    nonisolated static func enclosedCells(in line: String) -> [String] {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        var cells = rawCells(in: line)
        if line.hasPrefix("|") { cells.removeFirst() }
        // Only a pipe at the end of the line leaves nothing after it.
        if cells.last == "" { cells.removeLast() }
        return cells
    }

    /// The cells of a divider row of two or more columns, or `nil` for any
    /// other line. A divider cell is never blank, so doubled outer pipes and
    /// stray blanks at its edges do not count.
    nonisolated static func dividerCells(in line: String) -> [String]? {
        let cells = Array(
            rawCells(in: line)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .drop { $0.isEmpty }
                .reversed()
                .drop { $0.isEmpty }
                .reversed()
        )
        return cells.count >= 2 && isTableDividerRow(cells) ? cells : nil
    }

    /// The alignment a divider cell asks for: a colon on the left, on the
    /// right, or on both sides of its dashes.
    nonisolated static func columnAlignment(
        ofDividerCell cell: String
    ) -> AssistantMarkdownTableColumnAlignment? {
        let cell = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
        case (true, true): return .center
        case (true, false): return .left
        case (false, true): return .right
        case (false, false): return nil
        }
    }

    /// The alignment of each column when `line` is a divider row, as the
    /// table normalizer reads one: outer pipes may be doubled or missing.
    nonisolated static func dividerAlignments(
        in line: String
    ) -> [AssistantMarkdownTableColumnAlignment?]? {
        dividerCells(in: line)?.map { columnAlignment(ofDividerCell: $0) }
    }

    nonisolated static func rawCells(in line: String) -> [String] {
        AssistantMarkdownLexicalScanner.rawTableCells(in: line)
    }

    nonisolated private static func isTableDividerRow(_ cells: [String]) -> Bool {
        cells.allSatisfy { cell in
            let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 3
                && trimmed.allSatisfy { character in
                    character == "-" || character == ":"
                }
        }
    }
}
