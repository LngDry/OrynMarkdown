import Foundation

/// The answer text of an external corpus entry. Oryn's phone exports keep a
/// reasoning model's `<think>` envelopes inside `content`; the package cannot
/// see the app's `AssistantResponseContent`, so this is a copy of its
/// `split(_:).answer`: everything outside the envelopes, an unclosed envelope
/// reading as reasoning to the end, trimmed. Keep the two in step.
nonisolated enum ExternalCorpusText {
    static func answer(from content: String) -> String {
        var answer = ""
        var remaining = content[...]

        while let openingRange = remaining.range(of: "<think>") {
            answer.append(contentsOf: remaining[..<openingRange.lowerBound])
            remaining = remaining[openingRange.upperBound...]

            guard let closingRange = remaining.range(of: "</think>") else {
                return answer.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            remaining = remaining[closingRange.upperBound...]
        }

        answer.append(contentsOf: remaining)
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Deterministic, so a failing random input can be replayed. The same
/// generator as the app tests' (`HistorySearchIndexTests`).
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
