import Foundation

/// Delimiter-free formula inference: high-confidence inline math a provider
/// wrote without delimiters, wrapped outside code and existing formulas.
extension AssistantMarkdownTransportNormalizer {
    /// Compatible providers occasionally omit delimiters around a formula
    /// embedded in an otherwise ordinary sentence, for example:
    ///
    ///     投影结果：Z = X\,U_k \in \mathbb R^{n\times k}，其中 Z ...
    ///
    /// SwiftMath can typeset LaTeX, but it cannot decide which bytes in a prose
    /// paragraph were intended to be LaTeX.  Classify only relation-centred
    /// spans with a deliberately narrow mathematical left-hand side and an
    /// independent structural math signal.  Everything outside the matched
    /// span is copied byte-for-byte, so ordinary paragraph metrics and wrapping
    /// stay on the existing TextKit path.
    nonisolated static func repairHighConfidenceUndelimitedInlineMath(
        _ content: String
    ) -> String {
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var isInsideDelimitedDisplayMath = false
        return content
            .components(separatedBy: "\n")
            .map { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if fence.isFence(trimmed) {
                    return line
                }
                guard !fence.isInsideCodeFence,
                      !trimmed.hasPrefix("|") else {
                    return line
                }

                let beganInsideDelimitedDisplayMath = isInsideDelimitedDisplayMath
                let scan = displayMathDelimiterScan(
                    in: line,
                    initiallyInside: isInsideDelimitedDisplayMath
                )
                isInsideDelimitedDisplayMath = scan.isInsideAfterLine
                guard !beganInsideDelimitedDisplayMath,
                      !scan.containsDelimiter else {
                    // Existing display math already has an explicit owner.
                    // Inline recovery inside it would create nested markers
                    // and split one formula into unrelated visual blocks.
                    return line
                }
                return wrappingHighConfidenceInlineMathOutsideProtectedRanges(
                    in: line
                )
            }
            .joined(separator: "\n")
    }

    private struct InlineMathCandidate {
        let range: Range<String.Index>
        let source: String
        let isHighConfidence: Bool
        let endsAtPhysicalTail: Bool
    }

    /// Existing Markdown code, addresses and complete math spans already have
    /// an owner.
    /// Protect those exact ranges and classify only the bytes between them.
    /// This is intentionally range based instead of skipping an entire line:
    /// providers frequently emit one valid inline formula followed by another
    /// delimiter-free formula in the same Chinese sentence.
    nonisolated private static func wrappingHighConfidenceInlineMathOutsideProtectedRanges(
        in line: String
    ) -> String {
        let ranges = unprotectedInlineRanges(in: line)
        guard !ranges.isEmpty else { return line }

        var result = ""
        result.reserveCapacity(line.count + 8)
        var cursor = line.startIndex

        for range in ranges {
            if cursor < range.lowerBound {
                result.append(contentsOf: line[cursor..<range.lowerBound])
            }
            result.append(
                wrappingHighConfidenceInlineMathCandidates(
                    in: String(line[range])
                )
            )
            cursor = range.upperBound
        }
        if cursor < line.endIndex {
            result.append(contentsOf: line[cursor...])
        }
        return result
    }

    /// Returns only ranges that are not owned by inline code, a web address or
    /// an existing math delimiter. The ranges refer to `line` and retain every ordinary
    /// prose byte exactly as received.
    nonisolated private static func unprotectedInlineRanges(
        in line: String
    ) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var unprotectedStart = line.startIndex
        var index = line.startIndex
        var addresses = AssistantMarkdownAddressShield.ranges(in: line)[...]

        while index < line.endIndex {
            while let address = addresses.first, address.lowerBound < index {
                addresses.removeFirst()
            }
            guard let protected = addresses.first?.lowerBound == index
                ? addresses.first
                : protectedInlineRange(in: line, startingAt: index)
            else {
                index = line.index(after: index)
                continue
            }

            if unprotectedStart < protected.lowerBound {
                result.append(unprotectedStart..<protected.lowerBound)
            }
            index = protected.upperBound
            unprotectedStart = index
        }

        if unprotectedStart < line.endIndex {
            result.append(unprotectedStart..<line.endIndex)
        }
        return result
    }

    nonisolated private static func protectedInlineRange(
        in line: String,
        startingAt index: String.Index
    ) -> Range<String.Index>? {
        let character = line[index]

        if character == "`" {
            var runEnd = line.index(after: index)
            while runEnd < line.endIndex, line[runEnd] == "`" {
                runEnd = line.index(after: runEnd)
            }
            let delimiter = String(line[index..<runEnd])
            if let close = line.range(
                of: delimiter,
                range: runEnd..<line.endIndex
            ) {
                return index..<close.upperBound
            }
            return index..<line.endIndex
        }

        if character == "\\" {
            let delimiterEnd = line.index(after: index)
            guard delimiterEnd < line.endIndex else { return nil }
            let opener = line[delimiterEnd]
            guard opener == "(" || opener == "[" else { return nil }
            let bodyStart = line.index(after: delimiterEnd)
            let closer = opener == "(" ? #"\)"# : #"\]"#
            if let close = line.range(
                of: closer,
                range: bodyStart..<line.endIndex
            ) {
                return index..<close.upperBound
            }
            return index..<line.endIndex
        }

        if character == "$" {
            let next = line.index(after: index)
            let isDisplay = next < line.endIndex && line[next] == "$"
            let bodyStart = isDisplay ? line.index(after: next) : next
            let delimiter = isDisplay ? "$$" : "$"
            if let close = line.range(
                of: delimiter,
                range: bodyStart..<line.endIndex
            ) {
                return index..<close.upperBound
            }
        }

        return nil
    }

    nonisolated private static func wrappingHighConfidenceInlineMathCandidates(
        in line: String
    ) -> String {
        var result = line
        var candidates: [(lower: Int, upper: Int, source: String)] = []
        var searchEnd = line.endIndex

        while searchEnd > line.startIndex {
            let prefix = String(line[..<searchEnd])
            guard let candidate = lastInlineMathCandidate(in: prefix) else {
                break
            }
            guard candidate.isHighConfidence else {
                // A strict LHS followed by an ordinary assignment is not math.
                // Continue before that relation so an earlier real formula on
                // the same physical line can still be recovered.
                let offset = prefix.distance(
                    from: prefix.startIndex,
                    to: candidate.range.lowerBound
                )
                searchEnd = line.index(line.startIndex, offsetBy: offset)
                continue
            }

            let lowerOffset = prefix.distance(
                from: prefix.startIndex,
                to: candidate.range.lowerBound
            )
            let upperOffset = prefix.distance(
                from: prefix.startIndex,
                to: candidate.range.upperBound
            )
            candidates.append((lowerOffset, upperOffset, candidate.source))
            searchEnd = line.index(line.startIndex, offsetBy: lowerOffset)
        }

        // A provider can omit delimiters around a complete ratio without an
        // equals sign, for example `\sum.../(\sum...)`.  The relation-centred
        // classifier above intentionally cannot discover that shape.  Match
        // only this closed, structural TeX form; a prose word, path, division
        // sign, or incomplete streaming suffix can never enter this branch.
        for range in standaloneSummationRatioRanges(in: line) {
            let lower = line.distance(from: line.startIndex, to: range.lowerBound)
            let upper = line.distance(from: line.startIndex, to: range.upperBound)
            guard !candidates.contains(where: {
                max($0.lower, lower) < min($0.upper, upper)
            }) else {
                continue
            }
            candidates.append((lower, upper, String(line[range])))
        }

        // Recover common mathematical symbols that do not need a TeX command
        // to be unambiguous. These classifiers are deliberately structural:
        // homogeneous indexed sequences (`w_1,w_2,...,w_k`) and a single
        // symbol attached to an explicit mathematical role (`矩阵 U`, `d 个奇异值`).
        // Arbitrary English identifiers and ordinary comma-separated words do
        // not satisfy either grammar.
        for range in indexedSymbolSequenceRanges(in: line) {
            let lower = line.distance(from: line.startIndex, to: range.lowerBound)
            let upper = line.distance(from: line.startIndex, to: range.upperBound)
            let overlapping = candidates.indices.filter {
                max(candidates[$0].lower, lower) < min(candidates[$0].upper, upper)
            }
            if overlapping.isEmpty {
                candidates.append((lower, upper, String(line[range])))
                continue
            }

            // The indexed-family classifier owns the complete left side while
            // the relation-centred classifier often owns only its final term
            // (`w_k \in ...`). Merge them into one formula instead of keeping
            // several adjacent attachments with inconsistent emphasis.
            let mergedLower = overlapping.reduce(lower) {
                min($0, candidates[$1].lower)
            }
            let mergedUpper = overlapping.reduce(upper) {
                max($0, candidates[$1].upper)
            }
            for index in overlapping.reversed() {
                candidates.remove(at: index)
            }
            let mergedStart = line.index(line.startIndex, offsetBy: mergedLower)
            let mergedEnd = line.index(line.startIndex, offsetBy: mergedUpper)
            candidates.append((
                mergedLower,
                mergedUpper,
                String(line[mergedStart..<mergedEnd])
            ))
        }

        for range in semanticMathSymbolRanges(in: line) {
            let lower = line.distance(from: line.startIndex, to: range.lowerBound)
            let upper = line.distance(from: line.startIndex, to: range.upperBound)
            guard !candidates.contains(where: {
                max($0.lower, lower) < min($0.upper, upper)
            }) else {
                continue
            }
            candidates.append((lower, upper, String(line[range])))
        }

        // Better nothing than half a formula. Only the
        // candidate and the text before it decide, so a later token cannot
        // undo what an earlier revision already typeset.
        let found = candidates
        candidates.removeAll { candidate in
            guessedFormulaBoundaryWrong(
                candidate,
                in: line,
                others: found
            )
        }

        // All offsets refer to the original line. Replacing from right to left
        // keeps every earlier offset valid after delimiters are inserted.
        candidates.sort { lhs, rhs in lhs.lower > rhs.lower }

        for candidate in candidates {
            let normalized = normalizeClassifiedMathSource(candidate.source)
            let lower = result.index(result.startIndex, offsetBy: candidate.lower)
            let upper = result.index(result.startIndex, offsetBy: candidate.upper)
            result.replaceSubrange(lower..<upper, with: "\\(\(normalized)\\)")
        }
        // Two relation-centred spans can be adjacent in one mathematical
        // expression (`Z = X\\,U_k \\in ...`). They are discovered from
        // right to left, so coalesce the generated delimiter seam instead of
        // leaving two independent inline attachments with a visible gap.
        return result.replacingOccurrences(of: "\\)\\(", with: "")
    }

    /// A candidate whose boundary was guessed: a line written without any
    /// delimiters (`[ S = 1/n Z^T Z ]`) used to come out half typeset and
    /// half raw, which reads worse than the raw line. Reject the candidate
    /// when formula syntax is still raw before it on the line, when it starts
    /// right after an operator (it cut into an expression), or when it closes
    /// a bracket it did not open (it swallowed the surrounding `]`).
    nonisolated private static func guessedFormulaBoundaryWrong(
        _ candidate: (lower: Int, upper: Int, source: String),
        in line: String,
        others: [(lower: Int, upper: Int, source: String)]
    ) -> Bool {
        let source = candidate.source
        if source.filter({ $0 == "]" }).count > source.filter({ $0 == "[" }).count
            || source.filter({ $0 == ")" }).count > source.filter({ $0 == "(" }).count {
            return true
        }

        let start = line.index(line.startIndex, offsetBy: candidate.lower)
        // `*` is Markdown emphasis far more often than multiplication, and a
        // `-` that is all the line holds before the candidate is a list marker.
        let before = line[..<start]
        if let previous = before.last(where: { !$0.isWhitespace }),
           "=+-/^_".contains(previous),
           before.trimmingCharacters(in: .whitespaces) != String(previous) {
            return true
        }

        // The raw text before the candidate: everything earlier on the line
        // that no other candidate owns.
        var raw = ""
        var offset = 0
        for character in line[..<start] {
            if !others.contains(where: { $0.lower <= offset && offset < $0.upper }) {
                raw.append(character)
            }
            offset += 1
        }
        return raw.range(
            of: #"(?<![A-Za-z0-9])[A-Za-z]_(?:\{|[A-Za-z0-9](?![A-Za-z0-9]))|[A-Za-z0-9)\]]\^|[∑∏∫√]|\\[A-Za-z]{2,}"#,
            options: .regularExpression
        ) != nil
    }

    /// Finds only a fully closed ratio of two indexed summations. This is a
    /// source-recovery grammar for a provider transport defect, not a general
    /// TeX detector. Keeping it deliberately narrow protects ordinary text
    /// and also prevents a half-streamed expression from changing an already
    /// visible line when its remaining bytes arrive.
    /// Built once: the pattern is assembled from literals only, so rebuilding
    /// and recompiling it per call was pure overhead on the main thread.
    nonisolated private static let standaloneSummationRatioExpression:
        NSRegularExpression? = {
        let sum = #"(?:\\sum|∑)\s*_\{[^}\n]{1,40}\}\s*\^\{[^}\n]{1,20}\}"#
        let symbol = #"(?:\\[A-Za-z]+|[A-Za-zλμσ])\s*_\{?[^}\s,，。；;/()]{1,12}\}?"#
        let comparison = #"(?:\s*(?:\\ge|≥|\\le|≤)\s*(?:\\[A-Za-z]+|[A-Za-zλμστ]))?"#
        let pattern = "\(sum)\\s*\(symbol)\\s*/\\s*\\(\\s*\(sum)\\s*\(symbol)\\s*\\)\(comparison)"
        return try? NSRegularExpression(pattern: pattern)
    }()

    nonisolated private static func standaloneSummationRatioRanges(
        in source: String
    ) -> [Range<String.Index>] {
        guard let expression = standaloneSummationRatioExpression else {
            return []
        }
        return expression.matches(
            in: source,
            range: NSRange(source.startIndex..., in: source)
        ).compactMap { Range($0.range, in: source) }
    }

    /// Indexed vector/eigenvalue families are one mathematical phrase even
    /// without an equals sign. Requiring two or more scripted terms with the
    /// same base symbol excludes filenames and ordinary comma-separated prose.
    nonisolated private static let indexedSymbolSequenceExpression:
        NSRegularExpression? = {
        let symbol = #"[A-Za-zλμσΣ](?:_\{?[A-Za-z0-9]+\}?)(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?"#
        let ellipsis = #"(?:\\ldots|\\dots|\.\.\.|…)"#
        let pattern = #"(?<![A-Za-z0-9_])("#
            + symbol
            + #"(?:\s*[,，]\s*(?:"#
            + symbol
            + "|"
            + ellipsis
            + #")){1,})"#
        return try? NSRegularExpression(pattern: pattern)
    }()

    nonisolated private static func indexedSymbolSequenceRanges(
        in source: String
    ) -> [Range<String.Index>] {
        guard let expression = indexedSymbolSequenceExpression else {
            return []
        }
        return expression.matches(
            in: source,
            range: NSRange(source.startIndex..., in: source)
        ).compactMap { match -> Range<String.Index>? in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: source),
                  isHomogeneousIndexedSymbolSequence(String(source[range])) else {
                return nil
            }
            return range
        }
    }

    nonisolated private static func isHomogeneousIndexedSymbolSequence(
        _ source: String
    ) -> Bool {
        let terms = source.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !["...", "…", #"\ldots"#, #"\dots"#].contains($0) }
        guard terms.count >= 2 else { return false }

        let pattern = #"^([A-Za-zλμσΣ])_\{?[A-Za-z0-9]+\}?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return false
        }
        var base: String?
        for term in terms {
            guard let match = expression.firstMatch(
                in: term,
                range: NSRange(term.startIndex..., in: term)
            ), match.range == NSRange(term.startIndex..., in: term),
               let baseRange = Range(match.range(at: 1), in: term) else {
                return false
            }
            let nextBase = String(term[baseRange])
            if let base, base != nextBase { return false }
            base = nextBase
        }
        return true
    }

    /// A lone symbol is promoted only when nearby Chinese explicitly assigns
    /// it a mathematical role. This recovers `主成分为 U` and `d 个奇异值`
    /// without turning product names, acronyms, or normal English letters into
    /// equations. Markdown `**` around the token is deliberately outside the
    /// returned range so formula ownership wins without consuming the marker.
    nonisolated private static let semanticMathSymbolExpression:
        NSRegularExpression? = {
        let token = #"(?:\\(?:lambda|mu|sigma|Sigma)(?:_\{?[A-Za-z0-9]+\}?)?|[A-Za-zλμσΣ](?:_\{?[A-Za-z0-9]+\}?)?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?)"#
        let pattern = #"(?<![A-Za-z0-9_\\])("# + token + #")(?![A-Za-z0-9_])"#
        return try? NSRegularExpression(pattern: pattern)
    }()

    nonisolated private static func semanticMathSymbolRanges(
        in source: String
    ) -> [Range<String.Index>] {
        guard let expression = semanticMathSymbolExpression else {
            return []
        }

        return expression.matches(
            in: source,
            range: NSRange(source.startIndex..., in: source)
        ).compactMap { match -> Range<String.Index>? in
            guard match.numberOfRanges > 1,
                  let range = Range(match.range(at: 1), in: source),
                  isSemanticMathRole(
                      before: source[..<range.lowerBound],
                      after: source[range.upperBound...]
                  ) else {
                return nil
            }
            // Compatible providers sometimes use `{S}` as a prose-level
            // emphasis wrapper around a mathematical symbol. Once the symbol
            // has an independently proven semantic role, let TeX own the
            // complete brace group. TeX grouping keeps the braces invisible;
            // wrapping only `S` would strand two literal prose braces around
            // the inline attachment.
            if range.lowerBound > source.startIndex,
               range.upperBound < source.endIndex {
                let preceding = source.index(before: range.lowerBound)
                let following = range.upperBound
                if source[preceding] == "{", source[following] == "}" {
                    return preceding..<source.index(after: following)
                }
            }
            return range
        }
    }

    nonisolated private static func isSemanticMathRole(
        before: Substring,
        after: Substring
    ) -> Bool {
        let prefix = String(before.suffix(40))
        let suffix = String(after.prefix(24))
        // Each pattern below names words that must occur in it, so a side
        // without the first scalar of any of them cannot match, and its
        // patterns are not compiled and run. That was most of the time this
        // rule took: it is asked about nearly every Latin letter of an
        // answer. Scalars, as the patterns match them.
        let prefixMayMatch = prefix.unicodeScalars.contains {
            semanticRolePrefixScalars.contains($0)
        }
        let suffixMayMatch = suffix.unicodeScalars.contains {
            semanticRoleSuffixScalars.contains($0)
        }
        guard prefixMayMatch || suffixMayMatch else { return false }
        // The role word must be next to the symbol: only spaces, an opening
        // bracket or quote, or `**` may sit between them. The old 16-character
        // gap found `求` in `请求拦截、路由重写、A/B`, `向量` in `向量检索 Top-K`
        // and `变量` in `变量模板（C++14）`, the only three times this rule
        // fired on the phone corpus.
        let gap = #"[\s(（\[{“"「]*\*{0,2}[\s(（\[{“"「]*$"#
        let prefixPattern = #"(?:矩阵|向量|主成分|特征值|奇异值|得分|投影|变量|参数|均值|定义为|记为|记作|令|求|求解)(?:为|是)?"# + gap
        let qualifiedDirectionPattern = #"(?:正交|主成分|特征|投影)[^，。；！？\n]{0,12}方向(?:为|是)?"# + gap
        let suffixPattern = #"^\s*(?:\}|\)|）)?\s*\*{0,2}\s*(?:的(?:列|行|方向|分量|元素|对角线|特征向量|特征值|特征分解)|(?:是|为)(?:(?:对称|半正定|正定|协方差|相关|格拉姆|特征|正交|投影|数据)\s*){0,3}矩阵|(?:做|进行)(?:特征分解|奇异值分解)|个(?:样本|观测|特征|主成分|奇异值|维度)|维(?:向量|特征|空间)|阶矩阵)"#
        return prefixMayMatch
            && prefix.range(of: prefixPattern, options: .regularExpression) != nil
            || prefixMayMatch
            && prefix.range(
                of: qualifiedDirectionPattern,
                options: .regularExpression
            ) != nil
            || suffixMayMatch
            && suffix.range(of: suffixPattern, options: .regularExpression) != nil
    }

    /// The first scalars of the role words `isSemanticMathRole` looks for
    /// before a symbol (`方` for the `方向` every direction pattern ends in).
    nonisolated private static let semanticRolePrefixScalars: Set<Unicode.Scalar> = [
        "矩", "向", "主", "特", "奇", "得", "投", "变", "参", "均", "定", "记",
        "令", "求", "方",
    ]

    /// The first scalars of the words it looks for after one.
    nonisolated private static let semanticRoleSuffixScalars: Set<Unicode.Scalar> = [
        "的", "是", "为", "做", "进", "个", "维", "阶",
    ]

    /// Finds the last relation-centred candidate in a physical line. Returned
    /// indices belong to `line`. This deliberately accepts only compact math
    /// identifiers (single capital variables, scripted variables, or a few
    /// conventional equation names) and never a Chinese/prose left-hand side.
    nonisolated private static func lastInlineMathCandidate(
        in line: String
    ) -> InlineMathCandidate? {
        for relation in inlineMathRelationRanges(in: line).reversed() {
            let prefix = String(line[..<relation.lowerBound])
            guard let lhsRangeInPrefix = strictInlineMathLHSRange(in: prefix) else {
                continue
            }

            let lhsLowerOffset = prefix.distance(
                from: prefix.startIndex,
                to: lhsRangeInPrefix.lowerBound
            )
            let lhsLower = line.index(line.startIndex, offsetBy: lhsLowerOffset)
            let valueStart = relation.upperBound
            let end = inlineMathCandidateEnd(
                in: line,
                from: valueStart,
                relation: String(line[relation])
            )
            let trimmedEnd = trimmingTrailingMathWhitespace(in: line, before: end)
            guard trimmedEnd > valueStart else { continue }

            let source = String(line[lhsLower..<trimmedEnd])
            return InlineMathCandidate(
                range: lhsLower..<trimmedEnd,
                source: source,
                isHighConfidence: hasStructuralInlineMathSignal(source),
                endsAtPhysicalTail: end == line.endIndex
            )
        }
        return nil
    }

    /// Relation ranges are collected without rewriting the provider source.
    /// In addition to Unicode relations, accept the canonical TeX `\in`
    /// spelling so an expression such as `X \in \mathbb{R}^{n\times p}` is
    /// classified before the prose that follows it. Ordinary words containing
    /// `in` never enter this path because the leading backslash is required.
    nonisolated private static func inlineMathRelationRanges(
        in line: String
    ) -> [Range<String.Index>] {
        let relationCharacters: Set<Character> = ["=", "∈", "≤", "≥", "≠"]
        var result: [Range<String.Index>] = []
        var index = line.startIndex
        var braceDepth = 0

        while index < line.endIndex {
            let character = line[index]
            if character == "{" {
                braceDepth += 1
                index = line.index(after: index)
                continue
            }
            if character == "}" {
                braceDepth = max(0, braceDepth - 1)
                index = line.index(after: index)
                continue
            }
            if braceDepth == 0, relationCharacters.contains(character) {
                result.append(index..<line.index(after: index))
                index = line.index(after: index)
                continue
            }
            if braceDepth == 0, character == "\\" {
                let upper = line.index(index, offsetBy: 3, limitedBy: line.endIndex)
                if let upper, line[index..<upper] == #"\in"# {
                    result.append(index..<upper)
                    index = upper
                    continue
                }
            }
            index = line.index(after: index)
        }
        return result
    }

    nonisolated private static func strictInlineMathLHSRange(
        in prefix: String
    ) -> Range<String.Index>? {
        if let operatorRange = strictInlineOperatorExpressionLHSRange(
            in: prefix
        ) {
            return operatorRange
        }
        if let quadraticRange = strictQuadraticFormLHSRange(in: prefix) {
            return quadraticRange
        }
        if let normRange = strictNormLHSRange(in: prefix) {
            return normRange
        }
        // Keep this grammar intentionally smaller than TeX. It covers the
        // provider forms observed in equations while excluding assignments
        // such as `Version = stable` and prose containing an equals sign.
        let pattern = #"(?<![A-Za-z0-9_])((?:(?:MSE|Explained_?[A-Za-z]?|Cumulative\([A-Za-z]\))|\\(?:bar|hat|tilde|widetilde)\{[A-Za-z]\}(?:_\{?[A-Za-z0-9]+\}?)?|\\(?:lambda|mu|sigma|Sigma)(?:_\{?[A-Za-z0-9]+\}?)?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?|[A-ZΣ](?:[a-zλμσ]){1,3}|[A-ZΣ](?:\{[A-Za-z0-9]+\}|_\{?[A-Za-z0-9]+\}?|\([A-Za-z0-9_, ]+\))?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?|[A-Za-zλμσ](?:_\{?[A-Za-z0-9]+\}?)?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?(?:\s+[A-Za-zλμσ](?:_\{?[A-Za-z0-9]+\}?)?(?:\^\{?(?:[A-Za-z0-9]+|\\[A-Za-z]+)\}?)?)*))\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: prefix,
                  range: NSRange(prefix.startIndex..., in: prefix)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: prefix) else {
            return nil
        }
        return range
    }

    /// Accept a scalar quadratic form as the left-hand side of an undelimited
    /// equation. Providers frequently omit `$...$` around
    /// `c^\top Gc = \|Vc\|_2^2`; the general compact-identifier grammar cannot
    /// safely infer that product. Requiring the exact scalar-transpose,
    /// capital-matrix, scalar shape keeps prose assignments out of math while
    /// allowing the complete norm expression to receive one formula owner.
    nonisolated private static func strictQuadraticFormLHSRange(
        in prefix: String
    ) -> Range<String.Index>? {
        let vector = #"(?:[a-z]|\\(?:mathbf|boldsymbol)\s*\{\s*[a-z]\s*\})"#
        let matrix = #"(?:[A-Z]|\\(?:mathbf|boldsymbol)\s*\{\s*[A-Z]\s*\})"#
        let transpose = #"(?:\^\{?(?:T|†|\\(?:top|dag|dagger))\}?)"#
        let pattern = #"(?<![A-Za-z0-9_])("#
            + vector + transpose + #"[ \t]*"#
            + matrix + #"[ \t]*"# + vector + #")\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: prefix,
                  range: NSRange(prefix.startIndex..., in: prefix)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: prefix) else {
            return nil
        }
        return range
    }

    /// A provider commonly writes a unit-norm qualification immediately after
    /// a completed membership atom: `w \in \mathbb{R}^d(\|w\|_2=1)`.
    /// Owning the norm relation separately lets the membership formula seal at
    /// the opening parenthesis, so streaming never waits for the whole
    /// parenthetical suffix and the prose parenthesis stays on the baseline.
    nonisolated private static func strictNormLHSRange(
        in prefix: String
    ) -> Range<String.Index>? {
        let pattern = #"(?<![A-Za-z0-9_])((?:\\(?:lVert|rVert|Vert|\|)|\|)[ \t]*[A-Za-z](?:_\{?[A-Za-z0-9]+\}?)?[ \t]*(?:\\(?:lVert|rVert|Vert|\|)|\|)(?:_\{?[A-Za-z0-9]+\}?)?)\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: prefix,
                  range: NSRange(prefix.startIndex..., in: prefix)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: prefix) else {
            return nil
        }
        return range
    }

    /// Accept a complete trace expression as one relation left-hand side.
    /// Without this narrow branch, `tr(V_k^T \Sigma V_k) = \sum...` is split
    /// into unrelated fragments and the superscript/summation scripts lose
    /// their owner. Arbitrary function calls are intentionally excluded.
    nonisolated private static func strictInlineOperatorExpressionLHSRange(
        in prefix: String
    ) -> Range<String.Index>? {
        let trimmedEnd = prefix.lastIndex(where: { !$0.isWhitespace })
            .map { prefix.index(after: $0) }
            ?? prefix.startIndex
        guard trimmedEnd > prefix.startIndex,
              prefix[prefix.index(before: trimmedEnd)] == ")" else {
            return nil
        }

        let searchable = String(prefix[..<trimmedEnd])
        let patterns = [#"\operatorname{tr}("#, "trace(", "tr("]
        for pattern in patterns {
            guard let localRange = searchable.range(
                of: pattern,
                options: [.backwards, .caseInsensitive]
            ) else {
                continue
            }
            let lowerOffset = searchable.distance(
                from: searchable.startIndex,
                to: localRange.lowerBound
            )
            let lower = prefix.index(prefix.startIndex, offsetBy: lowerOffset)
            if lower > prefix.startIndex {
                let previous = prefix[prefix.index(before: lower)]
                guard !previous.isLetter, !previous.isNumber, previous != "_" else {
                    continue
                }
            }

            let candidate = String(prefix[lower..<trimmedEnd])
            guard candidate.count <= 160,
                  !candidate.unicodeScalars.contains(where: isCJKScalar),
                  isBalancedMathGrouping(candidate),
                  hasStructuralInlineMathSignal(candidate) else {
                continue
            }
            return lower..<trimmedEnd
        }
        return nil
    }

    nonisolated private static func isBalancedMathGrouping(
        _ source: String
    ) -> Bool {
        var parentheses = 0
        var braces = 0
        for character in source {
            switch character {
            case "(": parentheses += 1
            case ")":
                parentheses -= 1
                if parentheses < 0 { return false }
            case "{": braces += 1
            case "}":
                braces -= 1
                if braces < 0 { return false }
            default: break
            }
        }
        return parentheses == 0 && braces == 0
    }

    nonisolated private static func inlineMathCandidateEnd(
        in line: String,
        from start: String.Index,
        relation: String
    ) -> String.Index {
        var index = start
        var asciiParenthesisDepth = 0
        var fullWidthParenthesisDepth = 0
        while index < line.endIndex {
            let character = line[index]
            if character.unicodeScalars.contains(where: isCJKScalar)
                || "，。；！？、".contains(character) {
                return index
            }

            // `w \in \mathbb{R}^d` is already a complete, immutable math atom
            // before a following qualification or English comma. Keeping that
            // delimiter inside the active candidate makes streaming buffer
            // from `w` through the rest of the physical line. Seal only
            // conventional number domains; arbitrary functions and grouped
            // expressions retain their original formula owner.
            if (character == "(" || character == "（" || character == ","),
               relation == "∈" || relation == #"\in"#,
               isCompleteNumberDomainRHS(String(line[start..<index])),
               !isDimensionDomainParenthesis(in: line, at: index) {
                return index
            }

            if character == "(" {
                asciiParenthesisDepth += 1
            } else if character == ")" {
                guard asciiParenthesisDepth > 0 else { return index }
                asciiParenthesisDepth -= 1
            } else if character == "（" {
                fullWidthParenthesisDepth += 1
            } else if character == "）" {
                guard fullWidthParenthesisDepth > 0 else { return index }
                fullWidthParenthesisDepth -= 1
            }

            // A parenthetical prose gloss such as `(n 为样本数)` belongs to
            // the sentence, not to the preceding formula.
            if character == "(" || character == "（" {
                let suffix = line[index...]
                let closer: Character = character == "(" ? ")" : "）"
                if let close = suffix.firstIndex(of: closer) {
                    let body = suffix[suffix.index(after: suffix.startIndex)..<close]
                    if body.unicodeScalars.contains(where: isCJKScalar) {
                        return index
                    }
                }
            }

            if character == "." {
                // A three-dot run inside an already relation-owned candidate
                // is a mathematical sequence marker. Do not terminate at its
                // first dot: doing so used to split
                // `W_k = [w_1,w_2,...,w_k] \in ...` before the closing bracket
                // and left both the bracket and dimension in prose.
                let ellipsisEnd = line.index(
                    index,
                    offsetBy: 3,
                    limitedBy: line.endIndex
                )
                if let ellipsisEnd, line[index..<ellipsisEnd] == "..." {
                    index = ellipsisEnd
                    continue
                }
                let previous = index > start ? line[line.index(before: index)] : nil
                let nextIndex = line.index(after: index)
                let next = nextIndex < line.endIndex ? line[nextIndex] : nil
                if previous?.isNumber != true || next?.isNumber != true {
                    return index
                }
            }
            if character == "*" {
                let next = line.index(after: index)
                if next < line.endIndex, line[next] == "*",
                   asciiParenthesisDepth == 0,
                   fullWidthParenthesisDepth == 0 {
                    return index
                }
            }
            index = line.index(after: index)
        }
        return line.endIndex
    }

    nonisolated private static func isCompleteNumberDomainRHS(
        _ source: String
    ) -> Bool {
        let pattern = #"^\s*(?:(?:\\mathbb\s*\{?\s*[RNCZQ]\s*\}?)|[ℝℂℕℤℚRNCZQ])(?:\s*\^\s*\{?\s*[A-Za-z0-9]+\s*\}?)?\s*$"#
        return source.range(
            of: pattern,
            options: .regularExpression
        ) != nil
    }

    /// `\mathbb R(n×p)` is a dirty dimension shorthand and the parenthesis is
    /// part of the same mathematical atom. By contrast, `\mathbb R^d(\|w\|`
    /// starts a prose qualification and must seal before `(`. Keep this
    /// distinction narrow so the streaming boundary never regresses to
    /// swallowing an arbitrary parenthesized suffix.
    nonisolated private static func isDimensionDomainParenthesis(
        in source: String,
        at opening: String.Index
    ) -> Bool {
        guard opening < source.endIndex,
              source[opening] == "(" || source[opening] == "（" else {
            return false
        }
        let closer: Character = source[opening] == "(" ? ")" : "）"
        let bodyStart = source.index(after: opening)
        guard let close = source[bodyStart...].firstIndex(of: closer) else {
            return false
        }
        let body = String(source[bodyStart..<close])
        return body.range(
            of: #"^\s*[A-Za-z0-9]+\s*(?:×|x|\\times|\*)\s*[A-Za-z0-9]+\s*$"#,
            options: .regularExpression
        ) != nil
    }

    nonisolated private static func trimmingTrailingMathWhitespace(
        in line: String,
        before end: String.Index
    ) -> String.Index {
        var result = end
        while result > line.startIndex {
            let previous = line.index(before: result)
            guard line[previous].isWhitespace else { break }
            result = previous
        }
        return result
    }

    nonisolated private static func hasStructuralInlineMathSignal(
        _ source: String
    ) -> Bool {
        let signals = [
            "\\", "_", "^", "∈", "ℝ", "Σ", "∑", "λ", "μ", "σ",
            "×", "≠", "≤", "≥", "‖", "√"
        ]
        return signals.contains { source.contains($0) }
    }
}
