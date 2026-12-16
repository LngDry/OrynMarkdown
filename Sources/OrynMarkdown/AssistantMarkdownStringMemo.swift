import Foundation

/// Remembers the result of a pure `String -> String` transform.
///
/// A streamed paragraph is rendered again on every revision, and with it
/// every inline formula it holds: the formula source went through
/// `AssistantSwiftMathSourceNormalizer.normalize` and its Unicode alternative
/// text through `AssistantMarkdownMathRenderer.renderUnicode` once per
/// formula per revision, although the image itself came from a cache. In the
/// 2026-10-15 bench (phone corpus, simulator Debug) those two string passes
/// were about nine tenths of the time spent attaching inline formulas.
///
/// Only for transforms whose output depends on nothing but the input bytes.
/// A hit is checked against the stored input byte for byte, so the result is
/// what the transform returns for this exact string; eviction only costs a
/// recomputation. Inputs longer than `maximumInputBytes` are not kept.
nonisolated final class AssistantMarkdownStringMemo: @unchecked Sendable {
    private final class Entry: NSObject, @unchecked Sendable {
        let input: String
        let output: String

        init(input: String, output: String) {
            self.input = input
            self.output = output
        }
    }

    private let cache = NSCache<NSString, Entry>()
    private let maximumInputBytes: Int

    init(countLimit: Int, maximumInputBytes: Int = 4_096) {
        cache.countLimit = countLimit
        cache.totalCostLimit = 4 * 1_048_576
        self.maximumInputBytes = maximumInputBytes
    }

    func value(
        for input: String,
        _ transform: (String) -> String
    ) -> String {
        let inputBytes = input.utf8.count
        guard inputBytes <= maximumInputBytes else { return transform(input) }
        let key = input as NSString
        if let entry = cache.object(forKey: key),
           AssistantMarkdownUTF8.isEqual(entry.input, input) {
            return entry.output
        }
        let output = transform(input)
        cache.setObject(
            Entry(input: input, output: output),
            forKey: key,
            cost: inputBytes + output.utf8.count
        )
        return output
    }
}
