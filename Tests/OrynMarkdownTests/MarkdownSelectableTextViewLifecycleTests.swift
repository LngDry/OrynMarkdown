import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

@MainActor
struct MarkdownSelectableTextViewLifecycleTests {
    @Test
    func dismantleClearsSelectionBeforeTheViewLosesItsWindow() {
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(string: "selected paragraph")
        )
        textView.selectedTextRange = textView.textRange(
            from: textView.beginningOfDocument,
            to: textView.endOfDocument
        )
        #expect(textView.selectedTextRange != nil)

        MarkdownSelectableTextView.dismantleUIView(
            textView,
            coordinator: coordinator
        )

        #expect(textView.selectedTextRange == nil)
    }

    @Test
    func dismantleStillUnregistersFromTheInteractionStore() {
        let store = AssistantMarkdownTextInteractionStore()
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener()
        )
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(string: "registered paragraph")
        )
        coordinator.attachInteractionStore(store, to: textView)

        MarkdownSelectableTextView.dismantleUIView(
            textView,
            coordinator: coordinator
        )
        store.setScrolling(true)

        #expect(textView.isSelectable)
    }

    /// Every block's view moves into the window when a conversation opens,
    /// and UIKit builds scroll indicators on each move unless they are off --
    /// even though these views never scroll.
    @Test
    func factoryBuildsASelectableViewWithoutScrollIndicators() {
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: NSAttributedString(string: "paragraph")
        )

        #expect(!textView.isScrollEnabled)
        #expect(!textView.showsVerticalScrollIndicator)
        #expect(!textView.showsHorizontalScrollIndicator)
        #expect(textView.isSelectable)
    }
}
