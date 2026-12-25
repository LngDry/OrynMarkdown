import Combine
import Foundation
import SwiftUI

// The block split of a streamed answer: the snapshot of frozen blocks and
// the active one, its incremental cache, and the table-tail classifier.

nonisolated struct AssistantStreamingMarkdownBlockItem: Equatable, Identifiable, Sendable {
    let id: String
    let markdown: String
}

nonisolated struct AssistantStreamingMarkdownSnapshot: Equatable, Sendable {
    let frozenMarkdownBlocks: [String]
    /// A block inside a list item keeps its indentation.
    let activeMarkdown: String
    /// Where the next revision goes on from.
    var continuation = Continuation()

    struct Continuation: Equatable, Sendable {
        /// The ordered item open where the active block starts: what is
        /// appended to the block may still be that item's child.
        var parent = AssistantMarkdownControlNormalizer.OpenOrderedItem()
        /// The active block before shallow children were moved, or nil when
        /// none was. How far a child's own child moves depends on where the
        /// child was.
        var activeSource: String?
    }

    var frozenMarkdown: String? {
        guard !frozenMarkdownBlocks.isEmpty else {
            return nil
        }
        return frozenMarkdownBlocks.joined(separator: "\n\n")
    }

    var frozenMarkdownBlockItems: [AssistantStreamingMarkdownBlockItem] {
        var occurrenceCounts: [String: Int] = [:]
        return frozenMarkdownBlocks.map { markdown in
            let fingerprint = Self.stableFingerprint(for: markdown)
            let occurrence = occurrenceCounts[fingerprint, default: 0]
            occurrenceCounts[fingerprint] = occurrence + 1
            return AssistantStreamingMarkdownBlockItem(
                id: "\(fingerprint)-\(occurrence)",
                markdown: markdown
            )
        }
    }

    nonisolated init(frozenMarkdown: String?, activeMarkdown: String) {
        self.frozenMarkdownBlocks = frozenMarkdown.map(Self.splitStableBlocks) ?? []
        self.activeMarkdown = activeMarkdown
    }

    nonisolated init(frozenMarkdownBlocks: [String], activeMarkdown: String) {
        self.frozenMarkdownBlocks = frozenMarkdownBlocks
        self.activeMarkdown = activeMarkdown
    }

    nonisolated private static func splitStableBlocks(_ content: String) -> [String] {
        AssistantStreamingMarkdownSnapshotBuilder.stableBlocks(from: content)
    }

    nonisolated private static func stableFingerprint(for markdown: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037

        for byte in markdown.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }

        return String(hash, radix: 16)
    }
}

nonisolated struct AssistantStreamingMarkdownRenderItem: Equatable, Identifiable, Sendable {
    let id: String
    let markdown: String
    let presentationMode: AssistantMarkdownPresentationMode
    let parseEngine: AssistantMarkdownParseEngine
    /// How deep a list cut out of its parent list sits in the answer; added
    /// to the levels its items have on their own. Locked with the parser.
    var listDepth: Int = 0
}

nonisolated final class AssistantStreamingMarkdownSnapshotCache {
    // The type is deliberately not Sendable. Each instance is confined to
    // either one preparation worker or the MainActor render ledger.
    typealias Builder = @Sendable (
        String, AssistantMarkdownControlNormalizer.OpenOrderedItem
    ) -> AssistantStreamingMarkdownSnapshot
    private let snapshotBuilder: Builder
    private var cachedContent: String?
    private var cachedSnapshot: AssistantStreamingMarkdownSnapshot?
    /// The content the cached snapshot was extended from, kept for a
    /// revision that rewrites the cached one's tail instead of extending it.
    /// While a formula is still open the ledger's source ends in a closed
    /// copy of it that the next revision replaces, and every such revision
    /// used to rebuild the snapshot of the whole answer: a fifth of a
    /// formula answer's revision time. The
    /// source before the formula still starts the new revision, so it is
    /// extended exactly as an ordinary append would extend it.
    private var anchorContent: String?
    private var anchorSnapshot: AssistantStreamingMarkdownSnapshot?

    init(
        snapshotBuilder: @escaping Builder = {
            AssistantStreamingMarkdownSnapshotBuilder.snapshot(from: $0, under: $1)
        }
    ) {
        self.snapshotBuilder = snapshotBuilder
    }

    func snapshot(for content: String) -> AssistantStreamingMarkdownSnapshot {
        // Byte equality: a revision is never a canonically equivalent
        // respelling of the last one, and `==` walked both whole answers.
        if let cachedContent,
           AssistantMarkdownUTF8.isEqual(cachedContent, content),
           let cachedSnapshot {
            return cachedSnapshot
        }

        if let incrementalSnapshot = incrementalSnapshot(
            for: content,
            from: cachedContent,
            cachedSnapshot
        ) {
            anchorContent = cachedContent
            anchorSnapshot = cachedSnapshot
            cachedContent = content
            cachedSnapshot = incrementalSnapshot
            return incrementalSnapshot
        }

        if let incrementalSnapshot = incrementalSnapshot(
            for: content,
            from: anchorContent,
            anchorSnapshot
        ) {
            cachedContent = content
            cachedSnapshot = incrementalSnapshot
            return incrementalSnapshot
        }

        let snapshot = snapshotBuilder(content, .init())
        anchorContent = nil
        anchorSnapshot = nil
        cachedContent = content
        cachedSnapshot = snapshot
        return snapshot
    }

    private func incrementalSnapshot(
        for content: String,
        from cachedContent: String?,
        _ cachedSnapshot: AssistantStreamingMarkdownSnapshot?
    ) -> AssistantStreamingMarkdownSnapshot? {
        guard let cachedContent,
              let cachedSnapshot,
              let appendedContent = AssistantMarkdownUTF8.suffix(
                  of: content,
                  after: cachedContent
              ),
              !appendedContent.isEmpty else {
            return nil
        }

        let continuation = cachedSnapshot.continuation
        let activeCandidate = (continuation.activeSource ?? cachedSnapshot.activeMarkdown)
            + appendedContent
        let activeSnapshot = snapshotBuilder(activeCandidate, continuation.parent)

        var snapshot = AssistantStreamingMarkdownSnapshot(
            frozenMarkdownBlocks: cachedSnapshot.frozenMarkdownBlocks + activeSnapshot.frozenMarkdownBlocks,
            activeMarkdown: activeSnapshot.activeMarkdown
        )
        snapshot.continuation = activeSnapshot.continuation
        return snapshot
    }
}

enum AssistantStreamingMarkdownSnapshotBuilder {
    nonisolated private static let blockBoundaryCharacters = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: AssistantMarkdownTransportNormalizer.hardLineBreakMarker))

    /// `parent` is the ordered item open where `content` starts.
    nonisolated static func snapshot(
        from content: String,
        under parent: AssistantMarkdownControlNormalizer.OpenOrderedItem = .init()
    ) -> AssistantStreamingMarkdownSnapshot {
        var parentAtEnd = parent
        let normalizedContent = AssistantMarkdownControlNormalizer
            .recoverShallowChildrenOfOrderedItems(in: content, under: &parentAtEnd)
        let trimmedContent = trimBlockBoundaryCharacters(in: normalizedContent)
        var undivided = AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: nil,
            activeMarkdown: trimmedContent
        )
        undivided.continuation = continuation(under: parent, of: content, active: trimmedContent)
        guard !trimmedContent.isEmpty,
              let boundary = lastStableParagraphBoundary(in: normalizedContent) else {
            return undivided
        }

        let frozen = trimBlockBoundaryCharacters(
            in: String(normalizedContent[..<boundary])
        )
        let active = trimBlockBoundaryCharacters(
            in: String(normalizedContent[boundary...])
        )

        guard !frozen.isEmpty, !active.isEmpty else {
            return undivided
        }

        var snapshot = AssistantStreamingMarkdownSnapshot(
            frozenMarkdownBlocks: stableBlocks(from: frozen),
            activeMarkdown: active
        )
        // Children were moved within their lines, so the active block starts
        // at the same line of `content`, cut as that pass cuts it: at U+2028
        // and the like too, which it leaves as `\n`.
        let frozenLineCount = normalizedContent[..<boundary].utf8.count { $0 == 0x0A }
        let lines = content.components(separatedBy: .newlines)
        var activeParent = parent
        _ = AssistantMarkdownControlNormalizer.recoverShallowChildrenOfOrderedItems(
            in: lines[..<frozenLineCount].joined(separator: "\n"),
            under: &activeParent
        )
        snapshot.continuation = continuation(
            under: activeParent,
            of: lines[frozenLineCount...].joined(separator: "\n"),
            active: active
        )
        return snapshot
    }

    nonisolated private static func continuation(
        under parent: AssistantMarkdownControlNormalizer.OpenOrderedItem,
        of source: String,
        active: String
    ) -> AssistantStreamingMarkdownSnapshot.Continuation {
        let source = trimBlockBoundaryCharacters(in: source)
        return .init(
            parent: parent,
            activeSource: AssistantMarkdownUTF8.isEqual(source, active) ? nil : source
        )
    }

    nonisolated static func stableBlocks(from content: String) -> [String] {
        var blocks: [String] = []
        var currentLines: [String] = []
        var isInCodeFence = false
        var isInDisplayMath = false

        func flushCurrentBlock() {
            let source = currentLines
                .joined(separator: "\n")
            currentLines.removeAll()
            let block = trimBlockBoundaryCharacters(in: source)
            guard !block.isEmpty else {
                return
            }
            blocks.append(block)
        }

        for scanned in AssistantMarkdownLexicalScanner.lines(of: content) {
            let rawLine = scanned.text
            let line = scanned.trimmed
            isInCodeFence = scanned.isInsideCodeFence

            if scanned.isFence {
                currentLines.append(rawLine)
                continue
            }

            if !isInCodeFence {
                let beganInsideDisplayMath = isInDisplayMath
                let displayScan = AssistantMarkdownTransportNormalizer
                    .displayMathDelimiterScan(
                        in: rawLine,
                        initiallyInside: isInDisplayMath
                    )
                isInDisplayMath = displayScan.isInsideAfterLine
                if beganInsideDisplayMath || displayScan.containsDelimiter {
                    currentLines.append(rawLine)
                    continue
                }
            }

            if !isInCodeFence, !isInDisplayMath, line.isEmpty {
                flushCurrentBlock()
                continue
            }

            currentLines.append(rawLine)
        }

        flushCurrentBlock()
        return mergeRelatedContainerBlocks(blocks)
    }

    /// The block without the blanks around it, except its first line's
    /// indentation: that is there only inside a list item, the ledger reads
    /// the depth of the items from it, and takes it off again when it cuts
    /// the block out.
    nonisolated private static func trimBlockBoundaryCharacters(in content: String) -> String {
        let trimmed = content.trimmingCharacters(in: blockBoundaryCharacters)
        guard content.unicodeScalars.first.map(blockBoundaryCharacters.contains) == true,
              let start = content.firstIndex(where: { character in
                  !character.unicodeScalars.allSatisfy(blockBoundaryCharacters.contains)
              }) else { return trimmed }
        let indentation = content[..<start].reversed()
            .prefix { $0 == " " || $0 == "\t" }
        return String(indentation.reversed()) + trimmed
    }

    nonisolated private static func lastStableParagraphBoundary(in content: String) -> String.Index? {
        let lines = sourceLines(in: content)
        var lastBoundary: String.Index?
        var index = 0

        while index < lines.count {
            guard lines[index].isBlank,
                  !lines[index].isInsideCodeFence,
                  !lines[index].isInsideDisplayMath else {
                index += 1
                continue
            }

            var nextIndex = index + 1
            while nextIndex < lines.count, lines[nextIndex].isBlank {
                nextIndex += 1
            }

            guard index > 0, nextIndex < lines.count else {
                index = nextIndex
                continue
            }

            let previousKind = listContainerKind(
                in: lines,
                endingBefore: index
            )
            let nextKind = listMarkerKind(in: lines[nextIndex].trimmed)
            if previousKind == nil || previousKind != nextKind {
                lastBoundary = lines[nextIndex].startIndex
            }

            index = nextIndex
        }

        return lastBoundary
    }

    nonisolated private static func mergeRelatedContainerBlocks(
        _ blocks: [String]
    ) -> [String] {
        var merged: [String] = []

        for block in blocks {
            guard let last = merged.last,
                  let lastKind = listContainerKind(in: last),
                  lastKind == listContainerKind(in: block) else {
                merged.append(block)
                continue
            }

            merged[merged.count - 1] = last + "\n\n" + block
        }

        return merged
    }

    nonisolated private static func listContainerKind(
        in block: String
    ) -> ListContainerKind? {
        guard let firstLine = block.components(separatedBy: .newlines).first else {
            return nil
        }
        return listMarkerKind(
            in: firstLine.trimmingCharacters(in: .whitespaces)
        )
    }

    nonisolated private static func listContainerKind(
        in lines: [SourceLine],
        endingBefore blankIndex: Int
    ) -> ListContainerKind? {
        var segmentStart = blankIndex - 1
        while segmentStart > 0,
              !lines[segmentStart - 1].isBlank,
              !lines[segmentStart - 1].isInsideCodeFence,
              !lines[segmentStart - 1].isInsideDisplayMath {
            segmentStart -= 1
        }
        return listMarkerKind(in: lines[segmentStart].trimmed)
    }

    nonisolated private static func listMarkerKind(
        in line: String
    ) -> ListContainerKind? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return .unordered
        }
        if line.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil {
            return .ordered
        }
        return nil
    }

    nonisolated private static func sourceLines(in content: String) -> [SourceLine] {
        var lines: [SourceLine] = []
        var start = content.startIndex
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var isInDisplayMath = false

        while start <= content.endIndex {
            let end = content[start...].firstIndex(of: "\n") ?? content.endIndex
            let text = String(content[start..<end])
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            let isInCodeFence = fence.isInsideCodeFence
            let isFence = fence.isFence(trimmed)
            let beganInsideDisplayMath = isInDisplayMath
            let displayScan = isInCodeFence || isFence
                ? (isInsideAfterLine: isInDisplayMath, containsDelimiter: false)
                : AssistantMarkdownTransportNormalizer.displayMathDelimiterScan(
                    in: text,
                    initiallyInside: isInDisplayMath
                )
            lines.append(SourceLine(
                startIndex: start,
                trimmed: trimmed,
                isInsideCodeFence: isInCodeFence || isFence,
                isInsideDisplayMath: beganInsideDisplayMath
                    || displayScan.containsDelimiter
            ))

            if !isFence, !isInCodeFence {
                isInDisplayMath = displayScan.isInsideAfterLine
            }
            guard end < content.endIndex else {
                break
            }
            start = content.index(after: end)
        }

        return lines
    }

    nonisolated private enum ListContainerKind {
        case unordered
        case ordered
    }

    private struct SourceLine {
        let startIndex: String.Index
        let trimmed: String
        let isInsideCodeFence: Bool
        let isInsideDisplayMath: Bool

        nonisolated var isBlank: Bool { trimmed.isEmpty }
    }

}

enum AssistantStreamingMarkdownTailClassifier {
    /// `isLastLineWhole` when nothing more is written to the last line: a
    /// row of one cell (`| Group |`) looks like the start of a longer one.
    nonisolated static func hasCompleteTableSyntax(
        in content: String,
        isLastLineWhole: Bool = false
    ) -> Bool {
        if hasDividerStillBeingWritten(in: content) { return false }
        let normalized = AssistantMarkdownTableNormalizer.normalize(content)
        var previousRow: AssistantMarkdownTableLine?
        var hasHeaderAndDivider = false

        let lines = AssistantMarkdownLexicalScanner.lines(of: normalized)
        for (index, line) in lines.enumerated() {
            if line.isFence {
                previousRow = nil
                hasHeaderAndDivider = false
                continue
            }
            if hasHeaderAndDivider, !line.isInsideCodeFence,
               isLastLineWhole || index < lines.count - 1,
               AssistantMarkdownTableNormalizer.isTableRow(line.trimmed),
               AssistantMarkdownTableLineScanner.dividerCells(in: line.trimmed) == nil {
                return true
            }
            guard !line.isInsideCodeFence,
                  let row = AssistantMarkdownTableLineScanner.tableLine(from: line.trimmed) else {
                previousRow = nil
                hasHeaderAndDivider = false
                continue
            }

            if row.isDivider, previousRow?.isDivider == false {
                hasHeaderAndDivider = true
            } else if hasHeaderAndDivider, !row.isDivider {
                return true
            }
            previousRow = row
        }

        return false
    }

    /// The line under the header holds only dashes and colons but is not a
    /// valid divider yet: its last cell is still `-` or `--`, short of the
    /// three a divider cell needs. Read as a data row, it made the table look
    /// complete, so the table appeared with a row of dashes and was withdrawn
    /// when the next dash arrived -- a refused revision each time, up to 19
    /// in a row per table on the phone corpus.
    nonisolated private static func hasDividerStillBeingWritten(
        in content: String
    ) -> Bool {
        let lines = content.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let header = lines.firstIndex(where: { $0.hasPrefix("|") }),
              header + 1 < lines.count else {
            return false
        }
        let candidate = lines[header + 1]
        // Blank pieces do not count: a divider may start with `||`.
        let cells = AssistantMarkdownTableLineScanner.enclosedCells(in: candidate)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard candidate.hasPrefix("|"),
              AssistantMarkdownTableLineScanner.dividerCells(in: candidate) == nil,
              !cells.isEmpty else {
            return false
        }
        // A cell may still be a lone `:` -- an alignment colon whose dashes
        // have not arrived (`| :--- | :`), read as a data row otherwise.
        return cells.allSatisfy { cell in
            cell.range(of: #"^\s*(?::-*:?|-+:?)\s*$"#, options: .regularExpression) != nil
        }
    }

    nonisolated static func hasTableHeaderAndDivider(
        in content: String
    ) -> Bool {
        let normalized = AssistantMarkdownTableNormalizer.normalize(content)
        var previousRow: AssistantMarkdownTableLine?

        for line in AssistantMarkdownLexicalScanner.lines(of: normalized) {
            if line.isFence {
                previousRow = nil
                continue
            }
            guard !line.isInsideCodeFence,
                  let row = AssistantMarkdownTableLineScanner.tableLine(from: line.trimmed) else {
                previousRow = nil
                continue
            }
            if row.isDivider, previousRow?.isDivider == false {
                return true
            }
            previousRow = row
        }
        return false
    }
}
