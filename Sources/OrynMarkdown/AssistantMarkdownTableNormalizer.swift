import Foundation

/// Canonicalizes provider table variants, including omitted outer delimiters,
/// malformed divider edges, and an unambiguous outer-pipe header with no
/// divider. Ordinary prose that merely contains a vertical bar is untouched.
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
                  isTableDividerRow(lines[index]),
                  index > 0,
                  isTableCandidate(lines[index - 1]) else {
                index += 1
                continue
            }

            var endIndex = index + 1
            while endIndex < lines.count, isTableCandidate(lines[endIndex]) {
                endIndex += 1
            }

            // A header plus divider is already a complete table, even before
            // the first body row arrives. Waiting for a data row exposed the
            // malformed provider divider (for example `||---|---||`) as plain
            // text and then changed that visible section into a table on the
            // next token. Canonicalize the two-row skeleton atomically so its
            // render kind and line breaks are stable from first appearance.
            for lineIndex in (index - 1)..<endIndex {
                lines[lineIndex] = canonicalTableLine(lines[lineIndex])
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
                      isTableCandidate(lines[index]),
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
                  isTableCandidate(lines[endIndex]),
                  !isTableDividerRow(lines[endIndex]) {
                endIndex += 1
            }

            let columnCount = cells(in: lines[index]).count
            guard columnCount >= 2 else {
                index = endIndex
                continue
            }

            for lineIndex in index..<endIndex {
                lines[lineIndex] = canonicalTableLine(lines[lineIndex])
            }
            let divider = "| " + Array(repeating: "---", count: columnCount)
                .joined(separator: " | ") + " |"
            lines.insert(divider, at: index + 1)
            index = endIndex + 1
        }

        return lines.joined(separator: "\n")
    }

    nonisolated private static func isTableCandidate(_ line: String) -> Bool {
        let cells = cells(in: line)
        return cells.count >= 2
    }

    nonisolated private static func isTableDividerRow(_ line: String) -> Bool {
        let cells = cells(in: line)
        guard cells.count >= 2 else {
            return false
        }

        return cells.allSatisfy { cell in
            let value = cell.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.count >= 3 && value.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    nonisolated private static func isOuterPipeTableCandidate(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("|")
            && trimmed.hasSuffix("|")
            && isTableCandidate(trimmed)
    }

    nonisolated private static func canonicalTableLine(_ line: String) -> String {
        "| " + cells(in: line).joined(separator: " | ") + " |"
    }

    /// Pipes inside a cell -- escaped, or unescaped inside inline code -- stay
    /// in it, escaped; see `AssistantMarkdownTableLineScanner.rawCells`.
    nonisolated private static func cells(in line: String) -> [String] {
        var cells = AssistantMarkdownTableLineScanner.rawCells(in: line)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        while cells.first?.isEmpty == true {
            cells.removeFirst()
        }
        while cells.last?.isEmpty == true {
            cells.removeLast()
        }
        return cells
    }
}
