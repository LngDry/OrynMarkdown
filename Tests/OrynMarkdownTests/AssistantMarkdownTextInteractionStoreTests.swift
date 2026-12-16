import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

@MainActor
struct AssistantMarkdownTextInteractionStoreTests {
    @Test
    func scrollingSuppressesAndIdleRestoresInactiveSelection() {
        let store = AssistantMarkdownTextInteractionStore()
        let textView = UITextView()
        textView.isSelectable = true

        store.register(textView)
        store.setScrolling(true)
        #expect(!textView.isSelectable)

        store.setScrolling(false)
        #expect(textView.isSelectable)
    }

    @Test
    func unregisteredViewIsNotMutated() {
        let store = AssistantMarkdownTextInteractionStore()
        let textView = UITextView()
        textView.isSelectable = true

        store.register(textView)
        store.unregister(textView)
        store.setScrolling(true)

        #expect(textView.isSelectable)
    }

    @Test
    func viewMountedDuringScrollingStartsWithSelectionSuppressed() {
        let store = AssistantMarkdownTextInteractionStore()
        let textView = UITextView()
        textView.isSelectable = true

        store.setScrolling(true)
        store.register(textView)

        #expect(!textView.isSelectable)
    }
}
