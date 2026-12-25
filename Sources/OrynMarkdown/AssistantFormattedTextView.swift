import Combine
import SwiftUI
import UIKit

struct AssistantFormattedTextView: View {
    let content: String
    let usesCompletionLayout: Bool
    let presentationMode: AssistantMarkdownPresentationMode
    let usesStableSectionIdentity: Bool
    let parseEngine: AssistantMarkdownParseEngine?
    /// False while this is the streamed answer's last block and its display
    /// equations may still grow (`AssistantStableMathImageView.balancesBottom`).
    let settlesDisplayMath: Bool
    /// This block is the answer's last: its last display equation keeps the
    /// room it was written with (`AssistantStableMathImageView.keepsWrittenRoom`).
    let endsAnswer: Bool

    init(
        content: String,
        usesCompletionLayout: Bool = true,
        presentationMode: AssistantMarkdownPresentationMode = .completed,
        usesStableSectionIdentity: Bool = false,
        parseEngine: AssistantMarkdownParseEngine? = nil,
        settlesDisplayMath: Bool = true,
        endsAnswer: Bool = false
    ) {
        self.content = content
        self.usesCompletionLayout = usesCompletionLayout
        self.presentationMode = presentationMode
        self.usesStableSectionIdentity = usesStableSectionIdentity
        self.parseEngine = parseEngine
        self.settlesDisplayMath = settlesDisplayMath
        self.endsAnswer = endsAnswer
    }

    private var sectionItems: [AssistantMarkdownRenderSectionItem] {
        AssistantMarkdownPipeline.renderSectionItems(
            from: content,
            usesCompletionLayout: usesCompletionLayout,
            presentationMode: presentationMode,
            parseEngine: parseEngine
        )
    }

    var body: some View {
#if DEBUG
        let items = AssistantMarkdownTextViewInstrumentation.limited(sectionItems)
#else
        let items = sectionItems
#endif
        VStack(alignment: .leading, spacing: 0) {
            if usesStableSectionIdentity {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    spacedSectionView(item, at: index, in: items)
                }
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    spacedSectionView(item, at: index, in: items)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func spacedSectionView(
        _ item: AssistantMarkdownRenderSectionItem,
        at index: Int,
        in items: [AssistantMarkdownRenderSectionItem]
    ) -> some View {
        // An equation with a section after it in this block has finished,
        // even while the block is still the streamed answer's last.
        sectionView(
            item,
            settlesDisplayMath: settlesDisplayMath || index < items.count - 1,
            endsAnswer: endsAnswer && index == items.count - 1
        )
            .assistantMarkdownRevealBlock("\(index)")
            .padding(
                .top,
                index == 0 ? 0 : AssistantMarkdownBlockSpacingResolver.spacing(
                    after: items[index - 1].spacingRole,
                    before: item.spacingRole
                )
            )
    }

    @ViewBuilder
    private func sectionView(
        _ item: AssistantMarkdownRenderSectionItem,
        settlesDisplayMath: Bool,
        endsAnswer: Bool = false
    ) -> some View {
        switch item.section {
        case .text(let attributedText):
            NativeMarkdownTextView(attributedText: attributedText)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .displayMath(let latex, let fallback):
            AssistantDisplayMathView(
                latex: latex,
                fallback: fallback,
                balancesBottom: settlesDisplayMath,
                keepsWrittenRoom: endsAnswer
            )
        case .unorderedList(let items):
            AssistantUnorderedListView(items: items)
                .assistantMarkdownRevealsOnAppear("list")
        case .orderedList(let items):
            AssistantOrderedListView(items: items)
                .assistantMarkdownRevealsOnAppear("list")
        case .quote(let lines):
            AssistantQuoteBlockView(lines: lines)
                .assistantMarkdownRevealsOnAppear("quote")
        case .divider:
            AssistantMarkdownDividerView()
                .assistantMarkdownRevealsOnAppear("divider")
        case .code(let language, let code):
            AssistantFencedBlockView(
                language: language,
                code: code,
                // Only this block's last section can still be open.
                isComplete: settlesDisplayMath
                    || !AssistantMarkdownCodeFenceScanner.endsInsideFence(content)
            )
        case .table(let table):
            AssistantTableCardView(table: table)
                .assistantMarkdownRevealsOnAppear("table")
        }
    }
}

private struct AssistantDisplayMathView: View {
    let latex: String
    let fallback: AssistantDisplayMathFallbackText
    let balancesBottom: Bool
    let keepsWrittenRoom: Bool
    @StateObject private var renderState: AssistantDisplayMathRenderState

    init(
        latex: String,
        fallback: AssistantDisplayMathFallbackText,
        balancesBottom: Bool,
        keepsWrittenRoom: Bool
    ) {
        self.latex = latex
        self.fallback = fallback
        self.balancesBottom = balancesBottom
        self.keepsWrittenRoom = keepsWrittenRoom
        _renderState = StateObject(
            wrappedValue: AssistantDisplayMathRenderState(
                latex: latex,
                pointSize: AssistantMarkdownAttributedTextRenderer
                    .displayMathBasePointSize,
                accessibilityText: fallback
            )
        )
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            mathContent
                // Keep the vertical intrinsic height, but pass the message
                // column's real width into UIViewRepresentable.sizeThatFits.
                // Forcing the natural horizontal size here bypassed the math
                // fitting policy entirely and made a fit-capable equation
                // look truncated inside the scroll fallback.
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                mathContent
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 8)
        .onChange(of: latex, initial: true) { _, nextLatex in
            renderState.update(
                latex: nextLatex,
                accessibilityText: fallback
            )
        }
    }

    /// Let compact equations keep the conventional centered presentation,
    /// but do not force an oversized equation into a viewport-sized centered
    /// frame. The fallback scroll view therefore opens on the leading edge
    /// instead of hiding both the first and last terms offscreen.
    @ViewBuilder
    private var mathContent: some View {
        if let raster = renderState.raster {
            AssistantSwiftMathView(
                image: raster.image,
                revealKey: latex,
                baselineFromTop: raster.baselineFromTop,
                balancesBottom: balancesBottom,
                keepsWrittenRoom: keepsWrittenRoom,
                accessibilityText: renderState.accessibilityText,
                latex: renderState.renderedLatex ?? latex,
                pointSize: AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
            )
        } else {
            Text(AttributedString(fallback.attributedText))
                .textSelection(.enabled)
        }
    }
}

/// Strong, per-mounted-view ownership for the last successfully rendered
/// display equation. The global cache is deliberately evictable; it is an
/// optimization and must never be the source of truth for pixels already on
/// screen. If a newer provisional/final source fails transiently, this owner
/// keeps the previous native frame instead of publishing a formatted ->
/// Unicode fallback transition.
@MainActor
final class AssistantDisplayMathRenderState: ObservableObject {
    typealias ImageProvider = (String, CGFloat) -> AssistantDisplayMathRaster?

    @Published private(set) var raster: AssistantDisplayMathRaster?
    @Published private(set) var accessibilityText: AssistantDisplayMathFallbackText

    private let pointSize: CGFloat
    private let imageProvider: ImageProvider
    /// The formula on screen.
    private(set) var renderedLatex: String?

    init(
        latex: String,
        pointSize: CGFloat,
        accessibilityText: AssistantDisplayMathFallbackText,
        imageProvider: @escaping ImageProvider = {
            AssistantSwiftMathDisplayValidator.renderedDisplay(
                $0,
                pointSize: $1
            )
        }
    ) {
        self.pointSize = pointSize
        self.imageProvider = imageProvider
        self.raster = nil
        self.accessibilityText = accessibilityText
        update(latex: latex, accessibilityText: accessibilityText)
    }

    func update(
        latex: String,
        accessibilityText nextAccessibilityText: AssistantDisplayMathFallbackText
    ) {
        guard latex != renderedLatex else { return }
        guard let nextRaster = imageProvider(latex, pointSize) else {
            return
        }
        renderedLatex = latex
        raster = nextRaster
        // The label of the formula on screen. A failed raster keeps the
        // previous formula, and with it the previous label.
        accessibilityText = nextAccessibilityText
    }
}

struct NativeMarkdownTextView: View {
    let attributedText: NSAttributedString

    var body: some View {
        MarkdownSelectableTextView(attributedText: attributedText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AssistantQuoteBlockView: View {
    let lines: [AssistantQuoteRenderLine]

    var body: some View {
        HStack(alignment: .top, spacing: AssistantMarkdownStyle.quoteContentSpacing) {
            Capsule()
                .fill(Color.secondary.opacity(AssistantMarkdownStyle.quoteBarOpacity))
                .frame(width: AssistantMarkdownStyle.quoteBarWidth)

            VStack(alignment: .leading, spacing: AssistantMarkdownStyle.quoteLineSpacing) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    NativeMarkdownTextView(attributedText: line.content)
                        .padding(.leading, CGFloat(line.indentationLevel) * 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, AssistantMarkdownStyle.quoteHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.quoteVerticalPadding)
        .assistantMarkdownGlassCard(
            cornerRadius: AssistantMarkdownStyle.quoteCornerRadius,
            fallbackOpacity: AssistantMarkdownStyle.quoteBackgroundOpacity
        )
    }
}

/// Shared with the streaming block dispatch, which draws its own thematic
/// breaks now. One definition on purpose -- a copy would drift.
struct AssistantMarkdownDividerView: View {
    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(AssistantMarkdownStyle.dividerOpacity))
            .frame(height: 1)
            .padding(.vertical, AssistantMarkdownStyle.dividerVerticalPadding)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
    }
}
