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

    /// A loose child list still draws at the top level, but its items stay
    /// siblings: the second one used to nest under the first.
    @Test func looseChildListKeepsItsItemsSiblings() {
        Self.expectSameOnEveryPath(
            """
            1. **第一步**

               - 细节甲
               - 细节乙

            2. **第二步**

               - 细节丙

            结尾段落。
            """,
            ["OL0", "UL0,0", "OL0", "UL0", "T"]
        )
    }

    @Test func blankLineRunDedentsTheWholeLooseListBlock() {
        let normalized = AssistantMarkdownTransportNormalizer.collapsingBlankLineRuns(
            "1. a\n\n   - b\n   - c\n     more\n\n   para"
        )
        #expect(normalized == "1. a\n\n- b\n- c\n  more\n\npara")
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
