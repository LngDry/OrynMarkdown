import Foundation

enum AssistantMarkdownControlNormalizer {
    /// Keeps provider transport cleanup that is safe for CommonMark/GFM while
    /// deliberately avoiding legacy boundary-recovery rewrites. Rewriting an
    /// otherwise valid source before GFM parses it can split emphasis, code,
    /// and command-line arguments.
    nonisolated static func normalizeForGFM(_ content: String) -> String {
        let normalizedLines = transformLinesOutsideCode(in: separateInlineCodeFences(in: content)) { line in
            normalizeHeadingLine(
                normalizeCompactListLine(line)
            )
        }
        return separateStandaloneSectionLabelsFromLists(
            in: separateTrailingStrongSectionLabelsFromListItems(normalizedLines)
        )
    }

    nonisolated static func normalize(_ content: String) -> String {
        transformLinesOutsideCode(in: separateInlineCodeFences(in: content)) { line in
            normalizeHeadingLine(
                normalizeCompactListLine(
                    AssistantMarkdownBlockBoundaryRecoverer.recover(
                        in: line
                    )
                )
            )
        }
    }

    /// Applies compatibility repairs only to completed provider output that is
    /// about to be presented. Keeping these rewrites out of the core parser
    /// preserves CommonMark nesting and unfinished inline markers for callers
    /// that need source-faithful parsing.
    nonisolated static func normalizeProviderArtifactsForPresentation(
        _ content: String,
        repairsDanglingStrongOnFinalLine: Bool = true
    ) -> String {
        let nestedLists = recoverShallowChildrenOfOrderedItems(in: content)
        return transformLinesOutsideCodeWithPosition(in: nestedLists) { line, isFinalLine in
            let repairedLine = removeDanglingInlineCodeMarker(from: line)
            guard repairsDanglingStrongOnFinalLine || !isFinalLine else {
                return repairedLine
            }
            return closeDanglingStrongSpan(in: repairedLine)
        }
    }

    /// A physical line is an immutable streaming boundary. If a provider
    /// starts `**` on that line and forgets the closer, finish the strong span
    /// locally before parsing instead of allowing CommonMark to consume later
    /// lines or render only part of the intended emphasis. Active lines are
    /// still held by the source committer, so this never revises visible text.
    nonisolated static func closeDanglingStrongSpan(in line: String) -> String {
        var index = line.startIndex
        var markerCount = 0
        var inlineCodeRunLength: Int?

        while index < line.endIndex {
            if line[index] == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : next
                continue
            }
            guard line[index] == "*" || line[index] == "`" else {
                index = line.index(after: index)
                continue
            }

            let marker = line[index]
            var end = line.index(after: index)
            while end < line.endIndex, line[end] == marker {
                end = line.index(after: end)
            }
            let runLength = line.distance(from: index, to: end)
            if marker == "`" {
                if inlineCodeRunLength == runLength {
                    inlineCodeRunLength = nil
                } else if inlineCodeRunLength == nil {
                    inlineCodeRunLength = runLength
                }
            } else if inlineCodeRunLength == nil, runLength == 2 {
                markerCount += 1
            }
            index = end
        }

        return markerCount.isMultiple(of: 2) ? line : line + "**"
    }

    /// Chat providers commonly indent bullets below an ordered item by two
    /// spaces. That visually expresses nesting, but CommonMark requires the
    /// child to begin at the ordered item's content column (three or more
    /// spaces for `1. `). Promote only this contextual shape; unlike the old
    /// global rule, it never deletes indentation or flattens valid hierarchy.
    nonisolated static func recoverShallowChildrenOfOrderedItems(
        in content: String
    ) -> String {
        var parent = OpenOrderedItem()
        return recoverShallowChildrenOfOrderedItems(in: content, under: &parent)
    }

    /// The top-level ordered item open at a point of an answer.
    nonisolated struct OpenOrderedItem: Equatable, Sendable {
        var isOpen = false
        /// Its text ends in a colon, so a bullet at the margin is its child.
        var invitesChildList = false
        /// Where its last promoted child was, whose own children move along.
        var promotedChildIndentation: Int?
    }

    /// `parent` is the ordered item open where `content` starts, and where it
    /// ends afterwards.
    nonisolated static func recoverShallowChildrenOfOrderedItems(
        in content: String,
        under parent: inout OpenOrderedItem
    ) -> String {
        var output: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        // `content` starts an answer or a block of one.
        var followsBlankLine = true

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let startsBlock = followsBlankLine
            followsBlankLine = trimmed.isEmpty
            if fence.isFence(trimmed) {
                output.append(rawLine)
                continue
            }
            guard !fence.isInsideCodeFence else {
                output.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                // A blank line is legal between an ordered item and its
                // child list. GPT-style providers often emit that blank line
                // and then indent the child by only two spaces. Preserve the
                // open parent until a real root-level block proves that the
                // hierarchy ended.
                output.append(rawLine)
                continue
            }

            if rawLine.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil {
                parent = OpenOrderedItem()
                parent.isOpen = true
                parent.invitesChildList = orderedLineInvitesChildList(rawLine)
                output.append(rawLine)
                continue
            }

            // Dirty model output often emits the first child bullet at column
            // zero and the remaining siblings with one or two spaces:
            //
            //   4. **Books:**
            //   - First
            //     - Second
            //
            // Once the ordered label explicitly introduces a list with a
            // colon, the zero-column bullet cannot be a competing paragraph.
            // Promote it to the same CommonMark child column as the following
            // shallow bullets. This is decided before either row is rendered,
            // so no visible indentation is revised later.
            if parent.isOpen,
               parent.invitesChildList,
               rawLine.range(
                   of: #"^(?:[-+*][ ]+)"#,
                   options: .regularExpression
               ) != nil {
                parent.promotedChildIndentation = nil
                output.append("    " + rawLine)
                continue
            }

            if parent.isOpen,
               rawLine.range(
                   of: #"^[ ]{1,3}(?:[-+*][ ]+|\d+\.[ ]+)"#,
                   options: .regularExpression
               ) != nil {
                parent.promotedChildIndentation = rawLine.prefix { $0 == " " }.count
                output.append("    " + String(rawLine.drop { $0 == " " }))
                continue
            }

            if rawLine.first?.isWhitespace != true {
                parent = OpenOrderedItem()
            } else if let child = parent.promotedChildIndentation,
                      // `1. a` / `   - b` / `     - c`: with `b` moved to
                      // column four, `c` at five was its sibling.
                      (2...5).contains(rawLine.prefix { $0 == " " }.count - child),
                      rawLine.range(
                          of: #"^ +(?:[-+*]|\d+\.) "#,
                          options: .regularExpression
                      ) != nil {
                output.append(String(repeating: " ", count: 4 - child) + rawLine)
                continue
            } else if startsBlock, !startsWithListMarker(trimmed) {
                // After a paragraph of its own the item no longer ends in
                // the colon, and a bullet at the margin is not its child.
                parent.invitesChildList = false
            }
            output.append(rawLine)
        }
        return output.joined(separator: "\n")
    }

    nonisolated private static func orderedLineInvitesChildList(
        _ rawLine: String
    ) -> Bool {
        guard let marker = rawLine.range(
            of: #"^\d+\.\s+"#,
            options: .regularExpression
        ) else {
            return false
        }
        var label = rawLine[marker.upperBound...]
            .trimmingCharacters(in: .whitespaces)
        while let last = label.last,
              last == "*" || last == "_" || last == "`" {
            label.removeLast()
            label = label.trimmingCharacters(in: .whitespaces)
        }
        return label.hasSuffix(":") || label.hasSuffix("：")
    }

    /// A structural render item is parsed without the parent container that
    /// supplied its absolute source indentation. Remove that shared baseline
    /// from every physical line at once, retaining only indentation *within*
    /// the item. Trimming the whole String with `.whitespacesAndNewlines`
    /// instead removed spaces from the first line alone and produced exactly
    /// the one-root-plus-indented-siblings shape seen in the UI.
    nonisolated static func rebaseListBlockForIndependentParsing(
        _ source: String
    ) -> String {
        let lines = source.components(separatedBy: .newlines)
        guard let firstContentLine = lines.first(where: {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty
        }) else {
            return source
        }
        guard startsWithListMarker(
            firstContentLine.trimmingCharacters(in: .whitespaces)
        ) else { return source }

        let baseline = firstContentLine.prefix { $0 == " " || $0 == "\t" }
            .reduce(0) { total, character in
                total + (character == "\t" ? 4 : 1)
            }
        guard baseline > 0 else { return source }

        return lines.map { line in
            var remaining = baseline
            var index = line.startIndex
            while index < line.endIndex, remaining > 0 {
                if line[index] == " " {
                    remaining -= 1
                } else if line[index] == "\t" {
                    remaining = max(0, remaining - 4)
                } else {
                    break
                }
                index = line.index(after: index)
            }
            return String(line[index...])
        }.joined(separator: "\n")
    }

    nonisolated static func startsWithListMarker(_ line: String) -> Bool {
        line.hasPrefix("- ")
            || line.hasPrefix("+ ")
            || line.hasPrefix("* ")
            || line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) != nil
    }

    /// A completed provider line sometimes contains a lone backtick after a
    /// line wrap (`new/\n`delete`). It is not a valid code span and routing the
    /// entire response to the permissive fallback exposes the marker. Remove
    /// only the final unmatched, unescaped single marker on that line; paired
    /// code spans and fenced code remain untouched.
    nonisolated static func removeDanglingInlineCodeMarker(from line: String) -> String {
        var markerIndices: [String.Index] = []
        var index = line.startIndex

        while index < line.endIndex {
            guard line[index] == "`" else {
                index = line.index(after: index)
                continue
            }

            var runEnd = line.index(after: index)
            while runEnd < line.endIndex, line[runEnd] == "`" {
                runEnd = line.index(after: runEnd)
            }
            let runLength = line.distance(from: index, to: runEnd)
            let isEscaped = index > line.startIndex && line[line.index(before: index)] == "\\"
            if runLength == 1, !isEscaped {
                markerIndices.append(index)
            }
            index = runEnd
        }

        guard markerIndices.count.isMultiple(of: 2) == false,
              let danglingIndex = markerIndices.last else {
            return line
        }

        var result = line
        result.remove(at: danglingIndex)
        return result
    }

    nonisolated static func normalizeHeadingLine(_ line: String) -> String {
        line
            .components(separatedBy: .newlines)
            .map(normalizeSingleHeadingLine)
            .joined(separator: "\n")
    }

    nonisolated static func normalizeCompactListLine(_ line: String) -> String {
        line
            .replacingOccurrences(
                of: #"(?m)^([ \t]*)-([^\s\-])"#,
                with: "$1- $2",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?m)^([ \t]*\d+)\.([^\s])"#,
                with: "$1. $2",
                options: .regularExpression
            )
    }

    /// Some providers emit a code fence without either the boundary before it
    /// or the newline after its info string. A regular expression cannot tell
    /// an opening fence from a closing fence and used to consume text after a
    /// closing fence as its language (`####`, `class`, ...). Scan fences with
    /// state so only opening fences are allowed to own an info string.
    ///
    /// The fence rules are the lexical scanner's: a
    /// block is closed only by its own character, at least as many of them,
    /// and at a line start only by a line `closes` accepts, so a
    /// four-backtick block keeps the three-backtick fences it quotes and a
    /// `` ```python `` line inside a block stays code. A backtick run with
    /// another backtick later on its line is a code span, not a fence. The
    /// glued repairs are kept only where they are unambiguous: mid-line, a
    /// run closes a block only at the end of its line, and opens one only
    /// when nothing but its language follows.
    private nonisolated static func separateInlineCodeFences(in content: String) -> String {
        var output = ""
        var cursor = content.startIndex
        var openFence: AssistantMarkdownLexicalScanner.Fence?

        while let found = nextFence(in: content, from: cursor) {
            let runStart = found.range.lowerBound
            let character: Character = found.marker == "```" ? "`" : "~"
            let runEnd = content[runStart...].firstIndex { $0 != character }
                ?? content.endIndex
            let runLength = content.distance(from: runStart, to: runEnd)
            let lineStart = content[..<runStart].lastIndex(of: "\n")
                .map { content.index(after: $0) }
                ?? content.startIndex
            let lineEnd = content[runEnd...].firstIndex(of: "\n")
                ?? content.endIndex
            // Quote markers are the line's container, not text before the
            // fence: `> ```python` is a fence inside a quote, and breaking it
            // out left the quote's `>` behind as text (2026-10-17).
            let isAtLineStart = isLineStartPrefix(content[lineStart..<runStart])
            let restOfLine = content[runEnd..<lineEnd]

            if let fence = openFence {
                // Mid-line, only a run that ends its line closes: the
                // glued `}```` of a provider, not the `"```"` of a string.
                let closesFence = character == fence.character
                    && runLength >= fence.length
                    && (isAtLineStart
                        ? AssistantMarkdownLexicalScanner.closes(
                            String(content[runStart..<lineEnd]),
                            fence
                        )
                        : restOfLine.allSatisfy(\.isWhitespace))
                guard closesFence else {
                    output += content[cursor..<runEnd]
                    cursor = runEnd
                    continue
                }
            } else if character == "`", restOfLine.contains("`") {
                output += content[cursor..<lineEnd]
                cursor = lineEnd
                continue
            } else if !isAtLineStart, !mayOpenMidLine(restOfLine) {
                output += content[cursor..<runEnd]
                cursor = runEnd
                continue
            }

            let prefix = String(content[cursor..<runStart])
            output += prefix
            if !prefix.isEmpty, !prefix.hasSuffix("\n"), !isQuotedLineStart(content[lineStart..<runStart]) {
                output += "\n"
            }

            output += content[runStart..<runEnd]
            cursor = runEnd

            if openFence != nil {
                openFence = nil
                if cursor < content.endIndex, content[cursor] != "\n" {
                    output += "\n"
                }
                continue
            }

            openFence = AssistantMarkdownLexicalScanner.Fence(
                character: character,
                length: runLength
            )
            let tokenEnd = content[cursor...].firstIndex(where: { $0.isWhitespace }) ?? content.endIndex
            let token = String(content[cursor..<tokenEnd])
            let opening = splitOpeningFenceToken(token)
            output += opening.language

            if !opening.remainder.isEmpty {
                output += "\n" + opening.remainder
            }

            cursor = tokenEnd
        }

        output += content[cursor...]
        return output
    }

    /// Whitespace, or quote markers with whitespace (`> `, `>>`, `>    `).
    private nonisolated static func isLineStartPrefix(_ prefix: Substring) -> Bool {
        prefix.allSatisfy(\.isWhitespace) || isQuotedLineStart(prefix)
    }

    private nonisolated static func isQuotedLineStart(_ prefix: Substring) -> Bool {
        prefix.contains(">") && prefix.allSatisfy { $0 == ">" || $0 == " " || $0 == "\t" }
    }

    /// Mid-line, a run opens a block only when nothing follows it or one
    /// word that starts like a language name (`示例```python`, possibly with
    /// code glued on); `输入 ```python 开始` and `用 ~~~ 分隔。` are prose.
    private nonisolated static func mayOpenMidLine(_ restOfLine: Substring) -> Bool {
        let rest = restOfLine.trimmingCharacters(in: .whitespaces)
        guard let first = rest.first else { return true }
        return first.isASCII && first.isLetter
            && !rest.contains(where: \.isWhitespace)
    }

    private nonisolated static func nextFence(
        in content: String,
        from start: String.Index
    ) -> (range: Range<String.Index>, marker: String)? {
        let searchRange = start..<content.endIndex
        let backticks = content.range(of: "```", range: searchRange)
        let tildes = content.range(of: "~~~", range: searchRange)

        switch (backticks, tildes) {
        case let (left?, right?):
            return left.lowerBound <= right.lowerBound ? (left, "```") : (right, "~~~")
        case let (left?, nil):
            return (left, "```")
        case let (nil, right?):
            return (right, "~~~")
        case (nil, nil):
            return nil
        }
    }

    private nonisolated static func splitOpeningFenceToken(
        _ token: String
    ) -> (language: String, remainder: String) {
        guard !token.isEmpty else {
            return ("", "")
        }

        let languages = [
            "typescript", "javascript", "objective-c", "objectivec",
            "python", "swift", "kotlin", "golang", "shell", "bash",
            "csharp", "cpp", "rust", "ruby", "java", "json", "yaml",
            "html", "css", "sql", "xml", "c++", "c#", "js", "ts", "py", "go", "c"
        ]
        let codePrefixes = [
            "class", "struct", "template", "namespace", "public", "private",
            "protected", "using", "import", "include", "func", "def", "let",
            "var", "const", "enum", "interface", "auto", "void", "int", "#", "@"
        ]
        let lowercased = token.lowercased()

        for language in languages where lowercased.hasPrefix(language) {
            let boundary = token.index(token.startIndex, offsetBy: language.count)
            let remainder = String(token[boundary...])
            if !remainder.isEmpty,
               codePrefixes.contains(where: { remainder.lowercased().hasPrefix($0) }) {
                return (String(token[..<boundary]), remainder)
            }
        }

        return (token, "")
    }

    private nonisolated static func transformLinesOutsideCode(
        in content: String,
        transform: (String) -> String
    ) -> String {
        var lines: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                lines.append(rawLine)
                continue
            }

            lines.append(fence.isInsideCodeFence ? rawLine : transform(rawLine))
        }

        return lines.joined(separator: "\n")
    }

    private nonisolated static func transformLinesOutsideCodeWithPosition(
        in content: String,
        transform: (String, Bool) -> String
    ) -> String {
        let sourceLines = content.components(separatedBy: .newlines)
        var lines: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()

        for (offset, rawLine) in sourceLines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                lines.append(rawLine)
                continue
            }

            lines.append(
                fence.isInsideCodeFence
                    ? rawLine
                    : transform(rawLine, offset == sourceLines.count - 1)
            )
        }

        return lines.joined(separator: "\n")
    }

    /// CommonMark treats an unindented line after a list item as a lazy
    /// continuation. Chat providers frequently use a short `挑战：`/`总结：`
    /// label to leave the list without inserting the required blank line.
    /// Recover only that narrow, cross-line shape so ordinary prose remains
    /// untouched and the section label cannot be appended to the final item.
    private nonisolated static func separateStandaloneSectionLabelsFromLists(
        in content: String
    ) -> String {
        var output: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var hasOpenList = false

        for rawLine in content.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if fence.isFence(trimmed) {
                output.append(rawLine)
                continue
            }

            guard !fence.isInsideCodeFence else {
                output.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                output.append(rawLine)
                hasOpenList = false
                continue
            }

            if isTopLevelListMarker(trimmed) {
                hasOpenList = true
                output.append(rawLine)
                continue
            }

            // Only an unindented line is lazy. An indented one is the item's
            // own continuation (`- **变体一：**⏎  若已知 a > 0，则：`), even
            // when it reads like a label; a blank line before it would make
            // it the item's second paragraph, which a block parsed alone
            // with the GFM engine drops (2026-12-13).
            let isIndented = rawLine.first.map { $0 == " " || $0 == "\t" } ?? false
            if hasOpenList, !isIndented, isStandaloneSectionLabel(trimmed) {
                if output.last?.trimmingCharacters(in: .whitespaces).isEmpty == false {
                    output.append("")
                }
                hasOpenList = false
            }

            output.append(rawLine)
        }

        return output.joined(separator: "\n")
    }

    /// Recovers a narrow provider error such as
    /// `- ...。 **挑战：**`. The bold label is the next section heading, not
    /// part of the preceding list item. Restricting this to an end-of-line,
    /// bold, colon-terminated label avoids rewriting ordinary emphasis.
    private nonisolated static func separateTrailingStrongSectionLabelsFromListItems(
        _ content: String
    ) -> String {
        var output: [String] = []
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()

        for line in content.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if fence.isFence(trimmed) {
                output.append(line)
                continue
            }

            guard !fence.isInsideCodeFence,
                  isTopLevelListMarker(trimmed),
                  let match = trailingStrongSectionLabel(in: line) else {
                output.append(line)
                continue
            }

            output.append(match.listItem)
            output.append("")
            output.append(match.sectionLabel)
        }

        return output.joined(separator: "\n")
    }

    private nonisolated static func trailingStrongSectionLabel(
        in line: String
    ) -> (listItem: String, sectionLabel: String)? {
        let pattern = #"^(.*[。！？!?])\s*(\*\*([^*\n]{1,16}[：:])\*\*)\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: line,
                range: NSRange(line.startIndex..., in: line)
              ),
              let itemRange = Range(match.range(at: 1), in: line),
              let labelRange = Range(match.range(at: 2), in: line) else {
            return nil
        }

        return (
            String(line[itemRange]).trimmingCharacters(in: .whitespaces),
            String(line[labelRange]).trimmingCharacters(in: .whitespaces)
        )
    }

    private nonisolated static func isTopLevelListMarker(_ line: String) -> Bool {
        line.hasPrefix("- ")
            || line.hasPrefix("* ")
            || line.hasPrefix("+ ")
            || line.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil
    }

    private nonisolated static func isStandaloneSectionLabel(_ line: String) -> Bool {
        let visible = line
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard visible.count <= 24,
              visible.hasSuffix(":") || visible.hasSuffix("：") else {
            return false
        }

        let body = visible.dropLast().trimmingCharacters(in: .whitespaces)
        return !body.isEmpty
            && body.range(of: #"[。！？.!?]"#, options: .regularExpression) == nil
    }

    private nonisolated static func normalizeSingleHeadingLine(_ line: String) -> String {
        let leading = line.prefix { $0.isWhitespace }
        let body = line.dropFirst(leading.count).droppingMarkdownInvisiblePrefix()
        let markerBody = body.first == "\\" ? body.dropFirst() : body
        let markerCount = markerBody.prefix { $0 == "#" || $0 == "＃" }.count

        guard (1...6).contains(markerCount) else {
            return line
        }

        let remainder = markerBody.dropFirst(markerCount)
        guard let first = remainder.first else {
            return line
        }

        if first.isWhitespace {
            return String(leading) + String(repeating: "#", count: markerCount) + " " + remainder.drop { $0.isWhitespace }
        }

        if markerCount >= 2 || first.isLikelyCJK {
            return String(leading) + String(repeating: "#", count: markerCount) + " " + remainder
        }

        return line
    }
}
