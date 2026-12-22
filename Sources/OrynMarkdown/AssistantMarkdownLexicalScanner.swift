import Foundation

/// The one place that answers Markdown's lexical questions: *where is this
/// position* (inside a fenced code block, inside a code span) and *what is a
/// delimiter* (which pipes cut a table row).
///
/// The streaming source committer, the transport normalizer, the table
/// normalizer, the render ledger and the parser-routing fallback each used to
/// answer them with their own copy of the same scan. The copies then drifted:
/// the link boundary skipped fenced code while the tag and entity boundaries
/// did not, and three different splitters disagreed about a pipe inside a code
/// span, which is how one screenshot produced four separate fixes
/// A rule that lives here is answered the same way
/// for every caller.
///
/// Conventions, chosen to match what the callers already did:
/// - fences follow CommonMark: an opener is a run of
///   three or more backticks or tildes after trimming leading whitespace, and
///   a backtick opener's info string holds no backtick; only a run of the
///   same character, at least as long, with no info string after it closes
///   the block (`closes`). Everything else inside is code: a four-backtick
///   fence can quote a three-backtick one, and `` ```python `` inside a block
///   does not end it;
/// - `Line.isInsideCodeFence` describes the line's own content, so it is
///   `false` on an opener and `true` on a closer;
/// - an unclosed fence runs to the end of the content, which is what the
///   parser does with a half-streamed block.
enum AssistantMarkdownLexicalScanner {
    /// One physical line with the fence state it is read in.
    nonisolated struct Line {
        let index: Int
        let text: String
        /// `text` without leading or trailing whitespace, which is what every
        /// line-shape test (fence, table row, list marker) is applied to.
        let trimmed: String
        /// This line is a fence opener or closer, not content.
        let isFence: Bool
        /// This line's content belongs to a fenced code block.
        let isInsideCodeFence: Bool
    }

    /// A fenced code block's opening fence: its character and run length.
    nonisolated struct Fence: Equatable {
        let character: Character
        let length: Int
    }

    /// Whether the line has the shape of an opening fence. Only a
    /// `FenceTracker` knows whether a given one opens or closes a block, or is
    /// code inside one.
    nonisolated static func isCodeFenceLine(_ trimmedLine: String) -> Bool {
        openingFence(trimmedLine) != nil
    }

    /// The fence `trimmedLine` would open: a run of at least three backticks
    /// or tildes. A backtick fence's info string may not contain a backtick,
    /// so `` ```print()``` 是一个函数 `` is prose with a code span in it.
    nonisolated static func openingFence(_ trimmedLine: String) -> Fence? {
        guard let byte = trimmedLine.utf8.first,
              byte == UInt8(ascii: "`") || byte == UInt8(ascii: "~") else {
            return nil
        }
        let character = Character(Unicode.Scalar(byte))
        let length = trimmedLine.prefix { $0 == character }.count
        guard length >= 3 else { return nil }
        if character == "`", trimmedLine.dropFirst(length).contains("`") {
            return nil
        }
        return Fence(character: character, length: length)
    }

    /// Whether `trimmedLine` closes `fence`: the same character, at least as
    /// many of them, and nothing after them that reads as an info string.
    ///
    /// CommonMark allows nothing at all after a closer. The one departure is
    /// a closer a provider glued to the next line, `` ```#### 资源管理 ``: the
    /// GFM source repair (`AssistantMarkdownControlNormalizer`) splits it,
    /// so it closes here too, or every pass would read the rest of the
    /// answer as code. A word that could name a language (`` ```python ``,
    /// `` ```c++ 示例 ``) is another fence's opening line quoted inside this
    /// block, and stays code.
    nonisolated static func closes(_ trimmedLine: String, _ fence: Fence) -> Bool {
        // Every line of code comes here in every pass; almost none starts
        // with the fence character.
        guard trimmedLine.utf8.first == fence.character.asciiValue else {
            return false
        }
        let length = trimmedLine.prefix { $0 == fence.character }.count
        guard length >= fence.length else { return false }
        return !startsWithInfoString(trimmedLine.dropFirst(length))
    }

    /// Whether the text after a fence run starts with a word that could be a
    /// language name: an ASCII letter, then letters, digits or `_+#.-`.
    nonisolated private static func startsWithInfoString(
        _ text: Substring
    ) -> Bool {
        let word = text.drop { $0.isWhitespace }.prefix { !$0.isWhitespace }
        guard let first = word.first, first.isASCII, first.isLetter else {
            return false
        }
        return word.allSatisfy { character in
            character.isASCII
                && (character.isLetter || character.isNumber
                    || "_+#.-".contains(character))
        }
    }

    /// Fence state for a pass that walks lines one at a time.
    ///
    /// `lines(of:)` is the better answer when the pass only reads, but several
    /// normalization passes insert or remove lines as they go, which
    /// invalidates a precomputed state. They each kept their own
    /// `var isInsideCodeFence` with the same three lines of bookkeeping; this
    /// is that bookkeeping, once.
    nonisolated struct FenceTracker {
        /// The fence of the block the next line would be read in.
        private(set) var openFence: Fence?

        var isInsideCodeFence: Bool { openFence != nil }

        /// Feeds the next line and reports whether it is a fence line rather
        /// than content, which is what a caller skips before consulting
        /// `isInsideCodeFence` for the lines that follow. Inside a block only
        /// its closer is a fence line; any other line is code.
        @discardableResult
        mutating func isFence(_ trimmedLine: String) -> Bool {
            if let openFence {
                guard closes(trimmedLine, openFence) else { return false }
                self.openFence = nil
                return true
            }
            guard let fence = openingFence(trimmedLine) else { return false }
            openFence = fence
            return true
        }
    }

    /// Every line of `content` with its fence state, in order.
    nonisolated static func lines(of content: String) -> [Line] {
        var result: [Line] = []
        var fence = FenceTracker()
        for (index, text) in content.components(separatedBy: "\n").enumerated() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isInsideCodeFence = fence.isInsideCodeFence
            let isFence = fence.isFence(trimmed)
            result.append(Line(
                index: index,
                text: text,
                trimmed: trimmed,
                isFence: isFence,
                isInsideCodeFence: isInsideCodeFence
            ))
        }
        return result
    }

    /// Whether the character at `index` belongs to a fenced code block.
    ///
    /// The partial line `index` sits on counts: a position right after a
    /// `` ``` `` that has not reached its newline yet is already the fence's
    /// own line, not the code inside it. That is what the streaming committer
    /// has always done here, and holding a construct depends on it.
    nonisolated static func isInsideCodeFence(
        in content: String,
        at index: String.Index
    ) -> Bool {
        let prefix = content[..<index]
        if let answer = prefix.utf8.withContiguousStorageIfAvailable({
            isInsideCodeFence(lines: $0)
        }), let answer {
            return answer
        }
        var fence = FenceTracker()
        for line in prefix.components(separatedBy: .newlines) {
            fence.isFence(line.trimmingCharacters(in: .whitespaces))
        }
        return fence.isInsideCodeFence
    }

    /// The walk above over UTF-8, without splitting the whole prefix into
    /// strings: the streaming committer asks this several times a revision,
    /// and the split was most of what that cost. Lines are found with
    /// `memchr`, and only a line that may start with a fence character is
    /// handed to the tracker; `isFence` changes nothing for any other
    /// (`openingFence` and `closes` both look at the first byte). Nil, for
    /// the walk above to answer, when a line could end in anything but `\n`:
    /// `.newlines` also splits at `\r`, U+000B, U+000C, U+0085, U+2028 and
    /// U+2029.
    nonisolated private static func isInsideCodeFence(
        lines bytes: UnsafeBufferPointer<UInt8>
    ) -> Bool? {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return false }
        let count = bytes.count
        func find(_ byte: UInt8, from start: Int) -> Int? {
            guard start < count,
                  let found = memchr(base + start, Int32(byte), count - start)
            else { return nil }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
        }
        for byte: UInt8 in [0x0B, 0x0C, 0x0D] where find(byte, from: 0) != nil {
            return nil
        }
        var lead = find(0xC2, from: 0)
        while let position = lead {
            if position + 1 < count, bytes[position + 1] == 0x85 { return nil }
            lead = find(0xC2, from: position + 1)
        }
        lead = find(0xE2, from: 0)
        while let position = lead {
            if position + 2 < count, bytes[position + 1] == 0x80,
               bytes[position + 2] == 0xA8 || bytes[position + 2] == 0xA9 {
                return nil
            }
            lead = find(0xE2, from: position + 1)
        }

        var fence = FenceTracker()
        var lineStart = 0
        while true {
            let lineEnd = find(UInt8(ascii: "\n"), from: lineStart) ?? count
            if startsWithFenceCharacter(bytes, from: lineStart, to: lineEnd) {
                let line = String(decoding: UnsafeBufferPointer(
                    rebasing: bytes[lineStart..<lineEnd]
                ), as: UTF8.self)
                fence.isFence(line.trimmingCharacters(in: .whitespaces))
            }
            guard lineEnd < count else { break }
            lineStart = lineEnd + 1
        }
        return fence.isInsideCodeFence
    }

    // MARK: - Code spans

    /// The ranges a line's code spans occupy, backticks included. A run of
    /// backticks opens a span only when a run of the same length closes it, as
    /// CommonMark requires; a lone backtick is ordinary text, which is also
    /// what a half-written cell looks like while it streams.
    /// Spans whose `|` is cell content, not a delimiter: closed code spans
    /// and formulas the transport normalizer has already wrapped in its
    /// markers. A model writes `$ R = \frac{1}{\limsup |a_n|^{1/n}} $` and
    /// `$ |x|< R $` in a table without escaping the bars; cut at them, the
    /// row lost its formulas and its columns (2026-10-01). An inner
    /// span that starts inside an earlier one belongs to it.
    nonisolated static func cellContentSpanRanges(
        in characters: [Character]
    ) -> [Range<Int>] {
        var spans = codeSpanRanges(in: characters)
        var index = 0
        while index < characters.count {
            let closer: Character
            switch characters[index] {
            case AssistantMarkdownTransportNormalizer.mathOpenMarker:
                closer = AssistantMarkdownTransportNormalizer.mathCloseMarker
            case AssistantMarkdownTransportNormalizer.displayMathOpenMarker:
                closer = AssistantMarkdownTransportNormalizer.displayMathCloseMarker
            default:
                index += 1
                continue
            }
            guard let end = characters[(index + 1)...].firstIndex(of: closer) else {
                break
            }
            spans.append(index..<(end + 1))
            index = end + 1
        }
        var result: [Range<Int>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound })
        where span.lowerBound >= (result.last?.upperBound ?? 0) {
            result.append(span)
        }
        return result
    }

    nonisolated static func codeSpanRanges(in characters: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var index = 0
        var isEscaped = false
        while index < characters.count {
            let character = characters[index]
            if character == "`", !isEscaped {
                let openerEnd = backtickRunEnd(in: characters, from: index)
                guard let closer = closingBacktickRun(
                    length: openerEnd - index,
                    in: characters,
                    from: openerEnd
                ) else {
                    index = openerEnd
                    continue
                }
                ranges.append(index..<closer.upperBound)
                index = closer.upperBound
                continue
            }
            isEscaped = character == "\\" && !isEscaped
            index += 1
        }
        return ranges
    }

    /// The backtick run that opens a code span no later run on the line
    /// closes, when it is the only such run: the span a streamed line is
    /// still writing. With two or more unmatched runs nothing says which one
    /// the provider means, so there is no answer. Pairing and escapes are
    /// `codeSpanRanges`'s.
    nonisolated static func unclosedCodeSpanOpener(
        in characters: [Character]
    ) -> Range<Int>? {
        var opener: Range<Int>?
        var index = 0
        var isEscaped = false
        while index < characters.count {
            let character = characters[index]
            if character == "`", !isEscaped {
                let openerEnd = backtickRunEnd(in: characters, from: index)
                if let closer = closingBacktickRun(
                    length: openerEnd - index,
                    in: characters,
                    from: openerEnd
                ) {
                    index = closer.upperBound
                } else {
                    guard opener == nil else { return nil }
                    opener = index..<openerEnd
                    index = openerEnd
                }
                continue
            }
            isEscaped = character == "\\" && !isEscaped
            index += 1
        }
        return opener
    }

    nonisolated private static func backtickRunEnd(
        in characters: [Character],
        from start: Int
    ) -> Int {
        var end = start
        while end < characters.count, characters[end] == "`" {
            end += 1
        }
        return end
    }

    nonisolated private static func closingBacktickRun(
        length: Int,
        in characters: [Character],
        from start: Int
    ) -> Range<Int>? {
        var index = start
        while index < characters.count {
            guard characters[index] == "`" else {
                index += 1
                continue
            }
            let end = backtickRunEnd(in: characters, from: index)
            if end - index == length {
                return index..<end
            }
            index = end
        }
        return nil
    }

    /// Where `content` is code: each fenced block from its opening fence to
    /// the end of its closer, and each code span on the other lines. The
    /// newlines around a block and between prose lines belong to no range, so
    /// a pass that resets line-local state at a newline still sees every one
    /// outside code. An unclosed fence runs to the end; a backtick run with
    /// no closer on its line is text (`codeSpanRanges`).
    ///
    /// A pass that walks the whole answer on every streamed revision asks
    /// this once instead of keeping its own backtick state.
    nonisolated static func codeRanges(in content: String) -> [Range<String.Index>] {
        if let ranges = content.utf8.withContiguousStorageIfAvailable({
            codeRanges(in: content, bytes: $0)
        }) {
            return ranges
        }
        // A bridged string has no contiguous UTF-8 to scan; scan a copy.
        // The offsets map back through `content.utf8` all the same.
        return Array(content.utf8).withUnsafeBufferPointer {
            codeRanges(in: content, bytes: $0)
        }
    }

    /// `codeRanges(in:)` over the answer's UTF-8. Lines are found with
    /// `memchr`, and a line is read as characters only when it can hold
    /// code: inside a block, starting with a fence character, or holding a
    /// backtick. Walking every line, a Debug build spent up to 1.2 ms more
    /// on each streamed revision of a 32k-character answer, two thirds again
    /// the committer's whole scan.
    nonisolated private static func codeRanges(
        in content: String,
        bytes: UnsafeBufferPointer<UInt8>
    ) -> [Range<String.Index>] {
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return [] }
        let count = bytes.count
        func find(_ byte: Character, from start: Int, to end: Int) -> Int? {
            guard start < end,
                  let found = memchr(base + start, Int32(byte.asciiValue!), end - start)
            else { return nil }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found))
        }
        guard find("`", from: 0, to: count) != nil || find("~", from: 0, to: count) != nil else {
            return []
        }

        // Offsets only grow, so each index is reached from the one before.
        let utf8 = content.utf8
        var cursor = utf8.startIndex
        var cursorOffset = 0
        func index(at offset: Int) -> String.Index {
            cursor = utf8.index(cursor, offsetBy: offset - cursorOffset)
            cursorOffset = offset
            return cursor
        }

        var ranges: [Range<String.Index>] = []
        var fence = FenceTracker()
        // The byte offset a block of code lines began at, until it ends.
        var blockStart: Int?
        var lineStart = 0
        while true {
            let lineEnd = find("\n", from: lineStart, to: count) ?? count
            let mayBeFence = startsWithFenceCharacter(bytes, from: lineStart, to: lineEnd)
            let hasBacktick = !fence.isInsideCodeFence
                && find("`", from: lineStart, to: lineEnd) != nil
            var isCode = fence.isInsideCodeFence
            if mayBeFence {
                let trimmed = String(decoding: UnsafeBufferPointer(
                    rebasing: bytes[lineStart..<lineEnd]
                ), as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if fence.isFence(trimmed) { isCode = true }
            }
            if isCode {
                if blockStart == nil { blockStart = lineStart }
            } else {
                if let start = blockStart {
                    // The block ended on the line before this one.
                    ranges.append(index(at: start)..<index(at: lineStart - 1))
                    blockStart = nil
                }
                if hasBacktick {
                    let lineRange = index(at: lineStart)..<index(at: lineEnd)
                    let line = content[lineRange]
                    let indices = Array(line.indices) + [lineRange.upperBound]
                    for span in codeSpanRanges(in: Array(line)) {
                        ranges.append(indices[span.lowerBound]..<indices[span.upperBound])
                    }
                }
            }
            guard lineEnd < count else { break }
            lineStart = lineEnd + 1
        }
        if let start = blockStart {
            ranges.append(index(at: start)..<index(at: count))
        }
        return ranges
    }

    /// Whether the line's first visible character may be a fence character.
    /// Spaces and tabs are skipped here; a line that starts with any other
    /// space (U+3000, U+00A0) answers yes so that the caller trims it as
    /// characters, which is what `FenceTracker` is fed everywhere else.
    nonisolated private static func startsWithFenceCharacter(
        _ bytes: UnsafeBufferPointer<UInt8>,
        from start: Int,
        to end: Int
    ) -> Bool {
        var position = start
        while position < end {
            switch bytes[position] {
            case UInt8(ascii: " "), UInt8(ascii: "\t"):
                position += 1
            case UInt8(ascii: "`"), UInt8(ascii: "~"):
                return true
            case 0xC2, 0xE1, 0xE2, 0xE3:
                // The lead bytes of every space separator above ASCII. CJK
                // text starts at 0xE4 and never gets here.
                var iterator = UnsafeBufferPointer(rebasing: bytes[position..<end])
                    .makeIterator()
                var decoder = UTF8()
                if case .scalarValue(let scalar) = decoder.decode(&iterator) {
                    return scalar.properties.generalCategory == .spaceSeparator
                }
                return false
            default:
                return false
            }
        }
        return false
    }

    // MARK: - Table delimiters

    /// Splits a table line on the pipes that delimit its cells, keeping each
    /// cell's source. GFM reads `\|` as a literal pipe inside a cell, code
    /// spans included. A pipe inside a closed code span is content too:
    /// providers often leave it unescaped (`` `x |= n` ``) and cmark-gfm would
    /// cut the cell there, so it comes back escaped.
    nonisolated static func rawTableCells(in line: String) -> [String] {
        let characters = Array(line)
        let spans = cellContentSpanRanges(in: characters)
        var cells: [String] = []
        var current = ""
        var index = 0
        var isEscaped = false
        while index < characters.count {
            if let span = spans.first(where: { $0.lowerBound == index }) {
                var isCodeEscaped = false
                for position in span {
                    let character = characters[position]
                    if character == "|", !isCodeEscaped {
                        current.append("\\")
                    }
                    current.append(character)
                    isCodeEscaped = character == "\\" && !isCodeEscaped
                }
                index = span.upperBound
                isEscaped = false
                continue
            }
            let character = characters[index]
            if character == "|", !isEscaped {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
            isEscaped = character == "\\" && !isEscaped
            index += 1
        }
        cells.append(current)
        return cells
    }

    /// Where the pipes that delimit a table line's cells are: the ones
    /// `rawTableCells` splits at, so there is one fewer of them than cells.
    nonisolated static func tableDelimiterIndices(in line: String) -> [String.Index] {
        let characters = Array(line)
        let indices = Array(line.indices)
        let spans = cellContentSpanRanges(in: characters)
        var delimiters: [String.Index] = []
        var index = 0
        var isEscaped = false
        while index < characters.count {
            if let span = spans.first(where: { $0.lowerBound == index }) {
                index = span.upperBound
                isEscaped = false
                continue
            }
            let character = characters[index]
            if character == "|", !isEscaped {
                delimiters.append(indices[index])
            }
            isEscaped = character == "\\" && !isEscaped
            index += 1
        }
        return delimiters
    }

    /// How many cells a row encloses, or `nil` when the line is not a row.
    /// Counted on real delimiters, so a pipe inside a code span or an escape
    /// does not inflate it.
    nonisolated static func tableCellCount(in line: String) -> Int? {
        guard line.trimmingCharacters(in: .whitespaces).hasPrefix("|") else {
            return nil
        }
        let delimiterCount = rawTableCells(in: line).count - 1
        // A leading and a trailing delimiter enclose `delimiterCount - 1`
        // cells.
        return delimiterCount >= 3 ? delimiterCount - 1 : nil
    }

    /// Whether a line still carries a pipe inside a code span that no escape
    /// protects. `rawTableCells` escapes those, so this reports on source the
    /// table normalizer has not canonicalized yet.
    nonisolated static func hasUnescapedPipeInsideInlineCode(in line: String) -> Bool {
        let characters = Array(line)
        for span in codeSpanRanges(in: characters) {
            var isEscaped = false
            for position in span {
                let character = characters[position]
                if character == "|", !isEscaped {
                    return true
                }
                isEscaped = character == "\\" && !isEscaped
            }
        }
        return false
    }
}
