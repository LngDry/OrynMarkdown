import Foundation

enum AssistantGFMMarkdownFallback {
    nonisolated static func requiresLegacyFallback(
        source: String,
        adaptation: AssistantGFMMarkdownAdaptation
    ) -> Bool {
        let hasVisibleSource = !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasVisibleSource && (
            adaptation.blocks.isEmpty
                || adaptation.containsUnsupportedVisibleNodes
                || hasUnescapedPipeInsideInlineCodeInTable(source)
                || hasSurplusCellsInTable(source)
                || needsLegacyBoundaryRecovery(source)
                || hasUnclosedInlineSyntax(source)
                || hasStrongDelimitersGFMDidNotPair(source: source, adaptation: adaptation)
                || hasLegacyListContinuation(source)
                || hasBareDoubleHyphenCommand(source)
                || hasQuoteExitWithoutBlankLine(source)
                || source.contains("____")
                || hasPipeRowsWithoutTableDivider(source)
                || hasTwoSpaceOrderedChild(source)
                || hasSingleLooseBulletBetweenParagraphs(source)
                || hasUnadaptedTableCandidate(source, adaptation: adaptation)
        )
    }

    /// GFM requires a pipe inside a table cell to be escaped even when it is
    /// inside inline code. Providers frequently omit that escape. The old
    /// parser preserves this shape more faithfully, so use it only here.
    nonisolated private static func hasUnescapedPipeInsideInlineCodeInTable(
        _ source: String
    ) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        guard lines.contains(where: { AssistantMarkdownTableLineScanner.tableLine(from: $0)?.isDivider == true }) else {
            return false
        }

        return lines.contains { line in
            AssistantMarkdownLexicalScanner.hasUnescapedPipeInsideInlineCode(in: line)
        }
    }

    /// cmark-gfm discards columns beyond a table's header width. Provider
    /// output often has prose containing an unescaped pipe; the legacy parser
    /// keeps that prose rather than losing it, so route only this malformed
    /// table shape to the compatibility parser.
    nonisolated private static func hasSurplusCellsInTable(_ source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        guard lines.count >= 3 else { return false }

        for index in lines.indices.dropLast(2) {
            guard let header = tableCellCount(in: lines[index]),
                  AssistantMarkdownTableLineScanner.tableLine(from: lines[index + 1])?.isDivider == true,
                  header >= 2 else {
                continue
            }

            for rowIndex in lines.indices.dropFirst(index + 2) {
                guard let row = tableCellCount(in: lines[rowIndex]) else { break }
                if row > header { return true }
            }
        }
        return false
    }

    nonisolated private static func tableCellCount(in line: String) -> Int? {
        AssistantMarkdownLexicalScanner.tableCellCount(in: line)
    }

    /// Boundary recovery intentionally remains a fallback policy. Its regexes
    /// repair common provider shortcuts, but applying them to every GFM input
    /// would rewrite otherwise valid source before cmark-gfm can parse it.
    nonisolated private static func needsLegacyBoundaryRecovery(_ source: String) -> Bool {
        source
            .components(separatedBy: .newlines)
            .contains { line in
                AssistantMarkdownBlockBoundaryRecoverer.recover(in: line) != line
            }
    }

    nonisolated private static func hasUnclosedInlineSyntax(_ source: String) -> Bool {
        let backtickCount = source.reduce(into: 0) { count, character in
            if character == "`" { count += 1 }
        }
        let strongCount = occurrenceCount(of: "**", in: source)
        // An unclosed `[` is not a reason: cmark draws it as the text it is.
        // Sent to the legacy parser, every `[` still being streamed reparsed
        // its whole paragraph there, and the paragraph's earlier links --
        // `[[4]](…)`, a destination with `(…)` in it, which that parser does
        // not read -- turned back into source until the `]` came
        // (2026-10-09 library scan).

        return backtickCount.isMultiple(of: 2) == false
            || strongCount.isMultiple(of: 2) == false
    }

    /// cmark-gfm follows the CommonMark flanking rules, under which `**`
    /// cannot open between a CJK letter and CJK punctuation:
    /// `典型的**“未定式”**，` leaves that delimiter unpaired and bolds the
    /// wrong span. Compare the `**` pairs the provider wrote with the strong
    /// spans the GFM route recognized, and use the compatibility parser only
    /// when some were lost. Ordinary CJK emphasis that cmark pairs correctly,
    /// or that the adapter recovers from a literal text run, stays on GFM.
    nonisolated private static func hasStrongDelimitersGFMDidNotPair(
        source: String,
        adaptation: AssistantGFMMarkdownAdaptation
    ) -> Bool {
        // Most blocks reach this predicate (every earlier one is false for
        // ordinary GFM), so skip the scan when there is nothing to pair.
        guard source.contains("**") else { return false }
        return strongDelimiterPairCount(in: source) > adaptation.recognizedStrongCount
    }

    /// `**` delimiters outside code, protected math, escapes and thematic
    /// breaks, halved. A longer star run contributes one delimiter per two
    /// stars, so `***bold italic***` is one pair.
    nonisolated static func strongDelimiterPairCount(in source: String) -> Int {
        var delimiters = 0
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var mathCloser: Character?
        for line in source.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if mathCloser == nil, fence.isFence(trimmed) {
                continue
            }
            guard !fence.isInsideCodeFence else { continue }
            if trimmed.hasPrefix("*"),
               trimmed.range(
                   of: #"^(?:\*[ \t]*){3,}$"#,
                   options: .regularExpression
               ) != nil {
                // A `***` thematic break, not emphasis.
                continue
            }
            delimiters += strongDelimiterCount(in: line, mathCloser: &mathCloser)
        }
        return delimiters / 2
    }

    /// `mathCloser` carries a protected display formula across lines.
    nonisolated private static func strongDelimiterCount(
        in line: String,
        mathCloser: inout Character?
    ) -> Int {
        var count = 0
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if let closer = mathCloser {
                if character == closer { mathCloser = nil }
                index = line.index(after: index)
                continue
            }
            switch character {
            case AssistantMarkdownTransportNormalizer.mathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.mathCloseMarker
            case AssistantMarkdownTransportNormalizer.displayMathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.displayMathCloseMarker
            case "\\":
                // An escaped star is literal text; skip the escaped character.
                let next = line.index(after: index)
                if next < line.endIndex { index = next }
            case "`":
                var runEnd = line.index(after: index)
                while runEnd < line.endIndex, line[runEnd] == "`" {
                    runEnd = line.index(after: runEnd)
                }
                if let close = line.range(
                    of: line[index..<runEnd],
                    range: runEnd..<line.endIndex
                ) {
                    index = close.upperBound
                } else {
                    index = runEnd
                }
                continue
            case "*":
                var runEnd = line.index(after: index)
                while runEnd < line.endIndex, line[runEnd] == "*" {
                    runEnd = line.index(after: runEnd)
                }
                count += line.distance(from: index, to: runEnd) / 2
                index = runEnd
                continue
            default:
                break
            }
            index = line.index(after: index)
        }
        return count
    }

    /// Legacy accepts common chat formatting where a list item is continued
    /// on the following unindented line, or where a short single item acts as
    /// a label for the next paragraph. CommonMark treats those differently.
    nonisolated private static func hasLegacyListContinuation(_ source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            guard isListMarker(line) else { continue }
            let nextIndex = lines.index(after: index)
            guard lines.indices.contains(nextIndex) else { continue }
            let next = lines[nextIndex]

            if !next.trimmingCharacters(in: .whitespaces).isEmpty,
               !next.hasPrefix(" "),
               !next.hasPrefix("\t"),
               !isListMarker(next) {
                return true
            }

            let content = line.drop { $0.isWhitespace }
            if next.trimmingCharacters(in: .whitespaces).isEmpty,
               content.count <= 20,
               lines.indices.contains(nextIndex + 1),
               !lines[nextIndex + 1].trimmingCharacters(in: .whitespaces).isEmpty,
               !isListMarker(lines[nextIndex + 1]) {
                return true
            }
        }
        return false
    }

    nonisolated private static func isListMarker(_ line: String) -> Bool {
        let trimmed = line.drop { $0.isWhitespace }
        return trimmed.hasPrefix("- ")
            || trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil
    }

    /// cmark-gfm smart punctuation may turn `--flag` into an en dash. Preserve
    /// command-line arguments exactly through the legacy path. An address
    /// (`https://a.com/x--y`) is read right by the GFM route.
    nonisolated private static func hasBareDoubleHyphenCommand(_ source: String) -> Bool {
        guard source.contains("--") else { return false }
        return AssistantMarkdownAddressShield.apply(source).range(of: #"(?<!-)--[A-Za-z]"#, options: .regularExpression) != nil
    }

    /// Chat models often close a quote block by simply returning to an
    /// unprefixed line. CommonMark keeps that line in the quote unless a blank
    /// separator appears, while the established app behavior treats it as the
    /// next paragraph.
    nonisolated private static func hasQuoteExitWithoutBlankLine(_ source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() where line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
            let nextIndex = index + 1
            guard lines.indices.contains(nextIndex) else { continue }
            let next = lines[nextIndex].trimmingCharacters(in: .whitespaces)
            if !next.isEmpty, !next.hasPrefix(">") {
                return true
            }
        }
        return false
    }

    nonisolated private static func hasPipeRowsWithoutTableDivider(_ source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        guard !lines.contains(where: { AssistantMarkdownTableLineScanner.tableLine(from: $0)?.isDivider == true }) else {
            return false
        }

        var consecutivePipeRows = 0
        for line in lines {
            if AssistantMarkdownTableLineScanner.tableLine(from: line) != nil {
                consecutivePipeRows += 1
                if consecutivePipeRows >= 2 { return true }
            } else {
                consecutivePipeRows = 0
            }
        }
        return false
    }

    /// Providers occasionally emit a visually valid pipe table in a context
    /// cmark-gfm keeps as paragraphs. If GFM did not yield a table node, give
    /// the existing table normalizer one chance to recover the structure.
    nonisolated private static func hasUnadaptedTableCandidate(
        _ source: String,
        adaptation: AssistantGFMMarkdownAdaptation
    ) -> Bool {
        guard !adaptation.blocks.contains(where: { block in
            if case .table = block { return true }
            return false
        }) else {
            return false
        }

        let lines = source.components(separatedBy: .newlines)
        for index in lines.indices.dropFirst() {
            guard isLooseTableDivider(lines[index]),
                  looseTableCellCount(lines[index - 1]) >= 2 else {
                continue
            }
            return true
        }
        return false
    }

    nonisolated private static func isLooseTableDivider(_ line: String) -> Bool {
        let cells = looseTableCells(line)
        return cells.count >= 2 && cells.allSatisfy { cell in
            cell.count >= 3 && cell.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    nonisolated private static func looseTableCellCount(_ line: String) -> Int {
        looseTableCells(line).count
    }

    nonisolated private static func looseTableCells(_ line: String) -> [String] {
        var cells = line
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        if cells.first?.isEmpty == true { cells.removeFirst() }
        if cells.last?.isEmpty == true { cells.removeLast() }
        return cells
    }

    nonisolated private static func hasTwoSpaceOrderedChild(_ source: String) -> Bool {
        source.range(of: #"(?m)^ {2}\d+\.\s"#, options: .regularExpression) != nil
    }

    nonisolated private static func hasSingleLooseBulletBetweenParagraphs(_ source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        let listIndices = lines.indices.filter { isListMarker(lines[$0]) }
        guard listIndices.count == 1, let listIndex = listIndices.first else { return false }

        let hasPriorParagraph = lines[..<listIndex].contains {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let nextIndex = listIndex + 1
        guard nextIndex < lines.count else { return false }
        let hasFollowingParagraph = lines[nextIndex...].contains {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return hasPriorParagraph && hasFollowingParagraph
    }

    nonisolated static func convertsSingleUnseparatedListItemToParagraph(
        in source: String
    ) -> Bool {
        if hasSingleLooseBulletBetweenParagraphs(source) {
            return true
        }

        let lines = source.components(separatedBy: .newlines)
        return lines.indices.contains { index in
            guard isListMarker(lines[index]),
                  index > 0,
                  index + 1 < lines.count else {
                return false
            }
            return !lines[index - 1].trimmingCharacters(in: .whitespaces).isEmpty
                && !lines[index + 1].trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    nonisolated private static func occurrenceCount(of needle: String, in source: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        return source.components(separatedBy: needle).count - 1
    }
}
