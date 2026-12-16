import Foundation

/// Byte comparisons of whole answers, for the per-revision streaming path.
///
/// `String.hasPrefix`, `count` and `dropFirst(_:)` walk Characters, and
/// `utf8.starts(with:)` is a generic loop that a Debug build runs a byte at a
/// time; over a 16k-character answer, on every revision, they were a fifth of
/// what was left of a revision after the frozen blocks stopped being
/// re-segmented. These compare the UTF-8 bytes
/// in one `memcmp`, and fall back to the generic loop for a string without
/// contiguous UTF-8 (a bridged one).
nonisolated enum AssistantMarkdownUTF8 {
    /// Whether the UTF-8 of `string` starts with the UTF-8 of `prefix`.
    ///
    /// Stricter than `String.hasPrefix`: no canonical equivalence, and the
    /// prefix may end inside a grapheme cluster of `string`.
    static func hasPrefix(_ string: String, _ prefix: String) -> Bool {
        let bytes = string.utf8
        let prefixBytes = prefix.utf8
        guard prefixBytes.count <= bytes.count else { return false }
        let result = bytes.withContiguousStorageIfAvailable { buffer in
            prefixBytes.withContiguousStorageIfAvailable { prefixBuffer in
                prefixBuffer.isEmpty
                    || memcmp(
                        buffer.baseAddress!,
                        prefixBuffer.baseAddress!,
                        prefixBuffer.count
                    ) == 0
            }
        }
        return (result ?? nil) ?? bytes.starts(with: prefixBytes)
    }

    /// Whether the UTF-8 of `string` ends with the UTF-8 of `suffix`.
    static func hasSuffix(_ string: String, _ suffix: String) -> Bool {
        let bytes = string.utf8
        let suffixBytes = suffix.utf8
        guard suffixBytes.count <= bytes.count else { return false }
        let result = bytes.withContiguousStorageIfAvailable { buffer in
            suffixBytes.withContiguousStorageIfAvailable { suffixBuffer in
                suffixBuffer.isEmpty
                    || memcmp(
                        buffer.baseAddress! + (buffer.count - suffixBuffer.count),
                        suffixBuffer.baseAddress!,
                        suffixBuffer.count
                    ) == 0
            }
        }
        return (result ?? nil)
            ?? bytes.reversed().starts(with: suffixBytes.reversed())
    }

    /// Whether the UTF-8 of `string` contains `byte`.
    static func contains(_ string: String, byte: UInt8) -> Bool {
        let result = string.utf8.withContiguousStorageIfAvailable { buffer in
            buffer.isEmpty
                ? false
                : memchr(buffer.baseAddress!, Int32(byte), buffer.count) != nil
        }
        return result ?? string.utf8.contains(byte)
    }

    /// Whether the two strings have the same UTF-8.
    static func isEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.count == rhs.utf8.count && hasPrefix(lhs, rhs)
    }

    /// `string.hasPrefix(prefix)`. A byte-identical prefix that ends on a
    /// Character boundary answers without walking Characters (the
    /// Characters before that boundary are the prefix's own); anything else
    /// takes the Character path.
    static func hasCharacterPrefix(_ string: String, _ prefix: String) -> Bool {
        characterBoundary(of: string, afterBytePrefix: prefix) != nil
            || string.hasPrefix(prefix)
    }

    /// `String(string.dropFirst(prefix.count))` when
    /// `string.hasPrefix(prefix)`, nil when it does not; found the same way
    /// as `hasCharacterPrefix`.
    static func suffix(of string: String, after prefix: String) -> String? {
        if let cut = characterBoundary(of: string, afterBytePrefix: prefix) {
            return String(string[cut...])
        }
        guard string.hasPrefix(prefix) else { return nil }
        return String(string.dropFirst(prefix.count))
    }

    private static func characterBoundary(
        of string: String,
        afterBytePrefix prefix: String
    ) -> String.Index? {
        guard hasPrefix(string, prefix) else { return nil }
        let cut = string.utf8.index(
            string.utf8.startIndex,
            offsetBy: prefix.utf8.count
        )
        return String.Index(cut, within: string)
    }

    // MARK: - Finding ASCII characters

    /// `string.lastIndex(of: character)` for an ASCII `character`, found by
    /// its byte instead of walking every Character of the answer from the
    /// end, which the streaming committer did several times a revision.
    ///
    /// No scalar other than `<`, `&`, `\n`, `$`, `\` and `]` themselves
    /// forms a Character equal to one of them (checked over every scalar,
    /// 2026-10-15; `` ` `` and `;` do have canonical equivalents, U+1FEF and
    /// U+037E, so they are not passed here), and a Character equal to one is
    /// that one scalar. So the answer, if any, starts at the last such byte.
    /// When that byte is inside a larger Character (`\r\n`, a `<` carrying a
    /// combining mark) the Character walk answers instead.
    static func lastIndex(
        ofASCII character: Character,
        in string: Substring
    ) -> String.Index? {
        guard let byte = character.asciiValue else {
            return string.lastIndex(of: character)
        }
        let utf8 = string.utf8
        guard let found = utf8.withContiguousStorageIfAvailable({
            lastOffset(of: byte, in: $0)
        }) else {
            return string.lastIndex(of: character)
        }
        guard let offset = found else { return nil }
        let index = utf8.index(utf8.startIndex, offsetBy: offset)
        if let boundary = String.Index(index, within: string),
           string[boundary] == character {
            return boundary
        }
        return string.lastIndex(of: character)
    }

    /// The last line is usually short, so look back a little a byte at a
    /// time, then let `memchr` run forward through the rest.
    private static func lastOffset(
        of byte: UInt8,
        in buffer: UnsafeBufferPointer<UInt8>
    ) -> Int? {
        guard let base = buffer.baseAddress else { return nil }
        let nearEnd = max(0, buffer.count - 256)
        var position = buffer.count
        while position > nearEnd {
            position -= 1
            if base[position] == byte { return position }
        }
        var last: Int?
        var start = 0
        while start < nearEnd,
              let hit = memchr(base + start, Int32(byte), nearEnd - start) {
            let offset = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
            last = offset
            start = offset + 1
        }
        return last
    }

    /// Steps a Character walk over the Characters that cannot matter to it.
    ///
    /// A loop that reads every Character of an answer but acts on only a few
    /// of them (`$`, `\`, a newline) can ask for the next Character that may
    /// be one of those instead of stepping one at a time: the next Character
    /// that holds one of `bytes`. Each byte's next position is found with
    /// `memchr` and kept until the walk passes it.
    struct CharacterStops {
        private let content: String
        private let utf8: [UInt8]
        private let bytes: [UInt8]
        /// Per byte, the offset of its next occurrence at or after the last
        /// query, or `utf8.count` when there is none.
        private var next: [Int]
        private var lastQuery = 0

        /// - Parameter bytes: every byte a Character the walk acts on can
        ///   start with. Bytes that start other Characters too only cost a
        ///   stop.
        init(_ content: String, bytes: [UInt8]) {
            self.content = content
            self.utf8 = Array(content.utf8)
            self.bytes = bytes
            self.next = Array(repeating: -1, count: bytes.count)
        }

        /// The first Character boundary at or after `start` and before
        /// `limit` whose Character holds one of the bytes; `limit` rounded
        /// down to a Character boundary when there is none. Never before
        /// `start`, which must be a Character boundary. Calls must not go
        /// back: kept positions are dropped when one does.
        mutating func next(
            from start: String.Index,
            before limit: String.Index
        ) -> String.Index {
            guard start < limit else { return start }
            let view = content.utf8
            let from = view.distance(from: view.startIndex, to: start)
            let to = view.distance(from: view.startIndex, to: limit)
            if from < lastQuery {
                // Kept positions hold only for a walk that moves forward.
                next = Array(repeating: -1, count: bytes.count)
            }
            lastQuery = from
            var hit = to
            utf8.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for slot in bytes.indices {
                    if next[slot] < from {
                        next[slot] = memchr(
                            base + from,
                            Int32(bytes[slot]),
                            buffer.count - from
                        ).map {
                            UnsafeRawPointer(base).distance(to: UnsafeRawPointer($0))
                        } ?? buffer.count
                    }
                    hit = min(hit, next[slot])
                }
            }
            var target = view.index(view.startIndex, offsetBy: hit)
            while target > start, String.Index(target, within: content) == nil {
                target = content.unicodeScalars.index(before: target)
            }
            return max(target, start)
        }
    }
}
