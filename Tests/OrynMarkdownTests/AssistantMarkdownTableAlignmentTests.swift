import Foundation
import OrynMarkdownManifest
import SwiftUI
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// A divider cell's colons (`:---`, `:---:`, `---:`) align its column in the
/// comparison layout (three columns or more), header included.
@MainActor
struct AssistantMarkdownTableAlignmentTests {
    static let ranked = """
    | 模型 | 价格 | 状态 | 备注 |
    | :--- | ---: | :---: | --- |
    | 甲 | 12.50 | 可用 | 无 |
    | 乙 | 3 | **停用** | 见说明 |
    """

    private static func table(
        _ blocks: [AssistantMarkdownBlock]
    ) -> AssistantMarkdownTable? {
        for case .table(let table) in blocks { return table }
        return nil
    }

    static func alignment(_ text: NSAttributedString) -> NSTextAlignment? {
        guard text.length > 0 else { return nil }
        return (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
            as? NSParagraphStyle)?.alignment
    }

    /// Every cell of the table as its column's alignment, row by row, the
    /// header first; nil for a cell with no text.
    static func alignments(
        _ session: AssistantStreamingMarkdownRenderSession
    ) -> [[NSTextAlignment?]] {
        guard let table = session.renderBlocks.compactMap(\.stableTable).first else {
            return []
        }
        return [table.headers.map { alignment($0.attributedText) }]
            + table.rows.map { row in
                [alignment(row.title.attributedText)]
                    + row.fields.map { alignment($0.value.attributedText) }
            }
    }

    // MARK: - Parsing

    @Test func bothParsersReadTheDividersColons() {
        let expected: [AssistantMarkdownTableColumnAlignment?] = [.left, .right, .center, nil]
        let gfm = AssistantMarkdownParseRouter
            .parseCommittedPresentation(Self.ranked, using: .gfm)
        #expect(gfm.engine == .gfm)
        #expect(Self.table(gfm.blocks)?.columnAlignments == expected)

        let legacy = Self.table(AssistantMarkdownParser.parse(Self.ranked))
        #expect(legacy?.columnAlignments == expected)
    }

    @Test func aPlainDividerAsksForNoAlignment() {
        let markdown = "| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |"
        #expect(Self.table(AssistantMarkdownParser.parse(markdown))?.columnAlignments == [])
        let gfm = AssistantMarkdownParseRouter
            .parseCommittedPresentation(markdown, using: .gfm)
        #expect(Self.table(gfm.blocks)?.columnAlignments == [])
    }

    /// Divider shapes the table normalizer rewrites keep their colons, and a
    /// divider it has to add asks for nothing.
    @Test func normalizedDividersKeepTheirColons() {
        let doubled = "||名称|数量|合计||\n||:---|---:|---:||\n||甲|1|2||"
        let session = AssistantStreamingMarkdownRenderSession(content: doubled, isFinal: true)
        #expect(Self.alignments(session) == [
            [.natural, .right, .right], [.natural, .right, .right],
        ])

        let noOuterPipes = "名称 | 数量 | 合计\n:--- | ---: | :---:\n甲 | 1 | 2"
        let bare = AssistantStreamingMarkdownRenderSession(content: noOuterPipes, isFinal: true)
        #expect(Self.alignments(bare) == [
            [.natural, .right, .center], [.natural, .right, .center],
        ])

        let inferred = "| 名称 | 数量 | 合计 |\n| 甲 | 1 | 2 |"
        let added = AssistantStreamingMarkdownRenderSession(content: inferred, isFinal: true)
        #expect(Self.alignments(added) == [
            [.natural, .natural, .natural], [.natural, .natural, .natural],
        ])
    }

    // MARK: - Drawing

    @Test func columnsFollowTheirDividerInTheComparisonLayout() {
        let session = AssistantStreamingMarkdownRenderSession(content: Self.ranked, isFinal: true)
        let columns: [NSTextAlignment?] = [.natural, .right, .center, .natural]
        #expect(Self.alignments(session) == [columns, columns, columns])
    }

    /// Two columns are drawn as labelled fields, one under the other: there
    /// is no column to align.
    @Test func aTwoColumnTableStaysLeading() {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "| 名称 | 数量 |\n| :---: | ---: |\n| 甲 | 1 |",
            isFinal: true
        )
        #expect(Self.alignments(session) == [[.natural, .natural], [.natural, .natural]])
    }

    /// The whole cell is aligned: bold, code and formulas too, and every
    /// line of a cell that wraps.
    @Test func everyRunOfACellIsAligned() throws {
        let markdown = "| a | b | c |\n|---|---:|---|\n| 1 | **粗** `code` $x^2$ 文字 | 3 |"
        let session = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        let table = try #require(session.renderBlocks.first?.stableTable)
        let cell = try #require(table.rows.first?.fields.first).value.attributedText
        #expect(cell.string.contains("\u{FFFC}"))
        cell.enumerateAttribute(
            .paragraphStyle,
            in: NSRange(location: 0, length: cell.length)
        ) { value, range, _ in
            #expect((value as? NSParagraphStyle)?.alignment == .right, "\(range)")
        }
    }

    /// Laid out at the column's width, a right-aligned number ends at the
    /// column's edge and a centred one sits in its middle.
    @Test func alignedTextIsLaidOutAcrossTheColumn() throws {
        func glyphs(_ divider: String) throws -> CGRect {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "| a | b | c |\n|---|\(divider)|---|\n| 1 | 42 | 3 |",
                isFinal: true
            )
            let table = try #require(session.renderBlocks.first?.stableTable)
            let text = try #require(table.rows.first?.fields.first).value.attributedText
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: 148, height: 1_000))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            return layout.boundingRect(
                forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs),
                in: container
            )
        }
        #expect(abs(try glyphs("---").minX) < 1)
        #expect(abs(try glyphs("---:").maxX - 148) < 1)
        #expect(abs(try glyphs(":---:").midX - 74) < 1)
    }

    /// A stored manifest draws what a parse of the answer draws.
    @Test func aReopenedAnswerKeepsItsAlignment() {
        let manifest = AssistantMarkdownRenderManifestBuilder.make(for: Self.ranked)
        #expect(manifest != nil)
        let restored = AssistantStreamingMarkdownRenderSession(
            content: Self.ranked,
            isFinal: true,
            manifest: manifest
        )
        let parsed = AssistantStreamingMarkdownRenderSession(content: Self.ranked, isFinal: true)
        #expect(!Self.alignments(restored).isEmpty)
        #expect(Self.alignments(restored) == Self.alignments(parsed))
    }

    // MARK: - Column widths

    /// The card on the 16 Pro: the page's 402 pt less its 32 pt margins.
    private static let phoneCard: CGFloat = 338

    private static func columns(_ markdown: String) throws -> AssistantComparisonTableColumns {
        let session = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        return try #require(session.renderBlocks.compactMap(\.stableTable).first).columns
    }

    private static func contentWidth(_ widths: [CGFloat]) -> CGFloat {
        2 * AssistantMarkdownStyle.comparisonCellInsetFromCard
            + widths.reduce(0) { $0 + $1 + 2 * AssistantComparisonTableColumns.cellPadding }
    }

    /// The table that hid its weights (user, 12-22): two number columns now
    /// leave room for the name, and the whole table is on the card.
    @Test func numberColumnsAreNarrowEnoughToShowThemAll() throws {
        let columns = try Self.columns(
            "| 手机型号 | 价格（元） | 重量（克） |\n|---|---:|---:|\n| 手机 A | 2999 | 187 |"
        )
        let widths = columns.textWidths(cardWidth: Self.phoneCard)
        #expect(Self.contentWidth(widths) <= Self.phoneCard)
        #expect(widths[0] >= AssistantComparisonTableColumns.minimumTextWidthBesideNumbers)
        for (column, width) in zip(columns.columns, widths) {
            #expect(width >= min(column.headerWidth, AssistantComparisonTableColumns.textWidth))
        }
    }

    /// The comparison that hid its second plan (user, 12-23): the column of
    /// row names gives way, and the whole table is on the card.
    @Test func rowNamesUnderABlankCornerLeaveRoomForTheRest() throws {
        let markdown = "| | 方案 A | 方案 B |\n|---|---|---|\n| 价格 | ￥1,200/月 | ￥2,000/月 |"
        let columns = try Self.columns(markdown)
        let widths = columns.textWidths(cardWidth: Self.phoneCard)
        #expect(Self.contentWidth(widths) <= Self.phoneCard)
        #expect(widths[0] == AssistantComparisonTableColumns.rowNameTextWidth)
        #expect(widths[1] == widths[2] && widths[1] > widths[0])
        for text in ["约 120 MB/s", "￥1,200/月"] {
            let width = NSAttributedString(
                string: text, attributes: [.font: AssistantMarkdownStyle.bodyUIFont]
            ).size().width
            #expect(width < widths[1])
        }
        #expect(columns.textWidths(cardWidth: 600) == [148, 148, 148])

        // With a named corner the three columns still share the card.
        let named = try Self.columns(markdown.replacingOccurrences(of: "| | 方", with: "| 项目 | 方"))
        #expect(Set(named.textWidths(cardWidth: Self.phoneCard)).count == 1)
        // English names would break inside a word, so they keep their width.
        let english = try Self.columns("| | Plan A | Plan B |\n|---|---|---|\n| Performance | 1 | 2 |")
        #expect(english.textWidths(cardWidth: Self.phoneCard)[0] > 110)
    }

    /// Too many plans for the card: the names are narrow all the same, and
    /// the next header reaches in. Beside numbers only, the names take what
    /// the numbers leave, as before.
    @Test func rowNamesInWiderTables() throws {
        let four = try Self.columns("| | 方案一 | 方案二 | 方案三 | 方案四 |\n|---|---|---|---|---|\n| 价格 | 1 | 2 | 3 | 4 |")
        let widths = four.textWidths(cardWidth: Self.phoneCard)
        #expect(widths[0] == AssistantComparisonTableColumns.rowNameTextWidth)
        let third = AssistantMarkdownStyle.comparisonCellInsetFromCard
            + widths[0] + widths[1] + 5 * AssistantComparisonTableColumns.cellPadding
        #expect(third <= Self.phoneCard - AssistantComparisonTableColumns.peek)

        // Three plans with short headers: narrow names would end the third
        // on the card, and nothing would tell of the fourth.
        for headers in ["| | 苹果 | 三星 | 小米 |", "| | 方案 A | 方案 B | 方案 C |"] {
            for card in [CGFloat(311), 338, 376] {
                let columns = try Self.columns(headers + "\n|---|---|---|---|\n| 价格 | 1 | 2 | 3 |")
                let widths = columns.textWidths(cardWidth: card)
                let ends = widths.indices.map { index in
                    AssistantMarkdownStyle.comparisonCellInsetFromCard
                        + widths[...index].reduce(0) { $0 + $1 + 2 * AssistantComparisonTableColumns.cellPadding }
                }
                let cut = try #require(ends.firstIndex { $0 > card })
                let start = ends[cut - 1] + AssistantComparisonTableColumns.cellPadding
                #expect(start <= card - AssistantComparisonTableColumns.peek, "\(headers) \(card) \(widths)")
                #expect(start + columns.columns[cut].headerWidth
                    > card - AssistantComparisonTableColumns.fadeWidth, "\(headers) \(card) \(widths)")
            }
        }

        let numbers = try Self.columns("| | 一月 | 二月 |\n|---|---:|---:|\n| 收入 | 1 | 2 |")
        let named = try Self.columns("| 项目 | 一月 | 二月 |\n|---|---:|---:|\n| 收入 | 1 | 2 |")
        #expect(numbers.textWidths(cardWidth: Self.phoneCard) == named.textWidths(cardWidth: Self.phoneCard))
    }

    /// Without number columns a table that fits is drawn as it always was.
    @Test func otherTablesKeepTheirWidthWhereTheyFit() throws {
        let columns = try Self.columns("| a | b | c |\n|---|:---|:---:|\n| 1 | 2 | 3 |")
        #expect(columns.textWidths(cardWidth: 600) == [148, 148, 148])
    }

    /// Two 148 pt columns end exactly at a phone card's edge, which reads as
    /// the whole table: the next header has to reach in.
    @Test(arguments: [CGFloat(311), 338, 376])
    func aTableThatScrollsShowsWhereTheNextColumnStarts(card: CGFloat) throws {
        let columns = try Self.columns("| a | b | c | d |\n|---|---|---|---|\n| 1 | 2 | 3 | 4 |")
        let widths = columns.textWidths(cardWidth: card)
        #expect(Self.contentWidth(widths) > card)
        let thirdHeader = AssistantMarkdownStyle.comparisonCellInsetFromCard
            + widths[0] + widths[1] + 5 * AssistantComparisonTableColumns.cellPadding
        #expect(thirdHeader <= card - AssistantComparisonTableColumns.peek)
    }

    /// A centred header starts further in than its column, so the columns give
    /// way further before it shows.
    @Test func aCentredColumnBeyondTheEdgeShowsItsHeaderToo() throws {
        let columns = try Self.columns("| 功能 | 免费 | 付费 | 备注 |\n|---|:---:|:---:|---|\n| 导出 | ✗ | ✓ | 无 |")
        let widths = columns.textWidths(cardWidth: Self.phoneCard)
        let padding = 2 * AssistantComparisonTableColumns.cellPadding
        let column = AssistantMarkdownStyle.comparisonCellInsetFromCard
            + widths[0] + widths[1] + 2.5 * padding
        let header = column + (widths[2] - columns.columns[2].headerWidth) / 2
        #expect(header <= Self.phoneCard - AssistantComparisonTableColumns.peek)
        #expect(Set(widths).count == 1)
    }

    /// The first measurement already has the card's width: the name wraps in
    /// the narrowed column on a phone and not where the table has room. Read
    /// from `containerRelativeFrame`, that width came one layout late and the
    /// streamed table changed height.
    @Test func theFirstMeasurementUsesTheNarrowedColumns() {
        func height(width: CGFloat) -> CGFloat {
            UIHostingController(rootView: AssistantMarkdownDocumentTextView(
                content: "| 型号 | 价格 | 重量 |\n|---|---:|---:|\n| Galaxy S26 Ultra | 9 | 8 |",
                isFinal: true,
                onVisibleContentReady: {}
            ))
            .sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }
        #expect(height(width: Self.phoneCard) > height(width: 600) + 15)
    }

    /// Beside an avatar the stack first asks how narrow the answer can get.
    /// The heights of that question must not stay: the name's second line was
    /// cut off until the next resize.
    @Test func aTableBesideAnAvatarIsAsTallAsOneOfItsWidth() {
        let answer = AssistantMarkdownDocumentTextView(
            content: "| 型号 | 价格 | 重量 |\n|---|---:|---:|\n| Galaxy S26 Ultra | 9 | 8 |",
            isFinal: true,
            onVisibleContentReady: {}
        )
        func height(_ view: some View, width: CGFloat) -> CGFloat {
            UIHostingController(rootView: view)
                .sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }
        let beside = HStack(alignment: .top, spacing: 8) {
            Circle().frame(width: 32, height: 32)
            answer
        }
        #expect(height(beside, width: Self.phoneCard + 40) == height(answer, width: Self.phoneCard))
    }

    /// Numbers up to 99,999.99 stay on one line in the narrow columns, and
    /// longer ones get the room a wide card has left.
    @Test func numberColumnsHoldTheirNumbers() throws {
        func width(_ text: String) -> CGFloat {
            NSAttributedString(
                string: text, attributes: [.font: AssistantMarkdownStyle.bodyUIFont]
            ).size().width
        }
        let columns = try Self.columns("| 型号 | 价格 | 重量 |\n|---|---:|---:|\n| A | 1 | 2 |")
        let phone = columns.textWidths(cardWidth: Self.phoneCard)
        for number in ["$1,999.00", "24,500.00", "99,999.99", "1,234,567"] {
            #expect(width(number) < phone[1])
        }
        #expect(columns.textWidths(cardWidth: 600) == [148, 148, 148])
        let between = columns.textWidths(cardWidth: 420)
        #expect(between[0] == 148)
        #expect(between[1] > phone[1] && between[1] == between[2])
        #expect(Self.contentWidth(between) <= 420)
    }

    /// A long second header fills the card up to its edge; the third column
    /// still has to show.
    @Test func aLongHeaderDoesNotHideTheNextColumn() throws {
        let columns = try Self.columns(
            "| Tool | Recommended for | Notes |\n|---|---|---|\n| a | b | c |"
        )
        let widths = columns.textWidths(cardWidth: Self.phoneCard)
        let third = AssistantMarkdownStyle.comparisonCellInsetFromCard
            + widths[0] + widths[1] + 5 * AssistantComparisonTableColumns.cellPadding
        #expect(third <= Self.phoneCard - AssistantComparisonTableColumns.peek)
    }

    /// The widths come from the header and the divider alone, so no row that
    /// streams in moves a column.
    @Test func columnWidthsHoldWhileTheRowsStream() throws {
        let markdown = """
        | 型号 | 价格 | 说明 |
        |---|---:|---|
        | A | 1 | 短 |
        | 一个很长很长的型号名称 | 123,456,789,000.00 | 很长很长的一段说明文字 |
        """
        let final = try Self.columns(markdown)
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var seen = 0
        for count in 1...markdown.count {
            session.update(content: String(markdown.prefix(count)), isFinal: false)
            guard let table = session.renderBlocks.compactMap(\.stableTable).first else { continue }
            seen += 1
            #expect(table.columns == final)
        }
        #expect(seen > 20)
    }

    // MARK: - Streaming

    private static func cells(
        _ session: AssistantStreamingMarkdownRenderSession
    ) -> [[String]] {
        guard let table = session.renderBlocks.compactMap(\.stableTable).first else {
            return []
        }
        return table.rows.map { row in
            [row.title.attributedText.string] + row.fields.map(\.value.attributedText.string)
        }
    }

    /// Streams `markdown` one scalar at a time. No aligned cell may change
    /// once it shows text, every frame must be accepted, and the end must be
    /// the reopened answer.
    private static func expectAlignedCellsAppearWhole(
        _ markdown: String,
        alignedColumns: Set<Int>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var shown: [String: String] = [:]
        var prefix = String.UnicodeScalarView()
        func check(_ step: String) {
            for (row, cells) in cells(session).enumerated() {
                for (column, text) in cells.enumerated()
                where alignedColumns.contains(column) {
                    let key = "\(row),\(column)"
                    if let earlier = shown[key] {
                        #expect(text == earlier, "\(key) \(step)", sourceLocation: sourceLocation)
                    } else if !text.isEmpty {
                        shown[key] = text
                    }
                }
            }
        }
        for scalar in markdown.unicodeScalars {
            prefix.append(scalar)
            session.update(content: String(prefix), isFinal: false)
            #expect(
                session.didAcceptLastLedgerRevision,
                "\(String(prefix).suffix(24))",
                sourceLocation: sourceLocation
            )
            check("after \(String(prefix).suffix(12))")
        }
        session.update(content: markdown, isFinal: true)
        check("at the end")
        #expect(!session.didRebuildLastFinalRevision, sourceLocation: sourceLocation)

        let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        #expect(cells(session) == cells(reopened), sourceLocation: sourceLocation)
        #expect(alignments(session) == alignments(reopened), sourceLocation: sourceLocation)
        #expect(!shown.isEmpty, sourceLocation: sourceLocation)
    }

    @Test func alignedCellsAppearWholeWhileStreaming() {
        Self.expectAlignedCellsAppearWhole("前文。\n\n" + Self.ranked, alignedColumns: [1, 2])
        Self.expectAlignedCellsAppearWhole(
            Self.ranked + "\n\n后文继续写。",
            alignedColumns: [1, 2]
        )
        // The first column aligned: a new row waits for its first cell.
        Self.expectAlignedCellsAppearWhole(
            "| 排名 | 分数 | 名称 |\n|---:|---:|:---:|\n| 10 | 98.5 | 甲乙丙 |\n| 9 | 7 | 丁 |",
            alignedColumns: [0, 1, 2]
        )
    }

    @Test func alignedCellsWithInlineSyntaxAppearWhole() {
        Self.expectAlignedCellsAppearWhole(
            #"""
            | 名称 | 数值 | 写法 |
            | --- | ---: | :---: |
            | 甲 | **1,234** | `a|b` 和 `c` |
            | 乙 | $\frac{1}{2}$ | [说明](https://example.com) |
            | 丙 | 3 \| 4 | *斜体* |
            """#,
            alignedColumns: [1, 2]
        )
    }

    /// A pipe inside a formula is not a cell's end, however the formula is
    /// written; two prices in a row are not a formula.
    @Test(arguments: [
        "| $|x|$ | $|y|$ | 12 | 34 |",
        #"| \(|x|\) | 1 | \(|a|b|\) | 34 |"#,
        "| a | $ |x|< R $ | $\\|w\\|$ | 345 |",
        "| 套餐 | $5 | $6 | 789 |",
        "| `$|a` | `b|$` | 123 | 456 |",
    ])
    func pipesInFormulasDoNotEndACell(_ row: String) {
        for (divider, columns) in [
            ("|---|---:|:---:|---:|", Set([1, 2, 3])),
            ("|:---:|:---:|:---:|:---:|", Set([0, 1, 2, 3])),
        ] {
            Self.expectAlignedCellsAppearWhole(
                "| A | B | C | D |\n\(divider)\n| 1 | 2 | 3 | 4 |\n\(row)\n\n后文",
                alignedColumns: columns
            )
        }
    }

    /// The same without alignment: the first cell is never shown in pieces.
    @Test(arguments: ["| $|x|$ | 1 | 2 |", #"| \(|x|\) | 1 | 2 |"#])
    func aFirstCellWithPipesIsNotCutWhileTheRowArrives(_ row: String) {
        let head = "| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |\n"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        for count in 1...row.count {
            session.update(content: head + row.prefix(count), isFinal: false)
            let rows = Self.cells(session)
            #expect(rows.count == 1 || rows[1][0] == "\u{FFFC}", "\(row.prefix(count))")
        }
        #expect(Self.cells(session).count == 2)
    }

    /// A blank first cell is a column, so the hold counts it; and only the
    /// divider may have doubled outer pipes.
    @Test func theHoldCountsColumnsAsTheTableDoes() {
        let head = "| A | B | C |\n|---|---:|---|\n| 1 | 2 | 3 |\n"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: head + "|  | 5", isFinal: false)
        // 5 is in the aligned column and may still grow.
        #expect(Self.cells(session) == [["1", "2", "3"]])
        session.update(content: head + "|  | 5 | 正文", isFinal: false)
        #expect(Self.cells(session).last == ["", "5", "正文"])
        Self.expectAlignedCellsAppearWhole(
            "| A | B | C |\n||:---|---:|:---||\n| a | 12 | c |\n| b | 345 | d |\n\n后文",
            alignedColumns: [1]
        )
    }

    /// Rows with no outer pipe, or with two, which the table normalizer
    /// reads as one: the hold counts their columns as the table does.
    @Test func unusualOuterPipesDoNotShiftTheAlignedColumns() {
        let bare = "名称 | 数量 | 合计\n--- | ---: | ---:\n甲 | 1 | 20\n"
        let doubled = "||名称|数量|合计||\n||:---|---:|---:||\n||甲|1|20||\n"
        for (head, steps) in [
            (bare, [("乙 | 3 | 4", "3", ""), ("乙 | 3 | 40\n\n后文", "3", "40")]),
            (doubled, [("||乙|3", "", ""), ("||乙|3|4", "3", ""), ("||乙|3|40||", "3", "40")]),
        ] {
            for (row, second, third) in steps {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                session.update(content: head, isFinal: false)
                session.update(content: head + row, isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "\(row)")
                let last = Self.cells(session).last ?? []
                // Before its second cell closes, the doubled shape is cut
                // one column further right by cmark; the text is what counts.
                #expect(last.filter { !$0.isEmpty } == ["乙", second, third].filter { !$0.isEmpty }, "\(row)")
            }
        }
    }

    /// Only aligned columns wait; the others grow at their end as before.
    @Test func leadingColumnsStillGrowAsTheyArrive() {
        let head = "| 名称 | 数量 | 说明 |\n|---|---:|---|\n| 甲 | 1 | 首行 |\n"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: head + "| 乙", isFinal: false)
        #expect(Self.cells(session).last == ["乙", "", ""])
        session.update(content: head + "| 乙 | 12", isFinal: false)
        #expect(Self.cells(session).last == ["乙", "", ""])
        session.update(content: head + "| 乙 | 123 | 正在", isFinal: false)
        #expect(Self.cells(session).last == ["乙", "123", "正在"])
        session.update(content: head + "| 乙 | 123 | 正在写", isFinal: false)
        #expect(Self.cells(session).last == ["乙", "123", "正在写"])
    }

    /// A stopped answer shows the cell it was in the middle of.
    @Test func anAnswerThatStopsInsideACellShowsIt() {
        let markdown = "| a | b | c |\n|---|---:|---|\n| 1 | 2 | 3 |\n| 4 | 56"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: markdown, isFinal: false)
        #expect(Self.cells(session).last == ["4", "", ""])
        session.update(content: markdown, isFinal: true)
        #expect(Self.cells(session).last == ["4", "56", ""])
        #expect(!session.didRebuildLastFinalRevision)
    }

    @Test func delimiterIndicesAreWhereTheCellsAreCut() {
        for line in [
            "| a | b |", "a | b", "|a", "", "|", "| `x|y` | 2 |", #"| a \| b | c |"#,
            "| `未闭合 | b |", "||a||b||", #"| \\| b |"#,
        ] {
            #expect(
                AssistantMarkdownLexicalScanner.tableDelimiterIndices(in: line).count
                    == AssistantMarkdownLexicalScanner.rawTableCells(in: line).count - 1,
                "\(line)"
            )
        }
    }
}
