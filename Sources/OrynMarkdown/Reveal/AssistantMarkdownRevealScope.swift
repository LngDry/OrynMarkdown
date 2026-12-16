import QuartzCore
import SwiftUI

// MARK: - What a live answer has already shown

/// The text of one live answer that the reader has already seen, so a view
/// that SwiftUI mounts again does not fade it in a second time.
///
/// A streaming answer's document view owns one; a completed or reopened
/// answer has none, and nothing in it fades. Text views record what they
/// showed when they are torn down; a view mounted later fades only what
/// lies beyond the longest recorded text it starts with. While the scope
/// is in its baseline -- an answer that was already partly written when its
/// view appeared, such as a conversation opened mid-stream -- every view
/// mounts as already seen.
@MainActor
final class AssistantMarkdownRevealScope {
    private(set) var isBaseline: Bool
    private var shown: [NSString] = []
    private static let shownLimit = 512

    init(startsInBaseline: Bool) {
        isBaseline = startsInBaseline
    }

    func endBaseline() {
        isBaseline = false
    }

    func recordShown(_ text: NSString) {
        guard text.length > 0 else { return }
        if shown.count >= Self.shownLimit { shown.removeFirst() }
        shown.append(text)
    }

    /// Whether the block `key` names -- a display equation's source -- is
    /// appearing for the first time, recording it if so. A key that extends
    /// one already seen is the same block mounted again.
    ///
    /// One appearance can mount the block more than once: `ViewThatFits`
    /// builds both its candidates, and the first to be built claimed the
    /// key, so a wide equation, shown in the scrolling candidate, popped in
    /// whole. The same key claimed again within `siblingWindow` is that same
    /// appearance.
    func claimFirstAppearance(
        of key: String,
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> Bool {
        if let first = firstClaims[key] {
            return now - first < Self.siblingWindow
        }
        let text = key as NSString
        guard shownLength(of: text) == 0 else { return false }
        recordShown(text)
        firstClaims[key] = now
        return true
    }

    private var firstClaims: [String: CFTimeInterval] = [:]
    private static let siblingWindow: CFTimeInterval = 0.5

    /// How much of `text`, in UTF-16 units, the reader has already seen.
    func shownLength(of text: NSString) -> Int {
        guard !isBaseline else { return text.length }
        var longest = 0
        for seen in shown where seen.length > longest && seen.length <= text.length {
            if text.hasPrefix(seen as String) { longest = seen.length }
        }
        return longest
    }
}

private struct AssistantMarkdownRevealScopeKey: EnvironmentKey {
    static let defaultValue: AssistantMarkdownRevealScope? = nil
}

extension EnvironmentValues {
    var assistantMarkdownRevealScope: AssistantMarkdownRevealScope? {
        get { self[AssistantMarkdownRevealScopeKey.self] }
        set { self[AssistantMarkdownRevealScopeKey.self] = newValue }
    }
}
