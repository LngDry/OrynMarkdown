import Combine
import Foundation
import SwiftUI

/// Commits only source bytes whose visible meaning can no longer be revised by
/// a later transport byte. This keeps incomplete transport controls off screen
/// and closes an unfinished strong or code span in the presentation copy, so
/// its eventual font does not change glyph widths and re-wrap an already
/// visible paragraph when the real closer arrives.
enum AssistantStreamingMarkdownSourceCommitter {
    /// The already displayed answer is immutable except for this small suffix
    /// of its final active block. This is deliberately a character budget,
    /// not a time window: a slow and a fast provider therefore receive the
    /// same visual stability contract.
    nonisolated static let maximumMutableTailCharacterCount = 768

    nonisolated struct CommittedSource: Equatable, Sendable {
        let transport: String
        let presentation: String
    }

    /// Presentation contract used by compatibility callers that explicitly
    /// accept a bounded mutable tail. The normal live path no longer uses this
    /// for unfinished rich constructs because doing so exposes their raw
    /// source before the parser can create the final attachment.
    nonisolated static func mutableTailCommittedSource(
        of content: String,
        isFinal: Bool
    ) -> CommittedSource {
        guard isFinal else {
            // A streamed revision reuses the normalized form of its kept
            // prefix; the final one is normalized whole, as a reopen is.
            return CommittedSource(
                transport: content,
                presentation: AssistantMarkdownStreamingNormalizationCache
                    .normalize(content, variant: .preservingDelimiters)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        let presentationTransport = AssistantMarkdownTransportNormalizer
            .repairTerminalPendingMathForPresentation(content)
        return CommittedSource(
            transport: content,
            presentation: normalizedPresentation(presentationTransport)
        )
    }

    /// Live single-owner projection. Exact provider source advances on every
    /// revision. When the only unsafe suffix is an unfinished explicit
    /// formula, `presentation` closes a copy of that formula for SwiftMath and
    /// keeps it inside the primary Markdown/TextKit owner. The real source is
    /// never edited and replaces the presentation copy on the next revision.
    /// - Parameter precomputedCommittedPrefix: `committedPrefix(of: content,
    ///   isFinal: false)` when the caller already has it.
    /// - Parameter previewsUnfinishedDisplayMath: false holds an unfinished
    ///   display formula until its closer, as an inline one always is, so the
    ///   fade mode can unveil it whole where it stays.
    nonisolated static func singleOwnerLiveCommittedSource(
        of content: String,
        isFinal: Bool,
        establishedPendingMathOwnerUTF16Offset: Int? = nil,
        committedPrefix precomputedCommittedPrefix: String? = nil,
        previewsUnfinishedDisplayMath: Bool = true
    ) -> CommittedSource {
        guard !isFinal else {
            return mutableTailCommittedSource(of: content, isFinal: true)
        }

        var safeTransport = precomputedCommittedPrefix
            ?? committedPrefix(of: content, isFinal: false)
        var pending: AssistantPendingMathPresentation?
        if safeTransport != content {
            let unsafeTail = remainder(
                of: content,
                afterCommittedPrefix: safeTransport
            )
            pending = AssistantStreamingMarkdownRenderSession
                .pendingMathPresentation(in: unsafeTail)
            guard pending != nil else {
                // An incomplete entity/tag, or an empty formula opener, still
                // has no honest glyph to paint. Keep the established safety
                // lane behavior; only a previously formatted math owner is
                // allowed to outlive the generic dollar-prefix budget below.
                return CommittedSource(
                    transport: safeTransport,
                    presentation: liveNormalizedPresentation(safeTransport)
                )
            }
        } else if let established = AssistantStreamingMarkdownRenderSession
            .pendingMathPresentation(
                in: content,
                establishedOwnerUTF16Offset:
                    establishedPendingMathOwnerUTF16Offset
            ), let establishedPrefix = AssistantStreamingMarkdownRenderSession
                .sourcePrefix(
                    in: content,
                    utf16Offset: established.ownerUTF16Offset
                ) {
            // The generic safety classifier has reached its unclosed-dollar
            // budget. Continue only the exact owner already mounted by this
            // session; a fresh stray `$` receives no such exemption.
            safeTransport = establishedPrefix
            pending = established
        }
        guard let pending else {
            return CommittedSource(
                transport: content,
                presentation: liveNormalizedPresentation(content)
            )
        }

        // Keep the provider's formula kind and delimiter dialect in the
        // presentation-only closed copy. Converting every unfinished formula
        // to `\(...\)` made a real `$`/`$$` closer replace the entire visible
        // source with a value sharing no prefix. The immutable ledger then
        // correctly rejected that revision forever, even as transport and
        // haptics continued. With stable delimiters, body growth and the real
        // closer are both bounded tail refinements of one owner.
        //
        // Only display formulas get that copy. An unclosed inline formula is
        // held until its closer and then drawn whole (user decision,
        // 2026-10-08): previewed as it was written, a formula started near the
        // end of a line was laid out there first and jumped to the next line
        // once it grew too wide, and every superscript or lower limit made its
        // line taller under the bottom-anchored page. Held, it wraps once and
        // changes its line's height once.
        guard pending.kind == .display, previewsUnfinishedDisplayMath else {
            return CommittedSource(
                transport: safeTransport,
                presentation: liveNormalizedPresentation(safeTransport)
            )
        }
        // The first `$` of a `$$` closer can arrive alone. It is the closer
        // in progress, not formula content: kept in the body, the preview
        // became `$$…⏎$$$` and a literal `$` was painted under the formula
        // for one frame.
        var pendingLatex = pending.latex
        if pending.openingDelimiter == "$$",
           pendingLatex.hasSuffix("$"),
           !pendingLatex.hasSuffix(#"\$"#) {
            pendingLatex.removeLast()
        }
        guard let candidate = AssistantPendingSwiftMathSourceCompleter
            .renderableCandidate(
                for: pendingLatex,
                kind: pending.kind
            ) else {
            return CommittedSource(
                transport: safeTransport,
                presentation: liveNormalizedPresentation(safeTransport)
            )
        }

        // A `$$` written on its own line keeps that shape in the closed
        // copy. Joined to the body, `$$\frac{|\mathbf{u}|}$$` was read as a
        // dollar and an inline formula, and `=` on the line before made a
        // heading of it: the display turned into a text line for a frame
        // whenever a `|…|` pair closed (2026-10-09 library scan).
        // Only a `$$` that starts its line: in a quote (`> $$`) the closer
        // on its own line left the quote, and the ledger refused every
        // later revision of the answer.
        let beforeOpener = safeTransport + pending.leadingLiteralText
        let openerLinePrefix = beforeOpener.lastIndex(of: "\n")
            .map { beforeOpener[beforeOpener.index(after: $0)...] }
            ?? beforeOpener[...]
        let ownsItsLines = pending.openingDelimiter == "$$"
            && pending.latex.first?.isNewline == true
            && openerLinePrefix.allSatisfy { $0 == " " || $0 == "\t" }
        let presentationTransport = safeTransport
            + pending.leadingLiteralText
            + pending.openingDelimiter
            + (ownsItsLines ? "\n" : "")
            + candidate
            + (ownsItsLines ? "\n" : "")
            + pending.closingDelimiter
        return CommittedSource(
            transport: content,
            presentation: liveNormalizedPresentation(presentationTransport)
        )
    }

    /// An unclosed inline formula this projection holds that would have been
    /// previewed before inline previews were dropped: its candidate typesets,
    /// and a single-dollar body also passes the parser's eligibility rule
    /// (SwiftMath accepts `O(`, `f(x` and `[a,`; the parser does not).
    /// The session owns such a formula as it owned a painted
    /// one, so crossing the single-dollar prefix budget keeps it held instead
    /// of releasing its source as prose.
    nonisolated static func holdsRenderableInlineFormula(
        _ pending: AssistantPendingMathPresentation
    ) -> Bool {
        guard pending.kind == .inline,
              let candidate = AssistantPendingSwiftMathSourceCompleter
                .renderableCandidate(for: pending.latex, kind: .inline) else {
            return false
        }
        return pending.openingDelimiter != "$"
            || AssistantMarkdownTransportNormalizer
                .isEligibleSingleDollarInlineMathBody(candidate)
    }

    /// `content` after `prefix`, which `committedPrefix(of: content, isFinal:
    /// false)` cut from it at a Character boundary: found by the prefix's
    /// UTF-8 length rather than by counting the whole answer's Characters
    /// twice, as `dropFirst(prefix.count)` did on every revision. Content
    /// that does not start with `prefix` is returned whole.
    nonisolated static func remainder(
        of content: String,
        afterCommittedPrefix prefix: String
    ) -> String {
        // Provider corrections are uncommon but valid. Until the new
        // Markdown plan arrives, showing the corrected snapshot literally is
        // preferable to retaining text the provider has withdrawn.
        AssistantMarkdownUTF8.suffix(of: content, after: prefix) ?? content
    }

    /// Whether `next` only appends to `previous`, which is what a streamed
    /// revision of a block normally is. `String.hasPrefix` compares Characters,
    /// and a provider chunk can end inside a grapheme cluster: `⚠` whose U+FE0F
    /// arrives next, `👍` before its skin tone, one regional indicator of a
    /// flag. The completed cluster is another Character, so the grown block no
    /// longer "has the prefix" it grew from. Deeper in a block
    /// `isBoundedMutableTailRevision` absorbed that, but at a block's first
    /// character nothing was left in common: the ledger refused the revision
    /// and every later one, the final one included, and the answer stayed on a
    /// lone `⚠` until it was reopened. The source only grew by scalars, so
    /// compare those too; every revision `hasPrefix` accepted is still
    /// accepted.
    nonisolated static func isAppendOnlyRevision(
        from previous: String,
        to next: String
    ) -> Bool {
        // The same bytes followed by more are a unicode-scalar prefix, so
        // this only answers sooner what the two checks below would.
        AssistantMarkdownUTF8.hasPrefix(next, previous)
            || next.hasPrefix(previous)
            || next.unicodeScalars.starts(with: previous.unicodeScalars)
    }

    /// Returns true only when the changed part is confined to the tail budget.
    /// The common prefix may be arbitrarily long; no glyph before it is ever
    /// repainted. Both removal and insertion are bounded so a parser failure
    /// cannot accidentally replace a complete paragraph or an earlier card.
    nonisolated static func isBoundedMutableTailRevision(
        from previous: String,
        to next: String
    ) -> Bool {
        guard previous != next else { return true }
        let previousCharacters = Array(previous)
        let nextCharacters = Array(next)
        let commonCount = zip(previousCharacters, nextCharacters)
            .prefix { $0 == $1 }
            .count
        let previousChangedCount = previousCharacters.count - commonCount
        let nextChangedCount = nextCharacters.count - commonCount
        return commonCount > 0
            && previousChangedCount <= maximumMutableTailCharacterCount
            && nextChangedCount <= maximumMutableTailCharacterCount
    }

    nonisolated private static func normalizedPresentation(
        _ transport: String
    ) -> String {
        AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(transport)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Live source may only perform repairs owned by bytes that have not yet
    /// been painted. Delimiter-free formula inference deliberately scans back
    /// into the physical line (for example it can reinterpret a previously
    /// visible `w` after `(` arrives). That is useful for a terminal snapshot,
    /// but violates the streaming owner's immutable-prefix contract and makes
    /// every later revision queue behind a rejected visible update. Explicit
    /// math delimiters continue to be repaired and rendered normally here;
    /// high-confidence delimiter-free recovery remains available at terminal.
    /// This holds for the session's projection only: the render ledger's
    /// `mutableTailCommittedSource` normalizes with inference on every
    /// revision, which the bounded mutable tail keeps to the active block.
    nonisolated private static func liveNormalizedPresentation(
        _ transport: String
    ) -> String {
        closingUnfinishedInlineSpans(
            in: closingUnfinishedLink(
                in: AssistantMarkdownStreamingNormalizationCache
                    .normalize(transport, variant: .appendOnlyTail)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            )
        )
    }

    /// Stands in for a link destination that has not arrived yet.
    nonisolated static let pendingLinkDestination = "https://oryn.invalid/pending"

    /// A `[` on the last line that nothing has closed yet is drawn as the
    /// link it almost always opens: the presentation copy closes it with a
    /// stand-in destination. In the phone library 46 of 47 such brackets in
    /// an answer's prose opened a link (2026-10-09). Drawn as text, the `[`
    /// was taken back when the link closed, and the text turned into the
    /// link's heavier face: one character and a few points of width, but
    /// every later line of the paragraph re-wrapped (layout scan). Now the
    /// link text is a link from its first character and only its destination
    /// changes. It still streams -- an unfinished link must not stop the
    /// cursor -- and a bracket that turns out not to open a link (`[注]`)
    /// comes back as text once its `]` is followed by something else.
    ///
    /// The outer bracket of `[[4` opens the link, as `[[4]](…)` shows `[4]`.
    /// An image's `![`, a line with an open code span and a bracket inside a
    /// formula are left alone.
    nonisolated static func closingUnfinishedLink(
        in presentation: String
    ) -> String {
        let lineStart = presentation.lastIndex(of: "\n")
            .map { presentation.index(after: $0) } ?? presentation.startIndex
        let line = Array(presentation[lineStart...])
        guard line.contains("[") else { return presentation }
        let trimmed = String(line).trimmingCharacters(in: .whitespaces)
        guard AssistantMarkdownLexicalScanner.openingFence(trimmed) == nil else {
            return presentation
        }
        if let lastCode = AssistantMarkdownLexicalScanner.codeRanges(in: presentation).last,
           lastCode.lowerBound < lineStart,
           lastCode.upperBound == presentation.endIndex {
            return presentation
        }
        let codeSpans = AssistantMarkdownLexicalScanner.codeSpanRanges(in: line)
        var nextCodeSpan = 0
        var mathCloser: Character?
        // Formulas are still in their source here: `$[a,b)$` is an interval.
        var dollarRun: Int?
        var slashCloser: Character?
        var open: [Int] = []
        var index = 0
        while index < line.count {
            while nextCodeSpan < codeSpans.count, codeSpans[nextCodeSpan].upperBound <= index {
                nextCodeSpan += 1
            }
            if nextCodeSpan < codeSpans.count, codeSpans[nextCodeSpan].lowerBound <= index {
                index = codeSpans[nextCodeSpan].upperBound
                nextCodeSpan += 1
                continue
            }
            let character = line[index]
            if let closer = mathCloser {
                if character == closer { mathCloser = nil }
                index += 1
                continue
            }
            if character == "$" {
                var run = 1
                while index + run < line.count, line[index + run] == "$" { run += 1 }
                if dollarRun == nil {
                    dollarRun = min(run, 2)
                } else if dollarRun == min(run, 2) {
                    dollarRun = nil
                }
                index += run
                continue
            }
            if character == "\\", index + 1 < line.count {
                let next = line[index + 1]
                if let closer = slashCloser {
                    if next == closer { slashCloser = nil }
                } else if dollarRun == nil, next == "(" || next == "[" {
                    slashCloser = next == "(" ? ")" : "]"
                }
                index += 2
                continue
            }
            if dollarRun != nil || slashCloser != nil {
                index += 1
                continue
            }
            switch character {
            case AssistantMarkdownTransportNormalizer.mathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.mathCloseMarker
            case AssistantMarkdownTransportNormalizer.displayMathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.displayMathCloseMarker
            case "`":
                // A code span still open: its text may hold the bracket.
                return presentation
            case "[":
                open.append(index)
            case "]":
                if !open.isEmpty { open.removeLast() }
            default:
                break
            }
            index += 1
        }
        guard dollarRun == nil, slashCloser == nil,
              let opener = open.first,
              opener == 0 || line[opener - 1] != "!",
              opener + 1 < line.count else {
            return presentation
        }
        // `[[4`: the inner bracket is the citation's own and is closed too,
        // so the link text is `[4]` as it will be. Any other bracket left
        // open inside the link text leaves the line alone. (Escaping it as
        // `\[` split the list item it was in across two blocks, and the
        // ledger refused every later revision of the answer.)
        let inner = open.dropFirst()
        guard inner.allSatisfy({ $0 == opener + 1 }) else { return presentation }
        return presentation + String(repeating: "]", count: inner.count)
            + "](" + pendingLinkDestination + ")"
    }

    /// The presentation copy of a streamed answer whose last line is still
    /// inside a code span or a `**` span gets that span's closer, as an
    /// unfinished formula gets its own. Unclosed, the parser dropped the
    /// markers and painted the body as plain prose; when the real closer
    /// arrived the same glyphs turned bold or monospaced and the line
    /// re-wrapped (`**原子操作` regular, then bold; `` `std::atomic<T `` in
    /// three fonts, with `<T>` read as an HTML tag for a frame). Closed now,
    /// the span is drawn in its final style from its first character and the
    /// real closer changes nothing.
    ///
    /// Only the last line, only a span with text in it, and never a table
    /// row (a closer would move the row's pipes into code) or a line inside
    /// a code block. The transport source and the final render are untouched:
    /// a provider that never closes the span gets the old rendering once the
    /// line or the answer ends.
    nonisolated static func closingUnfinishedInlineSpans(
        in presentation: String
    ) -> String {
        let lineStart = presentation.lastIndex(of: "\n")
            .map { presentation.index(after: $0) } ?? presentation.startIndex
        let line = presentation[lineStart...]
        guard line.contains("`") || line.contains("*") else { return presentation }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            // A table row's last cell is closed like any other line: its
            // `**` (`| **Com` painted its stars until the cell's closer
            // arrived) and its code span (`` | `Si `` was prose, then code;
            // 2026-10-09 library scan). Only a span opened after the row's
            // last pipe: a closer anywhere else would move pipes into code.
            let characters = Array(line)
            if let lastPipe = characters.lastIndex(of: "|"),
               characters[..<lastPipe].filter({ $0 == "`" }).count.isMultiple(of: 2),
               let opener = AssistantMarkdownLexicalScanner
                .unclosedCodeSpanOpener(in: Array(characters[(lastPipe + 1)...])),
               opener.count <= 2,
               lastPipe + 1 + opener.upperBound < characters.count,
               !characters[lastPipe + 1 + opener.upperBound].isWhitespace {
                return presentation + String(repeating: "`", count: opener.count)
            }
            guard !line.contains("`"),
                  let emphasis = unfinishedEmphasisEnding(in: characters) else {
                return presentation
            }
            return String(presentation[..<lineStart])
                + String(characters[..<emphasis.keep]) + emphasis.closers
        }
        guard AssistantMarkdownLexicalScanner.openingFence(trimmed) == nil else {
            return presentation
        }
        if let lastCode = AssistantMarkdownLexicalScanner
            .codeRanges(in: presentation).last,
           lastCode.lowerBound < lineStart,
           lastCode.upperBound == presentation.endIndex {
            // An open fenced block runs to the end.
            return presentation
        }
        if lineStart > presentation.startIndex {
            // `**第一行⏎第二行**结束`: the line above left a `**` open, so
            // this line's first `**` closes it. Spans pair line by line
            // (`closeDanglingStrongSpan`), and closing this one as an opener
            // painted 结束 bold until the answer ended.
            let previousEnd = presentation.index(before: lineStart)
            let previousStart = presentation[..<previousEnd].lastIndex(of: "\n")
                .map { presentation.index(after: $0) } ?? presentation.startIndex
            let previous = String(presentation[previousStart..<previousEnd])
            if AssistantMarkdownControlNormalizer
                .closeDanglingStrongSpan(in: previous) != previous {
                return presentation
            }
        }

        var characters = Array(line)
        var closers = ""
        if let opener = AssistantMarkdownLexicalScanner
            .unclosedCodeSpanOpener(in: characters) {
            // `按 ` 键` is a stray backtick, not code: a span almost never
            // starts with a space. Closed, the rest of the line was code
            // until the line ended.
            guard opener.count <= 2,
                  opener.upperBound < characters.count,
                  !characters[opener.upperBound].isWhitespace else {
                return presentation
            }
            closers = String(repeating: "`", count: opener.count)
            characters += Array(closers)
        }
        if let emphasis = unfinishedEmphasisEnding(in: characters) {
            characters.removeSubrange(emphasis.keep...)
            return String(presentation[..<lineStart]) + String(characters)
                + emphasis.closers
        }
        return closers.isEmpty ? presentation : presentation + closers
    }

    /// How the line's unfinished emphasis ends in the presentation copy:
    /// keep the first `keep` characters, then append `closers`. `nil` leaves
    /// the line as it is.
    ///
    /// Spans are closed only when a `**` span is open, innermost first, so
    /// `**粗体 *斜` becomes `**粗体 *斜***`. A lone `*` span is not closed:
    /// in prose it is as often `n*m` as italics. A star run at the very end
    /// is still being written. It is the first star of the strong closer when
    /// it follows the body (`**原子操作*`, which used to show a stray `*`);
    /// otherwise it is an opener with no text yet, and is left out
    /// (`**粗体 *` would pair as `***`). Runs inside code spans and protected
    /// formulas do not count; three or more stars, or spans that cross, are
    /// left to the parser.
    nonisolated private static func unfinishedEmphasisEnding(
        in characters: [Character]
    ) -> (keep: Int, closers: String)? {
        let codeSpans = AssistantMarkdownLexicalScanner.codeSpanRanges(in: characters)
        var nextCodeSpan = 0
        var mathCloser: Character?
        // Open spans, outermost first: where each opener starts and its
        // length (1 or 2 stars).
        var open: [(start: Int, length: Int)] = []
        var trailing: (start: Int, length: Int)?
        var index = 0
        while index < characters.count {
            while nextCodeSpan < codeSpans.count,
                  codeSpans[nextCodeSpan].upperBound <= index {
                nextCodeSpan += 1
            }
            if nextCodeSpan < codeSpans.count,
               codeSpans[nextCodeSpan].lowerBound <= index {
                index = codeSpans[nextCodeSpan].upperBound
                nextCodeSpan += 1
                continue
            }
            let character = characters[index]
            if let closer = mathCloser {
                if character == closer { mathCloser = nil }
                index += 1
                continue
            }
            switch character {
            case AssistantMarkdownTransportNormalizer.mathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.mathCloseMarker
                index += 1
                continue
            case AssistantMarkdownTransportNormalizer.displayMathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.displayMathCloseMarker
                index += 1
                continue
            case "\\":
                // `\(x_*\)` and `\[…\]` closed on this line: their stars
                // are TeX, as in a dollar formula below.
                index = texFormulaEnd(in: characters, from: index) ?? index + 2
                continue
            case "$":
                // A dollar formula on this line: its stars are TeX
                // (`**证明 $x^*$ 是不动点：*` paired the formula's star with
                // the closer's first star and painted a stray `*`). An
                // unclosed dollar is prose, a price.
                index = dollarFormulaEnd(in: characters, from: index) ?? index + 1
                continue
            case "*":
                break
            default:
                index += 1
                continue
            }
            var end = index + 1
            while end < characters.count, characters[end] == "*" { end += 1 }
            let run = (start: index, length: end - index)
            index = end
            guard run.length <= 2 else { return nil }
            if end == characters.count {
                trailing = run
                break
            }
            // A star with space on both sides (a `* ` list marker, `a * b`)
            // is not emphasis.
            let spaceBefore = run.start == 0 || characters[run.start - 1].isWhitespace
            if run.length == 1, spaceBefore, characters[end].isWhitespace { continue }
            if open.last?.length == run.length {
                open.removeLast()
            } else if open.contains(where: { $0.length == run.length }) {
                return nil
            } else {
                open.append(run)
            }
        }

        var keep = characters.count
        var closers = ""
        if let run = trailing {
            let followsText = run.start > 0 && !characters[run.start - 1].isWhitespace
            if open.last?.length == run.length {
                // The real closer.
                open.removeLast()
            } else if run.length == 1, followsText,
                      let strong = open.last, strong.length == 2,
                      strong.start + 2 < run.start {
                open.removeLast()
                closers = "*"
            } else if open.contains(where: { $0.length == run.length }) {
                return nil
            } else if !open.isEmpty || followsText {
                // An opener with nothing after it yet.
                keep = run.start
                while keep > 0, characters[keep - 1].isWhitespace { keep -= 1 }
            } else {
                return nil
            }
        }

        // A lone `*` is italics when it starts a word -- after the line
        // start, a space or punctuation, before text -- and is closed like a
        // `**` span, so `*principal component` is drawn in italics as it
        // comes instead of painting its star until the closer arrives and
        // taking it back. Inside a word (`3*4`) it may be a product and is
        // left as it is.
        let closesItalics = !open.isEmpty && open.allSatisfy { span in
            span.length == 2 || startsWord(at: span.start, in: characters)
        }
        if closesItalics, let innermost = open.last {
            let body = characters[(innermost.start + innermost.length)..<keep]
            if innermost.length == 1, open.count == 1,
               !body.contains(where: { $0.isLetter || $0.isNumber }) {
                // `*"` has no word yet. Closed, its quote was drawn as a
                // closing quote and turned into an opening one when the word
                // arrived; the star and what follows it wait for the word.
                keep = innermost.start
                while keep > 0, characters[keep - 1].isWhitespace { keep -= 1 }
            } else {
                guard body.contains(where: { !$0.isWhitespace }) else {
                    return nil
                }
                for span in open.reversed() {
                    closers += String(repeating: "*", count: span.length)
                }
            }
        }
        guard keep < characters.count || !closers.isEmpty else { return nil }
        return (keep, closers)
    }

    /// Whether the star run at `start` opens a word: the line start, a
    /// space or punctuation before it.
    nonisolated private static func startsWord(
        at start: Int,
        in characters: [Character]
    ) -> Bool {
        guard start > 0 else { return true }
        let before = characters[start - 1]
        return before.isWhitespace
            || !(before.isLetter || before.isNumber || before == "*" || before == "\\")
    }

    /// Where the `\(` or `\[` formula opened at `start` ends (one past its
    /// closer), or nil when `start` opens neither or this line does not
    /// close it.
    nonisolated private static func texFormulaEnd(
        in characters: [Character],
        from start: Int
    ) -> Int? {
        guard start + 1 < characters.count else { return nil }
        let closer: Character
        switch characters[start + 1] {
        case "(": closer = ")"
        case "[": closer = "]"
        default: return nil
        }
        var index = start + 2
        while index + 1 < characters.count {
            if characters[index] == "\\" {
                if characters[index + 1] == closer { return index + 2 }
                index += 2
            } else {
                index += 1
            }
        }
        return nil
    }

    /// Where the dollar formula opened at `start` ends (one past its closer),
    /// or nil when this line does not close it.
    nonisolated private static func dollarFormulaEnd(
        in characters: [Character],
        from start: Int
    ) -> Int? {
        let isDisplay = start + 1 < characters.count && characters[start + 1] == "$"
        var index = start + (isDisplay ? 2 : 1)
        while index < characters.count {
            switch characters[index] {
            case "\\":
                index += 2
            case "$":
                if !isDisplay { return index + 1 }
                if index + 1 < characters.count, characters[index + 1] == "$" {
                    return index + 2
                }
                return nil
            default:
                index += 1
            }
        }
        return nil
    }

    nonisolated static func committedPrefix(
        of content: String,
        isFinal: Bool
    ) -> String {
        guard !isFinal else {
            return AssistantMarkdownTransportNormalizer
                .repairTerminalPendingMathForPresentation(content)
        }

        var boundary = content.endIndex
        if let tagBoundary = incompleteBreakTagBoundary(in: content) {
            boundary = min(boundary, tagBoundary)
        }
        if let entityBoundary = incompleteEntityBoundary(in: content) {
            boundary = min(boundary, entityBoundary)
        }
        if let emojiBoundary = incompleteEmojiBoundary(in: content) {
            boundary = min(boundary, emojiBoundary)
        }
        if let fenceBoundary = incompleteFenceCloserBoundary(in: content) {
            boundary = min(boundary, fenceBoundary)
        }
        if let mathBoundary = unclosedMathBoundary(in: content) {
            boundary = min(boundary, mathBoundary)
        }
        if let markupBoundary = incompleteTrailingMarkupBoundary(in: content) {
            boundary = min(boundary, markupBoundary)
        }
        // What a hold leaves can end in things that wait with it
        // (`heldTailBoundary`): `其中：⏎- $U` held at its `$` left `其中：⏎-`,
        // a heading underline, and the line above turned into a bold heading
        // 9 pt lower until the formula closed (2026-10-09 layout scan). Not
        // before a display formula, which streams from its opener on.
        if boundary < content.endIndex,
           !content[boundary...].hasPrefix("$$"),
           !content[boundary...].hasPrefix(#"\["#) {
            boundary = heldTailBoundary(in: content, keeping: boundary)
        }
        // Do not speculate that an ordinary `(`, a line-leading `X =`, or a
        // prose suffix containing Latin symbols will eventually become math.
        // The delimiter-free TeX and bare-matrix detectors are terminal repair
        // heuristics, not live commit boundaries. Making either one a global
        // live boundary let one unfinished `\lamb...` or `\begin{bmatrix}`
        // hold every later provider byte until a newline/closer arrived. That
        // was the direct cause of the visible pause followed by a paragraph
        // burst. Only explicitly delimited math may own a private live tail;
        // delimiter-free recovery is still performed by terminal normalization.
        // Everything except explicitly delimited math belongs to the bounded
        // mutable tail. Incomplete emphasis, links, inline code, list markers,
        // and table rows may restyle or reflow that tail when their closer
        // arrives, but they must never stop the presentation cursor. Treating
        // those guesses as global barriers let the exact transport continue
        // while the UI appeared frozen, then released an arbitrarily large
        // suffix in one burst. The active render block now owns that small,
        // local correction instead. (A link destination is held until it
        // closes, but it is never shown, so nothing visible waits for it.)
        return String(content[..<boundary])
    }

    /// Where the kept text ends once a hold has cut it at `boundary`. What
    /// is left can end in things of its own that wait with the held text, as
    /// they would at the end of the source: a marker line (`其中：⏎-` is a
    /// heading underline), a `[`, `**` or `\` run before a held word, and
    /// `std::` before a held name.
    nonisolated static func heldTailBoundary(
        in content: String,
        keeping boundary: String.Index
    ) -> String.Index {
        var boundary = boundary
        for _ in 0..<4 {
            guard boundary > content.startIndex, boundary < content.endIndex else { break }
            let lineStart = AssistantMarkdownUTF8.lastIndex(ofASCII: "\n", in: content[..<boundary])
                .map { content.index(after: $0) } ?? content.startIndex
            guard !AssistantMarkdownLexicalScanner.isInsideCodeFence(in: content, at: lineStart) else {
                break
            }
            var end = boundary
            while end > lineStart, "[*\\".contains(content[content.index(before: end)]) {
                end = content.index(before: end)
            }
            let line = content[lineStart..<end]
            var next = end
            if (line.contains(where: { $0 != " " && $0 != "\t" }) || end < boundary),
               isMarkerOnly(line) {
                next = lineStart
            } else if line.last == ":", let word = unfinishedWordBoundary(in: line) {
                next = word
            }
            guard next < boundary else { break }
            boundary = next
        }
        return boundary
    }

    nonisolated static func isInsideCodeFence(
        in content: String,
        at index: String.Index
    ) -> Bool {
        AssistantMarkdownLexicalScanner.isInsideCodeFence(in: content, at: index)
    }

    nonisolated private static func incompleteBreakTagBoundary(
        in content: String
    ) -> String.Index? {
        guard let start = AssistantMarkdownUTF8.lastIndex(ofASCII: "<", in: content[...]) else {
            return nil
        }
        let suffix = String(content[start...])
        guard !suffix.contains(">") else { return nil }
        let compact = suffix.lowercased().filter { !$0.isWhitespace && $0 != "/" }
        return ["<", "<b", "<br"].contains(compact) ? start : nil
    }

    nonisolated private static func incompleteEntityBoundary(
        in content: String
    ) -> String.Index? {
        guard let start = AssistantMarkdownUTF8.lastIndex(ofASCII: "&", in: content[...]) else {
            return nil
        }
        let suffix = String(content[start...]).lowercased()
        guard !suffix.contains(";") else { return nil }
        let entities = ["&nbsp;", "&amp;", "&lt;", "&gt;"]
        return entities.contains { $0.hasPrefix(suffix) } ? start : nil
    }

    /// A provider chunk can end inside a grapheme cluster. Most clusters
    /// complete without a visible change, but a text-default emoji (`⚠`, `❤`,
    /// `✔`, `©`) is drawn as a black glyph until its U+FE0F arrives, and one
    /// regional indicator as a boxed letter until the other half of its flag
    /// does. Hold that one scalar until the next chunk says what it is;
    /// nothing before it waits. A skin tone or
    /// a ZWJ sequence would mean holding every emoji, and a keycap every
    /// ASCII digit, so those still change shape once.
    nonisolated static func incompleteEmojiBoundary(
        in content: String
    ) -> String.Index? {
        guard let last = content.last,
              last.unicodeScalars.count == 1,
              let scalar = last.unicodeScalars.first else {
            return nil
        }
        let isRegionalIndicator = (0x1F1E6...0x1F1FF).contains(scalar.value)
        let awaitsPresentationSelector = scalar.properties.isEmoji
            && !scalar.properties.isEmojiPresentation
            && !scalar.isASCII
        guard isRegionalIndicator || awaitsPresentationSelector else {
            return nil
        }
        return content.index(before: content.endIndex)
    }

    /// A chunk can end on a character whose meaning the next one decides.
    /// Painted at once, it was taken back a frame later (2026-10-09 library
    /// scan, every answer streamed in random chunks):
    ///
    /// - a lone `\` at the end, the first half of `\(` or `\[`, painted as
    ///   a backslash before the formula replaced it (189 frames);
    /// - a trailing `*`, half of a `**` opener or closer, painted as a star,
    ///   or turning `**起点**` into italics with a star in front;
    /// - a trailing `[`, which opens a link drawn as one once its text starts
    ///   (`closingUnfinishedLink`);
    /// - a last line of only a marker: `*` drew an empty bullet list, `1`
    ///   and `1.` joined the paragraph above until the item's text arrived,
    ///   `#` and `--` were text before they became a heading or a divider;
    /// - a link destination, held until it closes
    ///   (`unfinishedLinkDestinationBoundary`).
    ///
    /// The others are held until the next character; nothing before them
    /// waits. Never in a code block, which streams as it is.
    nonisolated static func incompleteTrailingMarkupBoundary(
        in content: String
    ) -> String.Index? {
        guard let last = content.last else { return nil }
        let lineStart = AssistantMarkdownUTF8.lastIndex(ofASCII: "\n", in: content[...])
            .map { content.index(after: $0) } ?? content.startIndex
        guard !AssistantMarkdownLexicalScanner.isInsideCodeFence(in: content, at: lineStart) else {
            return nil
        }
        let line = content[lineStart...]
        guard !line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("```"),
              !line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("~~~") else {
            return nil
        }
        if let destination = unfinishedLinkDestinationBoundary(in: content, lineStart: lineStart) {
            return destination
        }
        if last == "\\" || last == "*" || last == "[" {
            var start = content.index(before: content.endIndex)
            while start > lineStart,
                  content[content.index(before: start)] == last {
                start = content.index(before: start)
            }
            // `1. **` is still only a marker: hold the whole line.
            return isMarkerOnly(content[lineStart..<start]) ? lineStart : start
        }
        return isMarkerOnly(line) ? lineStart : unfinishedWordBoundary(in: line)
    }

    /// The last Latin word (letters, digits, `_`) waits until a character
    /// ends it. A provider splits a long word into pieces -- `App` `Arm`
    /// `or` -- and the first piece painted at the end of a line jumped to the
    /// next line with the rest once the whole word no longer fitted (about
    /// 1,560 frames in the 2026-10-09 layout scan). A word in progress could
    /// also still become code: `constexp` was prose and then `constexpr`
    /// code, `concept` code and then `concepts` prose
    /// (`AssistantMarkdownInlineParser.classifyBareCode`). So the newest word
    /// shows one provider token late; at the end of the answer nothing is
    /// held. A run longer than 32 characters -- an ID, a hash -- streams as
    /// it arrives. `std:` and `std::` wait with the name they qualify. Not in
    /// a code span, nor after a backslash, which is TeX. (User decision,
    /// 2026-10-09, replacing "Latin words are never held".)
    nonisolated private static func unfinishedWordBoundary(
        in line: Substring
    ) -> String.Index? {
        func isWordCharacter(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber || character == "_")
        }
        var end = line.endIndex
        var colons = 0
        while end > line.startIndex, line[line.index(before: end)] == ":", colons < 2 {
            end = line.index(before: end)
            colons += 1
        }
        var start = end
        while start > line.startIndex, isWordCharacter(line[line.index(before: start)]) {
            start = line.index(before: start)
        }
        guard start < end else { return nil }
        let word = line[start..<end]
        if colons > 0, word != "std" { return nil }
        guard word.count <= maximumHeldWordLength else { return nil }
        let before = line[..<start]
        guard before.last != "\\",
              before.filter({ $0 == "`" }).count.isMultiple(of: 2) else {
            return nil
        }
        return start
    }

    nonisolated static let maximumHeldWordLength = 32

    /// A link's destination is never drawn, but while it arrived it was:
    /// `([example.com](https://www.example.com/en/…` wrapped onto another line
    /// and collapsed to `(example.com)` when its `)` came (2026-10-09 scan).
    /// Hold from the `]` until the destination closes, so what waits is only
    /// text that will not be shown; a trailing `]` waits one character for a
    /// `(`. Whitespace, a new line or 512 characters end the hold. The link
    /// text itself, `[` included, still streams: an unfinished link must not
    /// stop the cursor (`committedPrefix`).
    nonisolated private static func unfinishedLinkDestinationBoundary(
        in content: String,
        lineStart: String.Index
    ) -> String.Index? {
        let line = content[lineStart...]
        let close: String.Index
        if line.last == "]" {
            close = line.index(before: line.endIndex)
        } else if let marker = line.range(of: "](", options: .backwards) {
            var depth = 0
            var escaped = false
            for character in line[marker.upperBound...] {
                if escaped { escaped = false; continue }
                switch character {
                case "\\": escaped = true
                case "(": depth += 1
                case ")":
                    if depth == 0 { return nil }
                    depth -= 1
                default:
                    if character.isWhitespace { return nil }
                }
            }
            guard line.distance(from: marker.upperBound, to: line.endIndex) <= 512 else { return nil }
            close = marker.lowerBound
        } else {
            return nil
        }
        // `\]` closes display math, not link text.
        guard close > lineStart, line[line.index(before: close)] != "\\" else { return nil }
        let before = line[..<close]
        let opensLinkText = before.indices.contains { index in
            before[index] == "["
                && (index == before.startIndex || before[before.index(before: index)] != "\\")
        }
        guard opensLinkText,
              before.filter({ $0 == "`" }).count.isMultiple(of: 2) else {
            return nil
        }
        return close
    }

    nonisolated private static func isMarkerOnly(_ line: Substring) -> Bool {
        line.range(
            of: #"^[ \t]*(?:\d{1,3}[.)]?|[-+*]|-{2}|_{1,2}|#{1,6}|>|`{1,2}|~{1,2})?[ \t]*$"#,
            options: .regularExpression
        ) != nil && !line.isEmpty
    }

    /// A closing fence arrives a character at a time. Inside an open block,
    /// a last line of only the block's fence character, shorter than its
    /// opening fence, is that closer still being written: painted, it was a
    /// line of `` ` `` and then `` `` `` under the code, and the block grew
    /// by a line and shrank back when the third backtick closed it. Hold the
    /// line until the next character says what it is; anything else on it,
    /// or its newline, makes it code.
    nonisolated static func incompleteFenceCloserBoundary(
        in content: String
    ) -> String.Index? {
        let lineStart = AssistantMarkdownUTF8.lastIndex(ofASCII: "\n", in: content[...])
            .map { content.index(after: $0) } ?? content.startIndex
        let run = content[lineStart...].drop { $0 == " " || $0 == "\t" }
        guard let character = run.first,
              character == "`" || character == "~",
              run.allSatisfy({ $0 == character }) else {
            return nil
        }
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        for line in content[..<lineStart].split(
            separator: "\n",
            omittingEmptySubsequences: false
        ) {
            fence.isFence(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let open = fence.openFence,
              open.character == character,
              run.count < open.length else {
            return nil
        }
        return lineStart
    }

    /// While streaming, a `]` that ends the received text, or has only spaces
    /// after it, cannot be told from the formula's own bracket (`\right]`,
    /// `[q_1,\ldots,q_p]`). The normalizer reads the end of a finished answer
    /// as a boundary; here it is only where this chunk stopped. Taken as the
    /// raw closer, it released the formula as prose for one frame and took it
    /// back with the next chunk (2026-12-13). Wait for the character that
    /// decides; a final answer is not held at all.
    nonisolated private static func rawDisplayCloserIsDecidable(
        after index: String.Index,
        in content: String
    ) -> Bool {
        content[content.index(after: index)...].contains { character in
            character.isNewline || !character.isWhitespace
        }
    }

    /// Math delimiters are transport syntax, not visible text. If an opening
    /// delimiter is painted before its closer arrives, normalization later
    /// replaces an already-committed `\(` / `\[` prefix with control markers.
    /// That violates the render ledger's append-only contract and forces the
    /// active block to be rebuilt. Hold the formula at its opener so it appears
    /// once, with its final glyphs, when the closing delimiter arrives.
    nonisolated private static func unclosedMathBoundary(
        in content: String
    ) -> String.Index? {
        var index = content.startIndex
        var opening: (
            index: String.Index,
            bodyStart: String.Index,
            closer: Character
        )?
        var dollarOpening: (index: String.Index, length: Int)?
        var addresses = AssistantMarkdownAddressShield.Walk(content)
        // Code is what the lexical scanner says it is. This loop used to
        // keep its own backtick state: any run opened "code" until a run of
        // the same length, across lines and paragraphs, so one stray
        // backtick stopped every later formula from being held.
        let codeRanges = AssistantMarkdownLexicalScanner.codeRanges(in: content)
        var nextCodeRange = 0
        var stops = AssistantMarkdownUTF8.CharacterStops(
            content,
            bytes: mathBoundaryStopBytes
        )

        while index < content.endIndex {
            while nextCodeRange < codeRanges.count,
                  codeRanges[nextCodeRange].upperBound <= index {
                nextCodeRange += 1
            }
            if nextCodeRange < codeRanges.count,
               codeRanges[nextCodeRange].lowerBound <= index {
                index = codeRanges[nextCodeRange].upperBound
                nextCodeRange += 1
                continue
            }

            if content[index].isNewline,
               opening?.closer == ")" {
                // `\(...\)` is inline TeX and cannot own another physical
                // line. Reset immediately, not merely in the final unresolved
                // check: otherwise an unrelated `\)` several Markdown blocks
                // later retroactively closes this opener and turns headings,
                // dividers, and prose into one giant formula candidate.
                opening = nil
            }

            if content[index] == "\\" {
                let slashIndex = index
                var afterSlashes = index
                var slashCount = 0
                while afterSlashes < content.endIndex,
                      content[afterSlashes] == "\\" {
                    slashCount += 1
                    afterSlashes = content.index(after: afterSlashes)
                }
                guard afterSlashes < content.endIndex else {
                    let delimiterBoundary: String.Index?
                    if let opening,
                       opening.closer == ")",
                       content[opening.bodyStart...].contains("\n") {
                        delimiterBoundary = nil
                    } else {
                        delimiterBoundary = opening?.index
                    }
                    return delimiterBoundary ?? unresolvedDollarMathBoundary(
                        opening: dollarOpening,
                        in: content
                    )
                }

                let next = content[afterSlashes]
                if next == "[" || next == "]" {
                    if let active = opening, next == active.closer {
                        opening = nil
                    } else if opening == nil, next == "[",
                              dollarOpening?.length != 2,
                              dollarOpening == nil || slashCount < 2 {
                        // Inside `$$…$$` the TeX row break `\\[6pt]` is
                        // not a display opener. Read as one, it painted the
                        // open `$$\begin{cases}` as prose and, never closed,
                        // held every later block until the stream finished
                        // (Mimo, 2026-09-23). The same holds for `\\[2pt]`
                        // inside an open single-dollar formula, an inline
                        // matrix: it held the rest of the answer the same
                        // way.
                        opening = (
                            slashIndex,
                            content.index(after: afterSlashes),
                            "]"
                        )
                    }
                    index = content.index(after: afterSlashes)
                    continue
                }

                // Parenthesis math is standard only with one slash. Multiple
                // slashes before `(` are ordinary escaped source, unlike the
                // provider-specific display-bracket transport handled above.
                if slashCount == 1 {
                    if let active = opening, next == active.closer {
                        opening = nil
                    } else if opening == nil, next == "(" {
                        opening = (
                            slashIndex,
                            content.index(after: afterSlashes),
                            ")"
                        )
                    }
                }
                index = afterSlashes
                continue
            }

            // GPT OSS sometimes emits a valid `\[` opener and a raw `]`
            // closer. Once a high-confidence equation body and an unambiguous
            // display boundary are present, the transport normalizer above can
            // repair the slash safely. Treat it as closed here as well; keeping
            // the original opener pending would otherwise hide every later
            // paragraph until the request completes.
            if content[index] == "]",
               let active = opening,
               active.closer == "]",
               rawDisplayCloserIsDecidable(after: index, in: content),
               AssistantMarkdownTransportNormalizer.isRecoverableRawDisplayMathCloser(
                   body: String(content[active.bodyStart..<index]),
                   suffix: content[content.index(after: index)...]
               ) {
                opening = nil
                index = content.index(after: index)
                continue
            }

            if content[index].isNewline,
               let active = dollarOpening,
               active.length == 1 {
                let bodyStart = content.index(after: active.index)
                let body = content[bodyStart..<index]
                let keepsNarrowCrossLineRepair =
                    AssistantMarkdownTransportNormalizer
                        .isOperatorEndedCompactInlineMathBody(body)
                    || body.allSatisfy(\.isWhitespace)
                if !keepsNarrowCrossLineRepair {
                    // Single-dollar inline math is line-local. A stray opener
                    // must not close against a dollar in a later paragraph;
                    // doing so hides all intervening prose and releases it as
                    // one burst. Preserve only the established `$k-\n1$`
                    // compatibility repair and the explicit blank-line form.
                    dollarOpening = nil
                }
            }

            if opening == nil, content[index] == "$" {
                if let addressEnd = addresses.endOfAddress(around: index) {
                    // `?$top=5` opens no formula.
                    index = addressEnd
                    continue
                }
                let run = markerRun(in: content, from: index, marker: "$")
                let delimiterLength = run.count >= 2 ? 2 : 1
                if let active = dollarOpening,
                   active.length == 1,
                   delimiterLength == 1,
                   isSpacePaddedDollarOpening(active.index, in: content),
                   !AssistantMarkdownTransportNormalizer
                    .isEligibleSpacePaddedSingleDollarInlineMathBody(
                        content[content.index(after: active.index)..<index]
                    ) {
                    // The parser leaves the closer of a rejected padded pair
                    // (`$ \alpha 是…$x$`) free to open the next formula, so
                    // this dollar is re-read as a possible opener, not a
                    // closer.
                    dollarOpening = nil
                }
                if let active = dollarOpening {
                    if active.length == delimiterLength {
                        dollarOpening = nil
                    } else if active.length == 1,
                              delimiterLength == 2,
                              content[active.index..<index].contains("\n") {
                        // The earlier single-dollar atom is line-sealed and
                        // belongs to the line-oriented repair. A later `$$`
                        // starts a new display construct and must not inherit
                        // that stale inline ownership, otherwise the literal
                        // display token can become visible at finalization.
                        dollarOpening = (index, delimiterLength)
                    }
                } else if delimiterLength == 2 {
                    dollarOpening = (index, delimiterLength)
                } else {
                    let nextIndex = content.index(after: index)
                    if nextIndex == content.endIndex
                        || !content[nextIndex].isWhitespace
                        || content[nextIndex].isNewline
                        || mayOpenSpacePaddedDollarMath(content[nextIndex...]) {
                        dollarOpening = (index, delimiterLength)
                    }
                }
                index = run.endIndex
                continue
            }

            index = content.index(after: index)
            // Every branch above acts on a newline, `\`, `]` or `$` only.
            // Step straight to the next Character that may be one, which
            // is what walking the whole answer a Character at a time on
            // every revision came to, but not into the next code range: the
            // top of the loop steps over that itself.
            while nextCodeRange < codeRanges.count,
                  codeRanges[nextCodeRange].upperBound <= index {
                nextCodeRange += 1
            }
            index = stops.next(
                from: index,
                before: nextCodeRange < codeRanges.count
                    ? codeRanges[nextCodeRange].lowerBound
                    : content.endIndex
            )
        }

        let delimiterBoundary: String.Index?
        if let opening {
            let activeTail = content[opening.bodyStart...]
            if opening.closer == ")", activeTail.contains("\n") {
                // Inline TeX may not span physical lines in this renderer. A
                // malformed opener must not hide every later paragraph.
                delimiterBoundary = nil
            } else if AssistantMarkdownTransportNormalizer
                .containsDisplayMathRecoveryBoundary(activeTail) {
                // Display math may span physical lines, but not an empty
                // Markdown/prose block. The transport normalizer closes the
                // formula at the deterministic preceding line, so later prose
                // keeps streaming without exposing raw delimiters.
                delimiterBoundary = nil
            } else {
                delimiterBoundary = opening.index
            }
        } else {
            delimiterBoundary = nil
        }
        return delimiterBoundary ?? unresolvedDollarMathBoundary(
            opening: dollarOpening,
            in: content
        )
    }

    /// The bytes a Character `unclosedMathBoundary` acts on starts with:
    /// `$`, `\`, `]`, and a newline (`Character.isNewline`: U+000A to
    /// U+000D, and U+0085, U+2028, U+2029 behind the lead bytes 0xC2 and
    /// 0xE2). No other scalar forms a Character equal to `$`, `\` or `]`.
    nonisolated private static let mathBoundaryStopBytes: [UInt8] = [
        0x24, 0x5C, 0x5D, 0x0A, 0x0B, 0x0C, 0x0D, 0xC2, 0xE2
    ]

    /// `$ \int…` and `$ x …`: a padded opener counts while its line up to the
    /// next dollar can still be an eligible padded pair
    /// (`isEligibleSpacePaddedSingleDollarInlineMathBody`). While the spaces
    /// or a lone `\` are still the whole tail the next byte decides, so the
    /// opener is held for it rather than painted and then taken back.
    nonisolated private static func mayOpenSpacePaddedDollarMath(
        _ rest: Substring
    ) -> Bool {
        AssistantMarkdownTransportNormalizer
            .isPotentialSpacePaddedSingleDollarInlineMathPrefix(
                rest.prefix(while: { !$0.isNewline && $0 != "$" })
            )
    }

    nonisolated private static func isSpacePaddedDollarOpening(
        _ opening: String.Index,
        in content: String
    ) -> Bool {
        let next = content.index(after: opening)
        return next < content.endIndex
            && content[next].isWhitespace
            && !content[next].isNewline
    }

    /// Hold only high-confidence unclosed `$…` math. This makes `$n` and
    /// `$x_i` appear once with their final math typography, while ordinary
    /// currency such as `$100` and stock symbols such as `$AAPL` remain
    /// visible prose instead of waiting indefinitely for a closing dollar.
    nonisolated private static func unresolvedDollarMathBoundary(
        opening: (index: String.Index, length: Int)?,
        in content: String
    ) -> String.Index? {
        guard let opening else { return nil }
        let valueStart = content.index(
            opening.index,
            offsetBy: opening.length,
            limitedBy: content.endIndex
        ) ?? content.endIndex
        guard valueStart < content.endIndex else { return opening.index }
        let tail = String(content[valueStart...])

        // Display `$$...$$` may legitimately span physical lines and remains
        // withheld until its closing delimiter. Inline `$...$` may not. Once a
        // malformed single-dollar formula crosses a newline, let the narrow
        // transport repair classify its completed physical line instead of
        // withholding every later paragraph and releasing one large block.
        if opening.length == 1, tail.contains("\n") {
            if AssistantMarkdownTransportNormalizer
                .containsLineTrailingSingleDollarFormulaBoundary(tail) {
                return nil
            }
            guard let firstNewline = tail.firstIndex(of: "\n") else {
                return nil
            }
            let firstLine = tail[..<firstNewline]
            if AssistantMarkdownTransportNormalizer
                .isOperatorEndedCompactInlineMathBody(firstLine) {
                let nextLineStart = tail.index(after: firstNewline)
                let nextLineEnd = tail[nextLineStart...].firstIndex(of: "\n")
                    ?? tail.endIndex
                let nextLine = tail[nextLineStart..<nextLineEnd]
                let nextPrefix = nextLine.firstIndex(of: "$")
                    .map { nextLine[..<$0] }
                    ?? nextLine[...]
                if nextPrefix.isEmpty
                    || AssistantMarkdownTransportNormalizer
                        .isPotentialUnclosedCompactInlineMathBody(nextPrefix)
                    || nextPrefix.allSatisfy({ $0.isNumber }) {
                    return opening.index
                }
                return nil
            }
            guard firstLine.allSatisfy(\.isWhitespace) else {
                return nil
            }
            let followingLines = tail[tail.index(after: firstNewline)...]
                .split(separator: "\n", omittingEmptySubsequences: false)
            guard let formulaLineOffset = followingLines.firstIndex(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else {
                // The provider has emitted only the optional blank separator;
                // the candidate equation has not started yet.
                return opening.index
            }

            let formulaLine = followingLines[formulaLineOffset]
            let isFormulaLineSealed = formulaLineOffset < followingLines.count - 1
            if !isFormulaLineSealed,
               AssistantMarkdownTransportNormalizer
                .isPotentialLineTrailingSingleDollarFormulaBody(formulaLine) {
                return opening.index
            }

            // Once the first nonempty successor line is sealed, this malformed
            // single-dollar owner is finished regardless of whether it was an
            // equation. High-confidence equations are wrapped by the transport
            // normalizer; ordinary prose is released without allowing a later
            // dollar to retroactively absorb more Markdown blocks.
            return nil
        }

        if opening.length == 2 {
            // A blank line does not make literal `$$` safe to paint. It is a
            // common provider artifact between a formula line and its closer.
            // Release the pending span only when the transport normalizer can
            // close the same high-confidence equation at that boundary.
            return AssistantMarkdownTransportNormalizer
                .containsDollarDisplayMathRecoveryBoundary(tail)
                ? nil
                : opening.index
        }

        if opening.length == 1,
           let first = tail.first,
           first.isWhitespace {
            // `$ `, `$ \int…`, `$ a_n x`: held while the padded pair can
            // still close as a formula (see mayOpenSpacePaddedDollarMath);
            // `$ 5 美元` releases it for good.
            return AssistantMarkdownTransportNormalizer
                .isPotentialSpacePaddedSingleDollarInlineMathPrefix(tail)
                ? opening.index
                : nil
        }

        if AssistantMarkdownTransportNormalizer
            .isPotentialOperatorFormulaPrefix(tail) {
            // `$|x-c|>`, `$T:X`, `$x + y =`, `$0 <`: none fits the compact
            // forms below, and each was painted as `$…` source until its
            // closer turned it into a formula (2026-10-09 library scan).
            return opening.index
        }

        guard AssistantMarkdownTransportNormalizer
            .isPotentialSingleDollarInlineMathPrefix(tail) else {
            // A stray dollar has crossed into prose or grown beyond the
            // bounded inline-math grammar. Release it permanently as literal
            // source; a future dollar is not allowed to retroactively claim
            // these already-visible bytes. Until its tail rules a formula
            // out it still waits (`dollarTailRulesOutFormula`).
            return dollarTailRulesOutFormula(tail) ? nil : opening.index
        }

        if AssistantMarkdownTransportNormalizer
            .hasTerminalUnclosedHighConfidenceInlineMath(
                String(content[opening.index...])
            ) {
            // `$X =` and `$w_i` are not safe visible prefixes: the former is
            // semantically unfinished and the latter would change typography
            // if its closer arrives. Keep both behind the source ledger until
            // either a real closer or terminal presentation resolves them.
            return opening.index
        }

        let lineStart = content[..<opening.index].lastIndex(of: "\n")
            .map { content.index(after: $0) }
            ?? content.startIndex
        let prefixBeforeDollar = content[lineStart..<opening.index]
        if prefixBeforeDollar.allSatisfy(\.isWhitespace), tail.contains("=") {
            // A provider display equation may begin with one dollar and only
            // reveal its structural TeX command later (`$X=` ->
            // `$X=\\begin{...}`). Hold this line from its first equation
            // relation so raw source cannot flash before the narrow transport
            // repair can classify the terminated physical line.
            return opening.index
        }

        if tail.contains("\\")
            || tail.contains("_")
            || tail.contains("^")
            || tail.contains("{")
            || tail.contains("}") {
            return opening.index
        }

        if tail.count == 1, tail.first?.isLetter == true {
            return opening.index
        }

        if AssistantMarkdownTransportNormalizer.isPotentialPlainNumberList(tail)
            || AssistantMarkdownTransportNormalizer
                .isPotentialSpacedIntegerList(tail) {
            // `$1` waits for its next character: a closer makes it the
            // formula `$1$`; whitespace or prose releases it as a price (see
            // isPotentialSingleDollarInlineMathPrefix). No preview is drawn
            // meanwhile, so neither outcome replaces visible glyphs.
            return opening.index
        }

        if AssistantMarkdownTransportNormalizer
            .isPotentialUnclosedCompactInlineMathBody(tail) {
            return opening.index
        }

        if AssistantMarkdownTransportNormalizer
            .isPotentialConventionalDollarIntervalPrefix(tail) {
            // The paired form is deliberately narrow (`$[a,b]$` and its
            // parenthesized counterpart). Keep every incomplete prefix owned
            // by the pending atom so an opening bracket cannot first paint as
            // literal source and later be retroactively replaced by math.
            return opening.index
        }

        if AssistantMarkdownTransportNormalizer
            .isPotentialConventionalDollarArgumentListPrefix(tail) {
            // `$f(x, ` and `$x, `: the space after a comma is not a compact
            // body any more, but the closed pair is still a formula.
            return opening.index
        }

        if AssistantMarkdownTransportNormalizer
            .isConventionalDollarFactorial(tail) {
            // `$k!` waits for its closer like `$k` does; painted as prose it
            // would be replaced by the formula one byte later.
            return opening.index
        }

        return dollarTailRulesOutFormula(tail) ? nil : opening.index
    }

    /// Whether what follows an unclosed `$` on its line shows it is a price
    /// or prose, not a formula still being written: a Chinese character, a
    /// whole Latin word of three letters or more (`$5 per month`), or more
    /// than 40 characters. Until then the dollar waits. Released early,
    /// `$0 ` of `$0 < q < 1$`, `$+` of `$+\infty$` and `$2L` of `$2L$`
    /// painted their dollar and took it back when the formula closed
    /// (2026-12-13 comparison scan). A price waits for its next word.
    nonisolated private static func dollarTailRulesOutFormula(
        _ tail: String
    ) -> Bool {
        if tail.count > 40 { return true }
        var wordLength = 0
        var wordAfterSpace = false
        var previous: Character?
        for character in tail {
            if character.unicodeScalars.contains(where: {
                AssistantMarkdownTransportNormalizer.isCJKScalar($0)
                    || (0x3000...0x303F).contains($0.value)
                    || (0xFF00...0xFFEF).contains($0.value)
            }) {
                return true
            }
            if character.isASCII, character.isLetter {
                if wordLength == 0 {
                    wordAfterSpace = previous.map { $0.isWhitespace } ?? false
                }
                wordLength += 1
            } else {
                if wordLength >= 3, wordAfterSpace,
                   character.isWhitespace || character.isPunctuation {
                    return true
                }
                wordLength = 0
            }
            previous = character
        }
        return false
    }

    nonisolated private static func markerRun(
        in content: String,
        from start: String.Index,
        marker: Character
    ) -> (count: Int, endIndex: String.Index) {
        var count = 0
        var end = start
        while end < content.endIndex, content[end] == marker {
            count += 1
            end = content.index(after: end)
        }
        return (count, end)
    }

}
