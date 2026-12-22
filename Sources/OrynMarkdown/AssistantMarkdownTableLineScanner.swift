import Foundation

struct AssistantMarkdownTableLine {
    let cells: [String]
    let isDivider: Bool
}

enum AssistantMarkdownTableLineScanner {
    nonisolated static func tableLine(from line: String) -> AssistantMarkdownTableLine? {
        guard let cells = parseTableCells(line) else {
            return nil
        }

        return AssistantMarkdownTableLine(cells: cells, isDivider: isTableDividerRow(cells))
    }

    nonisolated private static func parseTableCells(_ line: String) -> [String]? {
        guard line.hasPrefix("|"), line.contains("|") else {
            return nil
        }

        // The cells as GFM reads them: an escaped pipe is a literal `|`.
        let cells = rawCells(in: line)
            .map {
                $0.replacingOccurrences(of: "\\|", with: "|")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .drop { $0.isEmpty }
            .reversed()
            .drop { $0.isEmpty }
            .reversed()

        guard cells.count >= 2 else {
            return nil
        }

        return Array(cells)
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
        let cells = rawCells(in: line)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .drop { $0.isEmpty }
            .reversed()
            .drop { $0.isEmpty }
            .reversed()
        guard cells.count >= 2, isTableDividerRow(Array(cells)) else { return nil }
        return cells.map { columnAlignment(ofDividerCell: $0) }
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
