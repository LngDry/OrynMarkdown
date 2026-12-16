import Foundation

/// Lets cmark-gfm pair a `**` that sits between CJK text and punctuation.
///
/// CommonMark only opens emphasis when the delimiter is not followed by
/// punctuation, or is preceded by whitespace or punctuation. `典型的**“未定式”**`
/// fails that: `的` is a letter and `“` is punctuation, so the opener can only
/// close and the bold lands on the wrong span. The streaming route keeps a
/// block on GFM once it has been painted, so the fallback that rescues this
/// on reopen cannot help while an answer streams.
///
/// Before cmark sees the source, a sentinel that cmark counts as punctuation
/// is put on the letter side of such a delimiter -- before an opener, after
/// a closer -- and the adapter removes it from the text runs of that parse,
/// so neither the painted nor the copied text changes. Only runs of exactly two stars, only
/// where one side is CJK, never inside code or protected math, and only on a
/// line whose `**` runs pair up: a literal `**` in prose stays literal.
///
/// U+1805 is real Mongolian punctuation. A source that already contains it
/// is left alone, and the adapter strips sentinels only from a parse this
/// shim changed, so Mongolian text is never altered; such a block just keeps
/// CommonMark's pairing.
enum AssistantCJKStrongFlankingShim {
    /// MONGOLIAN FOUR DOTS: general punctuation (Po) in cmark's table, and
    /// absent from the phone corpus.
    nonisolated static let sentinel: Character = "\u{1805}"

    /// Set by the adapter for the duration of a parse whose source this shim
    /// changed.
    @TaskLocal nonisolated static var removesSentinels = false

    nonisolated static func apply(_ source: String) -> String {
        guard source.contains("**"), !source.contains(sentinel) else {
            return source
        }
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var mathCloser: Character?
        var didChange = false
        let lines = source.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if mathCloser == nil, fence.isFence(trimmed) {
                return line
            }
            guard !fence.isInsideCodeFence else { return line }
            let shimmed = shimmedLine(line, mathCloser: &mathCloser)
            if shimmed != line { didChange = true }
            return shimmed
        }
        return didChange ? lines.joined(separator: "\n") : source
    }

    nonisolated static func removingInsertedSentinels(from text: String) -> String {
        guard removesSentinels, text.contains(sentinel) else { return text }
        return text.filter { $0 != sentinel }
    }

    /// `mathCloser` carries a protected display formula across lines.
    nonisolated private static func shimmedLine(
        _ line: String,
        mathCloser: inout Character?
    ) -> String {
        let characters = Array(line)
        var runs: [Int] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let closer = mathCloser {
                if character == closer { mathCloser = nil }
                index += 1
                continue
            }
            switch character {
            case AssistantMarkdownTransportNormalizer.mathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.mathCloseMarker
            case AssistantMarkdownTransportNormalizer.displayMathOpenMarker:
                mathCloser = AssistantMarkdownTransportNormalizer.displayMathCloseMarker
            case "\\":
                index += 2
                continue
            case "`":
                var runEnd = index + 1
                while runEnd < characters.count, characters[runEnd] == "`" { runEnd += 1 }
                let fence = characters[index..<runEnd]
                var search = runEnd
                var closeEnd: Int?
                while search + fence.count <= characters.count {
                    if characters[search..<(search + fence.count)].elementsEqual(fence),
                       search + fence.count == characters.count
                        || characters[search + fence.count] != "`" {
                        closeEnd = search + fence.count
                        break
                    }
                    search += 1
                }
                index = closeEnd ?? runEnd
                continue
            case "*":
                var runEnd = index + 1
                while runEnd < characters.count, characters[runEnd] == "*" { runEnd += 1 }
                if runEnd - index == 2 { runs.append(index) }
                index = runEnd
                continue
            default:
                break
            }
            index += 1
        }
        guard !runs.isEmpty, runs.count.isMultiple(of: 2) else { return line }

        var insertBefore: [Int] = []
        for (order, start) in runs.enumerated() {
            let previous = start > 0 ? characters[start - 1] : nil
            let next = start + 2 < characters.count ? characters[start + 2] : nil
            if order.isMultiple(of: 2) {
                // Opener: a letter before it, punctuation after it.
                if isLetterLike(previous), isPunctuation(next),
                   isCJKLetter(previous) || isCJKPunctuation(next) {
                    insertBefore.append(start)
                }
            } else {
                // Closer: punctuation before it, a letter after it.
                if isPunctuation(previous), isLetterLike(next),
                   isCJKPunctuation(previous) || isCJKLetter(next) {
                    insertBefore.append(start + 2)
                }
            }
        }
        guard !insertBefore.isEmpty else { return line }
        var result = characters
        for position in insertBefore.reversed() {
            result.insert(sentinel, at: position)
        }
        return String(result)
    }

    nonisolated private static func isPunctuation(_ character: Character?) -> Bool {
        guard let scalar = character?.unicodeScalars.first else { return false }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation,
             .closePunctuation, .initialPunctuation, .finalPunctuation,
             .otherPunctuation:
            return true
        default:
            return false
        }
    }

    /// Neither whitespace nor punctuation: the side CommonMark refuses.
    nonisolated private static func isLetterLike(_ character: Character?) -> Bool {
        guard let character else { return false }
        return !character.isWhitespace && !isPunctuation(character)
    }

    nonisolated private static func isCJKLetter(_ character: Character?) -> Bool {
        guard let scalar = character?.unicodeScalars.first?.value else { return false }
        return (0x3400...0x4DBF).contains(scalar)
            || (0x4E00...0x9FFF).contains(scalar)
            || (0xF900...0xFAFF).contains(scalar)
            || (0x3040...0x30FF).contains(scalar)
            || (0xAC00...0xD7AF).contains(scalar)
    }

    /// CJK and full-width punctuation, plus the curly quotes Chinese uses.
    nonisolated private static func isCJKPunctuation(_ character: Character?) -> Bool {
        guard let character, let scalar = character.unicodeScalars.first?.value else {
            return false
        }
        return (0x3000...0x303F).contains(scalar)
            || (0xFF00...0xFFEF).contains(scalar)
            || "“”‘’".contains(character)
    }
}
