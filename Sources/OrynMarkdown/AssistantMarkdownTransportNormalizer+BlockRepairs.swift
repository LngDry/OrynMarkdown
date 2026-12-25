import Foundation

/// Line passes that repair provider block artifacts before the math passes:
/// blank-line runs, empty ordered markers, nested quote payloads, display math
/// inside table cells and a `$$` opener at the end of a line.
extension AssistantMarkdownTransportNormalizer {
    /// Compatible providers sometimes serialize a mathematical quote as
    /// `> > formula >`. GFM sees the inner pair as literal prose because the
    /// second marker follows whitespace. Normalize only that explicitly
    /// math-shaped payload before either parser sees it; ordinary quoted text
    /// and fenced code remain byte-for-byte.
    nonisolated static func repairNestedMathQuotePayloads(
        _ content: String
    ) -> String {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        return content.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                return line
            }
            guard !fence.isInsideCodeFence,
                  line.hasPrefix(">"),
                  line.count > 1 else {
                return line
            }

            let afterMarker = line.index(after: line.startIndex)
            guard line[afterMarker].isWhitespace else { return line }
            let rawContent = line[afterMarker...]
                .trimmingCharacters(in: .whitespaces)
            let repaired = AssistantMarkdownQuoteLineScanner
                .normalizedQuoteContent(rawContent)
            guard repaired != rawContent else { return line }
            return "> " + repaired
        }.joined(separator: "\n")
    }

    /// Removes only a structurally empty ordered-list marker immediately
    /// followed by a real unordered item. Compatible providers occasionally
    /// emit `1.` as an abandoned outline seed and then switch to bullets; GFM
    /// otherwise paints that seed as a standalone `1`. A numbered item with
    /// any body, or one followed by ordinary prose, is preserved verbatim.
    nonisolated static func removeConfirmedEmptyOrderedListMarkers(
        _ content: String,
        keepsItemTextIndented: Bool = false
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        guard lines.count > 1 else { return content }

        var removals = IndexSet()
        for index in lines.indices {
            let marker = lines[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard marker.range(
                of: #"^\d+[.)]$"#,
                options: .regularExpression
            ) != nil else {
                continue
            }

            var next = index + 1
            while next < lines.count,
                  lines[next].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                next += 1
            }
            guard next < lines.count else { continue }
            let successor = lines[next]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard successor.range(
                of: #"^[-+*]\s+\S"#,
                options: .regularExpression
            ) != nil else {
                continue
            }
            removals.insert(index)
        }

        guard !removals.isEmpty else { return content }
        for index in removals.reversed() {
            lines.remove(at: index)
        }
        return collapsingBlankLineRuns(
            lines.joined(separator: "\n"),
            keepsItemTextIndented: keepsItemTextIndented
        )
    }

    nonisolated private static let blankLineRunExpression: NSRegularExpression = {
        guard let regex = try? NSRegularExpression(
            pattern: #"\n[ \t]*\n[ \t\n]*"#
        ) else {
            fatalError("blankLineRunExpression: invalid static pattern")
        }
        return regex
    }()

    /// Collapses each run of blank lines to one empty line. The match also
    /// takes the next line's leading blanks, which prose has always had
    /// removed. Inside a code fence those blanks are the code's indentation,
    /// so there the run ends at its last newline and the indentation stays;
    /// stripping it cost 8 of 22 stored answers with code their indentation
    /// after every blank line. A list item nested under an open one keeps its
    /// indentation too, since nothing else says that it is nested.
    ///
    /// The render ledger normalizes what the session already has, so the
    /// result must come out of a second pass unchanged. With
    /// `keepsItemTextIndented` a paragraph inside an item stays indented too:
    /// at the margin it would end the list in that second pass, and the items
    /// after it would lose their indentation there.
    nonisolated static func collapsingBlankLineRuns(
        _ source: String,
        keepsItemTextIndented: Bool = false,
        alwaysTracksItems: Bool = false
    ) -> String {
        let content = dedentingFencedCodeAfterBlankLines(source)
        let matches = blankLineRunExpression.matches(
            in: content,
            range: NSRange(content.startIndex..., in: content)
        )
        guard !matches.isEmpty else { return content }
        var result = ""
        var cursor = content.startIndex
        // Fence state is known for every line that starts before `scanned`.
        var scanned = content.startIndex
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        // Columns taken off a list item, or an item's paragraph, that follows
        // a blank line; the rest of its block loses as many
        // (`dedentingLines`).
        var blockDedent = 0
        // The same for the code of an open fence, which moves as one: by what
        // the block loses, but never by more than its opener has.
        var fenceDedent: Int?
        // Only a line indented after a blank one, or an indented item under a
        // fence or a formula, has a place that depends on the items above it.
        // Either is seen at that line: text further down moves nothing.
        // `alwaysTracksItems` is for the test that holds this to it.
        let tracksItems = alwaysTracksItems || matches.contains { match in
            Range(match.range, in: content).map {
                isIndentedLine(after: $0, in: content)
            } ?? false
        } || mayHaveIndentedItemUnderFenceOrMath(content)
        var openItems = OpenListItems()
        // Columns the outermost open item lost: the whole list is indented.
        var listDedent = 0
        var blockStart = content.startIndex
        // Where the first line of the block was written, for a block that
        // stays indented.
        var blockColumn = 0
        // The block began with a fence or a formula of an item, or inside
        // one, so no dedent says yet where an item right under it goes.
        var awaitsItem = false
        // Whether the blanks at `cursor` are still to be dedented.
        var startsLine = false
        // Columns between the block's first item and the open item it is
        // beside, whose place it takes with everything under it.
        var siblingShift = 0
        func appendBlock(upTo end: String.Index) {
            result.append(contentsOf: dedentingLines(
                of: content[cursor..<end],
                by: fenceDedent ?? blockDedent,
                includingFirst: startsLine
            ))
            cursor = end
            startsLine = true
        }
        func scanLines(upTo end: String.Index) {
            while scanned < end {
                let lineEnd = content[scanned...].firstIndex(of: "\n")
                    ?? content.endIndex
                let line = content[scanned..<lineEnd]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let isFence = fence.isFence(line)
                if tracksItems, isFence || !fence.isInsideCodeFence {
                    let indentation = content[scanned..<lineEnd]
                        .prefix { $0 == " " || $0 == "\t" }
                    let column = columns(of: indentation)
                    let isItem = OpenListItems.isListItem(line)
                    // A line further out than a block that was drawn closer
                    // in is not part of what moved: taking the same columns
                    // off an item put it beside its own parent. A marker
                    // whose text is still to come goes where the item will.
                    let leavesMovedBlock = scanned != blockStart
                        && blockDedent > listDedent
                        && column - listDedent < blockColumn
                        && !line.isEmpty
                    if (awaitsItem && isItem) || leavesMovedBlock,
                       !isFence, !openItems.isInsideDisplayMath {
                        // Placed as if a blank line came before it.
                        var entered = openItems
                        let place = entered.enterBlock(at: column - listDedent)
                        let drawn = place?.drawn ?? max(0, column - listDedent)
                        appendBlock(upTo: scanned)
                        result.append(String(repeating: " ", count: drawn))
                        cursor = indentation.endIndex
                        startsLine = false
                        if isItem {
                            openItems = entered
                            siblingShift = place?.siblingShift ?? 0
                            blockDedent = column - drawn
                            blockColumn = column - listDedent
                            awaitsItem = false
                        }
                    }
                    openItems.read(
                        isFence ? "" : line,
                        column: column - listDedent - siblingShift,
                        drawn: column - blockDedent,
                        startsBlock: scanned == blockStart
                    )
                    if isFence, fence.isInsideCodeFence {
                        if column < blockDedent { appendBlock(upTo: scanned) }
                        fenceDedent = min(column, blockDedent)
                    } else if isFence {
                        if fenceDedent != blockDedent { appendBlock(upTo: lineEnd) }
                        fenceDedent = nil
                    }
                }
                scanned = lineEnd < content.endIndex
                    ? content.index(after: lineEnd)
                    : lineEnd
            }
        }
        for found in matches {
            guard let match = Range(found.range, in: content) else { continue }
            // The line that ends where the run starts decides: an opening
            // fence line puts the run inside the code, a closing one outside.
            scanLines(upTo: match.lowerBound)
            // Blank lines never toggle a fence, so the next line to scan is
            // the one after the run's last newline.
            let lastNewline = content[match].lastIndex(of: "\n")
                ?? match.lowerBound
            appendBlock(upTo: match.lowerBound)
            result.append("\n\n")
            let takenBlanks = content[content.index(after: lastNewline)..<match.upperBound]
            siblingShift = 0
            if fence.isInsideCodeFence {
                result.append(contentsOf: dedentingLines(
                    of: takenBlanks,
                    by: fenceDedent ?? 0,
                    includingFirst: true
                ))
                blockDedent = 0
                awaitsItem = tracksItems
            } else {
                let nextLineEnd = content[match.upperBound...].firstIndex(of: "\n")
                    ?? content.endIndex
                let nextLine = content[match.upperBound..<nextLineEnd]
                let isListItem = OpenListItems.isListItem(nextLine)
                let taken = columns(of: takenBlanks)
                blockDedent = isListItem ? taken : 0
                awaitsItem = tracksItems
                    && (openItems.isInsideDisplayMath || mayBelongToItemFromTheMargin(nextLine))
                if !openItems.isInsideDisplayMath, !mayBelongToItemFromTheMargin(nextLine) {
                    let holdsIndentation = isListItem
                        || (keepsItemTextIndented && isPlainText(nextLine))
                    if holdsIndentation, let place = openItems.enterBlock(at: taken - listDedent) {
                        result.append(String(repeating: " ", count: place.drawn))
                        blockDedent = taken - place.drawn
                        blockColumn = taken - listDedent
                        siblingShift = isListItem ? place.siblingShift : 0
                    } else {
                        // At the margin nothing before it is still open.
                        openItems.closeAll()
                        listDedent = blockDedent
                    }
                }
            }
            cursor = match.upperBound
            startsLine = false
            scanned = content.index(after: lastNewline)
            blockStart = scanned
        }
        if awaitsItem || blockDedent > 0 || fenceDedent != nil {
            scanLines(upTo: content.endIndex)
        }
        appendBlock(upTo: content.endIndex)
        return result
    }

    /// Code and display formulas are written at the margin inside an item as
    /// often as indented, so they never end a list; what follows them does.
    nonisolated static func mayBelongToItemFromTheMargin(
        _ line: some StringProtocol
    ) -> Bool {
        ["```", "~~~", "$$", #"\["#].contains { line.hasPrefix($0) }
    }

    /// Whether an indented list item may follow a code fence or a display
    /// formula with no blank line between them; a false answer is exact. One
    /// pass over the UTF-8, as for `mayHaveIndentedFenceAfterBlankLine`.
    nonisolated private static func mayHaveIndentedItemUnderFenceOrMath(
        _ content: String
    ) -> Bool {
        content.utf8.withContiguousStorageIfAvailable { bytes in
            var isUnderFenceOrMath = false
            var isIndented = false
            var isBlank = true
            var previous: UInt8 = 0
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "\n"):
                    if isBlank { isUnderFenceOrMath = false }
                    isBlank = true
                    isIndented = false
                case UInt8(ascii: " "), UInt8(ascii: "\t"):
                    if isBlank { isIndented = true }
                default:
                    // The first character of a line decides whether it is an
                    // item; any byte above ASCII may start a number.
                    if isBlank, isIndented, isUnderFenceOrMath {
                        switch byte {
                        case UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "*"),
                             UInt8(ascii: "0")...UInt8(ascii: "9"), 0x80...:
                            return true
                        default:
                            break
                        }
                    }
                    isBlank = false
                    switch byte {
                    case UInt8(ascii: "`"), UInt8(ascii: "~"), UInt8(ascii: "$"):
                        if previous == byte { isUnderFenceOrMath = true }
                    case UInt8(ascii: "["), UInt8(ascii: "]"):
                        if previous == UInt8(ascii: "\\") { isUnderFenceOrMath = true }
                    default:
                        break
                    }
                }
                previous = byte
            }
            return false
        } ?? true
    }

    /// The list items open at a line, outermost first.
    nonisolated private struct OpenListItems {
        /// Where an item's marker is: `column` as it was written, without
        /// the indentation of the whole list, and `drawn` in the result.
        private struct Item {
            let column: Int
            let drawn: Int
        }

        private var items: [Item] = []
        private(set) var isInsideDisplayMath = false

        nonisolated static func isListItem(_ line: some StringProtocol) -> Bool {
            guard let first = line.first,
                  "-+*".contains(first) || first.isNumber,
                  !AssistantMarkdownDividerLineScanner.isDivider(line) else { return false }
            return line.range(
                of: #"^([-+*]|\d+[.)])[ \t]+\S"#,
                options: .regularExpression
            ) != nil
        }

        nonisolated mutating func closeAll() {
            items.removeAll()
        }

        /// Reads a line that does not follow a blank one, or the first line
        /// after one. `line` is trimmed; `startsBlock` for the latter.
        nonisolated mutating func read(
            _ line: String,
            column: Int,
            drawn: Int,
            startsBlock: Bool
        ) {
            let beganInsideDisplayMath = isInsideDisplayMath
            isInsideDisplayMath = AssistantMarkdownTransportNormalizer
                .displayMathDelimiterScan(in: line, initiallyInside: beganInsideDisplayMath)
                .isInsideAfterLine
            guard !beganInsideDisplayMath,
                  !AssistantMarkdownTransportNormalizer.mayBelongToItemFromTheMargin(line),
                  let first = line.first else { return }
            if Self.isListItem(line) {
                while let last = items.last, last.column >= column {
                    items.removeLast()
                }
                items.append(Item(column: max(0, column), drawn: max(0, drawn)))
            } else if column <= 0, startsBlock || "#>|-=*_+<".contains(first) {
                // Other text at the margin right under an item continues it.
                closeAll()
            }
        }

        /// Closes what an item or a paragraph at `column` after a blank line
        /// is not inside of, and gives the indentation to draw it at, or
        /// `nil` when no open item holds it. One column more than an item is
        /// beside that item, unless another one is exactly there; more than
        /// four past its parent would be code by itself.
        ///
        /// `siblingShift` is how far right of the item it is beside it was
        /// written. The new item takes that item's place, or a second pass,
        /// which reads both at one column, would put what follows elsewhere.
        nonisolated mutating func enterBlock(
            at column: Int
        ) -> (drawn: Int, siblingShift: Int)? {
            while let last = items.last, last.column > column {
                items.removeLast()
            }
            var sibling: Item?
            if let last = items.last, last.column >= column - 1 {
                sibling = last
                items.removeLast()
            }
            guard let parent = items.last else { return nil }
            if let sibling { return (sibling.drawn, column - sibling.column) }
            return (parent.drawn + min(column - parent.column, 4), 0)
        }
    }

    /// Not a list item, and nothing that starts another kind of block.
    nonisolated private static func isPlainText(_ line: Substring) -> Bool {
        guard let first = line.first else { return false }
        return !OpenListItems.isListItem(line) && !"#>|<".contains(first)
    }

    nonisolated private static func isIndentedLine(
        after blankLines: Range<String.Index>,
        in content: String
    ) -> Bool {
        guard let last = content[blankLines].last else { return false }
        return (last == " " || last == "\t") && blankLines.upperBound < content.endIndex
    }

    /// A list at the margin after a blank line loses the indentation of its
    /// first item; the rest of the block, up to the next blank line, loses the
    /// same columns, so its items stay siblings of the first (2026-12-15).
    /// The first line's blanks are often taken already.
    nonisolated private static func dedentingLines(
        of block: Substring,
        by width: Int,
        includingFirst: Bool
    ) -> String {
        guard width > 0 else { return String(block) }
        var lines = block.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        for index in lines.indices.dropFirst(includingFirst ? 0 : 1) {
            var remaining = width
            var start = lines[index].startIndex
            while start < lines[index].endIndex, remaining > 0 {
                let character = lines[index][start]
                guard character == " " || character == "\t" else { break }
                remaining -= character == "\t" ? 4 : 1
                start = lines[index].index(after: start)
            }
            // What a tab is wider than the dedent stays, as spaces.
            lines[index] = String(repeating: " ", count: max(0, -remaining))
                + lines[index][start...]
        }
        return lines.joined(separator: "\n")
    }

    nonisolated private static func columns(of blanks: Substring) -> Int {
        blanks.reduce(0) { total, character in
            switch character {
            case " ": total + 1
            case "\t": total + 4
            default: total
            }
        }
    }

    /// The run above takes the next line's leading blanks, so a fence opener
    /// indented under a list item moves to the margin while its code and
    /// closer keep the item's indentation: every code line began with the
    /// list's spaces (2026-10-17). Take the opener's indentation off the
    /// block's lines too, as CommonMark does for an indented fence.
    nonisolated static func dedentingFencedCodeAfterBlankLines(
        _ content: String
    ) -> String {
        guard mayHaveIndentedFenceAfterBlankLine(content) else {
            return content
        }
        return dedentingFencedCodeLines(content)
    }

    /// The walk itself, for the tests that hold the guard above to it.
    nonisolated static func dedentingFencedCodeLines(
        _ content: String
    ) -> String {
        var output: [String] = []
        var changed = false
        var dedent = 0
        var previousIsBlank = false
        for line in AssistantMarkdownLexicalScanner.lines(of: content) {
            var text = line.text
            if line.isInsideCodeFence {
                let removable = min(dedent, text.prefix { $0 == " " }.count)
                if removable > 0 {
                    text.removeFirst(removable)
                    changed = true
                }
                if line.isFence { dedent = 0 }
            } else if line.isFence {
                dedent = previousIsBlank
                    ? text.prefix { $0 == " " }.count
                    : 0
            }
            previousIsBlank = !output.isEmpty && line.trimmed.isEmpty
            output.append(text)
        }
        return changed ? output.joined(separator: "\n") : content
    }

    /// Whether the walk above could take anything off: only a fence opener
    /// that starts with a space, on a line after a blank one, sets a dedent.
    /// A superset, so a false answer is exact: "blank" is any line without a
    /// visible ASCII byte, and the fence is any run of three backticks or
    /// tildes on the line. One pass over the UTF-8, where the former guard,
    /// `contains("```") || contains("~~~")`, went through Foundation twice --
    /// ~1.3 ms on a 43k answer, every revision, the whole of the 5-9% the
    /// stream bench lost after 10-17 (PERFORMANCE-HISTORY 2026-10-22).
    nonisolated static func mayHaveIndentedFenceAfterBlankLine(
        _ content: String
    ) -> Bool {
        content.utf8.withContiguousStorageIfAvailable { bytes in
            var previousIsBlank = false
            var isBlank = true
            var startsWithSpace = false
            var atLineStart = true
            var run: UInt8 = 0
            var runLength = 0
            for byte in bytes {
                if byte == UInt8(ascii: "\n") {
                    previousIsBlank = isBlank
                    isBlank = true
                    atLineStart = true
                    runLength = 0
                    continue
                }
                if atLineStart {
                    startsWithSpace = byte == UInt8(ascii: " ")
                    atLineStart = false
                }
                if byte >= 0x21, byte <= 0x7E { isBlank = false }
                if byte == UInt8(ascii: "`") || byte == UInt8(ascii: "~") {
                    runLength = byte == run ? runLength + 1 : 1
                    run = byte
                    if runLength >= 3, previousIsBlank, startsWithSpace {
                        return true
                    }
                } else {
                    runLength = 0
                }
            }
            return false
        } ?? true
    }

    /// GFM table cells are line based and cannot own a block-level display
    /// span that starts in one physical row and closes on a later line. Dirty
    /// compatible-provider output nevertheless emits exactly that shape:
    ///
    ///     | 重构误差 | \[
    ///     \lVert X-\widehat X\rVert_F^2 = \cdots
    ///     \] |
    ///
    /// The streaming committer keeps the whole table row private until the
    /// closer arrives. Once complete, flatten the formula to an inline-owned
    /// cell before GFM sees it. This preserves the explicit table semantics
    /// without exposing a card whose value is a lone backslash.
    nonisolated static func flattenDisplayMathInsideMarkdownTableCells(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var lineIndex = 0

        while lineIndex < lines.count {
            let trimmed = lines[lineIndex]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                lineIndex += 1
                continue
            }
            guard !fence.isInsideCodeFence,
                  trimmed.hasPrefix("|"),
                  let opening = displayMathOpeningRange(in: lines[lineIndex]),
                  lines[lineIndex][..<opening.lowerBound].contains("|") else {
                lineIndex += 1
                continue
            }

            var closerLine = lineIndex
            var closer: EscapedDisplayMathDelimiter?
            var searchStart = opening.upperBound
            while closerLine < lines.count {
                if let candidate = nextEscapedDisplayMathDelimiter(
                    in: lines[closerLine],
                    from: searchStart
                ), candidate.bracket == "]" {
                    closer = candidate
                    break
                }
                closerLine += 1
                if closerLine < lines.count {
                    searchStart = lines[closerLine].startIndex
                }
            }
            guard let closer,
                  closerLine > lineIndex else {
                lineIndex += 1
                continue
            }

            let suffix = String(lines[closerLine][closer.range.upperBound...])
            guard suffix.trimmingCharacters(in: .whitespaces) == "|" else {
                lineIndex += 1
                continue
            }

            var bodyLines = [String(lines[lineIndex][opening.upperBound...])]
            if closerLine > lineIndex + 1 {
                bodyLines.append(contentsOf: lines[(lineIndex + 1)..<closerLine])
            }
            bodyLines.append(String(lines[closerLine][..<closer.range.lowerBound]))
            let body = bodyLines
                .joined(separator: " ")
                .replacingOccurrences(
                    of: #"\s+"#,
                    with: " ",
                    options: .regularExpression
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard isHighConfidenceDisplayMathBody(body) else {
                lineIndex += 1
                continue
            }

            let prefix = String(lines[lineIndex][..<opening.lowerBound])
            lines.replaceSubrange(
                lineIndex...closerLine,
                with: [
                    prefix
                        + #"\("#
                        + normalizeClassifiedMathSource(body)
                        + #"\)"#
                        + suffix
                ]
            )
            lineIndex += 1
        }

        return lines.joined(separator: "\n")
    }

    /// Some providers attach a block-dollar opener to the explanatory prose
    /// immediately before it (`重建误差： $$`). swift-markdown is then free to
    /// divide the two dollars across inline nodes before the math adapter sees
    /// them. Separate only a *paired*, line-trailing opener whose intervening
    /// body is independently equation-shaped. The prefix before `$$` is
    /// copied byte-for-byte and the inserted boundary is after that prefix, so
    /// the streaming ledger can append it without revising visible content.
    nonisolated static func separateLineTrailingDollarDisplayOpeners(
        _ content: String
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var index = 0

        while index < lines.count {
            let trimmed = lines[index]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fence.isFence(trimmed) {
                index += 1
                continue
            }
            guard !fence.isInsideCodeFence,
                  let opener = firstUnescapedDollarDisplayDelimiterRange(
                      in: lines[index]
                  ) else {
                index += 1
                continue
            }

            let prefix = String(lines[index][..<opener.lowerBound])
            let suffix = lines[index][opener.upperBound...]
            guard !prefix.trimmingCharacters(in: .whitespaces).isEmpty,
                  suffix.trimmingCharacters(in: .whitespaces).isEmpty else {
                index += 1
                continue
            }

            var closer: Int?
            var search = index + 1
            while search < lines.count {
                let candidate = lines[search]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if isCodeFenceLine(candidate) { break }
                if candidate == "$$" {
                    closer = search
                    break
                }
                if containsUnescapedDollarDisplayDelimiter(lines[search]) {
                    break
                }
                search += 1
            }

            guard let closer else {
                index += 1
                continue
            }
            let body = lines[(index + 1)..<closer].joined(separator: "\n")
            guard isHighConfidenceDollarDisplayMathBody(body) else {
                index += 1
                continue
            }

            let indentation = lines[index].prefix { $0 == " " || $0 == "\t" }
            lines[index] = prefix
            lines.insert("", at: index + 1)
            lines.insert("\(indentation)$$", at: index + 2)
            index = closer + 3
        }

        return lines.joined(separator: "\n")
    }
}
