import Foundation

/// Keeps cmark-gfm from reading a web address as prose.
///
/// swift-markdown has no autolink extension, so `https://a.com/v1...v2` is
/// ordinary text to cmark: `...` becomes an ellipsis and `--` a dash, `'`
/// becomes a curly quote, `__init__` in `#object.__init__` turns bold and two
/// `~` strike out what is between them. The address on screen, in a copy and
/// behind the link was then another one.
///
/// Before cmark sees the source, those characters are replaced in every
/// address by private stand-ins that mean nothing to it, and the adapter puts
/// them back in whatever it reads from that parse -- text, code, link
/// destinations -- so this needs no knowledge of where code or links are.
/// Chinese text that runs on after an address without a space is prose
/// again.
///
/// Whether a run of them is replaced depends on what comes before it, as an
/// answer is read again with each piece that arrives: `v1...` must not be
/// drawn as `v1…` until `v2` follows. The exception is a `_` at the end,
/// which may close emphasis around the address.
///
/// An address starts with a scheme and `://`, with `www.`, or with a domain
/// name and a `/`. A source that already holds a stand-in is left alone.
enum AssistantMarkdownAddressShield {
    /// Set by the adapter for the duration of a parse whose source this
    /// shield changed.
    @TaskLocal nonisolated static var isInUse = false

    /// Plane 15 is for private use; the stand-in of an ASCII character is
    /// that character's code there.
    nonisolated private static let standInPlane: UInt32 = 0xF_0000
    nonisolated private static let standIns: ClosedRange<UInt32> = 0xF_0020...0xF_007E

    nonisolated static func apply(_ source: String) -> String {
        guard mayNeedShield(source) else { return source }
        var scalars = Array(source.unicodeScalars)
        guard !scalars.contains(where: { standIns.contains($0.value) }) else { return source }

        var changed = false
        for address in addresses(in: scalars) where shield(&scalars, in: address) {
            changed = true
        }
        guard changed else { return source }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: scalars)
        return String(result)
    }

    /// The addresses in a text, for the passes that look for formulas:
    /// `v=dQw4_w9` in a video's address is none. A name without a scheme may
    /// be part of a formula itself, as in `$P.out/P.in$`.
    nonisolated static func ranges(
        in text: String,
        withSchemeOnly: Bool = false
    ) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        for line in linesThatMayHoldAddress(text, withSchemeOnly: withSchemeOnly) {
            let start = text.utf8.index(text.startIndex, offsetBy: line.lowerBound)
            let scalars = text.unicodeScalars[start..<text.utf8.index(start, offsetBy: line.count)]
            var position = 0
            var cursor = scalars.startIndex
            func index(at offset: Int) -> String.Index {
                cursor = scalars.index(cursor, offsetBy: offset - position)
                position = offset
                return cursor
            }
            for address in addresses(in: Array(scalars)) where address.hasScheme || !withSchemeOnly {
                let start = index(at: address.start)
                result.append(start..<index(at: address.end))
            }
        }
        return result
    }

    /// The addresses with a scheme in a text, for a pass that walks it once
    /// from start to end: a `$` in `?$top=5` opens no formula. The text is
    /// only searched when the pass first asks.
    nonisolated struct Walk {
        private let text: String
        private var remaining: ArraySlice<Range<String.Index>>?

        init(_ text: String) {
            self.text = text
        }

        /// Where the address that holds this character ends, or nil when the
        /// character is in none.
        mutating func endOfAddress(around index: String.Index) -> String.Index? {
            var addresses = remaining ?? ranges(in: text, withSchemeOnly: true)[...]
            while let address = addresses.first, address.upperBound <= index {
                addresses.removeFirst()
            }
            remaining = addresses
            guard let address = addresses.first, address.lowerBound <= index else { return nil }
            return address.upperBound
        }
    }

    private struct Address {
        let start: Int
        /// Past the scheme, or past a name that is the host itself.
        let nameEnd: Int
        let hostEnd: Int
        let end: Int
        /// `https://`, any other `name://`, or `www.`: nothing but an address.
        let hasScheme: Bool
    }

    nonisolated private static func addresses(in scalars: [Unicode.Scalar]) -> [Address] {
        var result: [Address] = []
        var isInsideQuotes = false
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            let previous = index > 0 ? scalars[index - 1] : nil
            if scalar == "\n" {
                isInsideQuotes = false
            } else if scalar == "'" {
                let followsWord = previous.map(isASCIIAlphanumeric) == true
                let isApostrophe = followsWord
                    && index + 1 < scalars.count && isASCIIAlphanumeric(scalars[index + 1])
                if !isApostrophe { isInsideQuotes = !isInsideQuotes && !followsWord }
            }
            guard isASCIIAlphanumeric(scalar), previous.map(isASCIIAlphanumeric) != true else {
                index += 1
                continue
            }
            var nameEnd = index + 1
            while nameEnd < scalars.count, isNameCharacter(scalars[nameEnd]) { nameEnd += 1 }
            guard let hostEnd = hostEnd(in: scalars, nameStart: index, nameEnd: nameEnd) else {
                index = nameEnd
                continue
            }
            let hasScheme = scalars[nameEnd...].starts(with: "://".unicodeScalars)
                || scalars[index...].starts(with: "www.".unicodeScalars)
            let end = addressEnd(
                in: scalars,
                hostEnd: hostEnd,
                hasScheme: hasScheme,
                isInsideQuotes: isInsideQuotes
            )
            result.append(Address(
                start: index, nameEnd: nameEnd, hostEnd: hostEnd, end: end, hasScheme: hasScheme
            ))
            index = end
        }
        return result
    }

    nonisolated static func restore(_ text: String) -> String {
        guard isInUse, text.unicodeScalars.contains(where: { standIns.contains($0.value) }) else {
            return text
        }
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            result.append(
                standIns.contains(scalar.value)
                    ? Unicode.Scalar(UInt8(scalar.value - standInPlane)) : scalar
            )
        }
        return String(result)
    }

    /// Most blocks hold no address, or none with anything to protect.
    nonisolated private static func mayNeedShield(_ source: String) -> Bool {
        mayHoldAddress(source) && (
            AssistantMarkdownUTF8.contains(source, byte: UInt8(ascii: "_"))
                || AssistantMarkdownUTF8.contains(source, byte: UInt8(ascii: "'"))
                || AssistantMarkdownUTF8.contains(source, byte: UInt8(ascii: "~"))
                || source.contains("--")
                || source.contains("...")
        )
    }

    /// The lines worth reading, as UTF-8 offsets. No address goes past the
    /// end of its line. The passes above ask on every revision of an answer,
    /// and most lines hold none, so this looks at bytes only.
    nonisolated private static func linesThatMayHoldAddress(
        _ text: String,
        withSchemeOnly: Bool
    ) -> [Range<Int>] {
        text.utf8.withContiguousStorageIfAvailable { bytes in
            var lines: [Range<Int>] = []
            var start = 0
            while start < bytes.count {
                let end = position(of: "\n", in: bytes, from: start) ?? bytes.count
                if mayHoldAddress(UnsafeBufferPointer(rebasing: bytes[start..<end]), withSchemeOnly: withSchemeOnly) {
                    lines.append(start..<end)
                }
                start = end + 1
            }
            return lines
        } ?? [0..<text.utf8.count]
    }

    nonisolated private static func mayHoldAddress(_ source: String) -> Bool {
        source.utf8.withContiguousStorageIfAvailable { mayHoldAddress($0, withSchemeOnly: false) } ?? true
    }

    /// `://`, a `/` right after a name with a dot in it, or `www.`.
    nonisolated private static func mayHoldAddress(
        _ bytes: UnsafeBufferPointer<UInt8>,
        withSchemeOnly: Bool
    ) -> Bool {
        var next = position(of: "/", in: bytes, from: 0)
        while let slash = next {
            if slash > 0, bytes[slash - 1] == UInt8(ascii: ":"),
               slash + 1 < bytes.count, bytes[slash + 1] == UInt8(ascii: "/") {
                return true
            }
            if !withSchemeOnly {
                var index = slash - 1
                while index >= 0, isNameByte(bytes[index]) {
                    if bytes[index] == UInt8(ascii: ".") { return true }
                    index -= 1
                }
            }
            next = position(of: "/", in: bytes, from: slash + 1)
        }
        var dot = position(of: ".", in: bytes, from: 3)
        while let index = dot {
            if bytes[index - 1] == UInt8(ascii: "w"), bytes[index - 2] == UInt8(ascii: "w"),
               bytes[index - 3] == UInt8(ascii: "w") {
                return true
            }
            dot = position(of: ".", in: bytes, from: index + 1)
        }
        return false
    }

    nonisolated private static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: ":"):
            true
        default: false
        }
    }

    nonisolated private static func position(
        of character: Unicode.Scalar,
        in bytes: UnsafeBufferPointer<UInt8>,
        from start: Int
    ) -> Int? {
        guard start < bytes.count, let base = bytes.baseAddress,
              let found = memchr(base + start, Int32(character.value), bytes.count - start) else {
            return nil
        }
        return UnsafeRawPointer(found) - UnsafeRawPointer(base)
    }

    // MARK: - Where an address is

    /// Where the host of the address that starts with this name ends, or nil
    /// when the name starts no address.
    nonisolated private static func hostEnd(
        in scalars: [Unicode.Scalar],
        nameStart: Int,
        nameEnd: Int
    ) -> Int? {
        let name = scalars[nameStart..<nameEnd]
        if nameEnd + 2 < scalars.count,
           scalars[nameEnd] == ":", scalars[nameEnd + 1] == "/", scalars[nameEnd + 2] == "/",
           name.count >= 2 {
            var end = nameEnd + 3
            while end < scalars.count, isHostCharacter(scalars[end], at: end, in: scalars) { end += 1 }
            return end
        }
        // `see--github.com` and `...github.com` are prose up to the name.
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2,
              labels.allSatisfy({ !$0.isEmpty && $0.first != "-" && $0.last != "-" }),
              !zip(name, name.dropFirst()).contains(where: { $0 == "-" && $1 == "-" }) else {
            return nil
        }
        if labels[0].elementsEqual("www".unicodeScalars) { return nameEnd }
        guard let topLevel = labels.last, topLevel.count >= 2,
              topLevel.allSatisfy({ $0.properties.isAlphabetic }) else { return nil }
        var end = nameEnd
        if end < scalars.count, scalars[end] == ":" {
            end += 1
            while end < scalars.count, ("0"..."9").contains(scalars[end]) { end += 1 }
        }
        return end < scalars.count && scalars[end] == "/" ? end : nil
    }

    /// A host holds single dots and any hyphens (`xn--fiqs8s`); a `...` after
    /// it is prose. User names and ports are part of it here.
    nonisolated private static func isHostCharacter(
        _ scalar: Unicode.Scalar,
        at index: Int,
        in scalars: [Unicode.Scalar]
    ) -> Bool {
        isASCIIAlphanumeric(scalar) || scalar == "-" || scalar == ":" || scalar == "@"
            || (scalar == "." && scalars[index - 1] != ".")
    }

    /// Without a path the address is its host: in `https://a.com's page` and
    /// `https://a.com...` the rest is prose.
    ///
    /// A path ends at a space, a quote, a bracket it did not open, the
    /// `**` or `~~` that closes a span around it, a table's `|`, and at any
    /// non-ASCII character that is not a letter or a digit. `$` and `\(` are
    /// formula delimiters in Chinese text that runs on after an address, and
    /// after a name without a scheme.
    nonisolated private static func addressEnd(
        in scalars: [Unicode.Scalar],
        hostEnd: Int,
        hasScheme: Bool,
        isInsideQuotes: Bool
    ) -> Int {
        guard hostEnd < scalars.count, "/?#".unicodeScalars.contains(scalars[hostEnd]) else {
            return hostEnd
        }
        var index = hostEnd
        var openBrackets: [Unicode.Scalar] = []
        var endsAtFormula = !hasScheme
        while index < scalars.count {
            let scalar = scalars[index]
            switch scalar {
            case "<", ">", "\"", "`", "|":
                return index
            case "'" where isInsideQuotes:
                return index
            case "\\":
                guard index + 1 < scalars.count, isEscapable(scalars[index + 1]) else { return index }
                let escaped = scalars[index + 1]
                if endsAtFormula, "()[]".unicodeScalars.contains(escaped) { return index }
                guard follows(escaped, openBrackets: &openBrackets) else { return index }
                index += 1
            case "$" where endsAtFormula:
                return index
            case "(", ")", "[", "]", "{", "}":
                guard follows(scalar, openBrackets: &openBrackets) else { return index }
            case "*", "~":
                if index + 1 < scalars.count, scalars[index + 1] == scalar { return index }
            default:
                guard scalar.isASCII
                    ? scalar.value > 0x20 && scalar.value != 0x7F
                    : scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                        || scalar.properties.generalCategory == .nonspacingMark else {
                    return index
                }
                if !scalar.isASCII { endsAtFormula = true }
            }
            index += 1
        }
        return scalars.count
    }

    /// Whether a bracket belongs to the address: one that closes must have
    /// been opened in it. Anything that is no bracket does.
    nonisolated private static func follows(
        _ scalar: Unicode.Scalar,
        openBrackets: inout [Unicode.Scalar]
    ) -> Bool {
        let opening: Unicode.Scalar
        switch scalar {
        case "(", "[", "{":
            openBrackets.append(scalar)
            return true
        case ")": opening = "("
        case "]": opening = "["
        case "}": opening = "{"
        default: return true
        }
        guard let match = openBrackets.lastIndex(of: opening) else { return false }
        openBrackets.remove(at: match)
        return true
    }

    // MARK: - What is protected in it

    nonisolated private static func shield(
        _ scalars: inout [Unicode.Scalar],
        in address: Address
    ) -> Bool {
        let path = address.hostEnd..<address.end
        var changed = false
        var index = address.nameEnd
        while index < path.upperBound {
            let scalar = scalars[index]
            if scalar == "\\" {
                index += 2
                continue
            }
            var runEnd = index + 1
            while runEnd < path.upperBound, scalars[runEnd] == scalar { runEnd += 1 }
            let isProtected = switch scalar {
            case ".": runEnd - index >= 3
            case "-": runEnd - index >= 2
            case "~", "'": true
            case "_": !closesEmphasis(scalars, run: index..<runEnd, in: path)
            default: false
            }
            // Not after Chinese text, which is prose again. A lone `~` is
            // literal in prose too, and `escapingLoneTildes` leaves the ones
            // in an address with a scheme to this.
            let previous = scalars[index - 1]
            if isProtected, scalar == "~" || previous.isASCII || standIns.contains(previous.value) {
                for position in index..<runEnd { scalars[position] = standIn(for: scalar) }
                changed = true
            }
            index = runEnd
        }
        return changed
    }

    /// The last `_` of an address may close emphasis around it, unless the
    /// address opened it: `__init__` in `#object.__init__`.
    nonisolated private static func closesEmphasis(
        _ scalars: [Unicode.Scalar],
        run: Range<Int>,
        in path: Range<Int>
    ) -> Bool {
        let isLast = scalars[run.upperBound..<path.upperBound].allSatisfy {
            ".,;:!?'*".unicodeScalars.contains($0)
        }
        guard isLast else { return false }
        let mark = standIn(for: "_")
        var index = path.lowerBound
        while index < run.lowerBound {
            guard scalars[index] == mark else {
                index += 1
                continue
            }
            var end = index
            while end < run.lowerBound, scalars[end] == mark { end += 1 }
            if end - index == run.count, !isASCIIAlphanumeric(scalars[index - 1]) { return false }
            index = end
        }
        return true
    }

    nonisolated private static func standIn(for scalar: Unicode.Scalar) -> Unicode.Scalar {
        Unicode.Scalar(standInPlane + scalar.value) ?? scalar
    }

    nonisolated private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
    }

    /// ASCII punctuation, which a backslash makes literal in Markdown.
    nonisolated private static func isEscapable(_ scalar: Unicode.Scalar) -> Bool {
        (0x21...0x7E).contains(scalar.value) && !isASCIIAlphanumeric(scalar)
    }

    nonisolated private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
        isASCIIAlphanumeric(scalar) || scalar == "-" || scalar == "."
    }
}
