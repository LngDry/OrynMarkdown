import QuartzCore
import SwiftUI

// MARK: - Blocks that are not text

/// The fade mode for what is not text: a code
/// block's card, a table row, a list item's marker, a quote, a divider fades
/// in once, on the text's timing, the first time it appears in a live
/// answer. Nothing moves; only opacity changes.
///
/// A part is named by its block's key (`assistantMarkdownRevealBlockKey`)
/// and its own name within the block, and claimed from the answer's
/// `AssistantMarkdownRevealScope`, so mounting the view again -- scrolling
/// away and back -- does not replay it. Without a scope, a completed or
/// reopened answer, the view is drawn as before.
///
/// A part that fades is the reveal of everything inside it that appears with
/// it: a text view mounted under it in the same moment skips its own
/// word-by-word fade of the text it starts with, and a nested part does not
/// fade a second time (`assistantMarkdownRevealContainerStart`). Text that
/// arrives later still fades word by word.
struct AssistantMarkdownRevealOnAppear: ViewModifier {
    /// How soon after a container's fade began a view counts as appearing
    /// with it.
    static let containerWindow: CFTimeInterval = 0.1

    let part: String

    @Environment(\.assistantMarkdownRevealScope) private var scope
    @Environment(\.assistantMarkdownRevealBlockKey) private var blockKey
    @Environment(\.assistantMarkdownRevealContainerStart) private var containerStart
    @State private var fade = Fade()
    @State private var hasEnded = false

    /// Decided once, on the view's first body.
    private final class Fade {
        var isDecided = false
        var start: CFTimeInterval?
        var timing: AssistantMarkdownReveal.Timing?
    }

    func body(content: Content) -> some View {
        if let scope {
            let fade = decide(in: scope)
            TimelineView(.animation(
                minimumInterval: 1 / Double(AssistantMarkdownReveal.framesPerSecond),
                paused: hasEnded || fade.start == nil
            )) { _ in
                content.opacity(opacity(of: fade))
            }
            .environment(\.assistantMarkdownRevealContainerStart, fade.start ?? containerStart)
            .task(id: fade.start) {
                guard let start = fade.start, let timing = fade.timing else { return }
                let remaining = start + timing.duration - CACurrentMediaTime()
                if remaining > 0 {
                    try? await Task.sleep(for: .seconds(remaining))
                }
                hasEnded = true
            }
        } else {
            content
        }
    }

    private func decide(in scope: AssistantMarkdownRevealScope) -> Fade {
        guard !fade.isDecided else { return fade }
        fade.isDecided = true
        let now = CACurrentMediaTime()
        guard let blockKey,
              let timing = AssistantMarkdownReveal.timing,
              // The scope reads a key that extends a seen one as that one
              // mounted again; the end mark keeps `item.10` from being
              // `item.1`.
              scope.claimFirstAppearance(of: "part:\(blockKey):\(part)|", now: now),
              !Self.appearsWithContainer(containerStart, now: now) else {
            return fade
        }
        fade.start = now
        fade.timing = timing
        return fade
    }

    private func opacity(of fade: Fade) -> CGFloat {
        guard !hasEnded, let start = fade.start, let timing = fade.timing else { return 1 }
        return timing.alpha(elapsed: CACurrentMediaTime() - start)
    }

    /// Whether a view mounting `now` appears with a container whose fade
    /// began at `start`.
    static func appearsWithContainer(_ start: CFTimeInterval?, now: CFTimeInterval) -> Bool {
        guard let start else { return false }
        return now - start < containerWindow
    }
}

extension View {
    /// Fades this part of a block in once, the first time it appears in a
    /// live answer with the fade mode on (`AssistantMarkdownRevealOnAppear`).
    func assistantMarkdownRevealsOnAppear(_ part: String) -> some View {
        modifier(AssistantMarkdownRevealOnAppear(part: part))
    }

    /// Names the block the parts below belong to; a section of a block
    /// extends its block's key.
    func assistantMarkdownRevealBlock(_ key: String) -> some View {
        transformEnvironment(\.assistantMarkdownRevealBlockKey) { current in
            current = current.map { "\($0).\(key)" } ?? key
        }
    }
}

private struct AssistantMarkdownRevealBlockKeyKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct AssistantMarkdownRevealContainerStartKey: EnvironmentKey {
    static let defaultValue: CFTimeInterval? = nil
}

extension EnvironmentValues {
    /// The block the parts below belong to (`assistantMarkdownRevealBlock`).
    var assistantMarkdownRevealBlockKey: String? {
        get { self[AssistantMarkdownRevealBlockKeyKey.self] }
        set { self[AssistantMarkdownRevealBlockKeyKey.self] = newValue }
    }

    /// When the nearest fading part above began its fade.
    var assistantMarkdownRevealContainerStart: CFTimeInterval? {
        get { self[AssistantMarkdownRevealContainerStartKey.self] }
        set { self[AssistantMarkdownRevealContainerStartKey.self] = newValue }
    }
}
