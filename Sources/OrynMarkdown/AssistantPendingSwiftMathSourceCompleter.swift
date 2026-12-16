import Accelerate
import OrynSwiftMath
import SwiftUI
import UIKit

// Presentation-only closing of an unfinished formula so SwiftMath can draw
// what has arrived.

/// Produces presentation-only candidates from an unfinished TeX body.
///
/// The provider source is never edited. Missing group/environment/right
/// delimiters are appended only to the copy sent to SwiftMath, allowing an
/// already received numerator or matrix row to be typeset before the real
/// closer arrives. If SwiftMath rejects every candidate, the primary ledger
/// keeps its preceding accepted revision instead of falling back to raw text.
nonisolated enum AssistantPendingSwiftMathSourceCompleter {
    /// Returns one balanced candidate that the production formula renderer has
    /// actually accepted. This is synchronous by design: the primary Markdown
    /// projection must never wait for a second view/task before it can advance.
    static func renderableCandidate(
        for source: String,
        kind: AssistantPendingMathPresentation.Kind
    ) -> String? {
        for candidate in candidates(for: source) {
            let canRender: Bool
            switch kind {
            case .inline:
                canRender = AssistantSwiftMathInlineAttachmentRenderer
                    .canRender(
                        latex: candidate,
                        baseFont: AssistantMarkdownStyle.bodyUIFont,
                        color: .label
                    )
            case .display:
                canRender = AssistantSwiftMathDisplayValidator.canRender(
                    candidate,
                    pointSize: AssistantMarkdownAttributedTextRenderer
                        .displayMathBasePointSize
                )
            }
            if canRender { return candidate }
        }
        return nil
    }

    static func candidates(for source: String) -> [String] {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // A provider revision may stop after either slash of a matrix row
        // separator or halfway through a control word such as `\mathbf`.
        // SwiftMath accepts several of those fragments without returning an
        // error, but paints the slash/control text as glyphs. Therefore its
        // successful rasterization is not sufficient evidence that the
        // revision is presentation-safe.
        //
        // Peel every still-ambiguous terminal control sequence before adding
        // synthetic group/environment closers. This makes `...x_1\\`,
        // `...x_1\\ \m`, and `...x_1\\ \mathbf` all reuse the exact last
        // complete row. As soon as the next row contains a real atom, the
        // candidate advances normally. Only this presentation copy is
        // shortened; provider source and transport cursors stay exact.
        var stableBase = trimmed
        while true {
            let preceding = removingIncompleteTerminalEnvironmentName(
                from: stableBase
            ) ?? removingUnclosedRadicalDegree(from: stableBase)
                ?? removingUnclosedRowSpacing(from: stableBase)
                ?? removingEmptyTerminalCommandGroup(from: stableBase)
                ?? removingIncompleteTerminalCommand(from: stableBase)
            guard let preceding, preceding != stableBase else { break }
            stableBase = preceding
        }
        guard !stableBase.isEmpty else { return [] }

        var result: [String] = []
        var seen = Set<String>()
        for closesEnvironmentFirst in [false, true] {
            let candidate = completedCandidate(
                stableBase,
                closesEnvironmentFirst: closesEnvironmentFirst
            )
            if !candidate.isEmpty, seen.insert(candidate).inserted {
                result.append(candidate)
            }
        }
        return result
    }

    private static func removingIncompleteTerminalEnvironmentName(
        from source: String
    ) -> String? {
        var latestOpening: Range<String.Index>?
        for marker in [#"\begin{"#, #"\end{"#] {
            guard let opening = source.range(
                of: marker,
                options: .backwards
            ), source[opening.upperBound...].firstIndex(of: "}") == nil else {
                continue
            }
            if latestOpening == nil
                || opening.lowerBound > latestOpening!.lowerBound {
                latestOpening = opening
            }
        }
        guard let latestOpening else { return nil }
        return String(source[..<latestOpening.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `\sqrt[n` whose degree has not reached its `]`. SwiftMath reads the
    /// degree up to a `]` and asserts when a `}` comes first, which is what
    /// the closers appended below supply: `\frac{1}{\sqrt[` became
    /// `\frac{1}{\sqrt[}` and the debug build crashed mid-answer (2026-10-01,
    /// DeepSeek writing the root test). Keep the frame before the radical
    /// until the degree is closed.
    private static func removingUnclosedRadicalDegree(
        from source: String
    ) -> String? {
        guard let opening = source.range(of: #"\sqrt["#, options: .backwards),
              source[opening.upperBound...].firstIndex(of: "]") == nil else {
            return nil
        }
        return String(source[..<opening.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A row break whose extra space, `\\[4pt]`, has not reached its `]`.
    /// The unfinished `[4p` was drawn as glyphs or as a taller gap, then
    /// dropped once the `]` arrived, so the rows above stepped down and back
    /// up (2026-10-08 phone corpus, `cases` with `\\[5pt]`). Keep the rows
    /// before the break until the spacing is complete.
    private static func removingUnclosedRowSpacing(
        from source: String
    ) -> String? {
        guard let opening = source.range(of: #"\\["#, options: .backwards),
              source[opening.upperBound...].firstIndex(of: "]") == nil else {
            return nil
        }
        return String(source[..<opening.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `\mathbf{`, `\frac{`, and similar command-plus-empty-group suffixes
    /// have not received a single body atom yet. Closing the brace
    /// synthetically would replace a previously valid formula with an empty or
    /// rejected construct, so keep the preceding frame until the first atom
    /// arrives.
    private static func removingEmptyTerminalCommandGroup(
        from source: String
    ) -> String? {
        guard source.last == "{" else { return nil }
        let brace = source.index(before: source.endIndex)
        guard let slash = source[..<brace].lastIndex(of: "\\") else {
            return nil
        }
        let commandStart = source.index(after: slash)
        let command = source[commandStart..<brace]
        guard !command.isEmpty, command.allSatisfy(\.isLetter) else {
            return nil
        }
        return String(source[..<slash])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func completedCandidate(
        _ source: String,
        closesEnvironmentFirst: Bool
    ) -> String {
        var candidate = source
        if candidate.last == "_" || candidate.last == "^" {
            candidate += "{}"
        }

        // Inner command/group scopes must close before their surrounding math
        // environment. Appending these after `\end{bmatrix}` produced invalid
        // candidates such as `\mathbf{x\end{bmatrix}}`, which made an already
        // formatted matrix disappear until the real brace arrived.
        candidate += String(
            repeating: "}",
            count: unmatchedBraceCount(in: candidate)
        )

        let environmentClosers = unclosedEnvironments(in: candidate)
            .reversed()
            .map { "\\end{\($0)}" }
            .joined()
        let rightClosers = String(
            repeating: #"\right."#,
            count: unmatchedLeftCommandCount(in: candidate)
        )
        if closesEnvironmentFirst {
            candidate += environmentClosers + rightClosers
        } else {
            candidate += rightClosers + environmentClosers
        }
        return candidate
    }

    private static func removingIncompleteTerminalCommand(
        from source: String
    ) -> String? {
        guard let slash = source.lastIndex(of: "\\") else { return nil }
        let command = source[source.index(after: slash)...]
        guard command.allSatisfy(\.isLetter) else { return nil }
        return String(source[..<slash])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unmatchedBraceCount(in source: String) -> Int {
        var balance = 0
        var consecutiveSlashes = 0
        for character in source {
            if character == "\\" {
                consecutiveSlashes += 1
                continue
            }
            let isEscaped = consecutiveSlashes % 2 == 1
            if !isEscaped {
                if character == "{" {
                    balance += 1
                } else if character == "}" {
                    balance = max(0, balance - 1)
                }
            }
            consecutiveSlashes = 0
        }
        return balance
    }

    private static func unmatchedLeftCommandCount(in source: String) -> Int {
        var count = 0
        var index = source.startIndex
        while index < source.endIndex {
            guard source[index] == "\\" else {
                index = source.index(after: index)
                continue
            }
            let commandStart = source.index(after: index)
            var commandEnd = commandStart
            while commandEnd < source.endIndex,
                  source[commandEnd].isLetter {
                commandEnd = source.index(after: commandEnd)
            }
            let command = source[commandStart..<commandEnd]
            if command == "left" {
                count += 1
            } else if command == "right" {
                count = max(0, count - 1)
            }
            index = commandEnd > index
                ? commandEnd
                : source.index(after: index)
        }
        return count
    }

    private static func unclosedEnvironments(in source: String) -> [String] {
        var stack: [String] = []
        var searchStart = source.startIndex
        while searchStart < source.endIndex,
              let slash = source[searchStart...].firstIndex(of: "\\") {
            let commandStart = source.index(after: slash)
            let command: String
            if source[commandStart...].hasPrefix("begin{") {
                command = "begin"
            } else if source[commandStart...].hasPrefix("end{") {
                command = "end"
            } else {
                searchStart = commandStart
                continue
            }

            let nameStart = source.index(
                commandStart,
                offsetBy: command.count + 1
            )
            guard let nameEnd = source[nameStart...].firstIndex(of: "}") else {
                break
            }
            let name = String(source[nameStart..<nameEnd])
            if command == "begin" {
                stack.append(name)
            } else if let matching = stack.lastIndex(of: name) {
                stack.removeSubrange(matching...)
            }
            searchStart = source.index(after: nameEnd)
        }
        return stack
    }
}
