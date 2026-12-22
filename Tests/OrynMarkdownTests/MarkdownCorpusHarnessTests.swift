import CryptoKit
import Foundation
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// The corpus comparison every Markdown change is verified with, as a test
/// instead of a scratch probe written from memory each time.
///
/// Four layers per answer, because a Markdown change can move any of them
/// independently: the final render, the formulas in it, the frame-by-frame
/// stream, and the invariants that hold at every frame. The report is one text file, so a
/// change shows up as a diff naming the answer and the step, and the recorded
/// baseline is the review artifact.
///
/// The committed fixture is synthetic. To run the same report over real
/// provider output -- a copy of the phone's library, which never enters the
/// repository -- point `ORYN_MD_CORPUS` at a JSON file of
/// `[{"name": ..., "markdown": ...}]` and diff two runs with
/// `scripts/CompareMarkdownCorpus.py`.
@MainActor
struct MarkdownCorpusHarnessTests {
    // MARK: - Report

    /// Rounded and bucketed on purpose: the exact face names move between OS
    /// releases, while "monospaced semibold at 16" is the property a
    /// typography change is supposed to preserve.
    nonisolated static func fontDescription(_ font: UIFont?) -> String {
        guard let font else { return "none" }
        let traits = font.fontDescriptor.object(forKey: .traits)
            as? [UIFontDescriptor.TraitKey: Any] ?? [:]
        let weight = (traits[.weight] as? CGFloat) ?? UIFont.Weight.regular.rawValue
        let name: String
        switch weight {
        case ..<UIFont.Weight.medium.rawValue: name = "regular"
        case ..<UIFont.Weight.semibold.rawValue: name = "medium"
        case ..<UIFont.Weight.bold.rawValue: name = "semibold"
        default: name = "bold"
        }
        let symbolic = font.fontDescriptor.symbolicTraits
        let family = symbolic.contains(.traitMonoSpace)
            ? "mono"
            : (font.fontName.contains("PingFang") ? "cjk" : "sans")
        let italic = symbolic.contains(.traitItalic) ? "-italic" : ""
        return "\(family)-\(name)\(italic)@\(String(format: "%.1f", font.pointSize))"
    }

    nonisolated static func runs(_ text: NSAttributedString) -> String {
        var description = ""
        text.enumerateAttribute(
            .font,
            in: NSRange(location: 0, length: text.length)
        ) { value, range, _ in
            description += "[\(fontDescription(value as? UIFont))]"
            description += (text.string as NSString)
                .substring(with: range)
                .replacingOccurrences(of: "\n", with: "⏎")
                .replacingOccurrences(of: "\u{FFFC}", with: "◻︎")
        }
        return description
    }

    nonisolated static func alignmentName(_ text: NSAttributedString) -> String {
        guard text.length > 0,
              let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle else { return "-" }
        switch style.alignment {
        case .right: return "right"
        case .center: return "center"
        default: return "-"
        }
    }

    static func describe(_ block: AssistantStreamingMarkdownRenderBlock) -> String {
        if let code = block.stableCode {
            let language = code.language ?? "-"
            return "code(\(language))["
                + code.code.replacingOccurrences(of: "\n", with: "⏎") + "]"
        }
        if let table = block.stableTable {
            let rows = table.rows.map { row in
                Self.runs(row.title.attributedText) + " => "
                    + row.fields.map { field in
                        (field.label.map { "\($0): " } ?? "")
                            + Self.runs(field.value.attributedText)
                    }.joined(separator: " ; ")
            }
            let headers = table.headers.map { Self.runs($0.attributedText) }
            // Named only when a column has one, so every other table's line
            // in the baseline reads as it did.
            let columns = table.headers.map { Self.alignmentName($0.attributedText) }
            let alignment = columns.contains { $0 != "-" }
                ? "(\(columns.joined(separator: ",")))"
                : ""
            return "table\(alignment)[" + (headers + rows).joined(separator: " || ") + "]"
        }
        if let list = block.stableUnorderedList {
            return "ul[" + list.items.map { item in
                "\(item.lockedPresentation)/\(item.indentationLevel):" + Self.runs(item.content)
            }.joined(separator: " || ") + "]"
        }
        if let list = block.stableOrderedList {
            return "ol[" + list.items.map { item in
                "\(item.number):" + Self.runs(item.content.attributedText)
            }.joined(separator: " || ") + "]"
        }
        if let quote = block.stableQuote {
            return "quote[" + quote.lines.map { Self.runs($0.content.attributedText) }
                .joined(separator: " || ") + "]"
        }
        if block.stableDivider { return "divider" }
        if let text = block.stableText {
            return "text(\(block.spacingRole))[" + Self.runs(text.attributedText) + "]"
        }
        return "fallback[" + block.fallbackMarkdown
            .replacingOccurrences(of: "\n", with: "⏎") + "]"
    }

    nonisolated static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// What a frame shows: the blocks plus the literal tail under them.
    static func frame(_ session: AssistantStreamingMarkdownRenderSession) -> String {
        session.renderBlocks.map(Self.describe).joined(separator: " | ")
            + " ‖tail:" + session.displayablePendingLiteralTail
    }

    struct Invariants {
        /// A tail previewed under a block that cannot merge it into its text.
        var tailOutsideItsBlock = 0
        /// A table that left its table model while it is still being written.
        var tableLeftItsModel = 0
        /// A table block replaced by a new one although its source only grew.
        var tableRebuilt = 0
        /// Revisions the ledger refused, which freeze the answer until the
        /// next accepted one.
        var rejectedRevisions = 0
    }

    static func report(for answers: [MarkdownCorpusAnswer]) -> String {
        var lines: [String] = []
        for answer in answers {
            lines.append("=== \(answer.name)")
            let final = AssistantStreamingMarkdownRenderSession(
                content: answer.markdown,
                isFinal: true
            )
            for (index, block) in final.renderBlocks.enumerated() {
                lines.append("final\t\(index)\t\(Self.describe(block))")
            }

            // Layer 1b: what each formula became. `final` shows a display
            // formula as its source and an inline one as an attachment
            // glyph, so a formula that fell back to Unicode, or that SwiftMath
            // drew with stray glyphs, was invisible there.
            var summary = MathSummary()
            for (index, block) in final.renderBlocks.enumerated() {
                for formula in Self.formulas(in: block) {
                    let outcome = Self.mathOutcome(formula)
                    summary.record(formula.kind, fellBack: outcome.fellBack)
                    lines.append("math\t\(index)\t\(formula.kind.rawValue)\t\(outcome.description)")
                }
            }
            lines.append("mathsummary\t\(summary.description)")

            // Layer 2: what the reader sees while the answer streams in.
            let characters = Array(answer.markdown)
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var count = 0
            var previousFrame = ""
            while count < characters.count {
                count = min(characters.count, count + 17)
                session.update(content: String(characters[0..<count]), isFinal: false)
                let frame = Self.frame(session)
                guard frame != previousFrame else { continue }
                previousFrame = frame
                lines.append(
                    "stream\t\(count)\t\(session.didAcceptLastLedgerRevision ? "accepted" : "REJECTED")\t\(Self.digest(frame))"
                )
            }
            session.update(content: answer.markdown, isFinal: true)
            let streamed = session.renderBlocks.map(Self.describe)
            // The fallback makes a refused final settle anyway, so name it
            // or the report would read it as a clean stream.
            lines.append(
                "settled\tstreamEqualsReopen=\(streamed == final.renderBlocks.map(Self.describe))"
                    + (session.didRebuildLastFinalRevision ? "\tfinalRebuilt=true" : "")
            )

            // Layer 3: the invariants, at a chunk size that splits constructs
            // the way a provider does (a 1-character step hides it).
            let invariants = Self.invariants(for: answer.markdown, chunk: 3)
            lines.append(
                "invariants\ttailOutsideItsBlock=\(invariants.tailOutsideItsBlock)\ttableLeftItsModel=\(invariants.tableLeftItsModel)\ttableRebuilt=\(invariants.tableRebuilt)\trejected=\(invariants.rejectedRevisions)"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func invariants(for markdown: String, chunk: Int) -> Invariants {
        var invariants = Invariants()
        let characters = Array(markdown)
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        var count = 0
        var lastTable: AssistantStreamingMarkdownRenderBlock?
        while count < characters.count {
            count = min(characters.count, count + chunk)
            session.update(content: String(characters[0..<count]), isFinal: false)
            if !session.didAcceptLastLedgerRevision {
                invariants.rejectedRevisions += 1
            }
            guard let last = session.renderBlocks.last else { continue }
            if !session.displayablePendingLiteralTail.isEmpty, last.stableText == nil {
                invariants.tailOutsideItsBlock += 1
            }
            let isTableSource = last.markdown.hasPrefix("|")
            if isTableSource, last.stableTable == nil {
                invariants.tableLeftItsModel += 1
            }
            if last.stableTable != nil {
                if let previous = lastTable,
                   previous !== last,
                   last.markdown.hasPrefix(String(previous.markdown.prefix(20))) {
                    invariants.tableRebuilt += 1
                }
                lastTable = last
            } else if !isTableSource {
                lastTable = nil
            }
        }
        return invariants
    }

    // MARK: - Math layer

    enum FormulaKind: String {
        /// `\[ … \]` or `$$ … $$` on its own: a SwiftMath display image.
        case display
        /// `$ … $` inside text: a SwiftMath attachment in the text run.
        case inline
        /// Display math inside a text run (a quote line): an attachment in
        /// display style since display math was typeset; Unicode before that.
        case embedded
    }

    struct Formula {
        let kind: FormulaKind
        let latex: String
    }

    /// Every formula of a block, from the same parse the renderer uses.
    static func formulas(in block: AssistantStreamingMarkdownRenderBlock) -> [Formula] {
        var found: [Formula] = []
        func visit(_ inlines: [AssistantMarkdownInline]) {
            for inline in inlines {
                switch inline {
                case .inlineMath(let latex):
                    found.append(Formula(kind: .inline, latex: latex))
                case .displayMath(let latex):
                    found.append(Formula(kind: .embedded, latex: latex))
                case .strongChildren(let children),
                     .emphasisChildren(let children),
                     .strikethroughChildren(let children),
                     .linkChildren(let children, _):
                    visit(children)
                case .text, .strong, .emphasis, .strikethrough, .inlineCode, .link:
                    break
                }
            }
        }
        let parsed = AssistantMarkdownPipeline.parseBlocks(
            from: block.markdown,
            presentationMode: block.presentationMode,
            parseEngine: block.parseEngine
        )
        for node in parsed {
            switch node {
            case .displayMath(let latex):
                found.append(Formula(kind: .display, latex: latex))
            case .richHeading(_, let content), .paragraph(let content):
                visit(content)
            case .unorderedList(let items):
                items.forEach { visit($0.content) }
            case .orderedList(let items):
                items.forEach { visit($0.content) }
            case .quote(let lines):
                lines.forEach { visit($0.content) }
            case .table(let table):
                table.headers.forEach(visit)
                table.rows.forEach { $0.cells.forEach(visit) }
            case .heading, .recoveryText, .divider, .code:
                break
            }
        }
        return found
    }

    struct MathOutcome {
        let fellBack: Bool
        let description: String
    }

    /// Whether SwiftMath drew the formula, at what size, and from what
    /// source. Inline formulas are measured at the body size; a heading or
    /// table cell draws them at its own size, but whether they draw at all
    /// does not depend on it.
    static func mathOutcome(_ formula: Formula) -> MathOutcome {
        let source = digest(AssistantSwiftMathSourceNormalizer.normalize(formula.latex))
        let image: UIImage?
        switch formula.kind {
        case .display:
            image = AssistantSwiftMathDisplayValidator.renderedImage(
                formula.latex,
                pointSize: AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
            )
        case .inline, .embedded:
            // The same prefix the renderer adds to embedded display math.
            let latex = formula.kind == .embedded
                ? #"\displaystyle "# + formula.latex
                : formula.latex
            let rendered = AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                latex: latex,
                baseFont: AssistantMarkdownStyle.bodyUIFont,
                color: .black,
                paragraphStyle: NSParagraphStyle()
            )
            image = (rendered?.attribute(.attachment, at: 0, effectiveRange: nil)
                as? NSTextAttachment)?.image
        }
        guard let image else {
            return MathOutcome(
                fellBack: true,
                description: "UNICODE\t-\t\(source)\t"
                    + AssistantMarkdownMathRenderer.renderUnicode(from: formula.latex)
                        .replacingOccurrences(of: "\n", with: "⏎")
            )
        }
        return MathOutcome(
            fellBack: false,
            description: String(
                format: "swiftmath\t%.1fx%.1f\t%@",
                image.size.width,
                image.size.height,
                source
            )
        )
    }

    struct MathSummary: CustomStringConvertible {
        var total: [FormulaKind: Int] = [:]
        var fellBack: [FormulaKind: Int] = [:]

        mutating func record(_ kind: FormulaKind, fellBack didFallBack: Bool) {
            total[kind, default: 0] += 1
            if didFallBack { fellBack[kind, default: 0] += 1 }
        }

        var description: String {
            [FormulaKind.display, .inline, .embedded].map { kind in
                "\(kind.rawValue)=\(total[kind, default: 0])"
                    + "\t\(kind.rawValue)Unicode=\(fellBack[kind, default: 0])"
            }.joined(separator: "\t")
        }
    }

    // MARK: - Files

    nonisolated static var fixtureDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    nonisolated static var baselineURL: URL {
        fixtureDirectory.appendingPathComponent("markdown-corpus-baseline.txt")
    }

    // MARK: - Tests

    /// The recorded report, line for line. A deliberate change is reviewed by
    /// re-recording it with `ORYN_MD_CORPUS_RECORD=1` and reading the diff;
    /// an accidental one fails here with the answer and step that moved.
    @Test
    func corpusMatchesItsRecordedBaseline() throws {
        let report = Self.report(for: MarkdownCorpusFixture.answers)
        let environment = ProcessInfo.processInfo.environment
        if environment["ORYN_MD_CORPUS_RECORD"] != nil {
            try FileManager.default.createDirectory(
                at: Self.fixtureDirectory,
                withIntermediateDirectories: true
            )
            try report.write(to: Self.baselineURL, atomically: true, encoding: .utf8)
            return
        }

        let baseline = try String(contentsOf: Self.baselineURL, encoding: .utf8)
        guard baseline != report else { return }

        // Write the actual report next to the baseline so the diff can be
        // read with ordinary tools, and name the first lines that moved.
        let actualURL = Self.fixtureDirectory
            .appendingPathComponent("markdown-corpus-actual.txt")
        try? report.write(to: actualURL, atomically: true, encoding: .utf8)
        let baselineLines = baseline.components(separatedBy: "\n")
        let reportLines = report.components(separatedBy: "\n")
        var differences: [String] = []
        var section = ""
        for index in 0..<max(baselineLines.count, reportLines.count) {
            let old = index < baselineLines.count ? baselineLines[index] : "<missing>"
            let new = index < reportLines.count ? reportLines[index] : "<missing>"
            if new.hasPrefix("===") { section = new }
            guard old != new else { continue }
            differences.append("\(section)\n  baseline: \(old)\n  actual:   \(new)")
            if differences.count == 5 { break }
        }
        Issue.record(
            """
            The Markdown corpus report changed. Review \(actualURL.path), then \
            re-record with ORYN_MD_CORPUS_RECORD=1 if the change is intended.

            \(differences.joined(separator: "\n"))
            """
        )
    }

    /// The parts of the report that are rules rather than recorded output, so
    /// a re-recorded baseline cannot quietly accept them.
    @Test
    func everyFrameKeepsTheStreamingInvariants() throws {
        for answer in MarkdownCorpusFixture.answers {
            let invariants = Self.invariants(for: answer.markdown, chunk: 3)
            #expect(invariants.tailOutsideItsBlock == 0, "\(answer.name)")
            #expect(invariants.tableLeftItsModel == 0, "\(answer.name)")
            // A rejected revision is not a rule violation on its own: a table
            // row can legitimately change shape and the ledger refuses that
            // frame. It is recorded
            // in the report so a change in it is reviewed, and what must hold
            // is that the answer settles on the same render a reopen builds.

            // Code is transport-repaired (`<br>` becomes a newline) but never
            // reflowed: every line of the source survives with its indentation.
            let final = AssistantStreamingMarkdownRenderSession(
                content: answer.markdown,
                isFinal: true
            )
            let streamed = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let characters = Array(answer.markdown)
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + 3)
                streamed.update(content: String(characters[0..<count]), isFinal: false)
            }
            streamed.update(content: answer.markdown, isFinal: true)
            #expect(
                streamed.renderBlocks.map(Self.describe)
                    == final.renderBlocks.map(Self.describe),
                "\(answer.name)"
            )
            // The rebuild of a refused final is a safety net for real
            // output, not a way to settle: a fixture that needs it is a bug.
            #expect(!streamed.didRebuildLastFinalRevision, "\(answer.name)")

            let sourceBodies = Self.fencedBodies(in: answer.markdown)
            let renderedBodies = final.renderBlocks.compactMap { $0.stableCode?.code }
            #expect(sourceBodies.count == renderedBodies.count, "\(answer.name)")
            for (source, rendered) in zip(sourceBodies, renderedBodies)
            where !source.localizedCaseInsensitiveContains("<br") {
                #expect(
                    Self.significantLines(source) == Self.significantLines(rendered),
                    "\(answer.name)"
                )
            }
        }
    }

    /// A provider chunk can end inside a grapheme cluster, and the layers
    /// above, which slice by Character, never do. An answer that holds a
    /// multi-scalar cluster is also streamed one scalar at a time and must
    /// settle on the render a reopen builds.
    @Test
    func splitGraphemeClustersSettleOnTheReopenRender() {
        for answer in MarkdownCorpusFixture.answers
        where answer.markdown.unicodeScalars.count != answer.markdown.count {
            let final = AssistantStreamingMarkdownRenderSession(
                content: answer.markdown,
                isFinal: true
            )
            let streamed = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let scalars = Array(answer.markdown.unicodeScalars)
            for count in 1...scalars.count {
                var prefix = String.UnicodeScalarView()
                prefix.append(contentsOf: scalars[0..<count])
                streamed.update(content: String(prefix), isFinal: false)
            }
            streamed.update(content: answer.markdown, isFinal: true)
            #expect(
                streamed.renderBlocks.map(Self.describe)
                    == final.renderBlocks.map(Self.describe),
                "\(answer.name)"
            )
        }
    }

    /// Streamed one scalar at a time, no frame shows half of an emoji the
    /// next chunk would redraw: a text-default emoji before its U+FE0F (a
    /// black `⚠`) or one regional indicator of a flag (a boxed letter).
    /// Answers that contain such a scalar on
    /// its own are skipped, since a frame may show that one legitimately.
    @Test
    func splitEmojiAreNeverPaintedHalfFinished() {
        func halfFinished(_ text: String) -> [Character] {
            text.filter { character in
                guard character.unicodeScalars.count == 1,
                      let scalar = character.unicodeScalars.first else { return false }
                return (0x1F1E6...0x1F1FF).contains(scalar.value)
                    || (scalar.properties.isEmoji
                        && !scalar.properties.isEmojiPresentation
                        && !scalar.isASCII)
            }
        }
        var checked = 0
        for answer in MarkdownCorpusFixture.answers
        where answer.markdown.unicodeScalars.count != answer.markdown.count
            && halfFinished(answer.markdown).isEmpty {
            checked += 1
            let streamed = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let scalars = Array(answer.markdown.unicodeScalars)
            var painted: [Int] = []
            for count in 1...scalars.count {
                var prefix = String.UnicodeScalarView()
                prefix.append(contentsOf: scalars[0..<count])
                streamed.update(content: String(prefix), isFinal: false)
                if !halfFinished(Self.frame(streamed)).isEmpty { painted.append(count) }
            }
            #expect(painted.isEmpty, "\(answer.name) at scalars \(painted)")
        }
        #expect(checked > 0)
    }

    /// A fixture formula that SwiftMath cannot draw is a regression, whatever
    /// the recorded baseline says: every one of them rendered when it was
    /// added.
    @Test
    func everyFixtureFormulaIsDrawnBySwiftMath() {
        for answer in MarkdownCorpusFixture.answers {
            let final = AssistantStreamingMarkdownRenderSession(
                content: answer.markdown,
                isFinal: true
            )
            for block in final.renderBlocks {
                for formula in Self.formulas(in: block) {
                    let outcome = Self.mathOutcome(formula)
                    #expect(!outcome.fellBack, "\(answer.name): \(formula.latex)")
                }
            }
        }
    }

    /// Optional second corpus: real provider output from a copy of the phone's
    /// library. It is never committed, so this only records a report to diff.
    @Test
    func recordsTheExternalCorpusWhenOneIsProvided() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let corpusPath = environment["ORYN_MD_CORPUS"] else { return }
        struct ExternalAnswer: Decodable {
            let name: String?
            let pk: Int?
            let markdown: String?
            let content: String?
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: corpusPath))
        let answers = try JSONDecoder().decode([ExternalAnswer].self, from: data)
            .map { answer in
                MarkdownCorpusAnswer(
                    name: answer.name ?? answer.pk.map(String.init) ?? "answer",
                    markdown: ExternalCorpusText
                        .answer(from: answer.markdown ?? answer.content ?? "")
                )
            }
            .filter { !$0.markdown.isEmpty }
        let output = environment["ORYN_MD_CORPUS_OUT"]
            ?? NSTemporaryDirectory() + "markdown-corpus-report.txt"
        try Self.report(for: answers).write(
            toFile: output,
            atomically: true,
            encoding: .utf8
        )
        print("Markdown corpus report: \(output) (\(answers.count) answers)")
    }

    // MARK: - Helpers

    /// Each fenced block's code as CommonMark reads it: inside a quote the
    /// markers are the container, and a fence indented by n spaces takes up
    /// to n off each of its lines (2026-10-17).
    nonisolated static func fencedBodies(in markdown: String) -> [String] {
        var bodies: [String] = []
        var current: [String]?
        var fence = AssistantMarkdownLexicalScanner.FenceTracker()
        var openerIndentation = 0
        for rawLine in markdown.components(separatedBy: "\n") {
            let line = withoutQuoteMarkers(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let wasInside = fence.isInsideCodeFence
            let indentation = line.prefix { $0 == " " }.count
            if fence.isFence(trimmed) {
                if wasInside {
                    bodies.append((current ?? []).joined(separator: "\n"))
                    current = nil
                } else {
                    current = []
                    openerIndentation = indentation
                }
            } else if wasInside {
                current?.append(String(line.dropFirst(min(openerIndentation, indentation))))
            }
        }
        return bodies
    }

    private nonisolated static func withoutQuoteMarkers(_ line: String) -> String {
        var rest = Substring(line)
        while true {
            let afterSpaces = rest.drop { $0 == " " }
            guard rest.count - afterSpaces.count <= 3,
                  afterSpaces.first == ">" else { break }
            rest = afterSpaces.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        return String(rest)
    }

    /// Blank lines may be collapsed; a line with content may not lose it, and
    /// that includes its indentation.
    nonisolated static func significantLines(_ code: String) -> [String] {
        code.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}
