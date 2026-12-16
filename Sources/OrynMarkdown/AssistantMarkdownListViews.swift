import Combine
import SwiftUI
import UIKit

// List blocks: unordered (completed and streaming, with their card groups and
// layout rules) and ordered, and the bullet-centre alignment they share.

extension VerticalAlignment {
    /// A bullet's centre and the middle of its item's first line
    /// (`AssistantMarkdownStyle.listBulletCenter`). A view without its own
    /// guide -- the bullet -- aligns by its centre.
    private enum ListBulletCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions.height / 2
        }
    }

    static let listBulletCenter = VerticalAlignment(ListBulletCenter.self)
}

struct AssistantUnorderedListView: View {
    let items: [AssistantUnorderedListRenderItem]

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                if group.rendersCardContainer {
                    cardGroupView(group)
                } else {
                    ordinaryGroupView(group)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var groups: [AssistantUnorderedListRenderGroup] {
        AssistantUnorderedListRenderGroupResolver.groups(from: items)
    }

    private func ordinaryGroupView(
        _ group: AssistantUnorderedListRenderGroup
    ) -> some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            positionedItemView(group.root)
            ForEach(Array(group.descendants.enumerated()), id: \.offset) { _, item in
                positionedItemView(item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cardGroupView(
        _ group: AssistantUnorderedListRenderGroup
    ) -> some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            cardRootContent(group.root)

            ForEach(Array(group.descendants.enumerated()), id: \.offset) { _, item in
                itemView(item)
                    .padding(
                        .leading,
                        CGFloat(relativeIndentation(for: item, root: group.root)) * 16
                    )
            }
        }
        .padding(.horizontal, AssistantMarkdownStyle.tableCardHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.tableCardVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity),
            in: RoundedRectangle(
                cornerRadius: AssistantMarkdownStyle.tableCardCornerRadius,
                style: .continuous
            )
        )
        .padding(
            .leading,
            CGFloat(
                AssistantUnorderedListLayoutResolver.visualIndentationLevel(
                    sourceLevel: group.root.indentationLevel,
                    presentation: group.root.presentation
                )
            ) * 16
        )
    }

    private func positionedItemView(
        _ item: AssistantUnorderedListRenderItem
    ) -> some View {
        itemView(item)
            .padding(
                .leading,
                CGFloat(
                    AssistantUnorderedListLayoutResolver.visualIndentationLevel(
                        sourceLevel: item.indentationLevel,
                        presentation: item.presentation
                    )
                ) * 16
            )
    }

    private func relativeIndentation(
        for item: AssistantUnorderedListRenderItem,
        root: AssistantUnorderedListRenderItem
    ) -> Int {
        max(0, item.indentationLevel - root.indentationLevel - 1)
    }

    @ViewBuilder
    private func itemView(_ item: AssistantUnorderedListRenderItem) -> some View {
        switch item.presentation {
        case .bullet:
            HStack(alignment: .listBulletCenter, spacing: AssistantMarkdownStyle.orderedMarkerSpacing) {
                listMarker(for: item.taskState)
                    .frame(width: AssistantMarkdownStyle.listMarkerWidth)

                MarkdownSelectableTextView(attributedText: item.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(.listBulletCenter) { dimensions in
                        AssistantMarkdownStyle.listBulletCenter(
                            in: item.content,
                            width: dimensions.width
                        )
                    }
            }
        case .plainCard:
            plainCard(content: item.content)
        case .sectionLabel(let label):
            Text(label + "：")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .fieldCard(let label, let value):
            fieldCardContent(label: label, value: value)
        }
    }

    @ViewBuilder
    private func cardRootContent(_ item: AssistantUnorderedListRenderItem) -> some View {
        switch item.presentation {
        case .plainCard:
            MarkdownSelectableTextView(attributedText: item.content)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .fieldCard(let label, let value):
            fieldCardContent(label: label, value: value)
        case .bullet, .sectionLabel:
            itemView(item)
        }
    }

    private func fieldCardContent(
        label: String,
        value: NSAttributedString
    ) -> some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableFieldSpacing) {
            Text(label)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)

            MarkdownSelectableTextView(attributedText: value)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func plainCard(content: NSAttributedString) -> some View {
        MarkdownSelectableTextView(attributedText: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AssistantMarkdownStyle.tableCardHorizontalPadding)
            .padding(.vertical, AssistantMarkdownStyle.tableCardVerticalPadding)
            .background(
                Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity),
                in: RoundedRectangle(
                    cornerRadius: AssistantMarkdownStyle.tableCardCornerRadius,
                    style: .continuous
                )
            )
    }

    @ViewBuilder
    private func listMarker(for taskState: AssistantMarkdownTaskState?) -> some View {
        switch taskState {
        case .unchecked:
            Image(systemName: "square")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary.opacity(0.58))
        case .checked:
            Image(systemName: "checkmark.square.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary.opacity(0.64))
        case nil:
            Circle()
                .fill(Color.secondary.opacity(0.38))
                .frame(width: 4, height: 4)
        }
    }
}

/// Renders an unordered list whose visible row semantics are locked by the
/// streaming render session. The container and title of a field card are
/// value-independent; only the observed row body changes as tokens arrive.
struct AssistantStreamingUnorderedListView: View {
    @ObservedObject var model: AssistantStreamingUnorderedListModel

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            ForEach(groups) { group in
                AssistantStreamingUnorderedListGroupView(group: group)
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var groups: [AssistantStreamingUnorderedListRenderGroup] {
        AssistantStreamingUnorderedListRenderGroupResolver.groups(from: model.items)
    }
}

@MainActor
private struct AssistantStreamingUnorderedListRenderGroup: Identifiable {
    let root: AssistantStreamingUnorderedListItem
    let descendants: [AssistantStreamingUnorderedListItem]

    var id: String { root.id }

    var rendersCardContainer: Bool {
        switch root.lockedPresentation {
        case .fieldCard, .plainCard, .sectionLabel:
            return true
        case .bullet:
            return false
        }
    }
}

@MainActor
private enum AssistantStreamingUnorderedListRenderGroupResolver {
    static func groups(
        from items: [AssistantStreamingUnorderedListItem]
    ) -> [AssistantStreamingUnorderedListRenderGroup] {
        var result: [AssistantStreamingUnorderedListRenderGroup] = []
        var index = 0

        while index < items.count {
            let root = items[index]
            var end = index + 1
            while end < items.count,
                  items[end].indentationLevel > root.indentationLevel {
                end += 1
            }
            result.append(
                AssistantStreamingUnorderedListRenderGroup(
                    root: root,
                    descendants: Array(items[(index + 1)..<end])
                )
            )
            index = end
        }
        return result
    }
}

private struct AssistantStreamingUnorderedListGroupView: View {
    @ObservedObject private var root: AssistantStreamingUnorderedListItem
    private let descendants: [AssistantStreamingUnorderedListItem]

    init(group: AssistantStreamingUnorderedListRenderGroup) {
        self._root = ObservedObject(wrappedValue: group.root)
        self.descendants = group.descendants
    }

    private var rendersCardContainer: Bool {
        switch root.lockedPresentation {
        case .fieldCard, .plainCard, .sectionLabel:
            return true
        case .bullet:
            return false
        }
    }

    var body: some View {
        Group {
            if rendersCardContainer {
                cardGroup
            } else {
                ordinaryGroup
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private var ordinaryGroup: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            positioned(root)
            ForEach(descendants) { item in
                positioned(item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cardGroup: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            AssistantStreamingUnorderedListItemView(
                item: root,
                rendersCardBackground: false
            )

            ForEach(descendants) { item in
                AssistantStreamingUnorderedListItemView(item: item)
                    .padding(
                        .leading,
                        CGFloat(max(
                            0,
                            item.indentationLevel - root.indentationLevel - 1
                        )) * 16
                    )
            }
        }
        .padding(.horizontal, AssistantMarkdownStyle.tableCardHorizontalPadding)
        .padding(.vertical, AssistantMarkdownStyle.tableCardVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity),
            in: RoundedRectangle(
                cornerRadius: AssistantMarkdownStyle.tableCardCornerRadius,
                style: .continuous
            )
        )
        .padding(
            .leading,
            CGFloat(
                AssistantStreamingUnorderedListLayoutResolver
                    .visualIndentationLevel(for: root)
            ) * 16
        )
        .assistantMarkdownRevealsOnAppear("group.\(root.id)")
    }

    private func positioned(
        _ item: AssistantStreamingUnorderedListItem
    ) -> some View {
        AssistantStreamingUnorderedListItemView(item: item)
            .padding(
                .leading,
                CGFloat(
                    AssistantStreamingUnorderedListLayoutResolver
                        .visualIndentationLevel(for: item)
                ) * 16
            )
    }
}

private struct AssistantStreamingUnorderedListItemView: View {
    @ObservedObject var item: AssistantStreamingUnorderedListItem
    var rendersCardBackground = true

    var body: some View {
        // Read here, not inside the alignment guide: SwiftUI treats that
        // closure as callable from any thread, and the item belongs to the
        // main actor. It is the same text the view beside it is built from.
        let content = item.content
        Group {
            switch item.lockedPresentation {
            case .bullet:
                HStack(alignment: .listBulletCenter, spacing: AssistantMarkdownStyle.orderedMarkerSpacing) {
                    listMarker
                        .frame(width: AssistantMarkdownStyle.listMarkerWidth)

                    MarkdownSelectableTextView(attributedText: content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listBulletCenter) { dimensions in
                            AssistantMarkdownStyle.listBulletCenter(
                                in: content,
                                width: dimensions.width
                            )
                        }
                }
            case .plainCard:
                MarkdownSelectableTextView(attributedText: item.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(AssistantConditionalListCardModifier(isEnabled: rendersCardBackground))
            case .sectionLabel(let label):
                Text(label + "：")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .fieldCard(let label):
                VStack(alignment: .leading, spacing: AssistantMarkdownStyle.tableFieldSpacing) {
                    Text(label)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)

                    MarkdownSelectableTextView(attributedText: item.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(AssistantConditionalListCardModifier(isEnabled: rendersCardBackground))
            }
        }
        .assistantMarkdownRevealsOnAppear("item.\(item.id)")
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    @ViewBuilder
    private var listMarker: some View {
        switch item.taskState {
        case .unchecked:
            Image(systemName: "square")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary.opacity(0.58))
        case .checked:
            Image(systemName: "checkmark.square.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary.opacity(0.64))
        case nil:
            Circle()
                .fill(Color.secondary.opacity(0.38))
                .frame(width: 4, height: 4)
        }
    }
}

private struct AssistantConditionalListCardModifier: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .padding(.horizontal, AssistantMarkdownStyle.tableCardHorizontalPadding)
                .padding(.vertical, AssistantMarkdownStyle.tableCardVerticalPadding)
                .background(
                    Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity),
                    in: RoundedRectangle(
                        cornerRadius: AssistantMarkdownStyle.tableCardCornerRadius,
                        style: .continuous
                    )
                )
        } else {
            content
        }
    }
}

enum AssistantStreamingUnorderedListLayoutResolver {
    @MainActor static func visualIndentationLevel(
        for item: AssistantStreamingUnorderedListItem
    ) -> Int {
        switch item.lockedPresentation {
        case .fieldCard, .plainCard:
            return min(max(0, item.indentationLevel), 1)
        case .bullet, .sectionLabel:
            return max(0, item.indentationLevel)
        }
    }
}

enum AssistantUnorderedListLayoutResolver {
    nonisolated static func visualIndentationLevel(
        sourceLevel: Int,
        presentation: AssistantUnorderedListItemPresentation
    ) -> Int {
        switch presentation {
        case .fieldCard, .plainCard:
            // Preserve one semantic nesting level so a field card that belongs
            // to a parent list item does not jump back to the document's root.
            // Capping the value still absorbs noisy provider indentation.
            return min(max(0, sourceLevel), 1)
        case .bullet, .sectionLabel:
            return max(0, sourceLevel)
        }
    }
}

struct AssistantOrderedListView: View {
    let items: [AssistantOrderedListRenderItem]

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.listItemSpacing) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(
                    alignment: .firstTextBaseline,
                    spacing: AssistantMarkdownStyle.listMarkerSpacing
                ) {
                    Text("\(item.number).")
                        .font(.system(size: AssistantMarkdownStyle.orderedListMarkerUIFont.pointSize, weight: .medium))
                        .foregroundStyle(.secondary.opacity(0.58))
                        .frame(
                            width: AssistantMarkdownStyle.orderedMarkerWidth(for: item.number),
                            alignment: .trailing
                        )

                    MarkdownSelectableTextView(attributedText: item.content)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.firstTextBaseline) { dimensions in
                            AssistantMarkdownStyle.listMarkerBaselineOffset(
                                in: item.content,
                                width: dimensions.width
                            )
                        }
                }
                .padding(.leading, CGFloat(item.indentationLevel) * 16)
            }
        }
        .padding(.leading, AssistantMarkdownStyle.orderedListLeadingPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
