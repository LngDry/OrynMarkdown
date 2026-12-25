import Foundation
import OrynMarkdownManifest
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// A blank cell is a cell. The table normalizer used to drop the ones at a
/// row's edges: a header with a blank corner no longer matched its divider,
/// and the whole table was shown as source; a row that started with one was
/// drawn a column too far left.
@MainActor
struct AssistantMarkdownTableBlankCellTests {
    /// The header and the rows of the only block, or nothing when it is not
    /// a table.
    private static func grid(
        _ session: AssistantStreamingMarkdownRenderSession
    ) -> [[String]] {
        guard session.renderBlocks.count == 1,
              let table = session.renderBlocks[0].stableTable else { return [] }
        return [table.headers.map(\.attributedText.string)] + table.rows.map { row in
            [row.title.attributedText.string] + row.fields.map(\.value.attributedText.string)
        }
    }

    /// Reopened, restored and streamed one scalar at a time, the table is
    /// `expected`; and while it streams, a cell's text only grows and stays
    /// in its column.
    private static func expectTable(
        _ markdown: String,
        _ expected: [[String]],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        #expect(grid(reopened) == expected, sourceLocation: sourceLocation)
        let restored = AssistantStreamingMarkdownRenderSession(
            content: markdown,
            isFinal: true,
            manifest: AssistantMarkdownRenderManifestBuilder.make(for: markdown)
        )
        #expect(grid(restored) == expected, sourceLocation: sourceLocation)

        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var prefix = String.UnicodeScalarView()
        var shown: [[String]] = []
        for scalar in markdown.unicodeScalars {
            prefix.append(scalar)
            session.update(content: String(prefix), isFinal: false)
            let step = "\(String(prefix).suffix(16))"
            #expect(session.didAcceptLastLedgerRevision, "\(step)", sourceLocation: sourceLocation)
            #expect(
                session.renderBlocks.allSatisfy { $0.stableTable != nil },
                "\(step)", sourceLocation: sourceLocation
            )
            let now = grid(session)
            #expect(now.count >= shown.count, "\(step)", sourceLocation: sourceLocation)
            for (row, cells) in shown.enumerated() where now.indices.contains(row) {
                #expect(
                    zip(cells, now[row]).allSatisfy { $1.hasPrefix($0) },
                    "\(step): \(cells) -> \(now[row])", sourceLocation: sourceLocation
                )
            }
            // A row appears with its first text, never blank.
            #expect(
                now.dropFirst().allSatisfy { $0.contains { !$0.isEmpty } },
                "\(step)", sourceLocation: sourceLocation
            )
            shown = now
        }
        session.update(content: markdown, isFinal: true)
        #expect(grid(session) == expected, sourceLocation: sourceLocation)
        #expect(!session.didRebuildLastFinalRevision, sourceLocation: sourceLocation)
    }

    @Test(arguments: [
        "|  | 方案一 | 方案二 |\n|---|---|---|\n| 价格 | 低 | 高 |\n| 速度 | 慢 | 快 |",
        "| | 方案一 | 方案二 |\n| --- | --- | --- |\n| 价格 | 低 | 高 |\n| 速度 | 慢 | 快 |",
        "||方案一|方案二|\n|---|---|---|\n|价格|低|高|\n|速度|慢|快|",
        "| | 方案一 | 方案二\n|---|---|---\n| 价格 | 低 | 高\n| 速度 | 慢 | 快",
    ])
    func aBlankCornerIsAColumn(_ markdown: String) {
        Self.expectTable(markdown, [
            ["", "方案一", "方案二"], ["价格", "低", "高"], ["速度", "慢", "快"],
        ])
    }

    @Test func aBlankCornerWithAlignedNumbers() {
        Self.expectTable(
            "| | 一月 | 二月 |\n|:---|---:|---:|\n| 收入 | 120 | 98 |\n| | 13 | 7 |",
            [["", "一月", "二月"], ["收入", "120", "98"], ["", "13", "7"]]
        )
    }

    @Test func blankHeadersElsewhereAreColumnsToo() {
        Self.expectTable(
            "| 项目 | 金额 | |\n|---|---|---|\n| 房租 | 3000 | 已付 |",
            [["项目", "金额", ""], ["房租", "3000", "已付"]]
        )
        Self.expectTable(
            "| | 值 |\n|---|---|\n| 宽 | 10 |\n| 高 | 20 |",
            [["", "值"], ["宽", "10"], ["高", "20"]]
        )
        Self.expectTable(
            "| | |\n|---|---|\n| 宽 | 10 |\n| 高 | 20 |",
            [["", ""], ["宽", "10"], ["高", "20"]]
        )
    }

    /// Rows keep their columns, and a row with one filled cell does not end
    /// the table: the rows after it used to get a divider of their own.
    @Test func blankCellsInRowsKeepTheirColumns() {
        Self.expectTable(
            """
            | 部门 | 姓名 | 人数 |
            |---|---|---|
            | 研发 | 小王 | 3 |
            | | 小李 | 4 |
            | | | 7 |
            | 小计 | | |
            | 市场 | 小张 | 2 |
            | 合计 |
            | 财务 | | 1 |
            """,
            [
                ["部门", "姓名", "人数"], ["研发", "小王", "3"], ["", "小李", "4"],
                ["", "", "7"], ["小计", "", ""], ["市场", "小张", "2"],
                ["合计", "", ""], ["财务", "", "1"],
            ]
        )
    }

    /// `||` at a row's edges is one outer pipe written twice when the header
    /// has more cells than the divider.
    @Test func doubledOuterPipesAreNotBlankCells() {
        let expected = [["名称", "数量", "合计"], ["甲", "1", "2"], ["乙", "", "4"]]
        for markdown in [
            "||名称|数量|合计||\n||---|---|---||\n||甲|1|2||\n||乙||4||",
            "|| 名称 | 数量 | 合计 ||\n|---|---|---|\n|| 甲 | 1 | 2 ||\n|| 乙 | | 4 ||",
        ] {
            let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
            #expect(Self.grid(reopened) == expected)
        }
    }

    /// Without a divider the header's cells are the columns.
    /// A first row of one cell, a group heading, held the whole table back
    /// until the answer was finished.
    @Test func aFirstRowOfOneCellDoesNotHoldTheTableBack() {
        let markdown = "| 名称 | 数量 |\n|---|---|\n| 水果 |\n| 苹果 | 2 |\n| 梨 | 4 |"
        Self.expectTable(markdown, [["名称", "数量"], ["水果", ""], ["苹果", "2"], ["梨", "4"]])

        for ending in ["\n| 苹", "\n\n后文"] {
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            session.update(content: "| 名称 | 数量 |\n|---|---|\n| 水果 |" + ending, isFinal: false)
            #expect(session.renderBlocks.first?.stableTable != nil, "\(ending)")
        }
    }

    @Test func aMissingDividerCountsBlankCells() {
        let markdown = "| | 方案一 | 方案二 |\n| 价格 | 低 | 高 |"
        let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        #expect(Self.grid(reopened) == [["", "方案一", "方案二"], ["价格", "低", "高"]])
    }

    /// One cell with text between pipes is not a table.
    @Test func aLineWithOneFilledCellStaysProse() {
        for markdown in ["| | x |", "|x|", "| |", "取绝对值 |x| 之后"] {
            let session = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
            #expect(session.renderBlocks.allSatisfy { $0.stableTable == nil }, "\(markdown)")
        }
    }

    /// A formula with pipes after a blank cell is not cut at them.
    @Test func aFormulaAfterABlankCellIsNotCut() {
        let head = "| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |\n"
        let row = "| | $|x|$ | 绝对值 |"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        for count in 1...row.count {
            session.update(content: head + row.prefix(count), isFinal: false)
            #expect(session.didAcceptLastLedgerRevision, "\(row.prefix(count))")
            let rows = Self.grid(session)
            #expect(rows.count == 2 || rows[2][1] == "\u{FFFC}", "\(row.prefix(count)) \(rows)")
        }
        #expect(Self.grid(session).last == ["", "\u{FFFC}", "绝对值"])
    }
}
