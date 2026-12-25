import Foundation
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown
import OrynMarkdownManifest

struct AssistantStreamingMarkdownSnapshotTests {
    @MainActor
    @Test
    func scheduledEagerProjectionDoesNotWaitForActiveStructuresToSeal() async throws {
        let paragraphSession = AssistantStreamingMarkdownRenderSession(
            content: "正文起点",
            isFinal: false
        )
        let paragraphBlock = try #require(paragraphSession.renderBlocks.first)
        let paragraphResult = await withCheckedContinuation { continuation in
            paragraphSession.scheduleUpdate(
                content: "正文起点继续流式增长",
                isFinal: false,
                completion: { continuation.resume(returning: $0) }
            )
        }

        #expect(paragraphResult.didAcceptRevision)
        #expect(paragraphSession.renderBlocks.first === paragraphBlock)
        #expect(paragraphBlock.markdown == "正文起点继续流式增长")
        #expect(paragraphSession.pendingLiteralTail.isEmpty)

        let listSession = AssistantStreamingMarkdownRenderSession(
            content: "- 第一项",
            isFinal: false
        )
        let listBlock = try #require(listSession.renderBlocks.first)
        let listModel = try #require(listBlock.stableUnorderedList)
        let listResult = await withCheckedContinuation { continuation in
            listSession.scheduleUpdate(
                content: "- 第一项继续\n- 第二项",
                isFinal: false,
                completion: { continuation.resume(returning: $0) }
            )
        }

        #expect(listResult.didAcceptRevision)
        #expect(listSession.renderBlocks.first === listBlock)
        #expect(listBlock.stableUnorderedList === listModel)
        #expect(listModel.items.count == 2)
        #expect(listSession.pendingLiteralTail.isEmpty)

        let initialTable = """
        | 项目 | 说明 |
        | --- | --- |
        | A | 第一项 |
        """
        let tableSession = AssistantStreamingMarkdownRenderSession(
            content: initialTable,
            isFinal: false
        )
        let tableBlock = try #require(tableSession.renderBlocks.first)
        let tableModel = try #require(tableBlock.stableTable)
        let tableResult = await withCheckedContinuation { continuation in
            tableSession.scheduleUpdate(
                content: initialTable + "\n| B | 第二项 |",
                isFinal: false,
                completion: { continuation.resume(returning: $0) }
            )
        }

        #expect(tableResult.didAcceptRevision)
        #expect(tableSession.renderBlocks.first === tableBlock)
        #expect(tableBlock.stableTable === tableModel)
        #expect(tableModel.rows.count == 2)
        #expect(tableSession.pendingLiteralTail.isEmpty)
    }

    /// A Markdown marker opening and then closing inside a cell rewrites that
    /// cell's visible text, which is not an append. The table, its row and its
    /// field keep their identity anyway: the cell is addressed by its
    /// (row, field) coordinate for as long as the shape does not change.
    /// Without this, the ledger rebuilt the whole table -- 94 times over 143
    /// real answers.
    @MainActor
    @Test
    func aMarkerClosingInsideACellKeepsTheTableItsRowAndItsField() async throws {
        let header = """
        | 名称 | 说明 |
        | --- | --- |
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: header + "\n| `swap` | 直接*替",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let table = try #require(block.stableTable)
        let row = try #require(table.rows.first)
        let field = try #require(row.fields.first)

        for suffix in ["换", "换*", "换*当前值 |"] {
            let result = await withCheckedContinuation { continuation in
                session.scheduleUpdate(
                    content: header + "\n| `swap` | 直接*替" + suffix,
                    isFinal: false,
                    completion: { continuation.resume(returning: $0) }
                )
            }
            #expect(result.didAcceptRevision, "\(suffix)")
            #expect(session.renderBlocks.first === block, "\(suffix)")
            #expect(block.stableTable === table, "\(suffix)")
            #expect(table.rows.first === row, "\(suffix)")
            #expect(row.fields.first === field, "\(suffix)")
        }

        // The emphasis closed, so the marker is gone from the visible text
        // and the cell is shorter than it was two revisions ago.
        #expect(!field.value.attributedText.string.contains("*"))
    }

    @MainActor
    @Test
    func unfinishedInitialDisplayFormulaIsOwnedByPrimaryLedger() {
        let source = "前文。\n\n\\[\nX"
        let session = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: false
        )

        let visibleSource = session.renderItems
            .map(\.markdown)
            .joined(separator: "\n\n")

        #expect(visibleSource.contains("前文。"))
        #expect(!visibleSource.contains("…"))
        #expect(visibleSource.contains("\\["))
        // Canonical presentation may trim the transport newline immediately
        // after a display opener; the exact parser tail below must retain it.
        #expect(visibleSource.contains("X"))
        #expect(visibleSource.contains("\\]"))
        #expect(session.pendingLiteralTail == "\\[\nX")
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.kind == .display)
        #expect(session.pendingMathPresentation?.latex == "\nX")
    }

    @MainActor
    @Test
    func scheduledUnfinishedParenthesizedFormulaIsHeldUntilItsCloser() throws {
        let prefix = "寻找单位向量 "
        let source = prefix + #"\(w \in \mathbb{R}^{d}("#
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )

        session.scheduleUpdate(content: source, isFinal: false)

        // The formula is recognised but not drawn: an unclosed inline formula
        // waits for its closer.
        #expect(session.pendingLiteralTail == #"\(w \in \mathbb{R}^{d}("#)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.kind == .inline)
        #expect(
            session.pendingMathPresentation?.latex
                == #"w \in \mathbb{R}^{d}("#
        )
        let block = try #require(session.renderBlocks.first)
        let textModel = try #require(block.stableText)
        #expect(!session.renderItems.map(\.markdown).joined().contains(#"\("#))

        let growing = source + #"w^T w = 1"#
        #expect(!session.update(content: growing, isFinal: false))
        #expect(session.renderBlocks.first === block)
        #expect(block.stableText === textModel)
        #expect(session.pendingMathPresentation?.latex.contains("1") == true)
        #expect(!session.renderItems.map(\.markdown).joined().contains("w^T"))

        let completed = growing + #")\)，后文立即显示。"#
        #expect(session.update(content: completed, isFinal: false))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(
            session.renderItems.map(\.markdown).joined()
                .contains("后文立即显示。")
        )
    }

    @Test
    func nativePendingMathOwnerMatchesEscapedOpenersAndStopsAtMarkdownBoundaries() {
        let doubleEscaped = AssistantStreamingMarkdownRenderSession
            .pendingMathPresentation(in: #"\\(w \in \mathbb{R}^p"#)
        #expect(doubleEscaped?.kind == .inline)
        #expect(doubleEscaped?.latex == #"w \in \mathbb{R}^p"#)

        #expect(
            AssistantStreamingMarkdownRenderSession
                .pendingMathPresentation(in: "\\(w\n### 后续标题") == nil
        )
        #expect(
            AssistantStreamingMarkdownRenderSession.pendingMathPresentation(
                in: "\\[\nw^T S w = \\lambda\n\n### 后续标题"
            ) == nil
        )
    }

    @MainActor
    @Test
    func closedFormulaPromotionNeverWaitsForBackgroundRenderCache() {
        let prefix = "对任意单位向量 "
        let source = prefix
            + #"\(u \in \mathbb{R}^p\)，满足 \(\lVert u\rVert_2=1\)，随后继续推导。"#
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )
        let didChange = session.scheduleUpdate(
            content: source,
            isFinal: false
        )

        // Cache warming is optional acceleration. It must never own the
        // visibility decision for a closer or the prose that follows it.
        #expect(didChange)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(
            session.renderItems.map(\.markdown).joined()
                .contains("随后继续推导")
        )
    }

    @MainActor
    @Test
    func eagerProjectionHoldsAnIncompleteInlineFormulaUntilItsCloser() throws {
        let prefix = "方差为 "
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let textModel = try #require(block.stableText)

        let growingRevisionChanged = session.scheduleUpdate(
            content: prefix + #"\(w^T S"#,
            isFinal: false
        )
        #expect(!growingRevisionChanged)
        #expect(session.pendingLiteralTail == #"\(w^T S"#)
        let firstPending = session.pendingMathPresentation
        #expect(firstPending?.kind == .inline)
        #expect(firstPending?.latex == "w^T S")
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.renderBlocks.first === block)
        #expect(block.stableText === textModel)
        #expect(!textModel.attributedText.string.contains("…"))
        #expect(!session.renderItems.map(\.markdown).joined().contains("w^T S"))

        let growingBodyChangedVisibility = session.scheduleUpdate(
            content: prefix + #"\(w^T S w"#,
            isFinal: false
        )
        #expect(!growingBodyChangedVisibility)
        #expect(session.pendingLiteralTail == #"\(w^T S w"#)
        #expect(session.pendingMathPresentation?.latex == "w^T S w")
        #expect(!session.renderItems.map(\.markdown).joined().contains("w^T S"))
        let completed = prefix + #"\(w^T S w\) 后续正文"#
        let completedRevisionChanged = session.scheduleUpdate(
            content: completed,
            isFinal: false
        )
        #expect(completedRevisionChanged)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(session.renderBlocks.first === block)
        #expect(block.stableText === textModel)
        #expect(!textModel.attributedText.string.contains("…"))
        #expect(
            session.renderItems.map(\.markdown).joined(separator: "\n")
                .contains(#"\(w^T S w\) 后续正文"#)
        )
    }

    @MainActor
    @Test
    func streamingInlineFormulaPaintsNothingUntilItsCloser() throws {
        let prefix = "对于单位向量 "
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let textModel = try #require(block.stableText)
        let revisions = [
            prefix + #"\(w"#,
            prefix + #"\(w \in"#,
            prefix + #"\(w \in \mathbb{R}^p"#,
            prefix + #"\(w \in \mathbb{R}^p ("#,
            // A provider chunk may end halfway through a TeX control word;
            // it is held like every other unclosed revision.
            prefix + #"\(w \in \mathbb{R}^p (\l"#,
            prefix + #"\(w \in \mathbb{R}^p (\lVert w"#,
            prefix + #"\(w \in \mathbb{R}^p (\lVert w\rVert_2=1"#
        ]

        for revision in revisions {
            _ = session.update(content: revision, isFinal: false)
            #expect(session.renderBlocks.first === block)
            #expect(block.stableText === textModel)

            var attachmentCount = 0
            textModel.attributedText.enumerateAttribute(
                .attachment,
                in: NSRange(
                    location: 0,
                    length: textModel.attributedText.length
                )
            ) { value, _, _ in
                if value is NSTextAttachment { attachmentCount += 1 }
            }
            #expect(attachmentCount == 0)
            #expect(!textModel.attributedText.string.contains("\\"))
            #expect(!textModel.attributedText.string.contains("…"))
        }

        let completed = prefix
            + #"\(w \in \mathbb{R}^p (\lVert w\rVert_2=1)\)，后文继续。"#
        #expect(session.update(content: completed, isFinal: false))
        #expect(session.renderBlocks.first === block)
        #expect(block.stableText === textModel)
        #expect(textModel.attributedText.string.contains("\u{FFFC}，后文继续。"))
        #expect(!textModel.attributedText.string.contains("\\"))
    }

    @Test
    func singleOwnerPreviewAdvancesExactSourceAndClosesOnlyPresentation() {
        // Only a display formula is previewed; an unclosed inline formula
        // holds the source cursor at its opener.
        let inlineSource = #"满足 \(w_1 \in \mathbb{R}^{p}"#
        let inline = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: inlineSource,
                isFinal: false
        )
        #expect(inline.transport == "满足 ")
        #expect(inline.presentation == "满足")

        let displaySource = #"公式：\[X^T X"#
        let display = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: displaySource,
                isFinal: false
        )
        #expect(display.transport == displaySource)
        #expect(display.presentation.contains(#"\["#))
        #expect(display.presentation.contains(#"\]"#))
        #expect(display.presentation.contains("X^T X"))

        let dollarSource = "方差为 $w^T S"
        let dollar = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: dollarSource,
                isFinal: false
        )
        #expect(dollar.transport == "方差为 ")
        #expect(dollar.presentation == "方差为")
    }

    @Test
    func explicitSlashMathIsHeldUntilItsCloser() {
        // From the empty opener to the last body token nothing of the
        // formula is painted; the prose before it stays as it was.
        let revisions = [
            #"满足 \("#,
            #"满足 \(w"#,
            #"满足 \(w_1 \in"#,
            #"满足 \(w_1 \in \mathbb{R}^{p}"#,
        ]
        for revision in revisions {
            let committed = AssistantStreamingMarkdownSourceCommitter
                .singleOwnerLiveCommittedSource(
                    of: revision,
                    isFinal: false
            )

            #expect(committed.transport == "满足 ", "\(revision)")
            #expect(committed.presentation == "满足", "\(revision)")
        }

        let completed = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: #"满足 \(w_1 \in \mathbb{R}^{p}\) 后文"#,
                isFinal: false
            )
        #expect(completed.transport == #"满足 \(w_1 \in \mathbb{R}^{p}\) 后文"#)
        #expect(completed.presentation.contains(#"\(w_1 \in \mathbb{R}^{p}\)"#))
        #expect(completed.presentation.hasSuffix("后文"))
    }

    @Test
    func casesRowSpacingNeverClosesTheOuterDisplayFormulaEarly() {
        let prefix = "- 无穷限 p-积分：\n\n"
        let partial = prefix + #"""
        \[
        \int_1^{+\infty}\frac{1}{x^p}\,dx =
        \begin{cases}
        收敛, & p > 1 \\[4pt]
        发散, & p
        """#
        let pending = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: partial,
                isFinal: false
            )

        // The unfinished formula advances with the source and is painted by
        // the single rich owner as one closed copy. Inside the open `cases`,
        // the Chinese branch labels and the `\\[4pt]` row spacing are rows of
        // the formula, never a prose boundary that closes it after
        // `\begin{cases}` and leaves the rest as raw TeX.
        #expect(pending.transport == partial)
        #expect(pending.presentation.contains(#"\\[4pt]"#))
        #expect(pending.presentation.contains("发散, & p"))
        #expect(pending.presentation.hasSuffix(#"\end{cases}\]"#))
        #expect(!pending.presentation.contains(#"\begin{cases} \]"#))

        let completed = partial + #"""
         \le 1
        \end{cases}
        \]
        """#
        let closed = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: completed,
                isFinal: false
            )

        #expect(closed.transport == completed)
        #expect(closed.presentation.contains(#"\begin{cases}"#))
        #expect(closed.presentation.contains(#"\\[4pt]"#))
        #expect(closed.presentation.contains(#"\end{cases}"#))
    }

    @MainActor
    @Test
    func consecutiveDisplayFormulasStreamWithoutAPlaceholder() {
        let prefix = "将数据按列排列成矩阵："
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )

        let firstPending = prefix + "\n\n\\[\nX = [x_1, x_2"
        _ = session.scheduleUpdate(content: firstPending, isFinal: false)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.kind == .display)
        #expect(session.pendingMathPresentation?.latex.contains("x_2") == true)
        #expect(!session.renderItems.map(\.markdown).joined().contains("…"))

        // The closed preview already showed `[x_1, x_2]`, so the real closer
        // need not change anything visible; it must only settle the owner.
        let firstClosed = prefix + "\n\n\\[\nX = [x_1, x_2]\n\\]"
        _ = session.scheduleUpdate(content: firstClosed, isFinal: false)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(session.renderItems.map(\.markdown).joined().contains("X ="))

        let secondPending = firstClosed + "\n\n继续推导：\n\n\\[\nZ = XW"
        _ = session.scheduleUpdate(content: secondPending, isFinal: false)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.kind == .display)
        #expect(session.pendingMathPresentation?.latex.contains("Z = XW") == true)
        #expect(!session.renderItems.map(\.markdown).joined().contains("…"))

        let secondClosed = secondPending + "\n\\]"
        #expect(session.scheduleUpdate(content: secondClosed, isFinal: false))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        let visibleSource = session.renderItems.map(\.markdown)
            .joined(separator: "\n\n")
        #expect(visibleSource.contains("X ="))
        #expect(visibleSource.contains("Z = XW"))
        #expect(!visibleSource.contains("…"))
    }

    @Test
    func pendingMathPlaceholderCoalescesOnlyAtATextOwner() {
        #expect(
            AssistantPendingMathPlaceholderLayout.shouldCoalesce(
                displayableTail: "…",
                lastBlockHasTextOwner: true
            )
        )
        #expect(
            !AssistantPendingMathPlaceholderLayout.shouldCoalesce(
                displayableTail: "…",
                lastBlockHasTextOwner: false
            )
        )
        #expect(
            AssistantPendingMathPlaceholderLayout.shouldCoalesce(
                displayableTail: "普通文字 …",
                lastBlockHasTextOwner: true
            )
        )
        #expect(
            !AssistantPendingMathPlaceholderLayout.shouldCoalesce(
                displayableTail: "第一行\n第二行 …",
                lastBlockHasTextOwner: true
            )
        )
        #expect(
            AssistantPendingMathPlaceholderLayout.trailingLiteralText(
                "…",
                after: "矩阵为："
            ) == " …"
        )
        #expect(
            AssistantPendingMathPlaceholderLayout.trailingLiteralText(
                "（w ∈ ℝᵖ …",
                after: "单位向量"
            ) == "（w ∈ ℝᵖ …"
        )
    }

    @Test
    func ordinaryMutableTailSyntaxNeverFreezesThePresentationCursor() {
        // An unfinished strong or code span is shown whole, with its closer
        // added to the presentation copy only, so it is drawn in its final
        // style from the first character.
        let revisions: [(source: String, closers: String)] = [
            ("C++ 是一门 **通用、编译型", "**"),
            ("This is _ital", ""),
            ("运行 `std::vector", "`"),
            ("- **项目", "**"),
            // A table row's last cell is closed too (2026-10-09 library
            // scan: `| **Com` showed stars, `` | `Si `` turned into code).
            ("| 名称 | **内容", "**"),
            ("| 名称 | `代码", "`"),
            (#"说明 X = \begin{bmatrix}x_1"#, ""),
            (#"特征为 \mathbf{u"#, ""),
            (#"寻找 w \in \mathbb{R}^{d}（满足"#, ""),
        ]

        for (revision, closers) in revisions {
            let committed = AssistantStreamingMarkdownSourceCommitter
                .singleOwnerLiveCommittedSource(
                    of: revision,
                    isFinal: false
                )

            // The Latin word at the end waits (withoutHeldWord); the rest
            // streams.
            let shown = Self.withoutHeldWord(revision)
            #expect(committed.transport == shown)
            #expect(committed.presentation == shown.trimmingCharacters(in: .whitespaces) + closers)
        }
        // An unclosed `[` is closed as a link in the presentation copy only;
        // the link text streams (closingUnfinishedLink).
        let pending = AssistantStreamingMarkdownSourceCommitter.pendingLinkDestination
        for (source, presentation) in [
            ("查看 [链接", "查看 [链接](\(pending))"),
            ("见[[注", "见[[注]](\(pending))"),
            // `4` waits as a word, and its brackets with it.
            ("见[[4", "见"),
            ("见[[4]](https://x.c", "见[[4]](\(pending))"),
            ("代码 `a[i", "代码 `a[i`"),
            ("图 ![示意", "图 ![示意"),
        ] {
            let link = AssistantStreamingMarkdownSourceCommitter
                .singleOwnerLiveCommittedSource(of: source, isFinal: false)
            #expect(link.presentation == presentation, "\(source)")
        }
    }

    @Test
    func explicitUnclosedDisplayMathAdvancesTheRichCursorWithAClosedCopy() {
        let source = "协方差为\n\n" + #"\[C = \frac{1}{n"#
        let committed = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: source,
                isFinal: false
        )

        // The exact source advances; only the presentation copy is closed,
        // including the group the provider has not finished yet. An inline
        // formula gets no copy (explicitSlashMathIsHeldUntilItsCloser).
        #expect(committed.transport == source)
        #expect(committed.presentation.hasSuffix(#"\[C = \frac{1}{n}\]"#))
    }

    @MainActor
    @Test
    func eagerProjectionStreamsPlainParenthesisWithoutTreatingItAsMath() {
        let source = "寻找单位向量 w（满足条件）(继续说明"
        let session = AssistantStreamingMarkdownRenderSession(
            content: "寻找单位向量 w",
            isFinal: false
        )

        let didChange = session.scheduleUpdate(
            content: source,
            isFinal: false
        )

        #expect(didChange)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        // The parentheses stay prose. `w` itself is typeset as a variable on
        // purpose: `单位向量` gives it a mathematical role, which is exactly
        // what semanticMathSymbolRanges promotes (`主成分为 U`, `d 个奇异值`).
        #expect(
            session.renderItems.map(\.markdown).joined()
                == #"寻找单位向量 \(w\)（满足条件）(继续说明"#
        )
    }

    @Test
    func undelimitedInlineFormulaStreamsAsTypedAndIsTypesetAtFinalization() {
        let liveSource = "我们寻找一个单位方向向量 w_1 \\in \\mathbb{R}^d（即"
        let finalSource = liveSource + "满足单位范数约束），随后继续推导。"

        let live = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: liveSource,
                isFinal: false
            )
        let final = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: finalSource,
                isFinal: true
            )

        // Delimiter-free TeX never holds the live cursor (committedPrefix,
        // holding it froze the answer, then released a burst). It
        // streams as typed; terminal normalization then typesets the
        // high-confidence span, and the parenthesised prose stays prose.
        #expect(live.transport == liveSource)
        #expect(final.transport.hasPrefix(live.transport))
        #expect(final.presentation.contains(#"\(w_1 \in \mathbb{R}^d\)"#))
        #expect(final.presentation.hasSuffix("（即满足单位范数约束），随后继续推导。"))
    }

    @MainActor
    @Test
    func eagerProjectionPublishesEachIncompleteFormulaRevisionToNativeOwner() {
        let prefix = "协方差为 "
        let revisions = [
            prefix + "$",
            prefix + "$\\",
            prefix + "$C",
            prefix + "$C = \\frac",
            prefix + "$C = \\frac{1}{n - 1}",
        ]
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )

        var previousVisible = session.renderItems.map(\.markdown).joined()
        for revision in revisions {
            let didChange = session.scheduleUpdate(
                content: revision,
                isFinal: false
            )
            let visible = session.renderItems.map(\.markdown).joined()

            // The unclosed formula is held: no `$` or raw TeX shows, and a
            // revision reports a change exactly when the screen moved.
            #expect(visible.hasPrefix(prefix.trimmingCharacters(in: .whitespaces)))
            #expect(visible.filter { $0 == "$" }.count.isMultiple(of: 2))
            #expect(didChange == (visible != previousVisible))
            let suffix = String(revision.dropFirst(prefix.count))
            let pendingMath = AssistantStreamingMarkdownRenderSession
                .pendingMathPresentation(
                    in: suffix,
                    ownerUTF16Offset: prefix.utf16.count
                )
            #expect(session.pendingLiteralTail == suffix)
            #expect(session.displayablePendingLiteralTail.isEmpty)
            #expect(session.pendingMathPresentation == pendingMath)
            previousVisible = visible
        }
        #expect(session.renderItems.map(\.markdown).joined() == "协方差为")

        let completed = prefix + "$C = \\frac{1}{n - 1} X^T X$ 后文"
        let didCommit = session.scheduleUpdate(
            content: completed,
            isFinal: false
        )
        let visible = session.renderItems.map(\.markdown).joined()

        #expect(didCommit)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(visible.contains("$C = \\frac{1}{n - 1} X^T X$"))
        #expect(visible.hasSuffix("后文"))
    }

    @Test
    func inlineFormulaPreviewNeverConsumesFollowingMarkdownBlocks() {
        let pending = #"""
        $

        w_k = \argmax_{\lVert w\rVert=1} w^T S w

        ---

        ### 6. 与奇异值分解（SVD）的联系
        """#

        let preview = AssistantStreamingMarkdownRenderSession
            .eagerLiteralPreview(in: pending)

        #expect(preview.isEmpty)
        #expect(!preview.contains("---"))
        #expect(!preview.contains("###"))
        #expect(!preview.contains("SVD"))
    }

    @MainActor
    @Test
    func blankSeparatedDollarFormulaReleasesLaterFormattedMarkdown() throws {
        let prefix = "第 k 个主方向定义为 "
        let active = prefix + #"""
        $

        w_k = \argmax_{\lVert w\rVert=1} w^T S w
        """#
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )

        #expect(!session.update(content: active, isFinal: false))
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(!session.displayablePendingLiteralTail.contains("w_k"))

        let sealed = active + #"""


        后续主方向保持正交。

        ---

        ### 6. 与奇异值分解（SVD）的联系

        中心化数据矩阵可进行 SVD。
        """#
        #expect(session.update(content: sealed, isFinal: false))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)

        let sections = session.renderItems.flatMap { item in
            AssistantMarkdownPipeline.renderSections(
                from: item.markdown,
                usesCompletionLayout: false,
                presentationMode: item.presentationMode,
                parseEngine: item.parseEngine
            )
        }
        let formulas = sections.compactMap { section -> String? in
            guard case .displayMath(let latex, _) = section else { return nil }
            return latex
        }
        let visibleText = sections.compactMap { section -> String? in
            guard case .text(let attributedText) = section else { return nil }
            return attributedText.string
        }.joined(separator: "\n")

        #expect(formulas.count == 1)
        #expect(formulas.first?.contains(#"\argmax"#) == true)
        #expect(sections.contains { section in
            if case .divider = section { return true }
            return false
        })
        #expect(visibleText.contains("与奇异值分解（SVD）的联系"))
        #expect(!visibleText.contains("###"))
        #expect(!visibleText.contains("---"))
    }

    @MainActor
    @Test
    func parenthesizedInlineMathCannotCloseAcrossMarkdownBlocks() {
        let source = #"""
        前文 \(w \in \mathbb{R}^{p}

        ---

        ### 后续标题

        后续正文 \)
        """#
        let committed = AssistantStreamingMarkdownSourceCommitter
            .singleOwnerLiveCommittedSource(
                of: source,
                isFinal: false
            )
        let protected = AssistantMarkdownTransportNormalizer
            .protectMathDelimiters(committed.presentation)
        let session = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: false
        )
        let sections = session.renderItems.flatMap { item in
            AssistantMarkdownPipeline.renderSections(
                from: item.markdown,
                usesCompletionLayout: false,
                presentationMode: item.presentationMode,
                parseEngine: item.parseEngine
            )
        }
        let visibleText = sections.compactMap { section -> String? in
            guard case .text(let attributedText) = section else { return nil }
            return attributedText.string
        }.joined(separator: "\n")

        #expect(committed.transport == source)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(!protected.contains(AssistantMarkdownTransportNormalizer.mathOpenMarker))
        #expect(sections.contains { section in
            if case .divider = section { return true }
            return false
        })
        #expect(visibleText.contains("后续标题"))
        #expect(visibleText.contains("后续正文"))
        #expect(!visibleText.contains("###"))
        #expect(!visibleText.contains("---"))
    }

    @MainActor
    @Test
    func delayedDisplayCloserCannotConsumeALaterMarkdownSection() {
        let bracketSource = #"""
        \[
        w_k = \argmax_{\lVert w\rVert=1} w^T S w

        ---

        ### 后续标题

        后续正文。

        \]
        """#
        let dollarSource = #"""
        $$
        w_k = \argmax_{\lVert w\rVert=1} w^T S w

        ---

        ### 后续标题

        后续正文。

        $$
        """#

        for source in [bracketSource, dollarSource] {
            let normalized = AssistantMarkdownTransportNormalizer
                .normalizePreservingMarkdownDelimiters(source)
            let sections = AssistantMarkdownPipeline.renderSections(
                from: normalized,
                usesCompletionLayout: false,
                presentationMode: .completed
            )
            let formulas = sections.compactMap { section -> String? in
                guard case .displayMath(let latex, _) = section else { return nil }
                return latex
            }
            let visibleText = sections.compactMap { section -> String? in
                guard case .text(let attributedText) = section else { return nil }
                return attributedText.string
            }.joined(separator: "\n")

            #expect(formulas.count == 1)
            #expect(formulas.first?.contains(#"\argmax"#) == true)
            #expect(sections.contains { section in
                if case .divider = section { return true }
                return false
            })
            #expect(visibleText.contains("后续标题"))
            #expect(visibleText.contains("后续正文"))
            #expect(!visibleText.contains("###"))
            #expect(!visibleText.contains("---"))

            // Streamed, the section is painted before the late closer
            // arrives. Pulling it into the formula then would be a revision
            // of painted blocks, which the ledger rejects -- a frozen answer.
            let characters = Array(source)
            let session = AssistantStreamingMarkdownRenderSession(
                content: String(characters.prefix(8)),
                isFinal: false
            )
            var end = 8
            while end < characters.count {
                end = min(characters.count, end + 8)
                _ = session.update(
                    content: String(characters.prefix(end)),
                    isFinal: false
                )
                #expect(session.didAcceptLastLedgerRevision, "rejected at \(end)")
            }
            _ = session.update(content: source, isFinal: true)
            #expect(
                session.renderBlocks.map(\.markdown)
                    == AssistantStreamingMarkdownRenderSession(
                        content: source,
                        isFinal: true
                    ).renderBlocks.map(\.markdown)
            )
        }
    }

    @MainActor
    @Test
    func parenthesisFollowedByASecondInlineFormulaIsHeldUntilItsCloser() {
        let prefix = #"对于任意单位向量 \(w \in \mathbb{R}^p\)（"#
        let session = AssistantStreamingMarkdownRenderSession(
            content: prefix,
            isFinal: false
        )

        // The second formula is recognised after the full-width parenthesis
        // and held: nothing on screen changes until its closer.
        let first = prefix + #"\(\lVert w"#
        #expect(!session.update(content: first, isFinal: false))
        #expect(session.pendingLiteralTail == #"\(\lVert w"#)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.latex == #"\lVert w"#)

        let second = first + #"\rVert_2=1"#
        #expect(!session.update(content: second, isFinal: false))
        #expect(session.pendingMathPresentation?.latex.contains("1") == true)

        let completed = second + #"\)，后续正文立即显示。"#
        #expect(session.update(content: completed, isFinal: false))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(
            session.renderItems.map(\.markdown).joined()
                .contains("后续正文立即显示。")
        )
    }

    @MainActor
    @Test
    func eagerProjectionNeverClaimsBytesMissingFromBothVisibleLanes() {
        let revisions = [
            "前文 ",
            #"前文 \(w"#,
            #"前文 \(w \in \mathbb{R}^{p}"#,
            #"前文 \(w \in \mathbb{R}^{p}\) 后文"#,
            #"前文 \(w \in \mathbb{R}^{p}\) 后文 $C"#,
            #"前文 \(w \in \mathbb{R}^{p}\) 后文 $C = X^T X$ 完成"#,
        ]
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )

        for revision in revisions {
            _ = session.scheduleUpdate(content: revision, isFinal: false)
            let committed = AssistantStreamingMarkdownSourceCommitter
                .singleOwnerLiveCommittedSource(
                    of: revision,
                    isFinal: false
                )

            // No byte may be lost from session state. The exact unsafe suffix
            // is always a suffix of the source; either the rich cursor owns it
            // through a closed presentation copy (and has reached the end), or
            // it is still held and the two lanes partition the source.
            #expect(revision.hasSuffix(session.pendingLiteralTail))
            #expect(
                committed.transport == revision
                    || committed.transport + session.pendingLiteralTail == revision
            )
            if let pendingMath = AssistantStreamingMarkdownRenderSession
                .pendingMathPresentation(
                    in: session.pendingLiteralTail,
                    ownerUTF16Offset: revision.utf16.count
                        - session.pendingLiteralTail.utf16.count
                ) {
                #expect(session.pendingMathPresentation == pendingMath)
                #expect(session.displayablePendingLiteralTail.isEmpty)
            } else {
                #expect(
                    session.displayablePendingLiteralTail
                        == AssistantStreamingMarkdownRenderSession
                            .eagerLiteralPreview(in: session.pendingLiteralTail)
                )
            }
        }

        let finalRevision = revisions.last ?? ""
        _ = session.scheduleUpdate(content: finalRevision, isFinal: true)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
    }

    @Test
    func liveProjectionNeverStopsBeforeAnIncompleteMathCondition() {
        let revisions = [
            #"寻找单位向量 \(w_1 \in \mathbb{R}^d\)（"#,
            #"寻找单位向量 \(w_1 \in \mathbb{R}^d\)（\|"#,
            #"寻找单位向量 \(w_1 \in \mathbb{R}^d\)（\|w_1"#,
            #"寻找单位向量 \(w_1 \in \mathbb{R}^d\)（\|w_1\|_2"#,
            #"寻找单位向量 \(w_1 \in \mathbb{R}^d\)（\|w_1\|_2 = 1"#,
        ]

        var previousPresentation = ""
        for revision in revisions {
            let committed = AssistantStreamingMarkdownSourceCommitter
                .singleOwnerLiveCommittedSource(
                    of: revision,
                    isFinal: false
                )

            #expect(committed.transport == Self.withoutHeldWord(revision))
            #expect(!committed.presentation.isEmpty)
            #expect(
                previousPresentation.isEmpty
                    || AssistantStreamingMarkdownSourceCommitter
                        .isBoundedMutableTailRevision(
                            from: previousPresentation,
                            to: committed.presentation
                        )
            )
            previousPresentation = committed.presentation
        }

        #expect(previousPresentation.contains("w_1"))
        #expect(previousPresentation.contains("1"))
    }

    @Test
    func literalFallbackAllowsOrdinaryPunctuationAndStopsAtTeX() {
        #expect(
            AssistantStreamingMarkdownRenderSession
                .literalFallbackSafePrefix(in: "普通文字（继续）")
                == "普通文字（继续）"
        )
        #expect(
            AssistantStreamingMarkdownRenderSession
                .literalFallbackSafePrefix(in: #"方差为 \(w^T S w\)"#)
                == "方差为 "
        )
    }

    @Test
    func trailingSingleDollarAndActiveNextLineRemainPrivateUntilFormulaSeals() {
        let prefix = "且主成分为 "
        let growing = prefix + "$\nZ = U_k D"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: growing,
                isFinal: false
            ) == prefix
        )

        let sealed = growing + "_k\n后续正文。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )
        let visible = AssistantMarkdownPipeline.visibleText(from: sealed)
        #expect(!visible.contains("$"))
        #expect(visible.contains("Z = Uₖ Dₖ"))
        #expect(visible.contains("后续正文。"))
    }

    @MainActor
    @Test
    func growingOrderedListStreamsThroughStableAppendOnlyRows() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "1. 第一项",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let orderedList = try #require(block.stableOrderedList)
        let firstItem = try #require(orderedList.items.first)

        session.update(
            content: "1. 第一项继续\n2. 第二项",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableOrderedList === orderedList)
        #expect(orderedList.items.first === firstItem)
        #expect(firstItem.content.attributedText.string == "第一项继续")
        #expect(orderedList.items.count == 2)
    }

    @MainActor
    @Test
    func growingQuoteStreamsThroughStableAppendOnlyLines() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "> 第一行",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let quote = try #require(block.stableQuote)
        let firstLine = try #require(quote.lines.first)

        session.update(
            content: "> 第一行继续\n> 第二行",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableQuote === quote)
        #expect(quote.lines.first === firstLine)
        // CommonMark represents consecutive quote source rows as one soft-
        // wrapped paragraph. The stable quote row still grows append-only.
        #expect(firstLine.content.attributedText.string == "第一行继续\n第二行")
        #expect(quote.lines.count == 1)
    }

    @MainActor
    @Test
    func growingFenceStreamsCodeWithoutWaitingForItsCloser() throws {
        let initial = """
        ```swift
        let value = 1
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let code = try #require(block.stableCode)

        #expect(code.language == "swift")
        #expect(code.code.contains("let value = 1"))

        session.update(
            content: initial + "\nlet next = value + 1",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableCode === code)
        #expect(code.code.contains("let next = value + 1"))

        session.update(
            content: initial + "\nlet next = value + 1\n```",
            isFinal: false
        )
        #expect(session.renderBlocks.first === block)
        #expect(block.stableCode === code)
        #expect(code.code.contains("let next = value + 1"))

        session.update(
            content: initial + "\nlet next = value + 1\n```\n后续说明。",
            isFinal: false
        )
        #expect(session.renderBlocks.first === block)
        #expect(block.stableCode === code)
        #expect(session.renderBlocks.count == 2)
        #expect(
            session.renderBlocks.last?.stableText?.attributedText.string
                == "后续说明。"
        )
    }

    @MainActor
    @Test
    func codeFenceThatBecomesVisibleBeforeItsBodyStillAppendsTheBody() throws {
        let opener = "示例代码（C++17 风格）\n\n```cpp"
        let session = AssistantStreamingMarkdownRenderSession(
            content: opener,
            isFinal: false
        )
        #expect(session.renderBlocks.count == 1)
        #expect(session.renderBlocks.allSatisfy { $0.stableCode == nil })

        let body = """

        #include <iostream>

        int main() {
            std::cout << "Hello";
            return 0;
        }
        """
        session.update(content: opener + body, isFinal: false)

        let codeBlock = try #require(session.renderBlocks.last)
        let code = try #require(codeBlock.stableCode)
        #expect(codeBlock.stableCode === code)
        #expect(code.code.contains("#include <iostream>"))
        #expect(code.code.contains("return 0;"))

        session.update(
            content: opener + body + "\n```\n\n学习建议",
            isFinal: true
        )

        #expect(code.code.contains("#include <iostream>"))
        #expect(code.code.contains("return 0;"))
        #expect(
            session.renderBlocks.last?.stableText?.attributedText.string
                == "学习建议"
        )
    }

    @MainActor
    @Test
    func terminalEmptyCodeFenceDoesNotCreateAButtonOnlyCard() {
        let content = """
        示例代码（C++17 风格）

        ```cpp
        ```

        学习建议
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: true
        )

        #expect(session.renderBlocks.allSatisfy { $0.stableCode == nil })
        let visibleText = session.renderBlocks.compactMap { block in
            block.stableText?.attributedText.string
        }
        #expect(visibleText.contains("学习建议"))
    }

    @MainActor
    @Test
    func renderSessionHoldsIncompleteInlineMathInTheSameBlock() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "解释率为 ",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)

        let hiddenMathChangedVisibility = session.update(
            content: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}"#,
            isFinal: false
        )
        #expect(!hiddenMathChangedVisibility)
        // The prose block keeps only its prose; the unsafe exact source is
        // kept alongside for diagnostics only.
        #expect(block.markdown == "解释率为")
        #expect(
            session.pendingLiteralTail
                == #"\(\frac{\lambda_i}{\sum_{j=1}"#
        )
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation?.kind == .inline)
        #expect(
            session.pendingMathPresentation?.latex
                == #"\frac{\lambda_i}{\sum_{j=1}"#
        )

        let closedMathChangedVisibility = session.update(
            content: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}\)"#,
            isFinal: false
        )
        let followingProseChangedVisibility = session.update(
            content: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}\)，后文立即可见"#,
            isFinal: false
        )

        #expect(closedMathChangedVisibility)
        #expect(followingProseChangedVisibility)
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)
        #expect(session.pendingMathPresentation == nil)
        #expect(session.renderBlocks.first === block)
        #expect(block.markdown.contains("后文立即可见"))
        #expect(block.stableText?.attributedText.string.contains("后文立即可见") == true)
    }

    @MainActor
    @Test
    func stableTextRejectsANonPrefixParserRevisionEvenAtTerminalHandoff() {
        let model = AssistantStreamingMarkdownTextModel(
            attributedText: NSAttributedString(string: "已经显示的前缀")
        )
        let revised = NSAttributedString(string: "最终规范化后的完整内容")

        #expect(!model.update(with: revised))
        #expect(model.attributedText.string == "已经显示的前缀")
        #expect(!model.update(with: revised))
        #expect(model.attributedText.string == "已经显示的前缀")
    }

    @MainActor
    @Test
    func nonPrefixTransportCorrectionCannotReplaceAVisibleGeneration() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "旧版本内容。",
            isFinal: false
        )
        let oldBlock = try #require(session.renderBlocks.first)
        let oldID = oldBlock.id

        let didChange = session.update(
            content: "服务端修订后的完整内容。",
            isFinal: false
        )
        let revisedBlock = try #require(session.renderBlocks.first)

        #expect(!didChange)
        #expect(revisedBlock === oldBlock)
        #expect(revisedBlock.id == oldID)
        #expect(revisedBlock.markdown == "旧版本内容。")
        #expect(
            revisedBlock.stableText?.attributedText.string
                == "旧版本内容。"
        )
    }

    @MainActor
    @Test
    func visibleBlockKeepsItsParseEngineWhenLaterSourceWouldChangeTheRouter() throws {
        let initial = "- 第一项"
        let revised = "- 第一项\n延续说明。\n\n下一段"
        let expectedVisibleList = "- 第一项\n延续说明。"
        #expect(AssistantMarkdownParseRouter.parse(initial).engine == .gfm)
        #expect(AssistantMarkdownParseRouter.parse(revised).engine == .legacy)

        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        #expect(block.parseEngine == .gfm)

        session.update(content: revised, isFinal: false)

        #expect(session.renderBlocks.first === block)
        #expect(block.parseEngine == .gfm)
        #expect(block.markdown == expectedVisibleList)
        #expect(
            block.stableUnorderedList?.items.first?.content.string
                .contains("延续说明。") == true
        )
    }

    @MainActor
    @Test
    func textKitStreamingLayoutFreezesCompletedVisualLines() throws {
        let initial = NSAttributedString(
            string: "C++ 是一种通用编程语言，由 Bjarne Stroustrup"
        )
        let firstUpdate = NSAttributedString(
            string: "C++ 是一种通用编程语言，由 Bjarne Stroustrup 于贝尔实验室开始设计"
        )
        let secondUpdate = NSAttributedString(
            string: "C++ 是一种通用编程语言，由 Bjarne Stroustrup 于贝尔实验室开始设计并实现。"
        )
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: initial
        )
        coordinator.observe(textView)
        coordinator.installInitialSource(initial)
        let width: CGFloat = 150
        let initialHeight = AssistantMarkdownTextViewUpdater.fittingHeight(
            for: textView,
            width: width
        )
        coordinator.recordMeasurement(width: width, height: initialHeight)

        AssistantMarkdownTextViewUpdater.apply(
            firstUpdate,
            to: textView,
            coordinator: coordinator
        )
        let firstDisplay = textView.textStorage.string
        let lastFrozenBreak = try #require(firstDisplay.lastIndex(of: "\u{2028}"))
        let frozenPrefix = String(firstDisplay[...lastFrozenBreak])

        AssistantMarkdownTextViewUpdater.apply(
            secondUpdate,
            to: textView,
            coordinator: coordinator
        )

        #expect(textView.textStorage.string.hasPrefix(frozenPrefix))
        #expect(
            textView.textStorage.string.replacingOccurrences(of: "\u{2028}", with: "")
                == secondUpdate.string
        )
    }

    @MainActor
    @Test
    func appendAfterInlineMathKeepsTheMountedAttachmentAndFrozenLines() throws {
        let prefix: [AssistantMarkdownInline] = [
            .strong("埃尔米特性（Hermitian）："),
            .text("在实数域中，"),
            .inlineMath(#"G^\top = G"#),
            .text("；在复数域中，"),
            .inlineMath(#"G^* = G"#),
            .text("。")
        ]
        let initial = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine(prefix)
        let firstUpdate = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine(prefix + [.text(" 后续文字继续流式传输")])
        let secondUpdate = AssistantMarkdownAttributedTextRenderer
            .renderListBodyLine(prefix + [.text(" 后续文字继续流式传输，并补充下一行。")])
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: initial
        )
        coordinator.observe(textView)
        coordinator.installInitialSource(initial)
        let width: CGFloat = 176
        coordinator.recordMeasurement(
            width: width,
            height: AssistantMarkdownTextViewUpdater.fittingHeight(
                for: textView,
                width: width
            )
        )

        AssistantMarkdownTextViewUpdater.apply(
            firstUpdate,
            to: textView,
            coordinator: coordinator
        )
        let firstAttachment: (NSAttributedString) -> NSTextAttachment? = { text in
            var result: NSTextAttachment?
            text.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: text.length)
            ) { value, _, stop in
                guard let attachment = value as? NSTextAttachment else { return }
                result = attachment
                stop.pointee = true
            }
            return result
        }
        let mountedAttachment = try #require(firstAttachment(textView.textStorage))
        let frozenDisplay = textView.textStorage.string
        #expect(frozenDisplay.contains("\u{2028}"))
        let editRecorder = AssistantTextStorageEditRecorder()
        textView.textStorage.delegate = editRecorder

        AssistantMarkdownTextViewUpdater.apply(
            secondUpdate,
            to: textView,
            coordinator: coordinator
        )

        let attachmentAfterAppend = try #require(
            firstAttachment(textView.textStorage)
        )
        #expect(attachmentAfterAppend === mountedAttachment)
        #expect(textView.textStorage.string.hasPrefix(frozenDisplay))
        #expect(!editRecorder.editedRanges.isEmpty)
        #expect(
            !editRecorder.editedRanges.contains { range in
                NSIntersectionRange(
                    range,
                    NSRange(location: 0, length: initial.length)
                ).length > 0
            }
        )
        #expect(
            textView.textStorage.string.replacingOccurrences(of: "\u{2028}", with: "")
                == secondUpdate.string
        )
    }

    @MainActor
    @Test
    func literalTailUpdatesInPlaceAcrossAppendAndPrefixPromotion() {
        let initial = AssistantMarkdownAttributedTextRenderer.renderLiteralBody(
            "第一段("
        )
        let appended = AssistantMarkdownAttributedTextRenderer.renderLiteralBody(
            "第一段(继续增长"
        )
        let promotedRemainder = AssistantMarkdownAttributedTextRenderer
            .renderLiteralBody("第二段(")
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener(),
            updatePolicy: .replaceableLiteralTail
        )
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: initial
        )
        let identity = ObjectIdentifier(textView)
        coordinator.observe(textView)
        coordinator.installInitialSource(initial)
        coordinator.recordMeasurement(
            width: 180,
            height: AssistantMarkdownTextViewUpdater.fittingHeight(
                for: textView,
                width: 180
            )
        )

        AssistantMarkdownTextViewUpdater.apply(
            appended,
            to: textView,
            coordinator: coordinator,
            updatePolicy: .replaceableLiteralTail
        )
        #expect(ObjectIdentifier(textView) == identity)
        #expect(textView.textStorage.string == appended.string)
        #expect(!textView.textStorage.string.contains("\u{2028}"))

        AssistantMarkdownTextViewUpdater.apply(
            promotedRemainder,
            to: textView,
            coordinator: coordinator,
            updatePolicy: .replaceableLiteralTail
        )
        #expect(ObjectIdentifier(textView) == identity)
        #expect(textView.textStorage.string == promotedRemainder.string)
        #expect(coordinator.sourceAttributedText?.string == promotedRemainder.string)
    }

    @Test
    func literalTailUsesTheSameParagraphMetricsAsRichBodyText() throws {
        let literal = AssistantMarkdownAttributedTextRenderer
            .renderLiteralBody("正文")
        let rich = AssistantMarkdownAttributedTextRenderer
            .renderBodyLine([.text("正文")])
        let literalStyle = try #require(
            literal.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let richStyle = try #require(
            rich.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )

        #expect(literalStyle.lineSpacing == richStyle.lineSpacing)
        #expect(literalStyle.paragraphSpacing == richStyle.paragraphSpacing)
        #expect(literalStyle.paragraphSpacingBefore == richStyle.paragraphSpacingBefore)
        #expect(literalStyle.lineBreakMode == richStyle.lineBreakMode)
    }

    @MainActor
    @Test
    func renderSessionOnlyPublishesWhenInputExplicitlyAdvances() {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "第一段",
            isFinal: false
        )
        let initialItems = session.renderItems

        session.update(content: "第一段", isFinal: false)
        #expect(session.renderItems == initialItems)

        session.update(content: "第一段继续", isFinal: false)
        #expect(session.renderItems.count == initialItems.count)
        #expect(session.renderItems.first?.id == initialItems.first?.id)
        #expect(session.renderItems.first?.markdown == "第一段继续")
    }

    @MainActor
    @Test
    func renderSessionKeepsExistingBlockIdentityWhenTailIsAppended() {
        let session = AssistantStreamingMarkdownRenderSession(
            content: """
            已完成段落

            正在生成
            """,
            isFinal: false
        )
        let firstID = session.renderItems.first?.id

        session.update(
            content: """
            已完成段落

            正在生成更多内容
            """,
            isFinal: false
        )

        #expect(session.renderItems.first?.id == firstID)
    }

    @MainActor
    @Test
    func headingWithoutBlankLineDoesNotSwallowFollowingParagraph() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "## 总结",
            isFinal: false
        )
        let heading = try #require(session.renderBlocks.first)

        session.update(
            content: "## 总结\nC++ 兼具抽象能力与底层控制。",
            isFinal: false
        )

        #expect(session.renderBlocks.count == 2)
        #expect(session.renderBlocks.first === heading)
        #expect(session.renderBlocks.last?.stableText?.attributedText.string.contains("C++") == true)
    }

    @MainActor
    @Test
    func paragraphFollowedByListWithoutBlankLineKeepsBothStructuresVisible() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "### 学习曲线\nC++ 的常见挑战包括：",
            isFinal: false
        )
        let paragraph = try #require(session.renderBlocks.last)

        session.update(
            content: """
            ### 学习曲线
            C++ 的常见挑战包括：
            - 内存管理
            - 模板错误
            ### 总结
            """,
            isFinal: false
        )

        #expect(session.renderBlocks.count == 4)
        #expect(session.renderBlocks[1] === paragraph)
        #expect(paragraph.stableText?.attributedText.string.contains("常见挑战") == true)
        #expect(session.renderBlocks[2].stableUnorderedList?.items.count == 2)
        #expect(session.renderBlocks[3].stableText?.attributedText.string.contains("总结") == true)
    }

    @MainActor
    @Test
    func renderSessionOnlyUpdatesTheActiveReferenceBlock() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: """
            已完成段落

            正在生成
            """,
            isFinal: false
        )
        let frozenBlock = try #require(session.renderBlocks.first)
        let activeBlock = try #require(session.renderBlocks.last)

        session.update(
            content: """
            已完成段落

            正在生成更多内容
            """,
            isFinal: false
        )

        #expect(session.renderBlocks.first === frozenBlock)
        #expect(session.renderBlocks.last === activeBlock)
        #expect(frozenBlock.markdown == "已完成段落")
        #expect(activeBlock.markdown == "正在生成更多内容")
    }

    @MainActor
    @Test
    func streamingBoldBulletRefinesOnlyItsVisibleTail() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: """
            - **性能极致**：接近汇编速度
            - **控制力强**：
            """,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let bullet = try #require(list.items.first)

        #expect(bullet.lockedLabel == nil)
        guard case .bullet = bullet.lockedPresentation else {
            Issue.record("Markdown rows must keep their list container")
            return
        }
        #expect(bullet.content.string == "性能极致：接近汇编速度")

        session.update(
            content: """
            - **性能极致**：接近汇编速度，适合系统软件
            - **控制力强**：可以管理内存
            - **生态成熟**：
            """,
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.first === bullet)
        #expect(bullet.lockedLabel == nil)
        #expect(bullet.content.string == "性能极致：接近汇编速度，适合系统软件")
    }

    @MainActor
    @Test
    func streamingTableAppendsRowsWithoutReplacingVisibleCells() throws {
        let initial = """
        | 项目 | 说明 |
        | --- | --- |
        | A | 第一项 |
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let table = try #require(block.stableTable)
        let firstRow = try #require(table.rows.first)
        let firstValue = try #require(firstRow.fields.first?.value)

        session.update(
            content: initial + "\n| B | 第二项 |",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableTable === table)
        #expect(table.rows.first === firstRow)
        #expect(firstRow.fields.first?.value === firstValue)
        #expect(table.rows.count == 2)
        #expect(table.rows.last?.fields.first?.value.attributedText.string == "第二项")
    }

    @MainActor
    @Test
    func nonPrefixTableCellGrowthKeepsItsTextKitOwnerAndUpdatesTheTail() throws {
        let initial = """
        | 项目 | 说明 |
        | --- | --- |
        | A | 第一项 |
        """
        let revised = """
        | 项目 | 说明 |
        | --- | --- |
        | A | 第一项扩展 |
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let table = try #require(block.stableTable)
        let value = try #require(table.rows.first?.fields.first?.value)

        session.update(content: revised, isFinal: false)

        #expect(session.renderBlocks.first === block)
        #expect(block.stableTable === table)
        #expect(table.rows.first?.fields.first?.value === value)
        #expect(value.attributedText.string == "第一项扩展")
    }

    @MainActor
    @Test
    func boldLabelListStreamsEveryRowAsOneBulletFamily() throws {
        let initial = """
        - **Lambda 表达式：** 定义匿名函数对象。
        - 基于范围的 for 循环
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: initial,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let firstBullet = try #require(list.items.first)

        #expect(list.items.count == 2)
        #expect(list.items.allSatisfy { item in
            if case .bullet = item.lockedPresentation { return true }
            return false
        })

        session.update(
            content: initial + "\n- **统一初始化：** 使用花括号保持一致语法。",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.first === firstBullet)
        #expect(list.items.count == 3)
        #expect(list.items.allSatisfy { item in
            if case .bullet = item.lockedPresentation { return true }
            return false
        })
    }

    @MainActor
    @Test
    func stableStreamingListNeverRemovesAnAlreadyVisibleCard() throws {
        let first = AssistantUnorderedListRenderItem(
            content: NSAttributedString(string: "性能极致：接近汇编速度"),
            indentationLevel: 0,
            taskState: nil,
            presentation: .fieldCard(
                label: "性能极致",
                value: NSAttributedString(string: "接近汇编速度")
            )
        )
        let second = AssistantUnorderedListRenderItem(
            content: NSAttributedString(string: "控制力强：可以管理内存"),
            indentationLevel: 0,
            taskState: nil,
            presentation: .fieldCard(
                label: "控制力强",
                value: NSAttributedString(string: "可以管理内存")
            )
        )
        let list = AssistantStreamingUnorderedListModel(items: [first, second])
        let visibleSecondCard = try #require(list.items.last)

        list.update(with: [first])

        #expect(list.items.count == 2)
        #expect(list.items.last === visibleSecondCard)
    }

    /// 82 of 152 phone-corpus answers settled unlike their reopen at a
    /// 3-character step. Most had a bold-led list item one level too deep:
    /// `- *` parses as an item holding an empty nested item, the list model
    /// never drops an item it has shown, and the next item filled that
    /// phantom at level 1. The same symptom came from the legacy
    /// route counting two spaces per level (a four-space child at level 2).
    @MainActor
    @Test
    func streamedListsSettleAtTheLevelsTheirReopenShows() {
        let sources = [
            "- **Bybit is a crypto company.**\n- Cryptocurrency prices can be volatile.\n- Card availability varies.\n\n后文。\n",
            "- **面向对象**：支持类。  \n- **泛型编程**：模板。  \n- **底层访问**：内存。\n",
            "1. **第一步**：准备。\n2. **第二步**：执行。\n",
            "- **编程支持：** \n    - **编写代码：** 编写功能模块。\n    - **调试代码：** 分析原因。\n- **知识解答：** 提供总结。\n",
        ]
        for source in sources {
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            let characters = Array(source)
            for chunk in 1...3 {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                }
                session.update(content: source, isFinal: true)
                #expect(
                    session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                    "chunk \(chunk): \(source)"
                )
            }
        }
        #expect(AssistantMarkdownASTParseBuffer.nestingLevels([0, 2, 2, 0]) == [0, 1, 1, 0])
        #expect(AssistantMarkdownASTParseBuffer.nestingLevels([0, 4, 2, 0]) == [0, 1, 1, 0])
        #expect(AssistantMarkdownASTParseBuffer.nestingLevels([1, 1]) == [1, 1])
    }

    /// 2026-12-13: a list item whose indented continuation ends with
    /// a colon, followed by an indented display formula. The list block lost
    /// the continuation line in the settled render and in the reopen.
    @MainActor
    @Test
    func indentedContinuationEndingInAColonSurvivesTheSettledRender() {
        let source = "在实际应用中会遇到变形。\n\n- **变体一（含常数系数）：**\n  若已知 $a > 0$，则：\n  $$\\int e^{-ax^2} dx = \\sqrt{\\frac{\\pi}{a}}$$\n  *证明：* 令 $t = \\sqrt{a}x$ 即可。\n\n- **变体二：**\n  若含有一次项 $bx$：\n  $$x^2 + bx$$\n"
        let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
            .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
        let shown = reopened.joined(separator: " | ")
        #expect(shown.contains("若已知"), "\(shown)")
        #expect(shown.contains("若含有一次项"), "\(shown)")

        let characters = Array(source)
        for chunk in 1...3 {
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + chunk)
                session.update(content: String(characters[0..<count]), isFinal: false)
            }
            session.update(content: source, isFinal: true)
            #expect(
                session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                "chunk \(chunk)"
            )
        }
    }

    /// Two causes behind most of the ~1,840 ledger refusals on the phone
    /// corpus (earlier left open), each checked at the
    /// provider-like 3-character step:
    /// - a quote line holding only `>` became a block of its own and was
    ///   folded back into the quote when its text arrived; every later
    ///   revision was refused and two answers froze until they finished;
    /// - a table divider still being written (`|---|--`) read as a data row,
    ///   so the table appeared with a row of dashes and was withdrawn again.
    @MainActor
    @Test
    func quoteMarkerLinesAndHalfWrittenDividersAreNeverRefused() {
        let sources = [
            "> **Pearson, K. (1901).**  \n> *Philosophical Magazine*, **2**, 559–572.  \n> DOI: 10.1080/14786440109462720\n\n后文。\n",
            "> **说明**  \n> - 在 32 位模式下，只有 **EAX** 是通用寄存器。  \n> - 高 8 位别名（**AH**）在 64 位模式下不可用。\n\n后文。\n",
            "| 名称 | 位宽 | 低 8 位别名 | 常见用途 |\n|------|------|------------|----------|\n| **AX** | 16 | **AL** | 累加 |\n\n后文。\n",
        ]
        for source in sources {
            let characters = Array(source)
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            var refused = 0
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + 3)
                session.update(content: String(characters[0..<count]), isFinal: false)
                if !session.didAcceptLastLedgerRevision { refused += 1 }
                let frame = MarkdownCorpusHarnessTests.frame(session)
                #expect(!frame.contains("------ ; "), "a divider painted as a row @\(count): \(frame)")
            }
            #expect(refused == 0, "\(refused) refused: \(source)")
            session.update(content: source, isFinal: true)
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
            #expect(
                session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
                    == reopened.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            )
        }
    }

    /// A frame that took the legacy route -- an odd `**` is enough --
    /// split a quote paragraph into one line per `>` line, where cmark-gfm
    /// keeps the paragraph as one line. The quote model never drops a line
    /// it has shown, so half a line (`Philosophical Magazine, 2*`) outlived
    /// the answer.
    @MainActor
    @Test
    func quoteParagraphsSettleWithTheLinesTheirReopenShows() {
        let sources = [
            "> **Pearson, K. (1901).**  \n> *Philosophical Magazine*, **2**, 559–572.  \n> DOI: 10.1080/14786440109462720\n\n后文。\n",
            "> 这是第一行说明，**重点\n> 在这里**继续。\n> 第三行结尾。\n\n后文。\n",
            "> **提示**  \n> - 第一项\n> - 第二项 **加粗**\n\n后文。\n",
        ]
        for source in sources {
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            let characters = Array(source)
            for chunk in 1...3 {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                }
                session.update(content: source, isFinal: true)
                #expect(
                    session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                    "chunk \(chunk): \(source)"
                )
            }
        }

        let document = AssistantMarkdownASTParser.parse(
            "> **甲**  \n> 乙\n> 丙\n> - 项\n"
        )
        guard case .quote(let lines)? = document.blocks.first else {
            Issue.record("expected a quote: \(document.blocks)")
            return
        }
        #expect(
            lines.map { AssistantMarkdownInlineParser.renderText($0.content) }
                == ["甲\n乙\n丙", "- 项"]
        )
    }

    /// A `**` between CJK text and punctuation
    /// cannot open or close under CommonMark's flanking rule, so the GFM
    /// route bolded the wrong span while streaming; the reopen was rescued by
    /// the legacy fallback. The shim lets cmark pair it, on both routes.
    @MainActor
    @Test
    func strongNextToCJKPunctuationPairsWhileStreamingAndOnReopen() {
        let sentinel = String(AssistantCJKStrongFlankingShim.sentinel)
        let cases: [(String, [AssistantMarkdownInline])] = [
            ("是一个典型的**“未定式”**，需要洛必达法则。", [
                .text("是一个典型的"), .strong("“未定式”"), .text("，需要洛必达法则。"),
            ]),
            ("采用**结构体数组（SoA）**内存布局。", [
                .text("采用"), .strong("结构体数组（SoA）"), .text("内存布局。"),
            ]),
        ]
        for (source, expected) in cases {
            let blocks = AssistantGFMMarkdownAdapter.adapt(source).blocks
            #expect(blocks == [.paragraph(expected)], "\(blocks)")
            #expect(!String(reflecting: blocks).contains(sentinel))
        }

        // Left as CommonMark has it: Latin text, and a literal `**` in prose.
        for source in ["foo**\"bar\"**baz", "小标题用###或**。可能用列表。"] {
            #expect(
                AssistantCJKStrongFlankingShim.apply(source) == source,
                "\(source)"
            )
        }

        // U+1805 is real Mongolian punctuation: a source holding it is not
        // shimmed, and the character survives the parse.
        let mongolian = "ᠮᠣᠩᠭᠣᠯ\u{1805} 典型的**“未定式”**。"
        #expect(AssistantCJKStrongFlankingShim.apply(mongolian) == mongolian)
        #expect(
            String(reflecting: AssistantGFMMarkdownAdapter.adapt(mongolian).blocks)
                .contains(sentinel)
        )

        for body in cases.map(\.0) {
            let source = body + "\n\n后文。\n"
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            let characters = Array(source)
            for chunk in 1...3 {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                }
                session.update(content: source, isFinal: true)
                #expect(
                    session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                    "chunk \(chunk): \(source)"
                )
            }
        }
    }

    /// The last ledger refusals on the phone corpus: a
    /// block or list item holding only `\` was painted empty and withdrawn
    /// when `\[` / `\(` turned out to be a formula still waiting for its
    /// body, and a table divider whose last cell was only its alignment
    /// colon (`| :--- | :`) read as a data row.
    @MainActor
    @Test
    func loneBackslashesAndHalfWrittenAlignedDividersAreNeverRefused() {
        let sources = [
            "按常见写法理解为 \\(\\cos^2 x=(\\cos x)^2\\)，则\n\n\\[\n\\int \\frac{dx}{1+\\cos^2 x}\n\\]\n\n后文。\n",
            "#### 简单例子\n\n- \\(\\displaystyle \\int_1^{+\\infty} \\frac{1}{x}\\,dx\\) 发散\n- 第二项\n\n后文。\n",
            "| 版本 | 发布年份 | 核心贡献 |\n| :--- | :--- | :--- |\n| C++98 | 1998 | 标准库 |\n\n后文。\n",
        ]
        for source in sources {
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            let characters = Array(source)
            for chunk in 1...3 {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                var refused: [Int] = []
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                    if !session.didAcceptLastLedgerRevision { refused.append(count) }
                }
                #expect(refused.isEmpty, "chunk \(chunk) refused at \(refused): \(source)")
                session.update(content: source, isFinal: true)
                #expect(
                    session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                    "chunk \(chunk): \(source)"
                )
            }
        }
    }

    /// A provider chunk can end inside a grapheme cluster: `⚠` whose U+FE0F
    /// comes in the next chunk, `👍` before its skin tone, one regional
    /// indicator of a flag, `1️` before its keycap. The completed cluster is
    /// a different Character, so the grown block failed `hasPrefix`, and at
    /// a block's first character the bounded tail had nothing in common
    /// either: the ledger refused that revision and every later one, the
    /// final one included, and a lone `⚠` stayed on screen until the answer
    /// was reopened. Streamed one scalar at a
    /// time, so every cluster arrives split.
    @MainActor
    @Test
    func graphemeClustersCompletedByTheNextChunkAreNeverRefused() {
        let sources = [
            "第一段。\n\n⚠️ 注意：这里是正文。\n\n最后一段。\n",
            "👍🏻 很好，继续。\n\n🇨🇳 中国队获胜。\n\n1️⃣ 第一步。\n\n👨‍👩‍👧 家庭。\n\n后文。\n",
            "- ✔️ 已完成\n- 1️⃣ 第一步\n\n## ➡️ 下一步\n\n> ❤️ 引用\n\n| 状态 | 说明 |\n| --- | --- |\n| ✅ | 👨‍👩‍👧 家庭 |\n\n后文。\n",
        ]
        for source in sources {
            let reopened = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            let scalars = Array(source.unicodeScalars)
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            var refused: [Int] = []
            for count in 1...scalars.count {
                var prefix = String.UnicodeScalarView()
                prefix.append(contentsOf: scalars[0..<count])
                session.update(content: String(prefix), isFinal: false)
                if !session.didAcceptLastLedgerRevision { refused.append(count) }
            }
            #expect(refused.isEmpty, "refused at \(refused): \(source)")
            session.update(content: source, isFinal: true)
            #expect(session.didAcceptLastLedgerRevision, "final refused: \(source)")
            #expect(
                session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                "\(source)"
            )
        }
    }

    /// Completing that cluster only appends scalars, so the painted block
    /// keeps its model and text owner instead of being rebuilt. A skin tone
    /// is the case that is still painted before it completes; a lone `⚠` is
    /// now held (`incompleteEmojiBoundary`).
    @MainActor
    @Test
    func completingAGraphemeClusterUpdatesThePaintedBlockInPlace() throws {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: "第一段。\n\n\u{1F44D}", isFinal: false)
        let block = try #require(session.renderBlocks.last)
        let text = try #require(block.stableText)
        #expect(block.markdown == "\u{1F44D}")

        session.update(content: "第一段。\n\n\u{1F44D}\u{1F3FB} 很好", isFinal: false)

        #expect(session.didAcceptLastLedgerRevision)
        #expect(session.renderBlocks.last === block)
        #expect(block.stableText === text)
        #expect(text.attributedText.string == "\u{1F44D}\u{1F3FB} 很好")
    }

    /// The same completion at the end of a fenced block's body: the code
    /// model asks the same append question and keeps its owner, rather than
    /// the block being rebuilt.
    @MainActor
    @Test
    func completingAGraphemeClusterInsideCodeUpdatesTheCodeBlockInPlace() throws {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: "说明：\n\n```text\n状态 \u{1F44D}", isFinal: false)
        let block = try #require(session.renderBlocks.last)
        let code = try #require(block.stableCode)

        session.update(content: "说明：\n\n```text\n状态 \u{1F44D}\u{1F3FB} 完成", isFinal: false)

        #expect(session.didAcceptLastLedgerRevision)
        #expect(session.renderBlocks.last === block)
        #expect(block.stableCode === code)
        #expect(code.code.contains("\u{1F44D}\u{1F3FB} 完成"))
    }

    /// A text-default emoji (`⚠`, `❤`, `✔`, `©`) is drawn as a black glyph
    /// until its U+FE0F arrives, and one regional indicator as a boxed letter
    /// until the other half of its flag does. That last scalar is held until
    /// the next chunk; nothing before it waits, and the final revision holds
    /// nothing. Seen on the 16 Pro three times out of three (2026-09-24).
    @Test
    func anEmojiTheNextChunkCanStillRedrawIsHeldForOneChunk() {
        func committed(_ content: String, isFinal: Bool = false) -> String {
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: content,
                isFinal: isFinal
            )
        }
        #expect(committed("注意 \u{26A0}") == "注意 ")
        #expect(committed("\u{26A0}") == "")
        #expect(committed("爱 \u{2764}") == "爱 ")
        #expect(committed("版权 \u{00A9}") == "版权 ")
        #expect(committed("国旗 \u{1F1E8}") == "国旗 ")
        #expect(committed("两面 \u{1F1E8}\u{1F1F3}\u{1F1EF}") == "两面 \u{1F1E8}\u{1F1F3}")

        // Already complete, or not worth holding every time it appears.
        for content in [
            "注意 \u{26A0}\u{FE0F}",
            "国旗 \u{1F1E8}\u{1F1F3}",
            "好 \u{1F44D}",
            "a #",
            "家 \u{1F468}\u{200D}",
            "普通文字",
        ] {
            #expect(committed(content) == content, "\(content)")
        }
        #expect(committed("注意 \u{26A0}", isFinal: true) == "注意 \u{26A0}")
        // A digit waits as the end of a word would (Latin words, 2026-10-09).
        #expect(committed("第 1") == "第 ")
    }

    /// The held scalar lands in the literal tail, and the tail preview must
    /// not paint it either, or the hold shows the black `⚠` anyway.
    @MainActor
    @Test
    func aHeldEmojiIsNotPreviewedAsLiteralText() {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: "第一段。\n\n注意 \u{26A0}", isFinal: false)
        let painted = session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            .joined() + session.displayablePendingLiteralTail
        #expect(!painted.unicodeScalars.contains("\u{26A0}"), "\(painted)")

        session.update(content: "第一段。\n\n注意 \u{26A0}\u{FE0F} 已完成", isFinal: false)
        #expect(session.didAcceptLastLedgerRevision)
        #expect(
            session.renderBlocks.last?.stableText?.attributedText.string
                == "注意 \u{26A0}\u{FE0F} 已完成"
        )
    }

    /// A final revision the painted graph cannot absorb is rebuilt the way a
    /// reopen builds it, instead of staying on the last accepted prefix until
    /// the answer is reopened. A provider rewrite of
    /// an earlier block is one way to get there. While streaming, the same
    /// rewrite is still refused: nothing is repainted mid-stream.
    @MainActor
    @Test
    func aRejectedFinalRevisionIsRebuiltTheWayAReopenBuildsIt() {
        let streamed = "第一段甲。\n\n第二段。\n\n第三段"
        let rewritten = "第一段乙，改过了。\n\n第二段。\n\n第三段。\n"
        let reopened = AssistantStreamingMarkdownRenderSession(content: rewritten, isFinal: true)
            .renderBlocks.map(MarkdownCorpusHarnessTests.describe)

        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: streamed, isFinal: false)
        let painted = session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)

        session.update(content: rewritten, isFinal: false)
        #expect(!session.didAcceptLastLedgerRevision)
        #expect(!session.didRebuildLastFinalRevision)
        #expect(session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == painted)

        let rebuildsBefore = AssistantMarkdownRenderDiagnostics.snapshot.finalRevisionRebuilds
        session.update(content: rewritten, isFinal: true)
        #expect(session.didRebuildLastFinalRevision)
        #expect(session.didAcceptLastLedgerRevision)
        #expect(session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened)
        #expect(
            AssistantMarkdownRenderDiagnostics.snapshot.finalRevisionRebuilds > rebuildsBefore
        )

        // Streaming continues from the rebuilt graph like any other session.
        session.update(content: rewritten + "\n第四段", isFinal: false)
        #expect(session.didAcceptLastLedgerRevision)
        #expect(!session.didRebuildLastFinalRevision)
    }

    /// An accepted final revision is reconciled in place, as before: the
    /// fallback never replaces blocks that could take the final source.
    @MainActor
    @Test
    func anAcceptedFinalRevisionKeepsItsBlocks() throws {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        session.update(content: "第一段。\n\n第二段", isFinal: false)
        let first = try #require(session.renderBlocks.first)
        session.update(content: "第一段。\n\n第二段。\n", isFinal: true)
        #expect(!session.didRebuildLastFinalRevision)
        #expect(session.renderBlocks.first === first)
    }

    /// The first `$` of a `$$` closer arriving alone stayed in the formula
    /// body, the preview became `$$…⏎$$$`, and a literal `$` was painted
    /// under the formula for one frame (2026-09-23).
    @MainActor
    @Test
    func halfArrivedDisplayCloserIsNeverPaintedAsText() {
        for source in [
            "说明：\n$$\nx^2 + y^2 = 1\n$$\n\n后文。\n",
            "1. **解方程组**\n   $$\n   x^2 + y^2 = 1\n   $$\n\n后文。\n",
        ] {
            let characters = Array(source)
            for chunk in 1...3 {
                let session = AssistantStreamingMarkdownRenderSession(
                    content: "",
                    isFinal: false
                )
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                    let frame = MarkdownCorpusHarnessTests.frame(session)
                    #expect(!frame.contains("$$$"), "chunk \(chunk) @\(count): \(frame)")
                }
            }
        }
    }

    /// A list inside a quote was flattened
    /// into one run of plain text with its items glued together.
    @MainActor
    @Test
    func listInsideAQuoteKeepsOneLinePerItemAndItsFormatting() throws {
        let source = """
        > **说明**
        > - 在 32 位模式下，只有 **EAX‑EDX** 是完整的通用寄存器。
        > - 低位可以通过后缀访问（如 `eax`、`al`）。
        >   1. 嵌套第一项
        """
        let quote = try #require(
            AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
                .renderBlocks.first?.stableQuote
        )
        let lines = quote.lines.map { $0.content.attributedText }
        try #require(lines.count == 4, "\(lines.map(\.string))")
        #expect(lines[1].string.hasPrefix("• 在 32 位模式下"))
        #expect(lines[2].string.hasPrefix("• 低位可以"))
        #expect(lines[3].string.hasPrefix("    1. 嵌套第一项"))
        // Inline code survives. (Bold does too, but a quote draws its body
        // and its strong runs at the same medium weight, so the font cannot
        // show it.)
        #expect(MarkdownCorpusHarnessTests.runs(lines[2]).contains("mono"))
    }

    /// Display math inside a quote was drawn
    /// as Unicode with the quote's `>` at both ends.
    @MainActor
    @Test
    func displayFormulaInsideAQuoteIsTypesetWithoutQuoteMarkers() throws {
        let source = """
        > 后者定义为
        >
        > \\[
        > \\text{P.V.} \\int_{-\\infty}^{+\\infty} f(x)\\,dx = \\lim_{R \\to +\\infty} \\int_{-R}^{R} f(x)\\,dx
        > \\]
        """
        let quoteLines = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        ).renderBlocks.compactMap(\.stableQuote).flatMap(\.lines)
        let formulaLine = try #require(quoteLines.last?.content.attributedText)
        #expect(formulaLine.string == "\u{FFFC}", "\(formulaLine.string)")
        let alternative = formulaLine.attribute(
            .assistantMathAlternativeText, at: 0, effectiveRange: nil
        ) as? String
        #expect(alternative?.contains(">") == false, "\(alternative ?? "-")")
    }

    /// Qwen, 2026-09-23: three consecutive `$$` formulas streamed as
    /// three and reopened as one, set on a single line wider than the
    /// screen. The closer of one and the opener of the next were removed as
    /// an "empty pair".
    @MainActor
    @Test
    func adjacentDisplayFormulasStaySeparateOnReopen() {
        let formulas = ["A = 0", "B = 0", "C = 0"]
        for (separator, indent) in [("", ""), ("\n", ""), ("", "   ")] {
            let body = formulas.map { "\(indent)$$\n\(indent)\($0)\n\(indent)$$" }
                .joined(separator: "\n" + separator)
            let source = (indent.isEmpty ? "令它们等于 0：\n" : "2. **求偏导**\n")
                + body + "\n\n后文。\n"
            let reopened = AssistantStreamingMarkdownRenderSession(
                content: source,
                isFinal: true
            ).renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            #expect(
                reopened.filter { $0.hasPrefix("fallback[$$") }.count == 3,
                "\(source)\n\(reopened)"
            )

            let streamed = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let characters = Array(source)
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + 3)
                streamed.update(content: String(characters[0..<count]), isFinal: false)
            }
            streamed.update(content: source, isFinal: true)
            #expect(
                streamed.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                "\(source)"
            )
        }

        // A real empty pair still disappears, also right after a formula.
        #expect(
            AssistantMarkdownTransportNormalizer.repairTerminalPendingMathForPresentation(
                "前文\n$$\nA = 0\n$$\n$$\n$$\n后文"
            ) == "前文\n$$\nA = 0\n$$\n\n\n后文"
        )
    }

    /// Qwen, 2026-09-23: the second line of a list item
    /// (`3. **解方程组**⏎   联立…`) waited for the next line to begin, so a
    /// one-line paragraph of 114 characters stayed hidden until the next
    /// heading closed the list, then appeared at once.
    @MainActor
    @Test
    func listItemContinuationLineStreamsBeforeItsLineEnds() throws {
        let body = "联立上述方程组，解出变量的值。得到的结果即为可能的极值点"
        for source in [
            "1. **解方程组**\n   " + body,
            "1. 第一项\n2. **解方程组**\n   " + body,
            "- **解方程组**\n  " + body,
            "1. **解方程组**\n" + body,
        ] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let characters = Array(source)
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + 3)
                session.update(content: String(characters[0..<count]), isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "\(source) @\(count)")
            }
            // Still streaming, no newline after the body: it is already shown.
            let visible = session.renderBlocks
                .map(MarkdownCorpusHarnessTests.describe)
                .joined()
            #expect(visible.contains(body), "\(source)\n\(visible)")
        }
    }

    /// The other half of that rule: a second line that may still turn into
    /// its own block keeps waiting, or a bare `-`, `1` or `$` would be
    /// painted as text and then replaced.
    @MainActor
    @Test
    func listItemContinuationThatCanOpenABlockStillWaits() throws {
        func visible(_ source: String) -> [String] {
            AssistantStreamingMarkdownRenderSession(content: source, isFinal: false)
                .renderBlocks
                .map(MarkdownCorpusHarnessTests.describe)
        }
        let item = "1. **解方程组**"
        let before = visible(item + "\n   ")
        #expect(before.joined().contains("解方程组"))
        for opener in ["-", "1", "$", "|", "#", ">", "`"] {
            #expect(visible(item + "\n   " + opener) == before, "\(opener)")
        }
    }

    @MainActor
    @Test
    func streamingLabelDoesNotGainACardFromItsSibling() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: """
            - **多范式支持：**
            - **函数式编
            """,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let labelItem = try #require(list.items.first)

        guard case .bullet = labelItem.lockedPresentation else {
            Issue.record("Expected the first row to keep its bullet")
            return
        }

        session.update(
            content: """
            - **多范式支持：**
            - **函数式编程：** 支持 lambda 和不可变对象。
            """,
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.first === labelItem)
        guard case .bullet = labelItem.lockedPresentation else {
            Issue.record("Sibling context must not change a visible bullet")
            return
        }
        #expect(labelItem.content.string.contains("多范式支持"))
    }

    @MainActor
    @Test
    func visibleStreamingBulletNeverMorphsIntoAFieldCard() throws {
        let provisional = AssistantUnorderedListRenderItem(
            content: NSAttributedString(string: "实际耗电影响"),
            indentationLevel: 0,
            taskState: nil,
            presentation: .bullet
        )
        let final = AssistantUnorderedListRenderItem(
            content: NSAttributedString(string: "实际耗电影响：持续调试会增加功耗"),
            indentationLevel: 0,
            taskState: nil,
            presentation: .fieldCard(
                label: "实际耗电影响",
                value: NSAttributedString(string: "持续调试会增加功耗")
            )
        )
        let list = AssistantStreamingUnorderedListModel(items: [provisional])
        let item = try #require(list.items.first)

        list.update(with: [final])

        #expect(list.items.first === item)
        #expect(item.lockedLabel == nil)
        guard case .bullet = item.lockedPresentation else {
            Issue.record("A visible bullet must keep its original container")
            return
        }
        #expect(item.content.string == "实际耗电影响：持续调试会增加功耗")
    }

    /// The ordered list refuses a revision that moves
    /// an item to another level; the unordered list used to accept it and
    /// keep the level it was created at, so a parser disagreement settled
    /// unlike the reopen. Refusing lets the active tail be rebuilt at the
    /// level the parser now reports.
    @MainActor
    @Test
    func unorderedListRowRefusesAChangedLevelOrTaskBox() throws {
        func item(
            _ text: String,
            level: Int,
            task: AssistantMarkdownTaskState? = nil
        ) -> AssistantUnorderedListRenderItem {
            AssistantUnorderedListRenderItem(
                content: NSAttributedString(string: text),
                indentationLevel: level,
                taskState: task,
                presentation: .bullet
            )
        }

        let nested = AssistantStreamingUnorderedListModel(
            items: [item("父项", level: 0), item("子项", level: 1)]
        )
        let moved = [item("父项", level: 0), item("子项继续", level: 0)]
        #expect(!nested.canUpdate(with: moved))
        #expect(!nested.update(with: moved))
        let child = try #require(nested.items.last)
        #expect(child.indentationLevel == 1)
        #expect(child.content.string == "子项")

        let task = AssistantStreamingUnorderedListModel(
            items: [item("买菜", level: 0, task: .unchecked)]
        )
        let ticked = [item("买菜", level: 0, task: .checked)]
        #expect(!task.canUpdate(with: ticked))
        #expect(!task.update(with: ticked))
        #expect(task.items.first?.taskState == .unchecked)

        // The same level and task box still take the bounded tail.
        let grown = [item("父项", level: 0), item("子项继续", level: 1)]
        #expect(nested.canUpdate(with: grown))
        #expect(nested.update(with: grown))
        #expect(nested.items.last?.content.string == "子项继续")
    }

    @MainActor
    @Test
    func finalizingStreamingListMatchesCompletedBulletPresentationWithoutReplacingBlock() throws {
        let content = """
        - **普通使用：** 仅打开开发者模式时，功耗提升较小。
        - **持续调试：** 日志采集会明显缩短续航。
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let restoredSession = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: true
        )
        let restoredList = try #require(
            restoredSession.renderBlocks.first?.stableUnorderedList
        )

        session.update(content: content, isFinal: true)

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.count == 2)
        #expect(list.items.allSatisfy { item in
            if case .bullet = item.lockedPresentation { return true }
            return false
        })
        #expect(
            list.items.map(\.lockedPresentation)
                == restoredList.items.map(\.lockedPresentation)
        )
    }

    @MainActor
    @Test
    func finalizingAStreamingFieldCardKeepsItsReferenceIdentity() throws {
        let content = """
        - 性能极致：接近汇编速度
        - 控制力强：可以管理内存
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let card = try #require(list.items.first)

        session.update(content: content, isFinal: true)

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.first === card)
    }

    @MainActor
    @Test
    func finalizingMathKeepsTheCanonicalBlockAndParser() throws {
        let content = #"投影方差为 \(w^\top Cw\)。"#

        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: false
        )
        let streamingBlock = try #require(session.renderBlocks.first)
        #expect(streamingBlock.presentationMode == .completed)

        session.update(content: content, isFinal: true)

        let completedBlock = try #require(session.renderBlocks.first)
        #expect(completedBlock === streamingBlock)
        #expect(completedBlock.presentationMode == .completed)
        #expect(completedBlock.markdown == content)
    }

    @MainActor
    @Test
    func terminalPartialResponseKeepsAlreadyVisibleMalformedMarkupReadable() throws {
        let content = """
        优势：
        - 性能高。

        挑战：
        - **复杂性
        """
        let session = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: false
        )
        let streamingMarkdown = session.renderItems.map(\.markdown)
            .joined(separator: "\n")
        // Ordinary malformed Markdown is never a visibility gate. Only an
        // unfinished explicit formula is isolated in the replaceable tail.
        #expect(streamingMarkdown.contains("复杂性"))
        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.displayablePendingLiteralTail.isEmpty)

        session.update(content: content, isFinal: true)

        let terminalMarkdown = session.renderItems.map(\.markdown)
            .joined(separator: "\n")
        #expect(terminalMarkdown.contains("- **复杂性"))
        // The streamed copy closed the span it was writing; that closer is
        // the only part of it the terminal source does not have.
        #expect(streamingMarkdown.hasSuffix("- **复杂性**"))
        #expect(terminalMarkdown.hasPrefix(String(streamingMarkdown.dropLast(2))))
    }

    @Test
    func renderLedgerKeepsAnExistingBlockIdentityAndParserModeWhileItGrows() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let first = ledger.renderItems(for: "C++ 是一门通用语言")
        let second = ledger.renderItems(for: "C++ 是一门通用语言，强调性能与控制力")

        let firstItem = try #require(first.first)
        let secondItem = try #require(second.first)
        #expect(firstItem.id == secondItem.id)
        #expect(firstItem.presentationMode == secondItem.presentationMode)
        #expect(secondItem.markdown.hasPrefix(firstItem.markdown))
    }

    @Test
    func rejectedLedgerRevisionDoesNotConsumeTheAcceptedSourceBaseline() {
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let initialSource = "第一段稳定。\n\n第二段稳定。"
        let initial = ledger.renderItems(for: initialSource)

        #expect(ledger.didAcceptLastRevision)
        #expect(initial.count >= 2)

        // Rewriting a non-tail block is deliberately outside the visible
        // mutation contract. It must be rejected atomically, including the
        // source/snapshot cursor used for the next provider update.
        let rejected = ledger.renderItems(
            for: "第一段被修订。\n\n第二段稳定。"
        )
        #expect(!ledger.didAcceptLastRevision)
        #expect(rejected == initial)

        // A later append based on the last accepted source must still be
        // renderable. Before the transactional cursor fix, the rejected
        // source was incorrectly recorded as consumed and this update could
        // remain invisible until a terminal rebuild or app restart.
        let recovered = ledger.renderItems(
            for: initialSource + "继续增长。"
        )
        #expect(ledger.didAcceptLastRevision)
        #expect(recovered.map(\.markdown).joined().contains("继续增长。"))
    }

    @MainActor
    @Test
    func rejectedVisibleBlockRevisionRollsBackTheLedgerAndTransportCursor() throws {
        let initialSource = "普通正文"
        let session = AssistantStreamingMarkdownRenderSession(
            content: initialSource,
            isFinal: false
        )
        let visibleBlock = try #require(session.renderBlocks.first)
        #expect(visibleBlock.stableText != nil)

        // The ledger can represent this bounded source correction, but the
        // already-visible text owner must not morph into a list owner.  The
        // complete revision therefore has to roll back rather than consuming
        // source that TextKit did not display.
        _ = session.update(content: "- 列表项目", isFinal: false)
        #expect(session.renderBlocks.first === visibleBlock)
        #expect(visibleBlock.markdown == initialSource)

        // A provider append based on the last actually painted source must be
        // accepted immediately.  A split ledger/visible cursor used to hide
        // this suffix until finalization or app restart.
        let recoveredSource = initialSource + "继续增长"
        let didRecover = session.update(
            content: recoveredSource,
            isFinal: false
        )
        #expect(didRecover)
        #expect(session.renderBlocks.first === visibleBlock)
        #expect(visibleBlock.markdown == recoveredSource)
        #expect(session.pendingLiteralTail.isEmpty)
    }

    @MainActor
    @Test
    func priorActiveFormulaTailCanFinalizeWhenTheSameRevisionAppendsASibling() throws {
        let initialSource = "\\[\nX"
        let session = AssistantStreamingMarkdownRenderSession(
            content: initialSource,
            isFinal: false
        )
        let provisionalTail = try #require(session.renderBlocks.first)
        #expect(provisionalTail.markdown.contains("\\["))
        #expect(provisionalTail.markdown.contains("\\]"))

        // The real closer replaces the presentation-only closer and appends a
        // heading in the same accepted ledger revision.
        // The old view preflight incorrectly treated the former active tail
        // as sealed merely because it is no longer last in the new graph, so
        // it rejected this and every following revision.
        let completedSource = "\\[\nX\n\\]\n\n## 后续推导"
        let didAdvance = session.update(
            content: completedSource,
            isFinal: false
        )

        #expect(didAdvance)
        #expect(session.renderBlocks.count == 2)
        #expect(session.renderBlocks.first !== provisionalTail)
        #expect(session.renderBlocks.first?.markdown.contains("\\]") == true)
        #expect(session.renderBlocks.last?.markdown == "## 后续推导")
        #expect(session.pendingLiteralTail.isEmpty)
    }

    @Test
    func renderLedgerBuffersATableCandidateUntilItsStructureIsKnown() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        #expect(ledger.renderItems(for: "| 标准 | 发布年份").isEmpty)
        #expect(ledger.renderItems(for: "| 标准 | 发布年份 | 核心变化").isEmpty)
        #expect(ledger.renderItems(for: """
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        """).isEmpty)

        let completed = ledger.renderItems(for: """
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        C++98 | 1998 | 首个正式标准 |
        """)
        let item = try #require(completed.first)
        #expect(completed.count == 1)
        #expect(item.presentationMode == .completed)

        let extended = ledger.renderItems(for: """
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        C++98 | 1998 | 首个正式标准 |
        | C++11 | 2011 | 自动类型推导 |
        """)
        let extendedItem = try #require(extended.first)
        #expect(extendedItem.id == item.id)
        #expect(extendedItem.presentationMode == item.presentationMode)
    }

    @Test
    func renderLedgerStreamsABoldLabelBulletWithoutWaitingForANewline() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let visible = ledger.renderItems(for: "- **性能极致**：接")
        let item = try #require(visible.first)
        let sections = AssistantMarkdownPipeline.renderSections(
            from: item.markdown,
            usesCompletionLayout: false,
            presentationMode: item.presentationMode
        )
        guard case .unorderedList(let listItems) = sections.first,
              let first = listItems.first,
              case .bullet = first.presentation else {
            Issue.record("A complete bold label must remain a Markdown bullet.")
            return
        }
        #expect(first.content.string == "性能极致：接")
    }

    @Test
    func renderLedgerStreamsAnOrdinaryBulletWithoutWaitingForTheNextLine() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let visible = ledger.renderItems(for: "- C++ 增加了面向对象、泛型和运算符重载")
        let item = try #require(visible.first)
        #expect(item.markdown == "- C++ 增加了面向对象、泛型和运算符重载")

        let extended = ledger.renderItems(
            for: "- C++ 增加了面向对象、泛型和运算符重载等机制。"
        )
        #expect(extended.first?.id == item.id)
        #expect(extended.first?.markdown.hasPrefix(item.markdown) == true)
    }

    @MainActor
    @Test
    func unfinishedBoldLabelBulletStreamsThroughOneStableItem() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "- **输入输出流**：接",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let list = try #require(block.stableUnorderedList)
        let item = try #require(list.items.first)

        #expect(item.lockedLabel == nil)
        guard case .bullet = item.lockedPresentation else {
            Issue.record("Bold labels must keep the bullet container")
            return
        }
        #expect(item.content.string == "输入输出流：接")

        session.update(content: "- **输入输出流**：接入 iost", isFinal: false)

        #expect(session.renderBlocks.first === block)
        #expect(block.stableUnorderedList === list)
        #expect(list.items.first === item)
        // `iost` waits as a word still being written.
        #expect(item.content.string == "输入输出流：接入")

        session.update(content: "- **输入输出流**：接入 iostream。", isFinal: false)
        #expect(list.items.first === item)
        #expect(item.content.string == "输入输出流：接入 iostream。")
    }

    @Test
    func renderLedgerDoesNotExposeAnIncompleteHeadingMarker() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        #expect(ledger.renderItems(for: "###").isEmpty)
        let visible = ledger.renderItems(for: "### 核心能力")
        let item = try #require(visible.first)
        #expect(item.markdown == "### 核心能力")
        #expect(item.presentationMode == .completed)
    }

    @Test
    func renderLedgerSeparatesAParagraphFromAPendingTrailingTable() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let openingPipe = ledger.renderItems(for: """
        以下为里程碑版本：
        |
        """)
        #expect(openingPipe.first?.markdown == "以下为里程碑版本：")

        let paragraphOnly = ledger.renderItems(for: """
        以下为里程碑版本：
        | 标准 | 发布年份 | 核心变化
        """)
        let paragraph = try #require(paragraphOnly.first)
        #expect(paragraphOnly.count == 1)
        #expect(paragraph.markdown == "以下为里程碑版本：")

        let dividerOnly = ledger.renderItems(for: """
        以下为里程碑版本：
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        """)
        #expect(dividerOnly.count == 1)
        #expect(dividerOnly.first?.id == paragraph.id)

        let completed = ledger.renderItems(for: """
        以下为里程碑版本：
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        C++98 | 1998 | 首个正式标准 |
        """)
        #expect(completed.count == 2)
        #expect(completed.first?.id == paragraph.id)
        #expect(completed.last?.presentationMode == .completed)
    }

    @Test
    func renderLedgerRefinesAnIncompleteTransportTagInsideTheMutableTail() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let initial = ledger.renderItems(for: "第一行<br")
        let initialItem = try #require(initial.first)
        #expect(initialItem.markdown == "第一行<br")

        let completed = ledger.renderItems(for: "第一行<br>第二行")
        let completedItem = try #require(completed.first)
        #expect(completedItem.id == initialItem.id)
        #expect(
            AssistantStreamingMarkdownSourceCommitter.isBoundedMutableTailRevision(
                from: initialItem.markdown,
                to: completedItem.markdown
            )
        )
        #expect(!completedItem.markdown.localizedCaseInsensitiveContains("<br"))
    }

    @Test
    func sourceCommitterStreamsAnUnclosedStrongSpanInsideTheMutableTail() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "C++ 是一门 **通用、编译型",
                isFinal: false
            ) == "C++ 是一门 **通用、编译型"
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "C++ 是一门 **通用、编译型** 的语言。",
                isFinal: false
            ) == "C++ 是一门 **通用、编译型** 的语言。"
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "挑战：\n- **复杂性",
                isFinal: false
            ) == "挑战：\n- **复杂性"
        )
    }

    @Test
    func contextualSingleVariableAppearsOnceOnlyAfterItsLineIsSealed() {
        let active = "- 矩阵 $C"
        let sealed = "- 矩阵 $C\n\n### 特征分解"

        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: active,
                isFinal: false
            ) == "- 矩阵 "
        )

        let committed = AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: sealed, isFinal: false)
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(committed)
        #expect(normalized.contains("- 矩阵 $C$"))

        let ledger = AssistantStreamingMarkdownRenderLedger()
        let initialItems = ledger.renderItems(for: active)
        let initial = initialItems.map(\.markdown).joined(separator: "\n\n")
        let completedItems = ledger.renderItems(for: sealed)
        let completed = completedItems.map(\.markdown).joined(separator: "\n\n")

        #expect(completed.hasPrefix(initial))
        #expect(completed.contains("$C$"))
    }

    /// The last Latin word waits until a character ends it (user decision,
    /// 2026-10-09): split into provider pieces, `App` painted at the end of
    /// a line jumped to the next one with `Armor`. Only that word waits --
    /// up to 32 characters -- and `std::` waits with the name after it.
    @Test
    func sourceCommitterHoldsOnlyTheLatinWordStillBeingWritten() {
        func held(_ content: String) -> String {
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(of: content, isFinal: false)
        }
        #expect(held("Network Link Conditione") == "Network Link ")
        #expect(held("Network Link Conditioner，保持连接。") == "Network Link Conditioner，保持连接。")
        #expect(held("Network Link Conditioner ") == "Network Link Conditioner ")
        // A `$` waits with what follows it until that rules out a formula
        // (`dollarTailRulesOutFormula`): a ticker shows with its next word.
        #expect(held("股票是 $AAPL") == "股票是 ")
        #expect(held("股票是 $AAPL 今天") == "股票是 $AAPL 今天")
        #expect(held("C++11 引入 auto") == "C++11 引入 ")
        #expect(held("以及 std::") == "以及 ")
        #expect(held("以及 std::opt") == "以及 ")
        #expect(held("Note:") == "Note:")
        #expect(held("查看 **App") == "查看 ")
        #expect(held("查看 [App") == "查看 ")
        let long = String(repeating: "a", count: 33)
        #expect(held("哈希 " + long) == "哈希 " + long)
        #expect(held("代码 `std::vec") == "代码 `std::vec")
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "Network Link Conditione",
                isFinal: true
            ) == "Network Link Conditione"
        )
    }


    @Test
    func sourceCommitterDoesNotTreatCPlusPlusIdentifiersAsMarkdownEmphasis() {
        let source = "C++ 使用 std::unique_ptr、std::shared_ptr、constexpr 与 range_for 管理资源。"

        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )
    }

    @Test
    func ordinaryParenthesesNeverBecomeAStreamingCommitBarrier() {
        let samples = [
            "对单位向量 w ∈ ℝ^d (",
            "标准模板库 (",
            "满足约束（",
        ]

        for source in samples {
            #expect(
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: source,
                    isFinal: false
                ) == source
            )
        }
        // A trailing `d` may still become `decltype`, which is set in the
        // code face: it alone waits for the next character.
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "选择前 d 个主成分 (d",
                isFinal: false
            ) == "选择前 d 个主成分 ("
        )
    }

    @Test
    func strayDollarIsReleasedAtChineseProseAndNeverReclaimsVisibleBytes() {
        let prefix = "上述问题的解是协方差矩阵 $Σ"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: prefix,
                isFinal: false
            ) == "上述问题的解是协方差矩阵 "
        )

        let prose = prefix + " 的特征分解，随后继续说明"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: prose,
                isFinal: false
            ) == prose
        )

        let lateDollar = prose + "，取前 k$ 个主成分。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: lateDollar,
                isFinal: false
            ) == lateDollar
        )
    }

    @Test
    func validSingleDollarFormulaKeepsItsExistingAtomicReveal() {
        let prefix = #"样本 $X \in \mathbb{R}^{n \times p}"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: prefix,
                isFinal: false
            ) == "样本 "
        )

        let sealed = prefix + "$ 完成。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )
    }

    /// `$1` may become the formula `$1$` or the price `$1 美元`. It waits for
    /// its next character with no formula preview, so neither outcome ever
    /// changes glyphs that were already on screen.
    @MainActor
    @Test
    func unclosedDollarNumberWaitsOneCharacterForFormulaOrPrice() throws {
        func attachments(in session: AssistantStreamingMarkdownRenderSession) -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(0) { count, text in
                var found = 0
                text.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: text.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { found += 1 }
                }
                return count + found
            }
        }

        let formulaPrefix = "所以该积分收敛且值为 "
        let formula = AssistantStreamingMarkdownRenderSession(
            content: formulaPrefix,
            isFinal: false
        )
        _ = formula.update(content: formulaPrefix + "$1", isFinal: false)
        let waiting = formula.renderItems.map(\.markdown).joined()
            + formula.displayablePendingLiteralTail
        #expect(!waiting.contains("$"))
        #expect(!waiting.contains("1"))
        #expect(formula.pendingMathPresentation == nil)
        _ = formula.update(content: formulaPrefix + "$1$。", isFinal: false)
        #expect(formula.didAcceptLastLedgerRevision)
        #expect(formula.renderItems.map(\.markdown).joined() == "所以该积分收敛且值为 $1$。")
        #expect(attachments(in: formula) == 1)

        let pricePrefix = "价格为 "
        let price = AssistantStreamingMarkdownRenderSession(
            content: pricePrefix,
            isFinal: false
        )
        _ = price.update(content: pricePrefix + "$5", isFinal: false)
        #expect(price.pendingMathPresentation == nil)
        #expect(attachments(in: price) == 0)
        _ = price.update(content: pricePrefix + "$5 美元", isFinal: false)
        #expect(price.didAcceptLastLedgerRevision)
        #expect(price.renderItems.map(\.markdown).joined() == "价格为 $5 美元")
        #expect(attachments(in: price) == 0)
    }

    /// `$000,100,` may still close as the number list `$000,100,010$`
    /// or turn out to be the price `$1,000 美元`. Like `$1`, it
    /// waits without a preview, so neither outcome replaces visible glyphs.
    @MainActor
    @Test
    func unclosedDollarNumberListWaitsForFormulaOrPrice() throws {
        func attachments(in session: AssistantStreamingMarkdownRenderSession) -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(0) { count, text in
                var found = 0
                text.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: text.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { found += 1 }
                }
                return count + found
            }
        }

        let prefix = "对应下标二进制 "
        let list = AssistantStreamingMarkdownRenderSession(content: prefix, isFinal: false)
        for partial in ["$0", "$000", "$000,", "$000,1", "$000,100,010"] {
            _ = list.update(content: prefix + partial, isFinal: false)
            let shown = list.renderItems.map(\.markdown).joined()
                + list.displayablePendingLiteralTail
            #expect(!shown.contains("$"), "partial: \(partial)")
            #expect(list.pendingMathPresentation == nil, "partial: \(partial)")
        }
        _ = list.update(content: prefix + "$000,100,010$，正是", isFinal: false)
        #expect(list.didAcceptLastLedgerRevision)
        #expect(attachments(in: list) == 1)

        let price = AssistantStreamingMarkdownRenderSession(content: "价格为 ", isFinal: false)
        _ = price.update(content: "价格为 $1,000", isFinal: false)
        #expect(price.pendingMathPresentation == nil)
        _ = price.update(content: "价格为 $1,000 美元", isFinal: false)
        #expect(price.didAcceptLastLedgerRevision)
        #expect(price.renderItems.map(\.markdown).joined() == "价格为 $1,000 美元")
        #expect(attachments(in: price) == 0)
    }

    /// A spaced integer list, `$00, 10, 01, 11$`, and a
    /// bracketed indexed list, `$[x[0], x[2], x[1], x[3]]$`, are held
    /// without a preview until the closer, so no glyph painted as prose is
    /// replaced by the formula. `$5, 10 美元` is released as a price.
    @MainActor
    @Test
    func unclosedSpacedAndBracketedListsWaitForTheirCloser() throws {
        func attachments(in session: AssistantStreamingMarkdownRenderSession) -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(0) { count, text in
                var found = 0
                text.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: text.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { found += 1 }
                }
                return count + found
            }
        }

        for (closed, partials) in [
            ("$00, 10, 01, 11$", ["$0", "$00,", "$00, ", "$00, 1", "$00, 10, 01, 1"]),
            ("$[x[0], x[2], x[1], x[3]]$", ["$[", "$[x[0", "$[x[0], ", "$[x[0], x[2], x[1], x[3]]"])
        ] {
            let prefix = "In binary, the indices "
            let session = AssistantStreamingMarkdownRenderSession(content: prefix, isFinal: false)
            for partial in partials {
                _ = session.update(content: prefix + partial, isFinal: false)
                let shown = session.renderItems.map(\.markdown).joined()
                    + session.displayablePendingLiteralTail
                #expect(!shown.contains("$"), "partial: \(partial)")
                #expect(attachments(in: session) == 0, "partial: \(partial)")
            }
            _ = session.update(content: prefix + closed + " are", isFinal: false)
            #expect(session.didAcceptLastLedgerRevision, "\(closed)")
            #expect(attachments(in: session) == 1, "\(closed)")
        }

        let price = AssistantStreamingMarkdownRenderSession(content: "价格为 ", isFinal: false)
        _ = price.update(content: "价格为 $5, 10", isFinal: false)
        #expect(price.pendingMathPresentation == nil)
        _ = price.update(content: "价格为 $5, 10 美元", isFinal: false)
        #expect(price.didAcceptLastLedgerRevision)
        #expect(price.renderItems.map(\.markdown).joined() == "价格为 $5, 10 美元")
        #expect(attachments(in: price) == 0)
    }

    /// `$f(g(x` was already held as a pending formula, but the closed
    /// composition was refused and painted as prose with its dollars.
    @MainActor
    @Test
    func streamedCompositionClosesAsAFormula() throws {
        let prefix = "若 $g(x)$ 落在区间内，则 "
        let session = AssistantStreamingMarkdownRenderSession(content: prefix, isFinal: false)
        for partial in ["$f", "$f(", "$f(g(", "$f(g(x", "$f(g(x)", "$f(g(x))"] {
            _ = session.update(content: prefix + partial, isFinal: false)
            let shown = session.renderItems.map(\.markdown).joined()
                + session.displayablePendingLiteralTail
            #expect(!shown.hasSuffix(partial), "partial: \(partial)")
        }
        _ = session.update(content: prefix + "$f(g(x))$ 可展开。", isFinal: false)
        #expect(session.didAcceptLastLedgerRevision)
        let reopened = AssistantStreamingMarkdownRenderSession(
            content: prefix + "$f(g(x))$ 可展开。",
            isFinal: true
        )
        #expect(
            session.renderItems.map(\.markdown) == reopened.renderItems.map(\.markdown)
        )
        let text = try #require(reopened.renderBlocks.compactMap(\.stableText).first)
        var formulas = 0
        text.attributedText.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: text.attributedText.length)
        ) { value, _, _ in
            if value is NSTextAttachment { formulas += 1 }
        }
        #expect(formulas == 2)
    }

    /// From a real answer: `$ \int … $` pads its dollars. The opener is held
    /// like any `$\int`, so its TeX never paints as prose and the closer adds
    /// one formula instead of replacing visible glyphs. A padded price stays
    /// prose and does not steal the closer of a later `$x$`.
    @MainActor
    @Test
    func spacePaddedDollarFormulaStreamsAsOneFormula() throws {
        func attachments(in session: AssistantStreamingMarkdownRenderSession) -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(0) { count, text in
                var found = 0
                text.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: text.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { found += 1 }
                }
                return count + found
            }
        }
        func stream(_ text: String) -> AssistantStreamingMarkdownRenderSession {
            let characters = Array(text)
            let session = AssistantStreamingMarkdownRenderSession(
                content: String(characters.prefix(1)),
                isFinal: false
            )
            var previousPainted = ""
            for end in 2...characters.count {
                let prefix = String(characters.prefix(end))
                _ = session.update(content: prefix, isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "prefix \(prefix)")
                // Painted glyphs: a formula is one attachment character, so
                // raw TeX or a dollar here means it was painted as prose.
                // (`\int_{0}^{+\infty}` alone is typeset as bare math either
                // way; `e^{-st}` and the dollars are what would leak.)
                let painted = session.renderBlocks.compactMap(\.stableText)
                    .map(\.attributedText.string).joined()
                    + session.displayablePendingLiteralTail
                if prefix.contains(#"\int"#) {
                    #expect(!painted.contains("^{"), "prefix \(prefix)")
                    #expect(!painted.contains("$"), "prefix \(prefix)")
                }
                // Nothing painted is ever taken back (a `$ ` painted and then
                // withdrawn when `\` arrives would fail here).
                #expect(painted.hasPrefix(previousPainted), "prefix \(prefix)")
                previousPainted = painted
            }
            return session
        }

        let formula = stream(#"实质是判断 $ \int_{0}^{+\infty}|f(t)e^{-st}|dt $ 是否收敛。"#)
        #expect(attachments(in: formula) == 1)

        let price = stream("价格 $ 5，折后 $x$ 元")
        #expect(attachments(in: price) == 1)
        #expect(price.renderItems.map(\.markdown).joined().contains("$ 5"))
    }

    /// The local Qwen3 models pad every inline formula (`$ a_n $`). Each
    /// padded opener is held until its closer, so no dollar or raw body is
    /// ever painted and no painted glyph is taken back; padded prices are
    /// released as prose on the byte that rules the formula out.
    @MainActor
    @Test
    func variableLedPaddedDollarFormulasStreamWithoutPaintingSource() throws {
        func attachments(in session: AssistantStreamingMarkdownRenderSession) -> Int {
            session.renderBlocks.compactMap(\.stableText).reduce(0) { count, text in
                var found = 0
                text.attributedText.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: text.attributedText.length)
                ) { value, _, _ in
                    if value is NSTextAttachment { found += 1 }
                }
                return count + found
            }
        }
        func stream(
            _ text: String,
            paintsDollars: Bool,
            retractsOneLetterPreview: Bool = false
        ) -> AssistantStreamingMarkdownRenderSession {
            let characters = Array(text)
            let session = AssistantStreamingMarkdownRenderSession(
                content: String(characters.prefix(1)),
                isFinal: false
            )
            var previousPainted = ""
            for end in 2...characters.count {
                let prefix = String(characters.prefix(end))
                _ = session.update(content: prefix, isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "prefix \(prefix)")
                let painted = session.renderBlocks.compactMap(\.stableText)
                    .map(\.attributedText.string).joined()
                    + session.displayablePendingLiteralTail
                if !paintsDollars {
                    #expect(!painted.contains("$"), "prefix \(prefix)")
                }
                // `$A` previews one letter as math, as before this rule; the
                // second letter withdraws it. Nothing longer is withdrawn.
                let withdrawsOneLetter = retractsOneLetterPreview
                    && previousPainted.hasSuffix("\u{FFFC}")
                    && painted.hasPrefix(String(previousPainted.dropLast()))
                #expect(
                    painted.hasPrefix(previousPainted) || withdrawsOneLetter,
                    "prefix \(prefix)"
                )
                previousPainted = painted
            }
            _ = session.update(content: text, isFinal: true)
            return session
        }

        let formulas = stream(
            "其中，$ a_n $ 是实数或复数，$ x $ 是变量；在 $ |x|< R $ 时收敛，$ R = 0 $ 时只有一项。",
            paintsDollars: false
        )
        #expect(attachments(in: formulas) == 4)

        // Named variables and indexed entries are held the same way.
        let named = stream(
            "拥塞窗口 $cwnd$ 和阈值 $ssthresh$，输出 $E[k]$ 与 $x[0],x[2],x[4]$。",
            paintsDollars: false
        )
        #expect(attachments(in: named) == 4)
        let ticker = stream("股票 $AAPL$ 涨了", paintsDollars: true, retractsOneLetterPreview: true)
        #expect(attachments(in: ticker) == 0)
        // A held word that turns out to be prose is released without a
        // preview to take back.
        let prose = stream("变量 $path and more", paintsDollars: true, retractsOneLetterPreview: true)
        #expect(attachments(in: prose) == 0)
        #expect(prose.renderItems.map(\.markdown).joined() == "变量 $path and more")

        for prose in ["价格 $ 5 美元，折后 $x$ 元", "cost $ 5 and $ 10 total"] {
            let session = stream(prose, paintsDollars: true)
            #expect(
                session.renderItems.map(\.markdown).joined().contains("$ 5"),
                "\(prose)"
            )
        }
    }

    @MainActor
    @Test
    func emptyOrderedSeedStaysPrivateUntilARealListShapeArrives() {
        let heading = "学习建议"
        let partial = heading + "\n\n1."

        // Streamed: the bare marker is never painted, so the revision in
        // which normalization drops it (a bullet follows) is accepted, and so
        // is every later one. It used to be painted, the ledger rejected the
        // deleting revision, and the answer froze until reopened.
        let bulleted = [
            partial + "\n\n- 《C++ Primer》",
            partial + "\n\n- 《C++ Primer》\n- 《Effective C++》",
            partial + "\n\n- 《C++ Primer》\n- 《Effective C++》\n\n最后总结。",
        ]
        let session = AssistantStreamingMarkdownRenderSession(
            content: partial,
            isFinal: false
        )
        #expect(session.renderBlocks.map(\.markdown) == [heading])
        for revision in bulleted {
            _ = session.update(content: revision, isFinal: false)
            #expect(session.didAcceptLastLedgerRevision)
            #expect(!session.renderBlocks.contains { $0.markdown == "1." })
        }
        _ = session.update(content: bulleted.last!, isFinal: true)
        let reopened = AssistantStreamingMarkdownRenderSession(
            content: bulleted.last!,
            isFinal: true
        )
        #expect(
            session.renderBlocks.map(\.markdown)
                == reopened.renderBlocks.map(\.markdown)
        )
        #expect(session.renderBlocks.last?.markdown == "最后总结。")

        // Followed by prose the marker is kept, and painted once it is sealed,
        // exactly as the completed answer shows it.
        let prose = partial + "\n\n普通说明。"
        let proseSession = AssistantStreamingMarkdownRenderSession(
            content: partial,
            isFinal: false
        )
        _ = proseSession.update(content: prose, isFinal: false)
        #expect(proseSession.didAcceptLastLedgerRevision)
        #expect(
            proseSession.renderBlocks.map(\.markdown)
                == AssistantStreamingMarkdownRenderSession(
                    content: prose,
                    isFinal: true
                ).renderBlocks.map(\.markdown)
        )
    }

    @Test
    func sourceCommitterDoesNotThrottleMutableURLs() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "查看 https://example.com?q=hel",
                isFinal: false
            ) == Self.withoutHeldWord("查看 https://example.com?q=hel")
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "查看 https://example.com?q=help。",
                isFinal: false
            ) == "查看 https://example.com?q=help。"
        )
    }

    @Test
    func sourceCommitterStreamsSingleMarkerEmphasisInsideTheMutableTail() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "This is _ital",
                isFinal: false
            ) == Self.withoutHeldWord("This is _ital")
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                // A trailing ASCII period remains ambiguous until the next
                // byte: it may still become a decimal/version token. The
                // following space seals both the emphasis and the word.
                of: "This is _italic_. ",
                isFinal: false
            ) == "This is _italic_. "
        )
    }

    @MainActor
    @Test
    func streamingFinalizationAndRestorationUseTheSameCanonicalRenderPlan() {
        let content = #"""
        ### 性能说明

        普通文本包含 `std::vector` 与 \(x_i\)。

        - **实时日志：** 持续采集会增加功耗。
        - 普通提醒保持项目符号。

        | 项目 | 说明 |
        | --- | --- |
        | CPU | 持续采样 |
        """#
        let live = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: false
        )
        let liveBlocks = live.renderBlocks

        #expect(live.renderItems.allSatisfy { $0.presentationMode == .completed })

        live.update(content: content, isFinal: true)
        let restored = AssistantStreamingMarkdownRenderSession(
            content: content,
            isFinal: true
        )

        #expect(live.renderItems == restored.renderItems)
        #expect(live.renderBlocks.count == liveBlocks.count)
        for (before, after) in zip(liveBlocks, live.renderBlocks) {
            #expect(before === after)
        }
    }

    @MainActor
    @Test
    func scheduledTerminalUpdateCommitsRichTableAndMathWithoutALiteralTail() {
        let streamingPrefix = """
        ## 9. 关键符号说明

        | 符号 | 说明 |
        """
        let completedSource = #"""
        ## 9. 关键符号说明

        | 符号 | 说明 |
        | --- | --- |
        | \(X \in \mathbb{R}^{n \times d}\) | 原始数据矩阵 |
        | \(\widetilde{X} \in \mathbb{R}^{n \times d}\) | 中心化后的数据矩阵 |
        | \(\Sigma \in \mathbb{R}^{d \times d}\) | 协方差矩阵 |
        """#
        let session = AssistantStreamingMarkdownRenderSession(
            content: streamingPrefix,
            isFinal: false
        )

        session.scheduleUpdate(
            content: completedSource,
            isFinal: true
        )

        #expect(session.pendingLiteralTail.isEmpty)
        #expect(session.renderItems.contains { item in
            item.markdown.contains("| --- | --- |")
                && item.markdown.contains(#"\mathbb{R}"#)
        })
        #expect(session.renderBlocks.contains { $0.stableTable != nil })
    }

    @MainActor
    @Test
    func scheduledTerminalUpdateCannotBeOverwrittenByOlderPreparation() async {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "正文（",
            isFinal: false
        )
        session.scheduleUpdate(
            content: #"正文（满足 \(w^\top w = 1\)"#,
            isFinal: false
        )
        let terminalSource = #"正文（满足 \(w^\top w = 1\)）后继续。"#

        session.scheduleUpdate(
            content: terminalSource,
            isFinal: true
        )
        await Task.yield()
        await Task.yield()

        #expect(session.pendingLiteralTail.isEmpty)
        #expect(
            session.renderItems.map(\.markdown)
                .joined(separator: "\n")
                .contains("）后继续。")
        )
    }

    @Test
    func sourceCommitterBuffersInlineAndDisplayMathUntilTheirGlyphsAreStable() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}"#,
                isFinal: false
            ) == "解释率为 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}\)"#,
                isFinal: false
            ) == #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}\)"#
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"矩阵为 \[\mathbf{C} = X^\top X"#,
                isFinal: false
            ) == "矩阵为 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "样本数为 $n",
                isFinal: false
            ) == "样本数为 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "样本数为 $n$。",
                isFinal: false
            ) == "样本数为 $n$。"
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "价格为 $100，股票是 $AAPL",
                isFinal: false
            ) == Self.withoutHeldWord("价格为 $100，股票是 $AAPL")
        )
    }

    @Test
    func sourceCommitterKeepsCompactDollarArithmeticPrivateUntilItsCloser() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "在已找到前 $k-",
                isFinal: false
            ) == "在已找到前 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "在已找到前 $k-\n1",
                isFinal: false
            ) == "在已找到前 "
        )
        let committed = AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(
                of: "在已找到前 $k-\n1$ 个主成分",
                isFinal: false
            )
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(committed)
        #expect(normalized.contains("$k-1$"))
    }

    @Test
    func sourceCommitterKeepsDollarIntervalPrivateUntilItsCloser() {
        let visiblePrefix = "积分区间 "
        for partial in ["$[", "$[a", "$[a,", "$[a,b]"] {
            #expect(
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: visiblePrefix + partial,
                    isFinal: false
                ) == visiblePrefix
            )
        }

        let completed = visiblePrefix + "$[a,b]$ 有限"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func sourceCommitterKeepsDollarGroupIndexPrivateUntilItsCloser() {
        let visiblePrefix = "子群指数 "
        for partial in ["$[", "$[G", "$[G:", "$[G:H]"] {
            #expect(
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: visiblePrefix + partial,
                    isFinal: false
                ) == visiblePrefix
            )
        }

        let completed = visiblePrefix + "$[G:H]$ 是正整数"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func sourceCommitterKeepsDollarTuplePrivateUntilItsCloser() {
        let visiblePrefix = "考虑有序四元组 "
        for partial in ["$(", "$(x", "$(x,y", "$(x,y,z,", "$(x,y,z,w)"] {
            #expect(
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: visiblePrefix + partial,
                    isFinal: false
                ) == visiblePrefix,
                "\(partial)"
            )
        }

        let completed = visiblePrefix + "$(x,y,z,w)$，其中"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func sourceCommitterKeepsDollarFactorialPrivateUntilItsCloser() {
        let visiblePrefix = "其中 "
        for partial in ["$", "$k", "$k!"] {
            #expect(
                AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                    of: visiblePrefix + partial,
                    isFinal: false
                ) == visiblePrefix,
                "\(partial)"
            )
        }

        let completed = visiblePrefix + "$k!$ 表示阶乘"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    @MainActor
    func incompleteTableFormulaRowNeverPaintsItsOpenFormula() {
        let stableTable = "| 项目 | 含义 |\n| --- | --- |\n| 均值 | 数据中心 |\n"
        let partial = stableTable + #"| 重构误差 | \["#
            + "\n"
            + #"\lVert X-\widehat X\rVert_F^2 = \sum_{j=k+1}^{d}\lambda_j"#

        // The rows already painted stay painted; the row whose display
        // formula is still open never reaches the screen as raw `\[`.
        let session = AssistantStreamingMarkdownRenderSession(
            content: stableTable,
            isFinal: false
        )
        _ = session.update(content: partial, isFinal: false)
        let painted = session.renderBlocks.map(\.markdown).joined(separator: "\n")
        #expect(painted.contains("| 均值 | 数据中心 |"))
        #expect(!painted.contains(#"\["#))

        let complete = partial + "\n" + #"\] |"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: complete,
                isFinal: false
            ) == complete
        )
    }

    @Test
    @MainActor
    func activeTableRowHoldsItsOpenInlineFormula() {
        let stableTable = "| 判别法 | 含义 |\n| --- | --- |\n"
        let growingRow = stableTable + #"| 极限比较 | 极限 \(\lim_{x\to a^+}"#

        // The growing row is painted in the table up to its formula, never
        // with a raw unclosed `\(`.
        let session = AssistantStreamingMarkdownRenderSession(
            content: growingRow,
            isFinal: false
        )
        let painted = session.renderBlocks.map(\.markdown).joined(separator: "\n")
        #expect(painted.contains("| 极限比较 | 极限"))
        #expect(!painted.contains(#"\("#))

        let sealedRow = growingRow + #" f(x)\) |"# + "\n"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealedRow,
                isFinal: false
            ) == sealedRow
        )
    }

    @Test
    func sourceCommitterOwnsDoubleEscapedDisplayMathBeforeItBecomesVisible() {
        let partial = #"""
        等价形式：
        \\[
        \min_{W\in\mathbb{R}^{d\times k},W^TW=I}\lVert X-WW^TX\rVert_F^2
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == "等价形式：\n"
        )

        let completed = partial + "\n]\n后续正文。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
        let displays = AssistantMarkdownPipeline.parseBlocks(from: completed)
            .compactMap { block -> String? in
                guard case .displayMath(let latex) = block else { return nil }
                return latex
            }
        #expect(displays.count == 1)
        #expect(displays[0].contains(#"\min_{W\in\mathbb{R}"#))
    }

    @Test
    func sourceCommitterOwnsEverySlashOfMultiplyEscapedDisplayMath() {
        let partial = #"""
        PCA 等价于：
        \\\\[
        \min_{W^TW=I_k}\sum_{i=1}^{n}\lVert x_i-WW^Tx_i\rVert^2
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == "PCA 等价于：\n"
        )

        let completed = partial + "\n]\n后续正文。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func terminalMathPresentationOnlyReleasesPreviouslyHiddenReadableBytes() {
        let truncated = "PCA 的数学描述\n\n给定数据集 $X ="
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: truncated,
                isFinal: false
            ) == "PCA 的数学描述\n\n给定数据集 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: truncated,
                isFinal: true
            ) == "PCA 的数学描述\n\n给定数据集 X ="
        )

        let completeAtom = "推导可得，即 $w_i"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completeAtom,
                isFinal: false
            ) == "推导可得，即 "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completeAtom,
                isFinal: true
            ) == "推导可得，即 $w_i$"
        )
    }

    @Test
    func terminalEmptyDisplayPairDoesNotLeakTransportDelimiters() {
        let source = #"""
        第一主成分定义为
        \\\\[

        ]
        后续正文仍然保留。
        """#
        let terminal = AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: source, isFinal: true)

        #expect(!terminal.contains(#"\["#))
        #expect(!terminal.components(separatedBy: .newlines).contains("]"))
        #expect(terminal.contains("第一主成分定义为"))
        #expect(terminal.contains("后续正文仍然保留。"))
    }

    @Test
    func terminalRepairsKeepEveryPreviouslyCommittedPrefixByte() {
        let chunks = [
            "通常先对 $X",
            "通常先对 $X\n然后计算协方差。",
            "通常先对 $X\n然后计算协方差。\n$$"
        ]
        var previous = ""
        for chunk in chunks {
            let committed = AssistantStreamingMarkdownSourceCommitter
                .committedPrefix(of: chunk, isFinal: false)
            #expect(committed.hasPrefix(previous))
            previous = committed
        }

        let terminal = AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: chunks.last!, isFinal: true)
        #expect(terminal.hasPrefix(previous))
        #expect(!terminal.components(separatedBy: .newlines).contains("$$"))
        let normalized = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(terminal)
        #expect(normalized.contains("$X$"))
    }

    @MainActor
    @Test
    func unfinishedFormulaTableRowIsNeverPaintedAtFinalization() {
        let source = #"""
        | 项目 | 数学表达 |
        | --- | --- |
        | 降维投影 | \(Z=\widetilde XW_k\) |
        | 重构误差 | \[
        """#
        // The terminal presentation drops the row whose formula never
        // opened a body; the rows before it are kept.
        let terminal = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        ).renderBlocks.map(\.markdown).joined(separator: "\n")

        #expect(terminal.contains("降维投影"))
        #expect(!terminal.contains("重构误差"))
        #expect(!terminal.contains(#"\["#))
    }

    @Test
    func terminalMathManifestReplaysReadablePresentationAgainstRawContent() throws {
        let rawProviderContent = "PCA 的数学描述\n\n给定数据集 $X ="
        let manifest = try #require(
            AssistantMarkdownRenderManifestBuilder.make(
                for: rawProviderContent
            )
        )
        let replay = try #require(
            AssistantMarkdownRenderManifestBuilder.renderItems(
                from: manifest,
                content: rawProviderContent
            )
        )
        let replayedSource = replay.map(\.markdown).joined(separator: "\n\n")

        #expect(manifest.isCompatible(
            with: rawProviderContent,
            rendererVersion: AssistantMarkdownPipeline.cacheVersion
        ))
        #expect(replayedSource.contains("给定数据集 X ="))
        #expect(!replayedSource.contains("$X ="))
    }

    @Test
    func unclosedDisplayFormulaCannotWithholdARecognizableLaterProseBlock() {
        let source = #"""
        矩阵为：\[
        \widetilde{X} = ZW_K^\top
        下一节正文必须继续渲染。
        """#

        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )

        let lowConfidence = #"普通文字 \[仍在输入"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: lowConfidence,
                isFinal: false
            ) == "普通文字 "
        )
    }

    @Test
    func malformedSingleDollarMathNeverWithholdsLaterParagraphs() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "$X=",
                isFinal: false
            ).isEmpty
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"$X=\begin{bmatrix}x_1^T"#,
                isFinal: false
            ).isEmpty
        )

        let source = #"""
        $X=\begin{bmatrix}x_1^T \\ x_2^T\end{bmatrix}
        对每一列减去均值，普通说明继续显示。
        """#

        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )
    }

    @Test
    func genuineMultilineDollarDisplayMathWaitsForItsCloser() {
        let partial = """
        计算结果：
        $$
        X = \\begin{bmatrix}
        """
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == "计算结果：\n"
        )

        let completed = partial + "x_1 \\\\ x_2\\end{bmatrix}\n$$"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func blankLineInsideDollarDisplayNeverCommitsLiteralDelimiters() {
        let partial = #"""
        主成分得分为：
        $$ t_{ik} = \mathbf{x}_i^T v_k.
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == "主成分得分为：\n"
        )

        let recoverable = partial + "\n"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: recoverable,
                isFinal: false
            ) == recoverable
        )

        let normalizedRecovery = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(recoverable)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(normalizedRecovery.contains(#"""
        $$ t_{ik} = \mathbf{x}_i^T v_k.
        $$
        """#))

        let lateCloser = recoverable + "$$\n后续正文。"
        let normalizedLateCloser = AssistantMarkdownTransportNormalizer
            .normalizePreservingMarkdownDelimiters(lateCloser)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(normalizedLateCloser.hasPrefix(normalizedRecovery))
        #expect(
            normalizedLateCloser.components(separatedBy: .newlines)
                .filter { $0.trimmingCharacters(in: .whitespaces) == "$$" }
                .count == 1
        )
    }

    @Test
    func sourceCommitterStreamsABareMatrixInsideTheMutableTail() {
        let partial = "说明：\nX = \\begin{bmatrix}x_1^T \\\\ x_2^T\\end{bmatrix}"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == partial
        )

        let sealed = partial + #"\in\mathbb{R}^{n\times p}"# + "\n"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )
    }

    @Test
    func sourceCommitterDoesNotSpeculateAboutALineLeadingAssignment() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\nX = ",
                isFinal: false
            ) == "说明：\nX = "
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\n普通文字 = 保持正文。",
                isFinal: false
            ) == "说明：\n普通文字 = 保持正文。"
        )
    }

    @Test
    func sourceCommitterStreamsTheExplicitTeXTailOfUndelimitedEquations() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\nExplained_j = \\frac{\\lambda_j}{",
                isFinal: false
            ) == "说明：\nExplained_j = \\frac{\\lambda_j}{"
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\nX=ZU_k^T+1_n\\mu^T",
                isFinal: false
            ) == Self.withoutHeldWord("说明：\nX=ZU_k^T+1_n\\mu^T")
        )
        let sealed = "说明：\nX=ZU_k^T+1_n\\mu^T\n后续正文。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\n普通文字 = 保持正文。",
                isFinal: false
            ) == "说明：\n普通文字 = 保持正文。"
        )
    }

    @Test
    func sourceCommitterDoesNotHoldAnUndelimitedInlineEquation() {
        let partial = #"投影结果：Z = X\,U_k"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == Self.withoutHeldWord(partial)
        )

        let sealed = partial + #" \in \mathbb R^{n\times k}，其中 Z 为结果。"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )

        let ordinary = "版本说明：Version = stable，普通文字立即显示。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: ordinary,
                isFinal: false
            ) == ordinary
        )
    }

    @Test
    func completedMembershipStreamsBeforeAParentheticalNormFinishes() {
        let checkpoint = #"对于单位向量 w \in \mathbb{R}^{d}("#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: checkpoint,
                isFinal: false
            ) == checkpoint
        )

        let growingNorm = checkpoint + #"\|w"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: growingNorm,
                isFinal: false
            ) == Self.withoutHeldWord(growingNorm)
        )

        let completed = checkpoint + #"\|w\|_2=1)，后续正文。"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func sourceCommitterDoesNotGuessThatPlainLatinSymbolsAreMath() {
        let introduction = "PCA 寻找一组正交方向（主成分） "
        let partial = introduction + "w_1,w_2,"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == partial
        )

        let relationOnly = introduction + #"w_1,w_2,...,w_k \in"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: relationOnly,
                isFinal: false
            ) == relationOnly
        )

        let sealed = relationOnly + #" \mathbb R^p，满足正交约束。"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )

        let rolePartial = "主成分为 U"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: rolePartial,
                isFinal: false
            ) == Self.withoutHeldWord(rolePartial)
        )
        let roleSealed = rolePartial + " 的列。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: roleSealed,
                isFinal: false
            ) == roleSealed
        )

        let requestedMatrixPartial = "求 S"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: requestedMatrixPartial,
                isFinal: false
            ) == Self.withoutHeldWord(requestedMatrixPartial)
        )
        let requestedMatrixSealed = requestedMatrixPartial + " 的特征值和特征向量："
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: requestedMatrixSealed,
                isFinal: false
            ) == requestedMatrixSealed
        )

        let bracedMatrixPartial = "协方差矩阵 {S"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: bracedMatrixPartial,
                isFinal: false
            ) == Self.withoutHeldWord(bracedMatrixPartial)
        )
        let bracedMatrixSealed = bracedMatrixPartial + "} 的特征向量。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: bracedMatrixSealed,
                isFinal: false
            ) == bracedMatrixSealed
        )

        let symmetricMatrixPartial = "因为 S"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: symmetricMatrixPartial,
                isFinal: false
            ) == Self.withoutHeldWord(symmetricMatrixPartial)
        )
        let symmetricMatrixSealed = symmetricMatrixPartial + " 是对称矩阵。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: symmetricMatrixSealed,
                isFinal: false
            ) == symmetricMatrixSealed
        )
    }

    @Test
    func sourceCommitterDoesNotHoldLineLeadingOrdinaryAssignments() {
        let ordinary = "Version = stable，C++ 普通正文立即显示。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: ordinary,
                isFinal: false
            ) == ordinary
        )

        let result = "Result = ordinary prose，后续文字立即显示。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: result,
                isFinal: false
            ) == result
        )

        // A delimiter-free matrix is not held either: holding it until its
        // environment closed stopped every later byte. It streams,
        // and terminal normalization classifies the finished line.
        let mathematical = #"X = \begin{bmatrix}"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: mathematical,
                isFinal: false
            ) == mathematical
        )
    }

    @Test
    func sourceCommitterDoesNotHoldMalformedUndelimitedMathAfterAClosedSpan() {
        let partial = #"已有 \(x_i\)，投影：Z = X\,U_k"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == Self.withoutHeldWord(partial)
        )

        let sealed = partial + #" \in ℝ(n×p)，后续普通文字立即显示。"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: sealed,
                isFinal: false
            ) == sealed
        )
    }

    @Test
    func malformedInlineMarkupNeverWithholdsLaterPhysicalLines() {
        let source = #"""
        第一行有损坏的 \(公式
        C++ 是一门通用编程语言。
        后续正文继续显示。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )

        let strong = "第一行有 **未闭合强调\nC++ 普通正文继续。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: strong,
                isFinal: false
            ) == strong
        )
    }

    @Test
    func sourceCommitterDoesNotTreatPlainStandaloneBracketsAsTeXDelimiters() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: "说明：\n[\n",
                isFinal: false
            ) == "说明：\n[\n"
        )
        let partial = "说明：\n[\nMSE=\\frac{1}{np}\\sum_{j=1}^{p}\\lambda_j"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: partial,
                isFinal: false
            ) == partial
        )

        let completed = partial + "\n]"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: completed,
                isFinal: false
            ) == completed
        )
    }

    @Test
    func malformedDisplayOpenersNeverWithholdLaterMarkdownParagraphs() {
        let bracket = #"""
        公式：
        [
        MSE=\frac{1}{n}\sum_{j=1}^{p}\lambda_j

        C++ 是一门通用编程语言。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: bracket,
                isFinal: false
            ) == bracket
        )

        let tex = #"""
        公式：\[
        MSE=\frac{1}{n}\sum_{j=1}^{p}\lambda_j

        后续普通文字继续出现。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: tex,
                isFinal: false
            ) == tex
        )

        let dollars = #"""
        $$
        MSE=\frac{1}{n}\sum_{j=1}^{p}\lambda_j

        后续普通文字继续出现。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: dollars,
                isFinal: false
            ) == dollars
        )
    }

    @Test
    func sourceCommitterStreamsIncompleteBareLatexCommandsAndFontArguments() {
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"特征值为 \lamb"#,
                isFinal: false
            ) == #"特征值为 \lamb"#
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"特征向量为 \mathbf{u"#,
                isFinal: false
            ) == Self.withoutHeldWord(#"特征向量为 \mathbf{u"#)
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"特征向量为 \mathbf{u}_j。"#,
                isFinal: false
            ) == #"特征向量为 \mathbf{u}_j。"#
        )
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: #"特征向量为 \mathbf{u}_j"#,
                isFinal: false
            ) == Self.withoutHeldWord(#"特征向量为 \mathbf{u}_j"#)
        )
    }

    /// A frame that stops right at a `]` inside an open `\[` cannot tell a
    /// provider's raw closer from the formula's own bracket. Releasing it
    /// painted `[` and loose formula pieces for one frame.
    @Test(arguments: [
        "可以直接求极限：\n\\[\n\\int_1^{\\infty} \\frac{1}{x^2} dx = \\lim_{b\\to\\infty} \\left[ -\\frac{1}{x} \\right]",
        "其中  \n\\[\nQ = [q_1,\\ldots,q_p]",
        "其中  \n\\[\nQ = [q_1,\\ldots,q_p]  ",
    ])
    func sourceCommitterHoldsAnOpenDisplayFormulaWhenAFrameStopsAtABracket(content: String) {
        let prefix = AssistantStreamingMarkdownSourceCommitter.committedPrefix(
            of: content,
            isFinal: false
        )
        #expect(!prefix.contains("\\["), "\(prefix)")
        // The next character decides, and the formula's own bracket stays
        // inside the formula.
        let continued = content.trimmingCharacters(in: .whitespaces) + " \\in \\mathbb R"
        #expect(
            !AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: continued,
                isFinal: false
            ).contains("\\[")
        )
    }

    @Test
    func sourceCommitterDoesNotBufferCompletedUnbracedMathArgumentsOrRawDisplayCloser() {
        let unbraced = #"""
        协方差 Σ∈\mathbb R^{p\times p} 为方阵。
        后续正文。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: unbraced,
                isFinal: false
            ) == unbraced
        )

        let mismatchedDisplay = #"""
        重构误差为 \[
        MSE=\frac{1}{n}\lVert X-ZW^\top\rVert_F^2
        =\frac{1}{n}\sum_{j=k+1}^{p}\lambda_j ] 该式表明误差来自舍弃项。
        后续正文。
        """#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: mismatchedDisplay,
                isFinal: false
            ) == mismatchedDisplay
        )

        // A half-typed delimiter-free command is released too; holding it
        // is the speculative barrier committedPrefix rules out.
        let incomplete = #"特征空间为 \mathbb"#
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: incomplete,
                isFinal: false
            ) == incomplete
        )
    }

    @Test
    func renderLedgerRevealsClosedMathWithoutReplacingVisiblePrefix() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let partial = ledger.renderItems(
            for: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}"#
        )
        let partialItem = try #require(partial.first)
        #expect(partialItem.markdown.contains("解释率为"))
        #expect(partialItem.markdown.contains(#"\("#))

        let completed = ledger.renderItems(
            for: #"解释率为 \(\frac{\lambda_i}{\sum_{j=1}^{d}\lambda_j}\)"#
        )
        let completedItem = try #require(completed.first)
        #expect(completedItem.id == partialItem.id)
        #expect(
            AssistantStreamingMarkdownSourceCommitter.isBoundedMutableTailRevision(
                from: partialItem.markdown,
                to: completedItem.markdown
            )
        )

        let rendered = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(
                from: completedItem.markdown,
                presentationMode: completedItem.presentationMode
            )
        )
        var attachmentCount = 0
        rendered.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: rendered.length)
        ) { value, _, _ in
            if value is NSTextAttachment {
                attachmentCount += 1
            }
        }
        #expect(attachmentCount == 1)
        #expect(!rendered.string.contains("\\"))
        #expect(!rendered.string.contains("_"))
    }

    @Test
    func renderLedgerRefinesAClosedStrongSpanInsideTheMutableTail() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()

        let partial = ledger.renderItems(for: "C++ 是一门 **通用、编译型")
        let partialItem = try #require(partial.first)
        #expect(partialItem.markdown == "C++ 是一门 **通用、编译型")

        let completed = ledger.renderItems(for: "C++ 是一门 **通用、编译型** 的语言。")
        let completedItem = try #require(completed.first)
        #expect(completedItem.id == partialItem.id)
        #expect(
            AssistantStreamingMarkdownSourceCommitter.isBoundedMutableTailRevision(
                from: partialItem.markdown,
                to: completedItem.markdown
            )
        )

        let partialText = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(
                from: partialItem.markdown,
                presentationMode: partialItem.presentationMode
            )
        )
        let completedText = AssistantMarkdownAttributedTextRenderer.render(
            AssistantMarkdownPipeline.parseBlocks(
                from: completedItem.markdown,
                presentationMode: completedItem.presentationMode
            )
        )
        _ = try #require(
            AssistantMarkdownAttributedTextUpdate.streamingMutableTailPatch(
                current: partialText,
                next: completedText
            )
        )
        let strongCharacterIndex = (completedText.string as NSString).range(of: "通").location
        let completedFont = try #require(
            completedText.attribute(
                .font,
                at: strongCharacterIndex,
                effectiveRange: nil
            ) as? UIFont
        )
        #expect(completedFont.fontName != AssistantMarkdownStyle.bodyUIFont.fontName)
    }

    @Test
    func everyVisibleStreamingSectionKeepsItsKindAndOnlyRefinesABoundedTail() {
        let response = """
        ### 什么是 C++？

        C++ 是一门 **通用、编译型** 的编程语言。

        - 性能极高：编译为原生代码，适合系统软件。
        - 控制力强：允许精细管理内存和硬件。

        以下为里程碑版本：
        | 标准 | 发布年份 | 核心变化
        ||------|---------|----------||
        C++98 | 1998 | 首个正式标准 |
        | C++11 | 2011 | 智能指针与 Lambda |
        """
        let ledger = AssistantStreamingMarkdownRenderLedger()
        var previousSections: [String: StreamingSectionSnapshot] = [:]

        for end in response.indices {
            let next = response.index(after: end)
            let prefix = String(response[..<next])
            let items = ledger.renderItems(for: prefix)
            var currentSections: [String: StreamingSectionSnapshot] = [:]

            for item in items {
                let sections = AssistantMarkdownPipeline.renderSections(
                    from: item.markdown,
                    usesCompletionLayout: false,
                    presentationMode: item.presentationMode
                )
                for (offset, section) in sections.enumerated() {
                    let key = "\(item.id):\(offset)"
                    let snapshot = StreamingSectionSnapshot(section)
                    if let previous = previousSections[key] {
                        #expect(
                            snapshot.kind == previous.kind,
                            "prefix=\(String(reflecting: prefix)) item=\(String(reflecting: item.markdown)) previous=\(previous.kind):\(previous.visibleLeafTexts) next=\(snapshot.kind):\(snapshot.visibleLeafTexts)"
                        )
                        for index in previous.visibleLeafTexts.indices {
                            #expect(snapshot.visibleLeafTexts.indices.contains(index))
                            if snapshot.visibleLeafTexts.indices.contains(index) {
                                let previousText = previous.visibleLeafTexts[index]
                                let nextText = snapshot.visibleLeafTexts[index]
                                #expect(
                                    nextText.hasPrefix(previousText)
                                        || AssistantStreamingMarkdownSourceCommitter
                                            .isBoundedMutableTailRevision(
                                                from: previousText,
                                                to: nextText
                                            )
                                )
                            }
                        }
                    }
                    currentSections[key] = snapshot
                }
            }
            previousSections = currentSections
        }
    }

    @Test
    func everyVisibleRenderItemSurvivesActiveToFrozenTransitions() {
        let response = """
        ### 什么是 C++？

        C++ 是一门 **通用、编译型** 的编程语言，支持过程式与面向对象编程。

        ### 优点

        - 性能极高：编译为原生代码。
        - 控制力强：可以精细管理资源。

        总结 C++ 兼具高层抽象与底层控制能力。
        """
        let ledger = AssistantStreamingMarkdownRenderLedger()
        var visibleByID: [String: String] = [:]

        for end in response.indices {
            let next = response.index(after: end)
            let prefix = String(response[..<next])
            let items = ledger.renderItems(for: prefix)
            let currentByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.markdown) })

            for (id, visibleMarkdown) in visibleByID {
                #expect(currentByID[id] != nil)
                if let currentMarkdown = currentByID[id] {
                    #expect(
                        currentMarkdown.hasPrefix(visibleMarkdown)
                            || AssistantStreamingMarkdownSourceCommitter
                                .isBoundedMutableTailRevision(
                                    from: visibleMarkdown,
                                    to: currentMarkdown
                                )
                    )
                }
            }

            visibleByID = currentByID
        }
    }

    @Test
    func keepsAllContentActiveWhenThereIsNoStableBoundary() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: "### 标题\n正在生成 **重点"
        )

        #expect(snapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: nil,
            activeMarkdown: "### 标题\n正在生成 **重点"
        ))
    }

    @Test
    func freezesPrefixBeforeLastParagraphBreak() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            ### 已完成标题

            正在生成 **重点
            """
        )

        #expect(snapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: "### 已完成标题",
            activeMarkdown: "正在生成 **重点"
        ))
    }

    @Test
    func freezesOnlyUpToTheLatestStableParagraphBoundary() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            ### 第一段

            - 已完成项目

            尾段正在生成
            """
        )

        #expect(snapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: """
            ### 第一段

            - 已完成项目
            """,
            activeMarkdown: "尾段正在生成"
        ))
    }

    @Test
    func frozenTableUsesGFMWhileTheActiveTailRemainsUnsealed() {
        let snapshot = AssistantMarkdownPipeline.streamingSnapshot(
            from: """
            | Name | Value |
            | --- | --- |
            | A | 1 |

            - unfinished
            """
        )

        #expect(snapshot.frozenMarkdownBlocks == [
            """
            | Name | Value |
            | --- | --- |
            | A | 1 |
            """
        ])
        #expect(snapshot.activeMarkdown == "- unfinished")
        #expect(
            AssistantMarkdownParseRouter.parse(snapshot.frozenMarkdownBlocks[0]).engine == .gfm
        )
    }

    @Test
    func exposesFrozenPrefixAsStableBlocksForCaching() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            ### 第一段

            - 已完成项目

            尾段正在生成
            """
        )

        #expect(snapshot.frozenMarkdownBlocks == [
            "### 第一段",
            "- 已完成项目"
        ])
        #expect(snapshot.frozenMarkdown == """
        ### 第一段

        - 已完成项目
        """)
    }

    @Test
    func blankLinesInsideDisplayMathNeverSplitItsAtomicSnapshotBlock() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: #"""
            目标：最大化投影方差。

            \[
            \begin{aligned}
            w_1 &= \operatorname{argmax}_{\lVert w\rVert=1}

                \operatorname{Var}(Xw) \\
                &= \operatorname{argmax}_{\lVert w\rVert=1}
                   \frac{1}{n}\lVert Xw\rVert^2
            \end{aligned}
            \]

            其中
            """#
        )

        #expect(snapshot.frozenMarkdownBlocks == [
            "目标：最大化投影方差。",
            #"""
            \[
            \begin{aligned}
            w_1 &= \operatorname{argmax}_{\lVert w\rVert=1}

                \operatorname{Var}(Xw) \\
                &= \operatorname{argmax}_{\lVert w\rVert=1}
                   \frac{1}{n}\lVert Xw\rVert^2
            \end{aligned}
            \]
            """#
        ])
        #expect(snapshot.activeMarkdown == "其中")
    }

    @Test
    func finalLedgerKeepsBlankLineAlignedFormulaBodyAndDelimitersTogether() throws {
        let source = #"""
        第一主成分方向定义为：

        \[
        \begin{aligned}
        w_1 &= \operatorname{argmax}_{\lVert w\rVert=1}

            \operatorname{Var}(Xw) \\
            &= \operatorname{argmax}_{\lVert w\rVert=1}
               \frac{1}{n}\lVert Xw\rVert^2
        \end{aligned}
        \]

        其中 w_1 为最优方向。
        """#
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let items = ledger.renderItems(for: source, isFinal: true)
        let sections = items.flatMap { item in
            AssistantMarkdownPipeline.renderSections(
                from: item.markdown,
                usesCompletionLayout: false,
                presentationMode: item.presentationMode,
                parseEngine: item.parseEngine
            )
        }
        let formulas = sections.compactMap { section -> String? in
            guard case .displayMath(let latex, _) = section else { return nil }
            return latex
        }

        #expect(formulas.count == 1)
        let formula = try #require(formulas.first)
        #expect(formula.contains(#"\begin{aligned}"#))
        #expect(formula.contains(#"\operatorname{argmax}"#))
        #expect(formula.contains(#"\frac{1}{n}"#))
        let visibleText = sections.compactMap { section -> String? in
            guard case .text(let attributedText) = section else { return nil }
            return attributedText.string
        }.joined(separator: "\n")
        #expect(!visibleText.contains(#"\["#))
        #expect(!visibleText.contains(#"\]"#))
    }

    @Test
    func exposesStableFrozenBlockItemsForSwiftUIDiffing() {
        let firstSnapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            ### 第一段

            - 已完成项目

            尾段正在生成
            """
        )
        let secondSnapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            ### 第一段

            - 已完成项目

            尾段正在生成更多内容
            """
        )

        #expect(firstSnapshot.frozenMarkdownBlockItems.map(\.id) == secondSnapshot.frozenMarkdownBlockItems.map(\.id))
        #expect(firstSnapshot.frozenMarkdownBlockItems.map(\.markdown) == [
            "### 第一段",
            "- 已完成项目"
        ])
    }

    @Test
    func keepsDuplicateFrozenBlockItemsUniquelyIdentifiable() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            重复段落

            重复段落

            尾段正在生成
            """
        )

        #expect(snapshot.frozenMarkdownBlockItems.map(\.markdown) == [
            "重复段落",
            "重复段落"
        ])
        #expect(Set(snapshot.frozenMarkdownBlockItems.map(\.id)).count == 2)
    }

    @Test
    func preservesSectionIDsWhenOnlyTheTailGrows() {
        let first = AssistantMarkdownPipeline.renderSectionItems(
            from: "### 已完成\n\n- 第一项\n\n尾段",
            usesCompletionLayout: false,
            presentationMode: .streaming
        )
        let second = AssistantMarkdownPipeline.renderSectionItems(
            from: "### 已完成\n\n- 第一项\n\n尾段继续",
            usesCompletionLayout: false,
            presentationMode: .streaming
        )

        #expect(first.prefix(2).map(\.id) == second.prefix(2).map(\.id))
    }

    @Test
    func cacheReusesSnapshotForUnchangedContent() {
        let buildCount = LockedTestValue(0)
        let cache = AssistantStreamingMarkdownSnapshotCache { content, parent in
            buildCount.withValue { $0 += 1 }
            return AssistantStreamingMarkdownSnapshot(
                frozenMarkdown: nil,
                activeMarkdown: content
            )
        }

        let firstSnapshot = cache.snapshot(for: "正在生成")
        let secondSnapshot = cache.snapshot(for: "正在生成")

        #expect(firstSnapshot == secondSnapshot)
        #expect(buildCount.value == 1)
    }

    @Test
    func cacheRebuildsSnapshotWhenContentChanges() {
        let buildCount = LockedTestValue(0)
        let cache = AssistantStreamingMarkdownSnapshotCache { content, parent in
            buildCount.withValue { $0 += 1 }
            return AssistantStreamingMarkdownSnapshot(
                frozenMarkdown: nil,
                activeMarkdown: content
            )
        }

        _ = cache.snapshot(for: "正在生成")
        let updatedSnapshot = cache.snapshot(for: "正在生成更多内容")

        #expect(updatedSnapshot.activeMarkdown == "正在生成更多内容")
        #expect(buildCount.value == 2)
    }

    @Test
    func cacheOnlyRebuildsPreviousActiveTailWhenContentAppends() {
        let builderInputs = LockedTestValue<[String]>([])
        let cache = AssistantStreamingMarkdownSnapshotCache { content, parent in
            builderInputs.withValue { $0.append(content) }
            return AssistantStreamingMarkdownSnapshotBuilder.snapshot(from: content, under: parent)
        }

        _ = cache.snapshot(
            for: """
            ### 已冻结

            正在生成
            """
        )
        let updatedSnapshot = cache.snapshot(
            for: """
            ### 已冻结

            正在生成

            新尾段
            """
        )

        #expect(builderInputs.value == [
            """
            ### 已冻结

            正在生成
            """,
            """
            正在生成

            新尾段
            """
        ])
        #expect(updatedSnapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdownBlocks: [
                "### 已冻结",
                "正在生成"
            ],
            activeMarkdown: "新尾段"
        ))
    }

    /// The pass that moves shallow children leaves U+2028 and the like as
    /// line feeds, so its result has more lines than the source has `\n`.
    @Test(arguments: ["\u{2028}", "\u{2029}", "\u{85}", "\u{0B}", "\u{0C}"])
    func otherLineSeparatorsNeitherTrapNorDropTheActiveBlock(separator: String) {
        let first = "甲\(separator)乙\(separator)丙。\n\n末段"
        let cache = AssistantStreamingMarkdownSnapshotCache()
        #expect(cache.snapshot(for: first).activeMarkdown == "末段")
        #expect(cache.snapshot(for: first + "继续").activeMarkdown == "末段继续")

        let reopened = AssistantStreamingMarkdownRenderSession(content: first, isFinal: true)
        #expect(reopened.renderBlocks.last?.stableText?.attributedText.string == "末段")
    }

    @Test
    func cacheFallsBackToFullRebuildWhenContentDoesNotAppend() {
        let builderInputs = LockedTestValue<[String]>([])
        let cache = AssistantStreamingMarkdownSnapshotCache { content, parent in
            builderInputs.withValue { $0.append(content) }
            return AssistantStreamingMarkdownSnapshotBuilder.snapshot(from: content, under: parent)
        }

        _ = cache.snapshot(for: "旧内容")
        _ = cache.snapshot(for: "完全不同的新内容")

        #expect(builderInputs.value == [
            "旧内容",
            "完全不同的新内容"
        ])
    }

    /// A formula still being written ends the ledger's source in a closed
    /// copy that the next revision replaces.
    /// The revision before the copy still starts the new one, so only its
    /// active block and what follows it are rebuilt, not the whole answer.
    @Test
    func cacheExtendsTheLastExtendedSnapshotWhenTheTailIsRewritten() {
        let builderInputs = LockedTestValue<[String]>([])
        let cache = AssistantStreamingMarkdownSnapshotCache { content, parent in
            builderInputs.withValue { $0.append(content) }
            return AssistantStreamingMarkdownSnapshotBuilder.snapshot(from: content, under: parent)
        }

        _ = cache.snapshot(for: "### 已冻结\n\n正在生成")
        _ = cache.snapshot(for: "### 已冻结\n\n正在生成 $x$")
        let rewritten = cache.snapshot(for: "### 已冻结\n\n正在生成 $x+y$")

        #expect(builderInputs.value == [
            "### 已冻结\n\n正在生成",
            "正在生成 $x$",
            "正在生成 $x+y$"
        ])
        #expect(rewritten == AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: "### 已冻结\n\n正在生成 $x+y$"
        ))
    }

    @Test
    func keepsClosedTableInFrozenPrefixWhenTailStartsAfterBlankLine() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            | 模块 | 作用 |
            | --- | --- |
            | 寄存器 | 保存临时数据 |

            下一段正在生成
            """
        )

        #expect(snapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: """
            | 模块 | 作用 |
            | --- | --- |
            | 寄存器 | 保存临时数据 |
            """,
            activeMarkdown: "下一段正在生成"
        ))
    }

    @Test
    func keepsUnsealedFieldListAsListInsteadOfCardDuringStreaming() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            - 简洁易读：语法接近自然语言。
            - 解释型语言：无需提前编译。
            - 动态类型：变量无需声明类型。
            """
        )

        let sections = AssistantMarkdownPipeline.renderSections(
            from: snapshot.activeMarkdown,
            usesCompletionLayout: false,
            presentationMode: .streaming
        )

        guard case .unorderedList(let items) = sections.first else {
            #expect(Bool(false), "Unsealed streaming tail should stay as an unordered list until the block is closed.")
            return
        }

        #expect(items.count == 3)
    }

    @Test
    func keepsSealedFieldListAsListDuringStreaming() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            - 简洁易读：语法接近自然语言。
            - 解释型语言：无需提前编译。
            - 动态类型：变量无需声明类型。

            下一段正在生成
            """
        )

        guard let sealedMarkdown = snapshot.frozenMarkdownBlocks.first else {
            #expect(Bool(false), "Expected the completed list to be sealed before the active tail.")
            return
        }

        let sections = AssistantMarkdownPipeline.renderSections(
            from: sealedMarkdown,
            usesCompletionLayout: false,
            presentationMode: .streaming
        )

        guard case .unorderedList(let items) = sections.first else {
            #expect(Bool(false), "Sealed field lists should keep their list form until completion.")
            return
        }

        #expect(items.count == 3)
    }

    @Test
    func keepsBlankLineSeparatedListItemsInOneStableBlock() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            - 性能卓越，资源开销可控。

            - 表达力强，可以精确控制硬件。

            挑战：
            - 语法复杂，学习曲线陡峭。
            """
        )

        #expect(snapshot.frozenMarkdownBlocks == [
            """
            - 性能卓越，资源开销可控。

            - 表达力强，可以精确控制硬件。
            """
        ])
        #expect(snapshot.activeMarkdown == """
        挑战：
        - 语法复杂，学习曲线陡峭。
        """)
    }

    @Test
    func independentlyRenderedChildBulletsShareOneVisualBaseline() throws {
        let source = """
        4. **多读经典书籍：**
        - 《C++ Primer》
          - 《Effective Modern C++》
          - 《The C++ Programming Language》
          - 《Effective STL》
        5. **实践项目：** 编写小型工具。
        """
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let items = ledger.renderItems(for: source, isFinal: true)
        let unorderedItems = items.compactMap { item -> [AssistantUnorderedListRenderItem]? in
            let sections = AssistantMarkdownPipeline.renderSections(
                from: item.markdown,
                usesCompletionLayout: false,
                presentationMode: item.presentationMode,
                parseEngine: item.parseEngine
            )
            guard sections.count == 1,
                  case .unorderedList(let rows) = sections[0] else {
                return nil
            }
            return rows
        }.flatMap { $0 }

        #expect(unorderedItems.count == 4)
        #expect(Set(unorderedItems.map(\.indentationLevel)) == [0])
        #expect(unorderedItems.allSatisfy { row in
            if case .bullet = row.presentation { return true }
            return false
        })
    }

    @Test
    func appendingDirtySiblingBulletsNeverRewritesTheVisibleFirstBullet() throws {
        let ledger = AssistantStreamingMarkdownRenderLedger()
        let firstSource = """
        4. **多读经典书籍：**
        - 《C++ Primer》
        """
        let firstItems = ledger.renderItems(for: firstSource, isFinal: false)
        let firstBullet = try #require(firstItems.last)

        let completeSource = """
        4. **多读经典书籍：**
        - 《C++ Primer》
          - 《Effective Modern C++》
          - 《The C++ Programming Language》
          - 《Effective STL》
        5. **实践项目：** 编写小型工具。
        """
        let finalItems = ledger.renderItems(for: completeSource, isFinal: true)
        let retainedBullet = try #require(
            finalItems.first(where: { $0.id == firstBullet.id })
        )

        #expect(retainedBullet.markdown.hasPrefix(firstBullet.markdown))
        let rows = AssistantMarkdownPipeline.renderSections(
            from: retainedBullet.markdown,
            usesCompletionLayout: false,
            presentationMode: retainedBullet.presentationMode,
            parseEngine: retainedBullet.parseEngine
        ).compactMap { section -> [AssistantUnorderedListRenderItem]? in
            guard case .unorderedList(let items) = section else { return nil }
            return items
        }.flatMap { $0 }
        #expect(rows.count == 4)
        #expect(Set(rows.map(\.indentationLevel)) == [0])
    }

    @MainActor
    @Test
    func ordinaryStreamingTextKeepsOneAppendOnlyAttributedOwner() throws {
        let session = AssistantStreamingMarkdownRenderSession(
            content: "已经显示的文本",
            isFinal: false
        )
        let block = try #require(session.renderBlocks.first)
        let textModel = try #require(block.stableText)

        session.update(
            content: "已经显示的文本继续生成，不应重新布局前缀。",
            isFinal: false
        )

        #expect(session.renderBlocks.first === block)
        #expect(block.stableText === textModel)
        #expect(textModel.attributedText.string == "已经显示的文本继续生成，不应重新布局前缀。")
        #expect(block.fallbackMarkdown == "已经显示的文本")
    }

    @Test
    func doesNotFreezeInsideAnUnclosedCodeFence() {
        let snapshot = AssistantStreamingMarkdownSnapshotBuilder.snapshot(
            from: """
            说明

            ```swift
            let value = 1
            """
        )

        #expect(snapshot == AssistantStreamingMarkdownSnapshot(
            frozenMarkdown: "说明",
            activeMarkdown: """
            ```swift
            let value = 1
            """
        ))
    }

    @MainActor
    @Test
    func attributedMutableTailCanRefineAnExistingGlyphWhenSuffixArrives() throws {
        let initial = NSAttributedString(
            string: "A",
            attributes: [.foregroundColor: UIColor.red]
        )
        let next = NSMutableAttributedString(
            string: "AB",
            attributes: [.foregroundColor: UIColor.blue]
        )
        next.addAttribute(
            .foregroundColor,
            value: UIColor.green,
            range: NSRange(location: 1, length: 1)
        )
        let model = AssistantStreamingMarkdownTextModel(
            attributedText: initial
        )

        #expect(model.update(with: next))
        #expect(model.attributedText.string == "AB")
        let originalColor = try #require(
            model.attributedText.attribute(
                .foregroundColor,
                at: 0,
                effectiveRange: nil
            ) as? UIColor
        )
        #expect(originalColor == .blue)
    }

    @Test
    func renderManifestReplaysCommittedBlockBoundaries() throws {
        let content = """
        # 标题

        正文包含 **强调**。
        """
        let manifest = try #require(
            AssistantMarkdownRenderManifestBuilder.make(for: content)
        )
        let replay = try #require(
            AssistantMarkdownRenderManifestBuilder.renderItems(
                from: manifest,
                content: content
            )
        )

        #expect(replay.map(\.id) == manifest.commits.map(\.id))
        #expect(replay.map(\.markdown) == manifest.commits.map(\.source))
        #expect(
            AssistantMarkdownRenderManifestBuilder.renderItems(
                from: manifest,
                content: content + "篡改"
            ) == nil
        )

        var corruptedManifest = manifest
        corruptedManifest.commits[0].source += "篡改"
        #expect(
            AssistantMarkdownRenderManifestBuilder.renderItems(
                from: corruptedManifest,
                content: content
            ) == nil
        )
    }

    /// A chunk ending in an incomplete entity (`&`, `&am`) is held until the
    /// entity is known. Holding used to discard the whole revision, so the
    /// bytes before the `&` in that chunk were painted nowhere: `(&a` left
    /// the code line at `atomic_store` with `&a` below it.
    @MainActor
    @Test
    func heldEntityKeepsTheBytesBeforeItInTheSameChunk() throws {
        let code = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        code.update(content: "```cpp\nstd::atomic_store", isFinal: false)
        code.update(content: "```cpp\nstd::atomic_store(&a", isFinal: false)
        let model = try #require(code.renderBlocks.last?.stableCode)
        #expect(model.code == "std::atomic_store(")
        #expect(code.pendingLiteralTail == "&a")

        let prose = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        prose.update(content: "Tom and Jer", isFinal: false)
        prose.update(content: "Tom and Jerry &", isFinal: false)
        let text = try #require(prose.renderBlocks.last?.stableText)
        #expect(text.attributedText.string == "Tom and Jerry")
        #expect(prose.displayablePendingLiteralTail == "&")
    }

    /// Inside a code fence the held `<br` / `&amp` bytes belong to the code
    /// block, which cannot show them yet (the final projection may still
    /// turn them into a newline or `&`). Previewing them as a prose row under
    /// the block was the flash in the screenshot; they simply wait.
    @MainActor
    @Test
    func heldTagOrEntityInsideACodeFenceIsNotPreviewedAsProse() {
        for source in [
            "```cpp\nstd::atomic_store(&a",
            "```cpp\nif (a <",
            "```html\n<p>x</p><br",
        ] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            session.update(content: source, isFinal: false)
            #expect(!session.pendingLiteralTail.isEmpty, "\(source)")
            #expect(session.displayablePendingLiteralTail.isEmpty, "\(source)")
        }

        // A closed fence ends the exemption: prose after it still previews.
        let after = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        after.update(content: "```cpp\nx\n```\n\nTom &", isFinal: false)
        #expect(after.displayablePendingLiteralTail == "&")
    }

    /// A new table row starts with `|` and no cell yet. cmark-gfm reads that
    /// line as a paragraph after the table, which no table model can hold, so
    /// the whole card list was redrawn by the fallback renderer with a stray
    /// `|` under it until the first cell byte arrived. The row now waits, like
    /// a body-less `1.`.
    @MainActor
    @Test
    func tableRowWithoutACellYetDoesNotLeaveTheTableModel() throws {
        let table = "说明\n\n| 函数 | 等价操作 |\n|------|----------|\n| `fetch_and(n)` | `x &= n`，返回旧值 |"
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        session.update(content: table, isFinal: false)
        let block = try #require(session.renderBlocks.last)
        let model = try #require(block.stableTable)
        #expect(model.rows.count == 1)

        for stub in ["\n|", "\n| ", "\n| `", "\n| **"] {
            session.update(content: table + stub, isFinal: false)
            #expect(session.renderBlocks.last === block, "\(stub)")
            #expect(block.stableTable === model, "\(stub)")
            #expect(model.rows.count == 1, "\(stub)")
            #expect(session.displayablePendingLiteralTail.isEmpty, "\(stub)")
        }

        session.update(content: table + "\n| `f", isFinal: false)
        #expect(session.renderBlocks.last === block)
        #expect(model.rows.count == 2)
    }

    /// A single-dollar formula is previewed by closing a copy of it, and the
    /// copy is accepted by SwiftMath but then handed to the parser, whose
    /// single-dollar rule can reject the same body: `$O(`, `$f(` and `$[a,`
    /// have no closed bracket and no structural symbol, so the whole span was
    /// painted as text, dollars included.
    @MainActor
    @Test
    func unclosedSingleDollarFormulaNeverShowsItsSource() throws {
        for source in [
            "复杂度为 $O(n \\log n)$，可以接受。",
            "函数 $f(x)$ 连续。",
            "区间 $[a, b]$ 上成立。",
            "概率 $P(A|B)$ 已知。",
            "空间 $O(1)$ 即可。",
            "目标函数 $f(x, y)$ 的极值。",
            "变量 $x, y$ 满足约束。",
        ] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            let characters = Array(source)
            var attachments = 0
            for count in 1...characters.count {
                session.update(content: String(characters[0..<count]), isFinal: false)
                let visible = session.renderBlocks.map { block in
                    block.stableText?.attributedText.string ?? block.markdown
                }.joined() + session.displayablePendingLiteralTail
                #expect(!visible.contains("$"), "\(source) @\(count): \(visible)")
                #expect(!visible.contains("\\"), "\(source) @\(count): \(visible)")

                // Once this owner has painted a formula, later bytes of the
                // same formula may refine it but never take it back.
                let painted = visible.filter { $0 == "\u{FFFC}" }.count
                #expect(painted >= attachments, "\(source) @\(count)")
                attachments = max(attachments, painted)
            }
            #expect(attachments >= 1, "\(source)")
        }
    }

    /// `显示为 $\begin{pmatrix} a & b \\[2pt] c & d \end{pmatrix}$`
    /// rendered as Unicode `( a b [2pt] c d )`. The GFM parser read the row
    /// break `\\` as an escaped backslash and kept one, and SwiftMath
    /// rejected `\[2pt]`. Inline row breaks now reach SwiftMath intact.
    @MainActor
    @Test
    func inlineMatrixAndCasesRowBreaksReachSwiftMath() {
        for source in [
            #"显示为 $\begin{pmatrix} a & b \\[2pt] c & d \end{pmatrix}$。"#,
            #"分段 $\begin{cases} x & x>0 \\ -x & x\le 0 \end{cases}$ 成立。"#,
        ] {
            let session = AssistantStreamingMarkdownRenderSession(content: source, isFinal: true)
            let text = session.renderBlocks.first?.stableText?.attributedText
            var attachments = 0
            text?.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: text?.length ?? 0)
            ) { value, _, _ in
                if value != nil { attachments += 1 }
            }
            #expect(attachments == 1, "\(source): \(text?.string ?? "nil")")
            #expect(text?.string.contains("[2pt]") == false, "\(source)")
        }
    }

    /// The same row break inside a single-dollar inline formula,
    /// `$\begin{pmatrix} 1 & 0 \\[2pt] 0 & 1 \end{pmatrix}$`, was read as a
    /// `\[` opener too: the closer and the prose after it had arrived, but
    /// the committer held everything from `\\[` until the stream finished
    /// (Found 2026-09-24.)
    @Test
    func rowBreakWithSpacingInsideInlineDollarsIsNotADisplayOpener() {
        let source = "矩阵 $\\begin{pmatrix} 1 & 0 \\\\[2pt] 0 & 1 \\end{pmatrix}$ 之后的正文。\n\n下一段。"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: source,
                isFinal: false
            ) == source
        )
        // A display bracket on its own line after a closed inline formula is
        // still a display opener.
        let display = "先有 $x$ 再有：\n\n\\[\nx^2"
        #expect(
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(
                of: display,
                isFinal: false
            ) == "先有 $x$ 再有：\n\n"
        )
    }

    /// Mimo, 2026-09-23: the row break `\\[6pt]` inside `$$\begin{cases}`
    /// was read as a `\[` display opener. The open `$$` block was painted as
    /// prose and, since that "opener" never closed, everything after it was
    /// held back until the stream finished and then appeared at once.
    @MainActor
    @Test
    func rowBreakWithSpacingInsideDisplayDollarsIsNotADisplayOpener() throws {
        let source = "条件为：\n\n$$\n\\begin{cases}\nf_x = \\lambda g_x \\\\[6pt]\ng(x) = 0\n\\end{cases}\n$$\n\n注意第二行恰好把约束条件恢复了回来。\n\n## 求解步骤\n\n1. 写出目标函数。\n"
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        let characters = Array(source)
        var sawFollowingProse = false
        for count in 1...characters.count {
            session.update(content: String(characters[0..<count]), isFinal: false)
            // Text as painted; a display formula block has no text owner.
            let visible = session.renderBlocks.compactMap {
                $0.stableText?.attributedText.string
            }.joined() + session.displayablePendingLiteralTail
            #expect(!visible.contains("$$"), "@\(count): \(visible)")
            #expect(!visible.contains("\\begin"), "@\(count): \(visible)")
            if visible.contains("求解步骤") { sawFollowingProse = true }
        }
        #expect(sawFollowingProse)
        #expect(session.didAcceptLastLedgerRevision)
    }

    /// Qwen, 2026-09-23: `$g(x, y) = 0$` painted as prose whenever a chunk
    /// skipped the moment `$g(x, y)` was a complete formula; the space or
    /// relation after `)` was not held.
    @MainActor
    @Test
    func functionOfSeveralArgumentsIsHeldThroughItsRelationAtAnyChunking() throws {
        for source in [
            "约束条件 $g(x, y) = 0$ 也是一条曲线。",
            "不等式约束（例如 $g(x, y) \\le 0$），则需要推广。",
            "约束 $g(x) = 0$ 成立。",
        ] {
            let characters = Array(source)
            for chunk in 1...4 {
                let session = AssistantStreamingMarkdownRenderSession(
                    content: "",
                    isFinal: false
                )
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + chunk)
                    session.update(content: String(characters[0..<count]), isFinal: false)
                    let visible = session.renderBlocks.compactMap {
                        $0.stableText?.attributedText.string
                    }.joined() + session.displayablePendingLiteralTail
                    #expect(!visible.contains("$"), "\(source) chunk \(chunk) @\(count): \(visible)")
                }
            }
        }
    }

    /// GPT-OSS, 2026-09-23: `+ \sum…` inside `\[ … \]` was read as a list
    /// item while the closer had not arrived, the display was closed early,
    /// and the append-only ledger kept that shape to the end.
    @MainActor
    @Test
    func operatorLedTeXRowInsideDisplayIsNotAListItem() throws {
        let source = "构造函数  \n\\[\n\\mathcal{L}(x,\\lambda)\n= f(x)\n+ \\sum_{i=1}^{m}\\lambda_i\\,g_i(x),\n\\]  \n其中 $\\lambda_i$ 为乘数。\n\n## 求解步骤\n\n1. 写出函数。\n"
        let reopened = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        ).renderBlocks.map(MarkdownCorpusHarnessTests.describe)
        let characters = Array(source)
        for chunk in 1...4 {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + chunk)
                session.update(content: String(characters[0..<count]), isFinal: false)
                #expect(
                    !session.renderBlocks.contains { $0.stableUnorderedList != nil },
                    "chunk \(chunk) @\(count)"
                )
            }
            session.update(content: source, isFinal: true)
            #expect(
                session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                "chunk \(chunk)"
            )
        }
    }

    /// 2026-09-25: `+ c+\frac{b^2}{4a}.` inside `$$ … $$` was read as a list
    /// item -- first as `+ c`, before the rest of the row had arrived -- the
    /// display was closed early, and the ledger refused every revision until
    /// the answer finished: the text stopped, then appeared all at once.
    @MainActor
    @Test
    func operatorLedRowWithALaterTeXCommandIsNotAListItem() throws {
        let source = "More generally,\n\n$$\n\\int e^{-ax^2+bx+c}\\,dx = \\sqrt{\\frac{\\pi}{a}}.\n$$\n\nIndeed,\n\n$$\n-ax^2+bx+c = -a\\left(x-\\frac{b}{2a}\\right)^2\n+ c+\\frac{b^2}{4a}.\n$$\n\nThis formula is useful.\n\n### 4. Next\n\nMore text with $x$.\n"
        let reopened = AssistantStreamingMarkdownRenderSession(
            content: source,
            isFinal: true
        ).renderBlocks.map(MarkdownCorpusHarnessTests.describe)
        #expect(!reopened.contains { $0.hasPrefix("ul[") })
        let characters = Array(source)
        for chunk in 1...4 {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var count = 0
            var rejected = 0
            while count < characters.count {
                count = min(characters.count, count + chunk)
                session.update(content: String(characters[0..<count]), isFinal: false)
                if !session.didAcceptLastLedgerRevision { rejected += 1 }
                #expect(
                    !session.renderBlocks.contains { $0.stableUnorderedList != nil },
                    "chunk \(chunk) @\(count)"
                )
            }
            #expect(rejected == 0, "chunk \(chunk)")
            session.update(content: source, isFinal: true)
            #expect(
                session.renderBlocks.map(MarkdownCorpusHarnessTests.describe) == reopened,
                "chunk \(chunk)"
            )
        }
    }

    /// A list item after a formula whose closer never came still ends the
    /// formula, once its line is complete: its TeX is between dollars, or
    /// its backslashes are not TeX (code review, 2026-09-25).
    @MainActor
    @Test
    func aListItemAfterAnUnclosedDisplayStillEndsIt() throws {
        for source in [
            "$$\nE = mc^2\n- where $m$ is the mass\n- and $c$ the speed of light\n",
            "$$\nE = mc^2\n- use \\n for a new line\n- the file is in C:\\Users\\Name\n",
            "$$\nE = mc^2\n- escape it as `\\frac{a}{b}`\n",
        ] {
            let final = AssistantStreamingMarkdownRenderSession(
                content: source,
                isFinal: true
            ).renderBlocks.map(MarkdownCorpusHarnessTests.describe)
            #expect(final.contains { $0.hasPrefix("ul[") }, "\(source): \(final)")
        }
    }

    /// Qwen, 2026-09-23: the closer of an earlier `$$` formula was re-read
    /// as an opener across a heading, paired with the next formula's
    /// opener, and that formula lost its synthesized closer: it flashed as
    /// prose while its own closer was arriving.
    @MainActor
    @Test
    func earlierDisplayCloserDoesNotPairWithTheNextFormulasOpener() throws {
        let source = "$$\n\\nabla f(x, y) = \\lambda \\nabla g(x, y)\n$$\n\n### 求解步骤\n\n1. **构造拉格朗日函数**\n   构造函数：\n   $$\n   L(x, y, \\lambda) = f(x, y) - \\lambda g(x, y)\n   $$\n\n2. **求偏导**\n"
        let characters = Array(source)
        for chunk in 1...3 {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + chunk)
                session.update(content: String(characters[0..<count]), isFinal: false)
                let visible = session.renderBlocks.compactMap {
                    $0.stableText?.attributedText.string
                }.joined() + session.displayablePendingLiteralTail
                #expect(!visible.contains("$$"), "chunk \(chunk) @\(count): \(visible)")
            }
        }
    }

    /// From a device recording (2026-10-08): a sum that starts near the end
    /// of a list item's first line was previewed there, jumped to the next
    /// line when `_{n=` made it too wide, and made that line taller with
    /// every limit. Held until its closer, it is drawn once, whole.
    @MainActor
    @Test
    func inlineFormulaAtALineEndAppearsOnlyOnceItIsClosed() throws {
        let source = "- **调和级数 (Harmonic Series)** 形式为 "
            + #"$\sum_{n=1}^{\infty} \frac{1}{n}$。"#
        let closerOffset = try #require(source.lastIndex(of: "$"))
        let characters = Array(source)
        let session = AssistantStreamingMarkdownRenderSession(
            content: String(characters.prefix(1)),
            isFinal: false
        )
        var previousPainted = ""
        var attachmentSeen = false
        for end in 2...characters.count {
            let prefix = String(characters.prefix(end))
            _ = session.update(content: prefix, isFinal: false)
            #expect(session.didAcceptLastLedgerRevision, "prefix \(prefix)")
            // The item is drawn by the list model, not a text model.
            let painted = session.renderBlocks.map { block in
                block.stableText?.attributedText.string
                    ?? block.stableUnorderedList?.items
                        .map(\.content.string).joined()
                    ?? ""
            }.joined() + session.displayablePendingLiteralTail
            let isClosed = prefix.endIndex > closerOffset
            #expect(!painted.contains("$"), "prefix \(prefix)")
            #expect(!painted.contains("\\"), "prefix \(prefix)")
            #expect(painted.contains("\u{FFFC}") == isClosed, "prefix \(prefix)")
            #expect(painted.hasPrefix(previousPainted), "prefix \(prefix)")
            if isClosed {
                #expect(painted.filter { $0 == "\u{FFFC}" }.count == 1)
                attachmentSeen = true
            }
            previousPainted = painted
        }
        #expect(attachmentSeen)
        #expect(previousPainted.hasSuffix("形式为 \u{FFFC}。"))
    }

    /// The census forms stream without painting a dollar or their source,
    /// and each appears once, on its closer.
    @MainActor
    @Test
    func censusInlineFormsStreamWithoutPaintingSource() throws {
        for source in [
            "这样卷积的时间复杂度从 $O(LM)$ 降低到 $O(N\\log N)$。",
            "| 空间 | 收缩常数 |\n|---|---|\n| $C([0,1])$ (最大范数) | $c=1$ |",
            "且 $f’$ 的级数就是原级数逐项求导的结果。",
        ] {
            let characters = Array(source)
            let session = AssistantStreamingMarkdownRenderSession(
                content: String(characters.prefix(1)),
                isFinal: false
            )
            func painted() -> String {
                session.renderBlocks.map { block in
                    block.stableText?.attributedText.string
                        ?? block.stableTable.map { table in
                            (table.headers.map(\.attributedText.string)
                                + table.rows.flatMap { row in
                                    [row.title.attributedText.string]
                                        + row.fields.map(\.value.attributedText.string)
                                }).joined(separator: "|")
                        }
                        ?? ""
                }.joined() + session.displayablePendingLiteralTail
            }
            for end in 2...characters.count {
                _ = session.update(content: String(characters.prefix(end)), isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "\(source) @\(end)")
                #expect(!painted().contains("$"), "\(source) @\(end): \(painted())")
            }
            _ = session.update(content: source, isFinal: true)
            #expect(!painted().contains("$"), "\(source) final: \(painted())")
            #expect(painted().contains("\u{FFFC}"), "\(source) final: \(painted())")
        }
    }

    /// Device recording (2026-10-09): Grok's chunks landed on an unclosed
    /// `$y′′`, and `y′′` was painted as prose with raw primes until the
    /// closer arrived; a chunk ending at `$f’` painted the dollar. A stream
    /// one character at a time never showed it: `$y` had already taken
    /// ownership. Every two-chunk split is checked here, and `″` (one
    /// character) must close as math too.
    @MainActor
    @Test
    func primedFormulaIsHeldWhereverAChunkEnds() throws {
        for source in [
            "二阶导记作 $y′′$。",
            "二阶导记作 $y''$。",
            "二阶导记作 $y″$。",
            "导数记作 $f’$。",
            "导数记作 $f'$。",
            "导数是 $f’(x)$。",
            "二阶导 $f″(x)$。",
        ] {
            let characters = Array(source)
            func raw(_ session: AssistantStreamingMarkdownRenderSession) -> String {
                session.renderBlocks.compactMap { $0.stableText?.attributedText.string }.joined()
                    + session.displayablePendingLiteralTail
            }
            for a in 1..<characters.count {
                for b in (a + 1)...characters.count {
                    let session = AssistantStreamingMarkdownRenderSession(
                        content: String(characters.prefix(a)),
                        isFinal: false
                    )
                    _ = session.update(content: String(characters.prefix(b)), isFinal: false)
                    let painted = raw(session)
                    #expect(
                        !painted.contains(where: { "$'’′″".contains($0) }),
                        "\(source) \(a)->\(b): \(painted)"
                    )
                }
            }
            let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            _ = session.update(content: source, isFinal: true)
            let painted = raw(session)
            #expect(!painted.contains(where: { "$'’′″".contains($0) }), "\(source) final: \(painted)")
            #expect(painted.contains("\u{FFFC}"), "\(source) final: \(painted)")
        }
    }

    /// What a reader sees, as one string: each block's text, a display
    /// formula as one mark. Table cells are joined without a separator so a
    /// cell that grows reads as text appended in place.
    @MainActor
    private static func visibleText(_ session: AssistantStreamingMarkdownRenderSession) -> String {
        session.renderBlocks.map { block -> String in
            if let code = block.stableCode { return code.code }
            if let table = block.stableTable {
                return (table.headers.map { $0.attributedText.string }
                    + table.rows.flatMap { row in
                        [row.title.attributedText.string]
                            + row.fields.map { $0.value.attributedText.string }
                    }).joined()
            }
            if let list = block.stableUnorderedList {
                return list.items.map { $0.content.string }.joined(separator: "\n")
            }
            if let list = block.stableOrderedList {
                return list.items.map { $0.content.attributedText.string }.joined(separator: "\n")
            }
            if let quote = block.stableQuote {
                return quote.lines.map { $0.content.attributedText.string }.joined(separator: "\n")
            }
            if block.stableDivider { return "—" }
            if let text = block.stableText { return text.attributedText.string }
            return "[D]"
        }.joined(separator: "\n") + session.displayablePendingLiteralTail
    }

    /// From the 2026-10-09 library scan (every answer streamed in random
    /// chunks): each of these painted something a later frame took back --
    /// a lone `\`, a half `**`, a bullet for a `*`, a `1.` joined to the
    /// paragraph above, `$|x-c|>` source, a display formula read as a text
    /// line, a link's `[` and destination. (The link text is not held: an
    /// unfinished link must not stop the cursor, see
    /// ordinaryMutableTailSyntaxNeverFreezesThePresentationCursor.) On every
    /// two-chunk split, what is painted must be the start of what the answer
    /// ends with.
    @MainActor
    @Test
    func streamedConstructsOnlyAppend() async throws {
        for source in [
            #"设 \(\varepsilon>0\)，当 \(|x-a|<\delta\) 时成立。"#,
            "这是**现代 C++ 的起点**，引入了 auto。",
            "鞍点。\n\n---\n\n**常见例子：**\n\n求解。",
            "**架构栈**：\n1. **C# Job**：安全\n2. **Burst**",
            "### 社会反响\n\nKimi 发布。",
            #"当 $|x-c|>R$ 时发散，$T:X\to X$ 压缩，$x + y = 1$。"#,
            "流线有\n\n$$\n\\frac{p}{\\rho}\n+\n\\frac{|\\mathbf{u}|^2}{2}\n=\n\\text{常数}.\n$$\n\n若",
            "于4~6核，unique_ptr、shared_ptr。",
            "> 则\n>\n> $$\n> T(x^*) = |x^*|.\n> $$\n>\n> 且",
            "书籍：\n   - 《C++ Primer》\n   - 《Effective C++》",
            "| 名称 | 说明 |\n|---|---|\n| **ComponentManager** | 管理组件 |",
            "难点：\n\n```cpp\nfor (auto& obj : objects) {}\n```",
            "详见（[example.com](https://www.example.com/en/help)）。见[[4]](https://x.com/4)，参考 [文档](https://x.com/d)。",
            // A citation in a list item: an escaped inner bracket split the
            // item across two blocks and froze the answer (2026-10-09).
            "### Highlights\n\n- Codex ships today.[[1]](https://x.com/a/1)\n- Users report validation.[[2]](https://x.com/b/2)\n\nCodex is active.",
        ] {
            let characters = Array(source)
            let finalSession = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            _ = finalSession.update(content: source, isFinal: true)
            let final = Self.visibleText(finalSession)
            for a in 1..<characters.count {
                // Tens of seconds on the main actor in Debug: let the other
                // tests' main-actor work run between rows, or suites with a
                // one-minute limit time out waiting and the host is replaced.
                await Task.yield()
                for b in (a + 1)...characters.count {
                    let session = AssistantStreamingMarkdownRenderSession(
                        content: String(characters.prefix(a)),
                        isFinal: false
                    )
                    _ = session.update(content: String(characters.prefix(b)), isFinal: false)
                    let refused = !session.didAcceptLastLedgerRevision
                    let shown = Self.visibleText(session)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    #expect(
                        final.hasPrefix(shown),
                        "\(source.prefix(12)) \(a)->\(b): \(shown) | final \(final)"
                    )
                    // A refused revision keeps the last frame. One that
                    // refuses everything after it freezes the answer: a
                    // quoted display did that from its first `$$` to the
                    // end. (A finished last row before `$$` is refused for
                    // one revision, as it was before.)
                    if refused {
                        _ = session.update(content: source, isFinal: false)
                        #expect(
                            session.didAcceptLastLedgerRevision,
                            "\(source.prefix(12)) \(a)->\(b) froze"
                        )
                    }
                }
            }
        }
    }

    /// What a hold leaves can end in a marker of its own (2026-10-09 layout
    /// scan): `其中：⏎- $U` held at its `$` left `其中：⏎-`, a heading
    /// underline, and `其中：` became a bold heading 9 pt lower until the
    /// formula closed. The marker waits with the formula.
    @Test
    func markerLeftBeforeAHeldFormulaIsHeldToo() {
        func held(_ content: String) -> String {
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(of: content, isFinal: false)
        }
        #expect(held(#"其中：⏎- $U \in \mathbb{R}^"#.replacingOccurrences(of: "⏎", with: "\n")) == "其中：\n")
        #expect(held(#"其中：⏎1. $U \in"#.replacingOccurrences(of: "⏎", with: "\n")) == "其中：\n")
        #expect(held(#"其中：⏎- 左奇异向量 $U \in"#.replacingOccurrences(of: "⏎", with: "\n")) == "其中：\n- 左奇异向量 ")
    }

    /// Streamed a character at a time, a refused revision is followed by an
    /// accepted one. Escaping the inner bracket of `[[2` split a list item
    /// across two blocks, and the ledger refused every later revision: the
    /// answer froze at the citation (2026-10-09 library scan, 289 refusals).
    @MainActor
    @Test
    func citationsInAListNeverFreezeTheAnswer() {
        let source = "### Highlights\n\n- Codex is confirmed to be shipping today with an ultra-fast mode.[[1]](https://x.com/a/status/1)\n- Users are sharing real-world field reports from community signals to validation.[[2]](https://x.com/b/status/2)\n\nCodex appears to be an active tool."
        let characters = Array(source)
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var refusedInARow = 0
        var longest = 0
        for count in 1...characters.count {
            session.update(content: String(characters.prefix(count)), isFinal: false)
            refusedInARow = session.didAcceptLastLedgerRevision ? 0 : refusedInARow + 1
            longest = max(longest, refusedInARow)
        }
        #expect(longest <= 1, "\(longest) refusals in a row")
    }

    /// What the committer shows of `content` once the Latin word still being
    /// written waits (`sourceCommitterHoldsOnlyTheLatinWordStillBeingWritten`).
    static func withoutHeldWord(_ content: String) -> String {
        var end = content.endIndex
        var colons = 0
        while end > content.startIndex, content[content.index(before: end)] == ":", colons < 2 {
            end = content.index(before: end)
            colons += 1
        }
        var start = end
        while start > content.startIndex {
            let previous = content[content.index(before: start)]
            guard previous.isASCII, previous.isLetter || previous.isNumber || previous == "_" else { break }
            start = content.index(before: start)
        }
        guard start < end,
              colons == 0 || content[start..<end] == "std",
              content.distance(from: start, to: end) <= 32,
              content[..<start].last != "\\",
              content[..<start].filter({ $0 == "`" }).count.isMultiple(of: 2) else {
            return content
        }
        return String(content[..<start])
    }

    /// A link's destination is held until it closes (2026-10-09 scan:
    /// `([example.com](https://www.example.com/en/…` wrapped onto another line,
    /// then collapsed). On every two-chunk split no `](` or destination is
    /// painted; the link text and the `[` still stream, and a `]` that turns
    /// out not to close link text is released by the next character.
    @MainActor
    @Test
    func linkDestinationIsNeverPainted() throws {
        let source = "详见（[example.com](https://www.example.com/en/help_(card))）。见[[4]](https://x.com/4)，a[i] 与 [注]。"
        let characters = Array(source)
        let finalSession = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        _ = finalSession.update(content: source, isFinal: true)
        #expect(Self.visibleText(finalSession) == "详见（example.com）。见[4]，a[i] 与 [注]。")
        for a in 1..<characters.count {
            for b in (a + 1)...characters.count {
                let session = AssistantStreamingMarkdownRenderSession(
                    content: String(characters.prefix(a)),
                    isFinal: false
                )
                _ = session.update(content: String(characters.prefix(b)), isFinal: false)
                let shown = Self.visibleText(session)
                #expect(
                    !shown.contains("](") && !shown.contains("http") && !shown.contains("x.com"),
                    "\(a)->\(b): \(shown)"
                )
            }
        }

        // A bracket inside a formula opens no link (2026-10-09 layout scan:
        // `$[a,+\infty)$` was closed as one and `](https://…` was drawn).
        for source in [#"设 $f$ 在 $[a,+\infty)$ 上可积，则定义："#, #"设函数 \(f(x)\) 在 \([a,+\infty)\) 上连续。"#] {
            let characters = Array(source)
            for end in 1...characters.count {
                let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
                _ = session.update(content: String(characters.prefix(end)), isFinal: false)
                let shown = Self.visibleText(session)
                #expect(!shown.contains("]("), "\(end): \(shown)")
            }
        }

        func held(_ content: String) -> String {
            AssistantStreamingMarkdownSourceCommitter.committedPrefix(of: content, isFinal: false)
        }
        #expect(held("查看 [链接") == "查看 [链接")
        #expect(held("查看 [链接]") == "查看 [链接")
        #expect(held("查看 [链接](https://exa") == "查看 [链接")
        #expect(held("查看 [链接](https://exa.com) 之后") == "查看 [链接](https://exa.com) 之后")
        #expect(held("查看 [链接](不是 链接") == "查看 [链接](不是 链接")
        #expect(held("a[i]") == "a[i")
        #expect(held("a[i] ") == "a[i] ")
        #expect(held(#"公式 \[x\]"#) == #"公式 \[x\]"#)
        #expect(held("代码 `a[i](b") == "代码 `a[i](b")
        #expect(held("```\nx[i](y") == "```\nx[i](y")
    }

    /// A painted character keeps its face (2026-10-09 library scan, which
    /// compared every painted character with the final one): `constexp` was
    /// prose and then `constexpr` code, `concept` code and then `concepts`
    /// prose, and `` | `Si `` in a table's last cell prose and then code. On
    /// every two-chunk split, each character shown has its final font.
    @MainActor
    @Test
    func paintedCharactersKeepTheirFace() throws {
        func painted(_ session: AssistantStreamingMarkdownRenderSession) -> NSAttributedString {
            let result = NSMutableAttributedString()
            for block in session.renderBlocks {
                if let text = block.stableText {
                    result.append(text.attributedText)
                } else if let table = block.stableTable {
                    for row in table.rows {
                        result.append(row.title.attributedText)
                        row.fields.forEach { result.append($0.value.attributedText) }
                    }
                }
            }
            return result
        }
        for source in [
            "C++11 引入 auto、nullptr 与 constexpr 等，以及 std::optional。",
            "C++20 引入概念（concepts）与 new/delete。",
            "It requires a new feature and auto typing.",
            "| 名称 | 说明 |\n|---|---|\n| 实体 | 带 `Signature` 位集 |",
        ] {
            let characters = Array(source)
            let finalSession = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
            _ = finalSession.update(content: source, isFinal: true)
            let final = painted(finalSession)
            for a in 1..<characters.count {
                for b in (a + 1)...characters.count {
                    let session = AssistantStreamingMarkdownRenderSession(
                        content: String(characters.prefix(a)),
                        isFinal: false
                    )
                    _ = session.update(content: String(characters.prefix(b)), isFinal: false)
                    let shown = painted(session)
                    let shownUnits = Array(shown.string.utf16), finalUnits = Array(final.string.utf16)
                    for index in 0..<min(shown.length, final.length) {
                        guard shownUnits[index] == finalUnits[index] else { break }
                        let shownFont = shown.attribute(.font, at: index, effectiveRange: nil) as? UIFont
                        let finalFont = final.attribute(.font, at: index, effectiveRange: nil) as? UIFont
                        #expect(
                            shownFont?.fontName == finalFont?.fontName,
                            "\(source.prefix(12)) \(a)->\(b) at \(index): \(shown.string)"
                        )
                        if shownFont?.fontName != finalFont?.fontName { break }
                    }
                }
            }
        }
    }

    /// A formula wrapped in a code span streams like a formula: no dollar,
    /// backslash or gray source on any split of the stream, and a formula
    /// at the end.
    @MainActor
    @Test
    func codeWrappedFormulaStreamsAsAFormula() throws {
        let source = #"对称性 `$\omega_N^{k+N/2} = -\omega_N^k$` 成立。"#
        let characters = Array(source)
        func painted(_ session: AssistantStreamingMarkdownRenderSession) -> String {
            session.renderBlocks.compactMap { $0.stableText?.attributedText.string }.joined()
                + session.displayablePendingLiteralTail
        }
        for a in 1..<characters.count {
            for b in (a + 1)...characters.count {
                let session = AssistantStreamingMarkdownRenderSession(
                    content: String(characters.prefix(a)),
                    isFinal: false
                )
                _ = session.update(content: String(characters.prefix(b)), isFinal: false)
                let text = painted(session)
                #expect(
                    !text.contains(where: { "$\\`_^".contains($0) }),
                    "\(a)->\(b): \(text)"
                )
            }
        }
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        _ = session.update(content: source, isFinal: true)
        let text = painted(session)
        #expect(text == "对称性 \u{FFFC} 成立。", "\(text)")
    }

    /// An unclosed formula waits for its closer without painting a dollar,
    /// while a price is painted as prose.
    @MainActor
    @Test
    func unclosedFormulaIsHeldWhileAPriceIsPainted() throws {
        let formula = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        formula.update(content: "已知 $\\alpha + ", isFinal: false)
        let painted = try #require(formula.renderBlocks.last?.stableText)
        #expect(painted.attributedText.string == "已知")
        formula.update(content: "已知 $\\alpha + \\beta$ 成立", isFinal: false)
        let closed = try #require(formula.renderBlocks.last?.stableText)
        #expect(closed.attributedText.string.contains("\u{FFFC}"))

        let price = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        price.update(content: "每月 $10 起", isFinal: false)
        let prose = try #require(price.renderBlocks.last?.stableText)
        #expect(prose.attributedText.string == "每月 $10 起")
        #expect(!prose.attributedText.string.contains("\u{FFFC}"))
    }

    /// The streaming table is always parsed by GFM, so an unescaped pipe
    /// inside inline code has to survive table normalization there too.
    @MainActor
    @Test
    func streamedTableKeepsAnUnescapedPipeInsideInlineCode() throws {
        let table = "说明\n\n| 原子操作 | 等价操作 |\n| --- | --- |\n| `fetch_and(n)` | `x &= n`（返回旧值） |\n| `fetch_or(n)` | `x |= n`（返回旧值） |"
        let session = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false
        )
        var count = 0
        let characters = Array(table)
        while count < characters.count {
            count = min(characters.count, count + 5)
            session.update(content: String(characters[0..<count]), isFinal: false)
        }
        let model = try #require(session.renderBlocks.last?.stableTable)
        let row = try #require(model.rows.last)
        #expect(row.fields.first?.value.attributedText.string == "x |= n（返回旧值）")

        session.update(content: table, isFinal: true)
        let final = try #require(session.renderBlocks.last?.stableTable?.rows.last)
        #expect(final.fields.first?.value.attributedText.string == "x |= n（返回旧值）")
    }

    /// The bars of `|a_n|` inside a table formula are cell content
    /// while the row streams too, and the finished row matches a reopen.
    @MainActor
    @Test
    func streamedTableKeepsAnUnescapedPipeInsideAFormula() throws {
        let table = "说明\n\n| 项数 | 收敛半径 | 收敛区间 |\n|------|-----------|-----------|\n| $ n $ | $ R = \\frac{1}{\\limsup |a_n|^{1/n}} $ | $ |x|< R $ |"
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var count = 0
        let characters = Array(table)
        while count < characters.count {
            count = min(characters.count, count + 5)
            session.update(content: String(characters[0..<count]), isFinal: false)
        }
        session.update(content: table, isFinal: true)
        let reopened = AssistantStreamingMarkdownRenderSession(content: table, isFinal: true)
        let streamed = try #require(session.renderBlocks.last?.stableTable?.rows.last)
        let fresh = try #require(reopened.renderBlocks.last?.stableTable?.rows.last)
        #expect(streamed.fields.count == 2)
        #expect(fresh.fields.count == 2)
        #expect(streamed.fields.map(\.value.attributedText.string)
            == fresh.fields.map(\.value.attributedText.string))
        // Each formula cell is one attachment, not split prose.
        for field in fresh.fields {
            #expect(field.value.attributedText.string == "\u{FFFC}")
        }
    }

    /// A held `&` / `<` that continues a card or list item belongs to that
    /// row; previewing it as prose put it under the whole table or list.
    @MainActor
    @Test
    func heldTagOrEntityInsideATableRowOrListItemIsNotPreviewedAsProse() {
        let table = "说明\n\n| 函数 | 等价操作 |\n|------|----------|\n| `fetch_add(n)` | `x += n` |"
        let list = "说明\n\n- 第一项\n- 模板允许编写与类型无关的代码"
        for (base, held, tail) in [
            (table, table + "\n| `fetch_and(n)` | `x &", "&"),
            (list, list + "，如 `template<", "<"),
        ] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            session.update(content: base, isFinal: false)
            session.update(content: held, isFinal: false)
            #expect(session.renderBlocks.last?.stableText == nil, "\(held)")
            #expect(session.pendingLiteralTail == tail, "\(held)")
            #expect(session.displayablePendingLiteralTail.isEmpty, "\(held)")
        }
    }


    // MARK: - Unfinished inline spans and fence closers

    /// The attributed text of every text-bearing model in `block`.
    @MainActor
    private static func visibleTexts(
        of block: AssistantStreamingMarkdownRenderBlock
    ) -> [NSAttributedString] {
        if let list = block.stableUnorderedList {
            return list.items.map(\.content)
        }
        if let list = block.stableOrderedList {
            return list.items.map(\.content.attributedText)
        }
        if let text = block.stableText {
            return [text.attributedText]
        }
        return []
    }

    /// Streams `markdown` at 1 and 3 characters a step and hands every
    /// frame's visible texts to `check`.
    @MainActor
    private static func eachStreamedFrame(
        of markdown: String,
        _ check: (_ prefix: String, _ texts: [NSAttributedString]) -> Void
    ) {
        let characters = Array(markdown)
        for step in [1, 3] {
            let session = AssistantStreamingMarkdownRenderSession(
                content: "",
                isFinal: false
            )
            var count = 0
            while count < characters.count {
                count = min(characters.count, count + step)
                let prefix = String(characters[0..<count])
                session.update(content: prefix, isFinal: false)
                #expect(session.didAcceptLastLedgerRevision, "\(prefix)")
                check(prefix, session.renderBlocks.flatMap(visibleTexts(of:)))
            }
        }
    }

    /// Each visible character of `body` in `texts`, with its font.
    private static func fonts(
        of body: String,
        in texts: [NSAttributedString]
    ) -> [(Character, UIFont?)] {
        var result: [(Character, UIFont?)] = []
        for text in texts {
            let string = text.string as NSString
            let range = string.range(of: body.prefix(1).description)
            guard range.location != NSNotFound else { continue }
            var location = range.location
            for character in body {
                guard location < string.length,
                      string.substring(with: NSRange(location: location, length: 1))
                        == String(character) else {
                    break
                }
                result.append((
                    character,
                    text.attribute(.font, at: location, effectiveRange: nil) as? UIFont
                ))
                location += 1
            }
        }
        return result
    }

    /// `**原子操作` used to stream in regular weight with its markers hidden,
    /// then turn bold when the closer arrived; `**原子操作*` showed a stray
    /// star for a frame.
    @MainActor
    @Test
    func unfinishedStrongSpanIsBoldFromItsFirstCharacter() {
        for markdown in [
            "下面是要点：\n\n- **原子操作**：在多线程环境中，不会被打断。",
            "这是一段话，其中**原子操作很重要**之后继续。",
            "**原子操作 *斜体* 收尾**后文",
        ] {
            Self.eachStreamedFrame(of: markdown) { prefix, texts in
                #expect(!texts.contains { $0.string.contains("*") }, "\(prefix)")
                for (character, font) in Self.fonts(of: "原子操作", in: texts) {
                    let weight = MarkdownCorpusHarnessTests.fontDescription(font)
                    #expect(
                        weight.contains("semibold") || weight.contains("bold"),
                        "\(prefix): \(character) is \(weight)"
                    )
                }
            }
        }
    }

    /// `` `std::atomic<T `` streamed in three fonts -- prose, monospace, prose
    /// again from `<T` -- and `<T>` disappeared for a frame as an HTML tag.
    /// A new item that was only `` - ` `` also took the code font off the
    /// item above for a frame.
    @MainActor
    @Test
    func unfinishedCodeSpanIsMonospacedFromItsFirstCharacter() {
        for (markdown, body) in [
            ("- **原子操作**：在多线程中。\n- **`std::atomic<T>`**：模板类。", "std::atomic<T>"),
            ("- `atomic<int>`：整型原子\n- `atomic<long>`：长整型原子", "atomic<"),
        ] {
            Self.eachStreamedFrame(of: markdown) { prefix, texts in
                #expect(!texts.contains { $0.string.contains("`") }, "\(prefix)")
                for (character, font) in Self.fonts(of: body, in: texts) {
                    #expect(
                        MarkdownCorpusHarnessTests.fontDescription(font).hasPrefix("mono"),
                        "\(prefix): \(character)"
                    )
                }
            }
        }
    }

    /// The closing fence used to be painted as code one backtick at a time:
    /// the block grew a `` ` `` line, then `` `` ``, and shrank back when the
    /// third backtick closed it.
    @MainActor
    @Test
    func closingFenceIsNotPaintedAsCodeWhileItArrives() {
        for markdown in [
            "示例：\n\n```cpp\nint main() {\n    return 0;\n}\n```\n\n结束。",
            "示例：\n\n````md\n```py\nx\n```\n````\n\n完。",
            "示例：\n\n~~~\ncode\n~~~\n\n完。",
        ] {
            let characters = Array(markdown)
            for step in [1, 3] {
                let session = AssistantStreamingMarkdownRenderSession(
                    content: "",
                    isFinal: false
                )
                var count = 0
                while count < characters.count {
                    count = min(characters.count, count + step)
                    let prefix = String(characters[0..<count])
                    session.update(content: prefix, isFinal: false)
                    for block in session.renderBlocks {
                        guard let code = block.stableCode?.code,
                              let last = code.components(separatedBy: "\n").last else {
                            continue
                        }
                        let partialCloser = !last.isEmpty
                            && (last.allSatisfy { $0 == "`" } || last.allSatisfy { $0 == "~" })
                            && last.count < 3
                        #expect(!partialCloser, "\(prefix)")
                    }
                    #expect(session.displayablePendingLiteralTail.isEmpty, "\(prefix)")
                }
                session.update(content: markdown, isFinal: true)
                let reopened = AssistantStreamingMarkdownRenderSession(
                    content: markdown,
                    isFinal: true
                )
                #expect(
                    session.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
                        == reopened.renderBlocks.map(MarkdownCorpusHarnessTests.describe)
                )
            }
        }
        // A line of backticks that turns out to be code is shown once its
        // newline arrives, and a full-length closer is not held.
        let code = "```\n``\nx"
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: code, isFinal: false) == code)
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: "```\nx\n```", isFinal: false) == "```\nx\n```")
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: "```\nx\n``", isFinal: false) == "```\nx\n")
        // In prose, a line of one or two backticks is held too, for one
        // character: it is usually an opening fence on its way, and was
        // painted as `` `` `` text before the code block replaced it
        // (2026-10-09 library scan). `` ``x `` waits with its word `x`, and
        // is released once the word ends.
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: "正文\n``", isFinal: false) == "正文\n")
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: "正文\n``x", isFinal: false) == "正文\n")
        #expect(AssistantStreamingMarkdownSourceCommitter
            .committedPrefix(of: "正文\n``x`` 说明", isFinal: false) == "正文\n``x`` 说明")
    }

    /// What the presentation copy closes, and what it leaves alone.
    @Test
    func closingUnfinishedInlineSpansClosesOnlyWhatTheLineIsWriting() {
        let close = AssistantStreamingMarkdownSourceCommitter.closingUnfinishedInlineSpans
        // Closed.
        #expect(close("- **原子操作") == "- **原子操作**")
        #expect(close("- **原子操作*") == "- **原子操作**")
        #expect(close("**粗体 *") == "**粗体**")
        #expect(close("**粗体 *斜") == "**粗体 *斜***")
        #expect(close("`std::atomic<T") == "`std::atomic<T`")
        // A table row's last cell, opened after its last pipe (2026-10-09).
        #expect(close("| `std::atomic<T") == "| `std::atomic<T`")
        #expect(close("- **`std::") == "- **`std::`**")
        #expect(close("``foo") == "``foo``")
        #expect(close("正文\n其中**重点") == "正文\n其中**重点**")
        // A lone `*` that starts a word is italics (2026-12-15); one with
        // only punctuation after it waits for its word.
        #expect(close("*斜体") == "*斜体*")
        #expect(close("the term *principal comp") == "the term *principal comp*")
        #expect(close(#"keeps: *""#) == "keeps:")
        // A formula's star is TeX, not emphasis.
        #expect(close("**证明 $x^*$ 是不动点：*") == "**证明 $x^*$ 是不动点：**")
        #expect(close(#"对新样本 \(x_*\)，其坐标为 *投影"#) == #"对新样本 \(x_*\)，其坐标为 *投影*"#)
        // An opener with nothing after it yet is left out.
        #expect(close("其中*") == "其中")
        #expect(close("其中**") == "其中")
        // Left alone.
        for unchanged in [
            "- **",
            "- **`",
            "**",
            "按 ` 键",
            "``a ` b",
            "3*4=12",
            "2 * 5 = 10",
            "```cpp",
            "说明\n\n```\nlet a = `b",
            "**第一行\n第二行**结",
            "**a *b** c*",
            "***粗斜",
            "正文",
        ] {
            #expect(close(unchanged) == unchanged, "\(unchanged)")
        }
    }

}

private nonisolated final class LockedTestValue<Value>:
    @unchecked Sendable
{
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        storage = value
    }

    var value: Value {
        lock.withLock { storage }
    }

    func withValue(_ update: (inout Value) -> Void) {
        lock.withLock {
            update(&storage)
        }
    }
}


@MainActor
private final class AssistantTextStorageEditRecorder:
    NSObject,
    NSTextStorageDelegate
{
    private(set) var editedRanges: [NSRange] = []

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        _ = textStorage
        _ = editedMask
        _ = delta
        editedRanges.append(editedRange)
    }
}


private struct StreamingSectionSnapshot {
    let kind: String
    let visibleLeafTexts: [String]

    init(_ section: AssistantMarkdownRenderSection) {
        switch section {
        case .text(let text):
            kind = "text"
            visibleLeafTexts = [text.string]
        case .displayMath(_, let fallback):
            kind = "display-math"
            visibleLeafTexts = [fallback.string]
        case .unorderedList(let items):
            kind = "unordered-list"
            visibleLeafTexts = items.map(\.content.string)
        case .orderedList(let items):
            kind = "ordered-list"
            visibleLeafTexts = items.map(\.content.string)
        case .quote(let lines):
            kind = "quote"
            visibleLeafTexts = lines.map(\.content.string)
        case .divider:
            kind = "divider"
            visibleLeafTexts = []
        case .code(_, let code):
            kind = "code"
            visibleLeafTexts = [code]
        case .table(let table):
            kind = "table"
            visibleLeafTexts = table.headers.map(\.string)
                + table.rows.flatMap { row in
                    [row.title.string] + row.fields.map(\.value.string)
                }
        }
    }
}
