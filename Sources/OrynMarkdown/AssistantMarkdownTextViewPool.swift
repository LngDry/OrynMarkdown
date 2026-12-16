import UIKit

/// Opening a conversation builds one `UITextView` per Markdown block -- 37 to
/// 134 of them on the four threads the open driver rotates.
/// Creating one costs ~0.42 ms and almost none of that is text layout: the
/// leaves are `_commonInitWithTextContainer:`, the text interaction
/// assistants, gesture recognizers and drag-and-drop support. Reusing one
/// costs ~0.08 ms. Building the view with selection off is *worse*, not
/// better, because `selectable` is an argument of that same initializer, so
/// clearing it afterwards installs the machinery and then tears it down --
/// reuse is the only lever.
///
/// SwiftUI dismantles the outgoing page before it builds the incoming one, so
/// a pool fed by `dismantleUIView` serves the next conversation from views the
/// previous one gave back. Measured on the 16 Pro: `makeUIView` 57.0 -> 10.8
/// ms, BUILD 161 -> 128 ms (and 140.5 -> 105.5 on the formula-free thread),
/// main-thread occupancy 28-47 ms lower per open.
@MainActor
enum AssistantMarkdownTextViewPool {
    /// A pool smaller than one page only serves part of it: at 64 slots the
    /// 134-block thread still built 97 views and returned barely a third of
    /// the win. So the capacity follows the largest page seen, up to a ceiling
    /// that bounds what an idle pool costs in memory.
    private static let ceiling = 256
    private static var capacity = 64
    private static var borrowed = 0
    private static var available: [AssistantMarkdownTextView] = []
    private static var observers: [NSObjectProtocol] = []

    static func borrow(attributedText: NSAttributedString) -> UITextView {
        observeMemoryPressureIfNeeded()
        borrowed += 1
        capacity = min(max(capacity, borrowed), ceiling)
        guard !isDisabled, let textView = available.popLast() else {
            countCreation()
            return AssistantMarkdownTextViewFactory.makeTextView(
                attributedText: attributedText
            )
        }
        textView.attributedText = attributedText
        countReuse()
        return textView
    }

    static func give(back textView: UITextView) {
        borrowed = max(0, borrowed - 1)
        guard !isDisabled,
              let textView = textView as? AssistantMarkdownTextView,
              available.count < capacity,
              !available.contains(where: { $0 === textView }) else {
            return
        }
        // A pooled view must hold no conversation text: otherwise it keeps the
        // page's attributed strings -- formula attachments included -- alive
        // for as long as the pool does. The caller has already cleared the
        // selection and unregistered the interaction store.
        textView.delegate = nil
        (textView.layoutManager as? AssistantMarkdownRevealLayoutManager)?.revealRuns = []
        textView.attributedText = NSAttributedString()
        textView.textContainer.size = CGSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.contentOffset = .zero
        available.append(textView)
    }

    /// Idle views are a cache, not state: drop them under memory pressure and
    /// when the app is no longer on screen.
    static func purge() {
        available.removeAll(keepingCapacity: false)
    }

    private static func observeMemoryPressureIfNeeded() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [
            UIApplication.didReceiveMemoryWarningNotification,
            UIApplication.didEnterBackgroundNotification
        ] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { purge() }
                }
            )
        }
    }

    // MARK: - Instrumentation

#if DEBUG
    static var isDisabled: Bool {
        AssistantMarkdownTextViewInstrumentation.isPoolDisabled
    }

    private static func countCreation() {
        AssistantMarkdownTextViewInstrumentation.countCreation()
    }

    private static func countReuse() {
        AssistantMarkdownTextViewInstrumentation.countReuse()
    }

    /// Testing seam: the pool outlives any one view, so a test that wants a
    /// known starting point has to say so.
    static var pooledCount: Int { available.count }

    static func resetForTesting() {
        available.removeAll()
        borrowed = 0
        capacity = 64
    }
#else
    static let isDisabled = false

    private static func countCreation() {}

    private static func countReuse() {}
#endif
}
