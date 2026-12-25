import Foundation
import OrynMarkdownManifest
import Testing
@_spi(OrynHost) @testable import OrynMarkdown

/// A list nested under an item of the other kind is cut out of its parent
/// and parsed alone, so the block itself carries how deep it sits. Every
/// path that builds blocks -- streaming, a reopen, a stored manifest -- has
/// to draw the same levels.
@MainActor
struct AssistantStreamingNestedListDepthTests {
    private static func levels(
        _ session: AssistantStreamingMarkdownRenderSession
    ) -> [String] {
        session.renderBlocks.map { block in
            if let list = block.stableUnorderedList {
                return "UL" + list.items.map { "\($0.indentationLevel)" }.joined(separator: ",")
            }
            if let list = block.stableOrderedList {
                return "OL" + list.items.map { "\($0.indentationLevel)" }.joined(separator: ",")
            }
            return "T"
        }
    }

    private static func expectSameOnEveryPath(
        _ markdown: String,
        _ expected: [String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let reopened = AssistantStreamingMarkdownRenderSession(content: markdown, isFinal: true)
        #expect(levels(reopened) == expected, sourceLocation: sourceLocation)

        let streamed = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var prefix = String.UnicodeScalarView()
        for scalar in markdown.unicodeScalars {
            prefix.append(scalar)
            streamed.update(content: String(prefix), isFinal: false)
            #expect(streamed.didAcceptLastLedgerRevision, sourceLocation: sourceLocation)
        }
        streamed.update(content: markdown, isFinal: true)
        #expect(levels(streamed) == expected, sourceLocation: sourceLocation)

        let manifest = AssistantMarkdownRenderManifestBuilder.make(for: markdown)
        #expect(manifest != nil, sourceLocation: sourceLocation)
        let restored = AssistantStreamingMarkdownRenderSession(
            content: markdown,
            isFinal: true,
            manifest: manifest
        )
        #expect(levels(restored) == expected, sourceLocation: sourceLocation)
    }

    @Test func crossKindChildrenKeepTheirDepth() {
        Self.expectSameOnEveryPath(
            """
            1. 安装依赖
               - 打开终端
               - 运行
            2. 配置项目

            - 准备工作
              1. 备份数据
              2. 关闭服务
            - 收尾
            """,
            ["OL0", "UL1,1", "OL0", "UL0", "OL1,1", "UL0"]
        )
    }

    @Test func depthFollowsEveryLevel() {
        Self.expectSameOnEveryPath(
            """
            1. 顶层
               - 第二层
                 1. 第三层
                 2. 第三层二
               - 第二层二
            2. 顶层二
            """,
            ["OL0", "UL1", "OL2,2", "UL1", "OL0"]
        )
    }

    @Test func textAtTheMarginEndsTheList() {
        Self.expectSameOnEveryPath(
            """
            1. 列表
               - 子项

            普通段落

            - 新列表
            """,
            ["OL0", "UL1", "T", "UL0"]
        )
    }

    /// The blank line used to cost a child list its level (until 0.2.1).
    @Test func looseChildListKeepsItsDepth() {
        Self.expectSameOnEveryPath(
            """
            1. **第一步**

               - 细节甲
               - 细节乙

            2. **第二步**

               - 细节丙

            结尾段落。
            """,
            ["OL0", "UL1,1", "OL0", "UL1", "T"]
        )
    }

    /// Blank lines between all items, children of the same kind as their
    /// parent, two to four columns of indentation, tabs.
    @Test(arguments: [
        ("- a\n\n  - b\n\n  - c\n\n- d", ["UL0", "UL1", "UL1", "UL0"]),
        ("- a\n\n    - b\n    - c\n\n- d", ["UL0", "UL1,1", "UL0"]),
        ("1. a\n\n  - b\n  - c\n\n2. d", ["OL0", "UL1,1", "OL0"]),
        ("1. a\n\n   1. b\n\n   2. c\n\n2. d", ["OL0", "OL1", "OL1", "OL0"]),
        ("10. a\n\n    - b\n\n      - c\n\n11. d", ["OL0", "UL1", "UL2", "OL0"]),
        ("1. a\n\n\t- b\n\n\t- c\n\n2. d", ["OL0", "UL1", "UL1", "OL0"]),
        ("- a\n\n  1. b\n  2. c\n\n- d", ["UL0", "OL1,1", "UL0"]),
        ("- a\n\n  - b\n    - c\n\n      - d\n\n  - e\n\n- f", ["UL0", "UL1,2", "UL3", "UL1", "UL0"]),
        ("  1. a\n\n     - b\n\n  2. c", ["OL0", "UL1", "OL0"]),
        ("1. a\n\n      - b\n\n      - c\n\n      - d\n\n2. e", ["OL0", "UL1", "UL1", "UL1", "OL0"]),
        ("1. a\n\n        - b\n\n          - c\n\n        - d", ["OL0", "UL1", "UL2", "UL1"]),
        ("   1. x\n\n      * c\n\n      * d", ["OL0", "UL1", "UL1"]),
    ])
    func looseChildrenOfEveryShapeKeepTheirDepth(markdown: String, levels: [String]) {
        Self.expectSameOnEveryPath(markdown, levels)
    }

    /// One column more than an item is not a child, and an indented list
    /// that no item is open above starts at the margin.
    @Test(arguments: [
        ("- a\n\n - b", ["UL0", "UL0"]),
        ("段落\n\n    - a\n    - b", ["T", "UL0,0"]),
        ("1. a\n\n段落\n\n  - b\n  - c", ["OL0", "T", "UL0,0"]),
        ("1. a\n\n## 标题\n\n  - b", ["OL0", "T", "UL0"]),
        ("1. a\n\n$y$ 是\n\n  - b", ["OL0", "T", "UL0"]),
    ])
    func indentationWithoutAnOpenParentIsNoDepth(markdown: String, levels: [String]) {
        Self.expectSameOnEveryPath(markdown, levels)
    }

    /// Text, code and formulas inside an item do not end its list. Code and
    /// formulas are often written at the margin there.
    @Test(arguments: [
        ("1. a\n\n   说明\n   还有\n\n   - b\n\n     更多\n\n     - c\n\n   结尾\n\n   - d\n\n2. e",
         ["OL0", "T", "UL1", "T", "UL2", "T", "UL1", "OL0"]),
        ("- a\n\n  第一句。\n\n  - b\n  - c\n\n文字\n\n- d", ["UL0", "T", "UL1,1", "T", "UL0"]),
        ("1. a\n\n   ```swift\n   let x = 1\n\n   - no\n   ```\n\n   - b", ["OL0", "T", "UL1"]),
        ("1. a\n\n```\nx\n\n   - no\n```\n\n   - b", ["OL0", "T", "UL1"]),
        ("1. a\n\n$$\n-x\n\n   y\n$$\n\n   - b", ["OL0", "T", "UL1"]),
        ("1. a\n\n   $x$ 是\n\n   - b", ["OL0", "T", "UL1"]),
    ])
    func whatAnItemHoldsDoesNotEndItsList(markdown: String, levels: [String]) {
        Self.expectSameOnEveryPath(markdown, levels)
    }

    /// An item right under a fence or a formula of the item before it goes
    /// where it would go after a blank line.
    @Test(arguments: [
        ("说明\n\n  1. a\n\n     - b\n\n```\nc\n\nd\n```\n     - e\n  2. f", ["T", "OL0", "UL1", "T", "UL1", "OL0"]),
        ("  1. a\n\n     - b\n\n```\nc\n```\n     - e\n\n  2. f", ["OL0", "UL1", "T", "UL1", "OL0"]),
        ("  1. a\n\n     * b\n\n       $$\n       x\n       $$\n     * c\n\n       * d", ["OL0", "UL1", "T", "UL1", "UL2"]),
        ("* a\n\n  * b\n\n       * c\n\n```\nd\n```\n       * e\n       * f\n\n       * g", ["UL0", "UL1", "UL2", "T", "UL2,2", "UL2"]),
        ("说明\n\n```\nc\n```\n- a\n\n  - b", ["T", "T", "UL0", "UL1"]),
    ])
    func anItemRightUnderAFenceKeepsItsDepth(markdown: String, levels: [String]) {
        Self.expectSameOnEveryPath(markdown, levels)
    }

    /// Where that item goes depends on the text up to it, not on whether
    /// something further down is indented.
    @Test func anItemRightUnderAFenceDoesNotWaitForLaterText() {
        let markdown = "- a\n  - b\n\n```\nc\n```\n   - d"
        Self.expectSameOnEveryPath(markdown, ["UL0,1", "T", "UL1"])
        Self.expectSameOnEveryPath(markdown + "\n\n   文字", ["UL0,1", "T", "UL1", "T"])
        let alone = AssistantMarkdownTransportNormalizer.collapsingBlankLineRuns(markdown)
        #expect(AssistantMarkdownTransportNormalizer
            .collapsingBlankLineRuns(markdown + "\n\n   文字").hasPrefix(alone))
    }

    /// Skipping the items of an answer that nothing in it depends on is only
    /// a saving.
    @Test func trackingItemsOnlyWhereNeededChangesNothing() {
        let lines = [
            "", "", "- a", "  - b", "   - c", "      1. d", "\t* e", "1. f", "文字", "   文字",
            "```", "   ```", "$$", "   $$", #"\["#, #"   \]"#, "x = 1", "    y", "* * *",
        ]
        var state: UInt64 = 20_261_225
        for _ in 0..<4_000 {
            let answer = (0..<12).map { _ -> String in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return lines[Int(state >> 33) % lines.count]
            }.joined(separator: "\n")
            for keepsText in [true, false] {
                let needed = AssistantMarkdownTransportNormalizer
                    .collapsingBlankLineRuns(answer, keepsItemTextIndented: keepsText)
                let always = AssistantMarkdownTransportNormalizer.collapsingBlankLineRuns(
                    answer, keepsItemTextIndented: keepsText, alwaysTracksItems: true
                )
                #expect(needed == always, "\(answer)")
            }
        }
    }

    /// A thematic break written with blanks looks like an item.
    @Test(arguments: ["* * *", "- - -", "_ _ _", "***"])
    func aThematicBreakIsNoItem(rule: String) {
        Self.expectSameOnEveryPath("文字\n\n\(rule)\n\n  - a\n  - b", ["T", "T", "UL0,0"])
        Self.expectSameOnEveryPath("- a\n\n\(rule)\n\n  - b", ["UL0", "T", "UL0"])
    }

    /// The code in a list that moves to the margin moves as one: by what its
    /// opener loses, before and after its blank lines.
    @Test(arguments: [
        ("步骤：\n\n  - 运行：\n    ```py\n    def f():\n        x = 1\n\n        return x\n    ```\n  - 然后",
         "步骤：\n\n- 运行：\n  ```py\n  def f():\n      x = 1\n\n      return x\n  ```\n- 然后"),
        ("步骤：\n\n  1. 运行：\n```yaml\na:\n  b:\n    c: 1\n\n  d: 2\n```\n  2. 然后",
         "步骤：\n\n1. 运行：\n```yaml\na:\n  b:\n    c: 1\n\n  d: 2\n```\n2. 然后"),
        ("1. a\n\n      - b\n```\nx\n  y\n```\n      - c", "1. a\n\n    - b\n```\nx\n  y\n```\n    - c"),
        ("步骤：\n\n  - a\n\t```\n\tx\n\t\ty\n\n\t\tz\n\t```", "步骤：\n\n- a\n  ```\n  x\n  \ty\n\n  \tz\n  ```"),
        ("步骤：\n\n  - a\n    ```\n    x\n    ```\n    ```\n      y\n    ```\n    文字",
         "步骤：\n\n- a\n  ```\n  x\n  ```\n  ```\n    y\n  ```\n  文字"),
    ])
    func codeInAMovedListKeepsItsIndentation(markdown: String, expected: String) {
        for keepsText in [true, false] {
            let once = AssistantMarkdownTransportNormalizer
                .collapsingBlankLineRuns(markdown, keepsItemTextIndented: keepsText)
            #expect(once == expected)
            #expect(AssistantMarkdownTransportNormalizer
                .collapsingBlankLineRuns(once, keepsItemTextIndented: keepsText) == once)
        }
    }

    /// Every marker CommonMark knows makes the same list.
    @Test(arguments: [
        ("1. a\n   * b\n   * c\n2. d", ["OL0", "UL1,1", "OL0"]),
        ("1. a\n\n   * b\n   * c\n\n2. d", ["OL0", "UL1,1", "OL0"]),
        ("* a\n\n  * b\n\n  * c\n\n* d", ["UL0", "UL1", "UL1", "UL0"]),
        ("* a\n  1. b\n  2. c\n* d", ["UL0", "OL1,1", "UL0"]),
        ("1. a\n   + b\n\n   + c", ["OL0", "UL1", "UL1"]),
        ("1) a\n   - b\n2) c", ["OL0", "UL1", "OL0"]),
        ("1) a\n\n   - b\n\n2) c", ["OL0", "UL1", "OL0"]),
    ])
    func everyListMarkerKeepsItsDepth(markdown: String, levels: [String]) {
        Self.expectSameOnEveryPath(markdown, levels)
    }

    /// An item written far to the right is drawn closer to its parent. The
    /// item under it that goes back out keeps its own level, and a second
    /// pass finds nothing left to move.
    @Test(arguments: [
        ("1. k\n\n   - a\n\n            - b\n   - c\n\n   - d\n\n     1. e",
         ["OL0", "UL1", "UL2", "UL1", "UL1", "OL2"]),
        ("* a\n\n  * b\n\n         1. c\n  * d\n\n  * e\n* f", ["UL0", "UL1", "OL2", "UL1", "UL1", "UL0"]),
        ("1. a\n   - b\n\n```\nc\n```\n\n           1. d\n\n           2. e\n   - f\n\n   - g",
         ["OL0", "UL1", "T", "OL2", "OL2", "UL1", "UL1"]),
        ("1. a\n\n   - b\n\n             文字\n   - c\n\n   - d", ["OL0", "UL1", "T", "UL1", "UL1"]),
        ("1. a\n\n   - b\n\n            - c\n   接着写\n   1. d\n\n   - e", ["OL0", "UL1", "UL2", "OL1", "UL1"]),
    ])
    func anItemFurtherOutThanAMovedOneKeepsItsDepth(markdown: String, expected: [String]) {
        Self.expectSameOnEveryPath(markdown, expected)
        let once = AssistantMarkdownTransportNormalizer
            .collapsingBlankLineRuns(markdown, keepsItemTextIndented: true)
        #expect(AssistantMarkdownTransportNormalizer
            .collapsingBlankLineRuns(once, keepsItemTextIndented: true) == once)
    }

    /// `1. a：` asks for a list, but not once the item has gone on.
    @Test func aBulletAtTheMarginAfterAnItemsTextIsNotItsChild() {
        Self.expectSameOnEveryPath("1. a：\n\n- b\n- c", ["OL0", "UL1,1"])
        Self.expectSameOnEveryPath("1. a：\n\n   说明\n\n- b", ["OL0", "T", "UL0"])
    }

    /// Without blank lines: the third level was drawn beside the second, and
    /// a parent beside its last child of the same kind.
    @Test func compactListsKeepEveryLevel() {
        Self.expectSameOnEveryPath("1. a\n   - b\n     - c\n   - d", ["OL0", "UL1,2,1"])
        Self.expectSameOnEveryPath(
            "1. a\n   - b\n     1. c\n2. d\n  - e\n    - f",
            ["OL0", "UL1", "OL2", "OL0", "UL1,2"]
        )
    }

    @Test func blankLineRunKeepsOnlyTheIndentationOfWhatIsNested() {
        func collapsed(_ content: String, _ keepsText: Bool = true) -> String {
            AssistantMarkdownTransportNormalizer.collapsingBlankLineRuns(
                content,
                keepsItemTextIndented: keepsText
            )
        }
        let nested = "1. a\n\n   - b\n   - c\n     more\n\n   para"
        #expect(collapsed(nested) == nested)
        #expect(collapsed(nested, false) == "1. a\n\n   - b\n   - c\n     more\n\npara")
        #expect(collapsed("甲\n\n   - b\n   - c\n     more\n\n   para")
            == "甲\n\n- b\n- c\n  more\n\npara")
        // More than four columns past the parent would be code by itself.
        #expect(collapsed("- a\n\n        - b\n        - c") == "- a\n\n    - b\n    - c")
    }

    /// The ledger normalizes the session's normalized source again.
    @Test(arguments: [
        "1. a\n\n     说明\n\n     - b\n\n       更多\n\n         - c\n\n   - d\n\n文字\n\n   - e",
        "  1. a\n\n     - b\n\n     说明\n\n     - c\n\n  2. d",
        "1. a\n\n   ```\n     x\n   ```\n\n   - b\n\n$$\nx\n\n  y\n$$\n\n   - c",
        "1. a\n\n   说明\n\n   1.\n   - b\n\n   - c",
        "   1. x\n\n      * c\n\n      * c",
        "1. a\n\n        - b\n\n        说明\n\n        - c",
        "- a\n - b\n  - c\n\n  - d",
        "- a\n - b\n\n  - c",
        "- a\n - b\n\n  - c\n  - d\n\n  text\n\n  - e",
        "- a\n - b\n\n  - c\n    - d\n\n     - e\n\n  - f",
        "说明\n\n   1. a\n   2. b\n\n\t  1. c\n\t  2. d\n\n\t  3. e",
        "说明\n\n   * a\n\t 1. b\n\n\t 2. c\n\n   * d",
        "- a\n - b\n  - c\n\n  说明\n\n  - d",
    ])
    func normalizingTwiceChangesNothing(markdown: String) {
        let once = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(markdown)
        #expect(AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(once) == once)
    }

    /// Only a nested list records a depth, so every other stored manifest
    /// encodes and digests as it did before.
    @Test func manifestRecordsDepthOnlyForNestedLists() throws {
        let flat = try #require(AssistantMarkdownRenderManifestBuilder.make(for: "- a\n- b\n\n段落"))
        #expect(flat.commits.allSatisfy { $0.listDepth == nil })
        let flatJSON = String(decoding: try JSONEncoder().encode(flat), as: UTF8.self)
        #expect(!flatJSON.contains("listDepth"))

        let nested = try #require(AssistantMarkdownRenderManifestBuilder.make(for: "1. a\n   - b"))
        #expect(nested.commits.map(\.listDepth) == [nil, 1])
        let decoded = try JSONDecoder().decode(
            MarkdownRenderManifest.self,
            from: JSONEncoder().encode(nested)
        )
        #expect(decoded.isCompatible(
            with: "1. a\n   - b",
            rendererVersion: AssistantMarkdownPipeline.cacheVersion
        ))
    }
}
