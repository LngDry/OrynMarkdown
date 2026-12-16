import SwiftUI
import UIKit

/// Keeps inactive TextKit selection machinery out of the parent scroll view's
/// per-frame notification path. A long answer can contain many independent
/// selectable text blocks; while the user drags the conversation, each one
/// otherwise receives selection/edit-menu scroll notifications even though no
/// text interaction is taking place.
///
/// This store mutates only `UITextView.isSelectable`. It never changes text,
/// attributed attachments, measurement, or view identity. A block that is
/// already first responder remains selectable so an active selection is not
/// interrupted.
@MainActor
@_spi(OrynHost) public final class AssistantMarkdownTextInteractionStore {
    private let textViews = NSHashTable<UITextView>.weakObjects()
    private(set) var suppressesInactiveSelection = false

    /// The views this store actually suppressed, so the restore pass can touch
    /// exactly those. Without it, a view that scrolled off screen while
    /// suppressed would never be made selectable again.
    private let suppressed = NSHashTable<UITextView>.weakObjects()

    public init() {}

    func register(_ textView: UITextView) {
        textViews.add(textView)
        if applyCurrentState(to: textView), suppressesInactiveSelection {
            suppressed.add(textView)
        }
    }

    func unregister(_ textView: UITextView) {
        textViews.remove(textView)
        suppressed.remove(textView)
    }

    public func setScrolling(_ isScrolling: Bool) {
        guard suppressesInactiveSelection != isScrolling else { return }
        suppressesInactiveSelection = isScrolling
        // Assigning `isSelectable` makes UIKit rebuild the view's whole
        // UITextInteractionAssistant, measured at ~0.18 ms each. Walking every
        // registered view cost 21 ms per scroll transition on a long answer --
        // several dropped frames at the moment a drag begins -- and the
        // registry spans the conversation, not one message. Only what is on
        // screen can be part of a selection the user is about to make, so
        // suppress that much and remember it, since a view that scrolls away
        // while suppressed would otherwise never be restored.
        let affected: [UITextView]
        if isScrolling {
            suppressed.removeAllObjects()
            affected = textViews.allObjects.filter(isOnScreen)
        } else {
            affected = suppressed.allObjects
        }
        for textView in affected where applyCurrentState(to: textView) {
            if isScrolling { suppressed.add(textView) }
        }
        if !isScrolling { suppressed.removeAllObjects() }
    }

    /// Fails safe: a view we cannot place — not in a window yet — is treated as
    /// on screen and suppressed, so narrowing this filter can only ever skip a
    /// view we positively know is outside the visible bounds.
    private func isOnScreen(_ textView: UITextView) -> Bool {
        guard let window = textView.window else { return true }
        return textView.convert(textView.bounds, to: nil)
            .intersects(window.bounds)
    }

    /// Reports whether the view's selectability actually changed, so the
    /// caller knows which views it owes a restore to.
    @discardableResult
    private func applyCurrentState(to textView: UITextView) -> Bool {
        let isSelectable = !suppressesInactiveSelection
            || textView.isFirstResponder
        guard textView.isSelectable != isSelectable else { return false }
        textView.isSelectable = isSelectable
        return true
    }
}

private struct AssistantMarkdownTextInteractionStoreKey:
    EnvironmentKey {
    static let defaultValue: AssistantMarkdownTextInteractionStore? = nil
}

extension EnvironmentValues {
    @_spi(OrynHost) public var assistantMarkdownTextInteractionStore:
        AssistantMarkdownTextInteractionStore? {
        get { self[AssistantMarkdownTextInteractionStoreKey.self] }
        set { self[AssistantMarkdownTextInteractionStoreKey.self] = newValue }
    }
}
