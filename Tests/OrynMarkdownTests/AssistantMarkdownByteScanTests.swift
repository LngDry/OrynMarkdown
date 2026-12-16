import Foundation
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// The streaming committer answers "where is the last `<`", "is this line in
/// a code block" and "where is the next `$`" on every revision. Those used to
/// walk the whole answer a Character at a time; they now look at its UTF-8
/// (2026-10-15). These pin the byte answers to the Character ones they
/// replace, over every scalar and over seeded random text full of the shapes
/// that make bytes and Characters disagree: `\r\n`, combining marks, a `$`
/// inside a prepended cluster, the other newlines.
@MainActor
struct AssistantMarkdownByteScanTests {
    /// SplitMix64, so a failure names a seed that reproduces it.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let pieces = [
        "a", "x", "中", "文", " ", "\t", "\u{3000}", "\u{00A0}",
        "$", "$$", "\\", "\\(", "\\)", "\\[", "\\]", "]", "[",
        "<", "<br", "&", "&amp", ">", ";", "\u{037E}",
        "\n", "\r\n", "\r", "\u{000B}", "\u{000C}", "\u{0085}", "\u{2028}", "\u{2029}",
        "`", "``", "```", "~~~", "````",
        "\u{301}", "e\u{301}", "<\u{338}", "\u{0600}$", "\u{0600}\\",
        "👨‍👩‍👧", "🇨", "🇨🇳", "—", "“", "×", "≤",
    ]

    private static func randomText(_ generator: inout SeededGenerator) -> String {
        let length = Int.random(in: 0...60, using: &generator)
        return (0..<length).map { _ in
            pieces.randomElement(using: &generator)!
        }.joined()
    }

    /// `isInsideCodeFence(in:at:)` as it was before the byte walk.
    private static func referenceIsInsideCodeFence(
        in content: String,
        at index: String.Index
    ) -> Bool {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        for line in content[..<index].components(separatedBy: .newlines) {
            fence.isFence(line.trimmingCharacters(in: .whitespaces))
        }
        return fence.isInsideCodeFence
    }

    @Test
    func onlyTheCharacterItselfEqualsTheSearchedASCIICharacters() {
        for character: Character in ["<", "&", "\n", "$", "\\", "]"] {
            for value in 0...0x10FFFF {
                guard let scalar = Unicode.Scalar(value),
                      scalar.value != UInt32(character.asciiValue!) else { continue }
                #expect(Character(scalar) != character, "U+\(String(value, radix: 16))")
            }
        }
    }

    @Test
    func lastIndexByByteIsTheLastIndexByCharacter() {
        var generator = SeededGenerator(state: 20_261_015)
        for _ in 0..<4_000 {
            let text = Self.randomText(&generator)
            let ends = Array(text.indices) + [text.endIndex]
            let end = ends.randomElement(using: &generator)!
            for character: Character in ["<", "&", "\n"] {
                #expect(
                    AssistantMarkdownUTF8.lastIndex(ofASCII: character, in: text[..<end])
                        == text[..<end].lastIndex(of: character),
                    "\(text.debugDescription) \(character.debugDescription)"
                )
            }
        }
    }

    @Test
    func codeFenceStateByByteIsTheStateByLine() {
        var generator = SeededGenerator(state: 15_102_026)
        for _ in 0..<3_000 {
            let text = Self.randomText(&generator)
            for index in Array(text.indices) + [text.endIndex] {
                #expect(
                    AssistantMarkdownLexicalScanner.isInsideCodeFence(in: text, at: index)
                        == Self.referenceIsInsideCodeFence(in: text, at: index),
                    "\(text.debugDescription) at \(text.distance(from: text.startIndex, to: index))"
                )
            }
        }
    }

    /// A stop is the first Character at or after the start that holds one
    /// of the bytes, or the limit; every Character stepped over holds none
    /// of them.
    @Test
    func characterStopsSkipOnlyCharactersThatHoldNoneOfTheBytes() {
        let bytes: [UInt8] = [0x24, 0x5C, 0x5D, 0x0A, 0x0B, 0x0C, 0x0D, 0xC2, 0xE2]
        func holdsStopByte(_ character: Character) -> Bool {
            String(character).utf8.contains { bytes.contains($0) }
        }
        var generator = SeededGenerator(state: 42)
        for _ in 0..<3_000 {
            let text = Self.randomText(&generator)
            let boundaries = Array(text.indices) + [text.endIndex]
            var stops = AssistantMarkdownUTF8.CharacterStops(text, bytes: bytes)
            var start = text.startIndex
            while start < text.endIndex {
                let limit = boundaries.filter { $0 > start }.randomElement(using: &generator)!
                let stop = stops.next(from: start, before: limit)
                let expected = text[start..<limit].indices
                    .first { holdsStopByte(text[$0]) } ?? limit
                #expect(stop == expected, "\(text.debugDescription)")
                start = stop < text.endIndex ? text.index(after: stop) : stop
            }
        }
    }

    // MARK: - The indented-fence guard (2026-10-22)

    /// Lines, not characters: what decides a dedent is a blank line, then a
    /// fence opener indented by spaces, then code lines with or without that
    /// indentation -- plus the blanks and line ends that are blank to
    /// `trimmingCharacters(in: .whitespacesAndNewlines)` but not to a byte.
    private static let fenceLinePieces = [
        "", " ", "  ", "\t", "\u{3000}", "\u{00A0}", "\r", " \r",
        "```", "   ```", "  ```bash", " ~~~", "    ````", "  `` `", "\t```",
        " \u{301}```", "  > ```", "1. 第一步", "   npm install", "  code",
        "text ```", "   ~~~~ x", "中文", "`", "e\u{301}",
    ]

    private static func fenceText(_ generator: inout SeededGenerator) -> String {
        let count = Int.random(in: 0...12, using: &generator)
        return (0..<count).map { _ in
            fenceLinePieces.randomElement(using: &generator)!
        }.joined(separator: "\n")
    }

    /// The guard only skips work: with it, the dedent is the walk's answer
    /// for every text, including the ones the walk changes.
    @Test
    func theIndentedFenceGuardNeverSkipsADedent() {
        typealias Normalizer = AssistantMarkdownTransportNormalizer
        var generator = SeededGenerator(state: 20_261_022)
        var changed = 0
        for _ in 0..<20_000 {
            let text = Self.fenceText(&generator)
            let walked = Normalizer.dedentingFencedCodeLines(text)
            if walked != text { changed += 1 }
            #expect(
                Normalizer.dedentingFencedCodeAfterBlankLines(text) == walked,
                "\(text.debugDescription)"
            )
        }
        #expect(changed > 500)
        for answer in MarkdownCorpusFixture.answers {
            var end = answer.markdown.startIndex
            while true {
                let prefix = String(answer.markdown[..<end])
                #expect(
                    Normalizer.dedentingFencedCodeAfterBlankLines(prefix)
                        == Normalizer.dedentingFencedCodeLines(prefix),
                    "\(answer.name) at \(prefix.count)"
                )
                guard end < answer.markdown.endIndex else { break }
                end = answer.markdown.index(
                    end, offsetBy: 7, limitedBy: answer.markdown.endIndex
                ) ?? answer.markdown.endIndex
            }
        }
    }

    /// Prose and code at the margin, the usual answer, never reach the walk.
    @Test
    func theIndentedFenceGuardPassesOnlyAnIndentedOpenerAfterABlankLine() {
        let guarded = AssistantMarkdownTransportNormalizer
            .mayHaveIndentedFenceAfterBlankLine
        #expect(!guarded("说明\n\n```swift\nlet a = 1\n```"))
        #expect(!guarded("1. 第一步\n   ```bash\n   npm install\n   ```"))
        #expect(!guarded("文字里有 ``` 但不在行首"))
        #expect(guarded("1. 第一步\n\n   ```bash\n   npm install\n   ```"))
        #expect(guarded("1. 第一步\n \u{3000}\n  ~~~\n  x\n  ~~~"))
    }
}
