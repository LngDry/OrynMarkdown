import Foundation

/// Recovers Markdown block boundaries from compact provider output before lexing.
/// This is intentionally the sole home for non-standard, provider-facing recovery.
enum AssistantMarkdownBlockBoundaryRecoverer {
    nonisolated static func recover(in line: String) -> String {
        rules.reduce(line) { partialResult, rule in
            partialResult.replacingOccurrences(
                of: rule.pattern,
                with: rule.replacement,
                options: .regularExpression
            )
        }
    }

    nonisolated private static let rules: [Rule] = [
        // Split a divider that is joined directly to an ATX heading.
        Rule(
            pattern: #"(?m)^((?:-{3,}|\*{3,}|_{3,}))(?=#{1,6}(?:\s|[\u4E00-\u9FFF\u3400-\u4DBF]))"#,
            replacement: "$1\n"
        ),
        // Split a compact CJK ATX title followed by an ordered-list marker.
        Rule(
            pattern: #"(?m)^(#{1,6}\s*[\u4E00-\u9FFF\u3400-\u4DBF]{2,20})(?=\d{1,2}\.)"#,
            replacement: "$1\n"
        ),
        // `主要特性####1. 标题` → `主要特性\n####1. 标题`
        Rule(
            pattern: #"(?<=[^\s#])(?=#{2,6}\s*(?:\d|[\u4E00-\u9FFF\u3400-\u4DBF]))"#,
            replacement: "\n"
        ),
        // `优缺点**优点：**` → `优缺点\n**优点：**`
        // Only a colon-ended label that closes the line. The unrestricted
        // form matched every `汉字**` -- ordinary mid-sentence emphasis and
        // even closing delimiters (`关系**为`) -- and since this list also
        // decides `needsLegacyBoundaryRecovery`, it both routed those blocks
        // to legacy and then broke them there: a spurious space before the
        // bold phrase and nested math markers. 79 corpus matches, none of
        // them this shape.
        Rule(
            pattern: #"(?m)(?<=[\u4E00-\u9FFF\u3400-\u4DBF])(?=\*\*[\u4E00-\u9FFF\u3400-\u4DBFA-Za-z0-9][^*\n]{0,40}[：:]\*\*[ \t]*$)"#,
            replacement: "\n"
        ),
        // `标题 - **项目**` → `标题\n- **项目**`
        Rule(
            pattern: #"(?<=\S)[ \t]*-[ \t]+(?=\*\*\S)"#,
            replacement: "\n- "
        ),
        // `主要特点- **项目**` → `主要特点\n- **项目**`
        Rule(
            pattern: #"(?<=[\u4E00-\u9FFF\u3400-\u4DBF])-(?=[ \t]*\*\*\S)"#,
            replacement: "\n- "
        ),
        // Sentence-delimited compact lists.
        Rule(
            pattern: #"(?<=[。.!?])\s+-\s+"#,
            replacement: "\n- "
        ),
        // Sentence-delimited compact headings, including headings without a space.
        Rule(
            pattern: #"(?<=[。.!?])\s*(#{2,6}\s*|\\?#\s+|#(?=[\u4E00-\u9FFF\u3400-\u4DBF]))"#,
            replacement: "\n$1"
        )
    ]

    private struct Rule: Sendable {
        let pattern: String
        let replacement: String
    }
}
