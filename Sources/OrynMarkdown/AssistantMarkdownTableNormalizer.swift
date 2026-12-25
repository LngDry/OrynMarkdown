import Foundation

/// Canonicalizes provider table variants, including omitted outer delimiters,
/// malformed divider edges, and an unambiguous outer-pipe header with no
/// divider. Blank cells keep their place. Ordinary prose that merely contains
/// a vertical bar is untouched.
enum AssistantMarkdownTableNormalizer {
    nonisolated static func normalize(_ content: String) -> String {
        var lines = content.components(separatedBy: .newlines)
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var index = 0

        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }

            guard !fence.isInsideCodeFence,
                  index > 0,
                  let shape = AssistantMarkdownTableShape(
                      header: lines[index - 1],
                      divider: lines[index]
                  ),
                  shape.cells(in: lines[index - 1]).count >= 2 else {
                index += 1
                continue
            }

            var endIndex = index + 1
            while endIndex < lines.count, isTableRow(lines[endIndex]) {
                endIndex += 1
            }

            // A header plus divider is already a complete table, even before
            // the first body row arrives. Waiting for a data row exposed the
            // malformed provider divider (for example `||---|---||`) as plain
            // text and then changed that visible section into a table on the
            // next token. Canonicalize the two-row skeleton atomically so its
            // render kind and line breaks are stable from first appearance.
            for lineIndex in (index - 1)..<endIndex {
                lines[lineIndex] = canonicalTableLine(lines[lineIndex], shape: shape)
            }
            index = endIndex
        }

        // Some providers emit visually valid outer-pipe tables but omit the
        // Markdown divider row while streaming. Without recovery the parser
        // turns every row into a separate paragraph; a stable single-text
        // renderer then used to display only the first row. Infer a divider
        // for an unambiguous outer-pipe header. A single completed header is
        // also recovered: several providers emit only that row and then move
        // directly back to prose. Leaving it raw is worse than rendering the
        // header-only table, while requiring outer pipes avoids changing
        // ordinary prose that merely contains `|`.
        fence = AssistantMarkdownLexicalScanner.FenceTracker()
        index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }

            // The first pass has already canonicalized a standard table. Do
            // not begin missing-divider inference again from one of its data
            // rows, otherwise two adjacent data rows gain a second synthetic
            // divider and one of them is rendered as an em-dash row.
            if !fence.isInsideCodeFence, isTableDividerRow(lines[index]) {
                index += 1
                while index < lines.count,
                      isTableRow(lines[index]),
                      !isTableDividerRow(lines[index]) {
                    index += 1
                }
                continue
            }

            guard !fence.isInsideCodeFence,
                  isOuterPipeTableCandidate(lines[index]),
                  !isTableDividerRow(lines[index]) else {
                index += 1
                continue
            }

            // The first pass already owns a real header/divider pair. Let the
            // divider branch below skip its body rather than inserting a
            // second inferred divider after the header.
            if lines.indices.contains(index + 1),
               isTableDividerRow(lines[index + 1]) {
                index += 1
                continue
            }

            var endIndex = index + 1
            while endIndex < lines.count,
                  isTableRow(lines[endIndex]),
                  !isTableDividerRow(lines[endIndex]) {
                endIndex += 1
            }

            let shape = AssistantMarkdownTableShape(headerWithoutDivider: lines[index])
            for lineIndex in index..<endIndex {
                lines[lineIndex] = canonicalTableLine(lines[lineIndex], shape: shape)
            }
            let divider = "| " + Array(repeating: "---", count: shape.columnCount)
                .joined(separator: " | ") + " |"
            lines.insert(divider, at: index + 1)
            index = endIndex + 1
        }

        return lines.joined(separator: "\n")
    }

    /// Whether a line after a table's divider is one of its rows: two or more
    /// cells, or a single one between outer pipes. A row of one cell used to
    /// end the table here, and the rows after it got a divider of their own.
    nonisolated static func isTableRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let cellCount = AssistantMarkdownTableLineScanner.enclosedCells(in: trimmed).count
        return cellCount >= 2
            || (cellCount == 1 && trimmed.hasPrefix("|") && trimmed.hasSuffix("|"))
    }

    nonisolated private static func isTableDividerRow(_ line: String) -> Bool {
        AssistantMarkdownTableLineScanner.dividerCells(in: line) != nil
    }

    /// A header that may be missing its divider: outer pipes around at least
    /// two cells with text, so `| | x |` stays prose.
    nonisolated private static func isOuterPipeTableCandidate(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("|"), trimmed.hasSuffix("|") else { return false }
        let filled = AssistantMarkdownTableLineScanner.enclosedCells(in: trimmed)
            .map { !$0.allSatisfy(\.isWhitespace) }
        guard let first = filled.firstIndex(of: true),
              let last = filled.lastIndex(of: true) else { return false }
        return last > first
    }

    /// Pipes inside a cell -- escaped, or unescaped inside inline code -- stay
    /// in it, escaped; see `AssistantMarkdownTableLineScanner.rawCells`.
    nonisolated private static func canonicalTableLine(
        _ line: String,
        shape: AssistantMarkdownTableShape
    ) -> String {
        let cells = AssistantMarkdownTableLineScanner.dividerCells(in: line)
            ?? shape.cells(in: line)
        return "| " + cells.joined(separator: " | ") + " |"
    }
}
