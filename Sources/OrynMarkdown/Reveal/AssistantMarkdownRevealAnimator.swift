import QuartzCore
import UIKit

// MARK: - One text view's fading groups

/// The groups of new text one text view is fading, in source offsets (the
/// coordinator's canonical presentation, without frozen separators), so a
/// separator frozen into a group later does not move it. Each tick maps
/// them to glyphs and asks for those glyphs to be drawn again.
@MainActor
final class AssistantMarkdownRevealAnimator {
    private struct Group {
        let sourceRange: NSRange
        let start: CFTimeInterval
        let timing: AssistantMarkdownReveal.Timing
    }

    private weak var textView: UITextView?
    private let displayRange: (NSRange) -> NSRange
    private var groups: [Group] = []
    private var drawnCharacters: NSRange?

    /// - Parameter displayRange: a source range as display characters.
    init(textView: UITextView, displayRange: @escaping (NSRange) -> NSRange) {
        self.textView = textView
        self.displayRange = displayRange
    }

    var isActive: Bool { !groups.isEmpty }

    /// Starts fading `ranges`, one batch split into groups, drawn
    /// transparent from the next frame on, staggered and never before the
    /// groups already fading (`Timing.starts`).
    func reveal(
        _ ranges: [NSRange],
        timing: AssistantMarkdownReveal.Timing,
        now: CFTimeInterval = CACurrentMediaTime()
    ) {
        let ranges = ranges.filter { $0.length > 0 }
        guard !ranges.isEmpty else { return }
        let starts = timing.starts(
            count: ranges.count,
            at: now,
            after: groups.map(\.start).max()
        )
        for (range, start) in zip(ranges, starts) {
            groups.append(Group(sourceRange: range, start: start, timing: timing))
        }
        AssistantMarkdownRevealClock.shared.add(self)
        tick(now: now)
    }

    /// Ends every group whose text starts at or after `sourceOffset`: an
    /// edit there replaced it. Earlier groups keep fading.
    func finish(from sourceOffset: Int) {
        let kept = groups.filter { NSMaxRange($0.sourceRange) <= sourceOffset }
        guard kept.count != groups.count else { return }
        groups = kept
        tick(now: CACurrentMediaTime())
    }

    /// Draws everything opaque now.
    func finishAll() {
        guard !groups.isEmpty || drawnCharacters != nil else { return }
        groups.removeAll()
        tick(now: CACurrentMediaTime())
    }

    /// Recomputes the runs; false once nothing fades.
    @discardableResult
    func tick(now: CFTimeInterval) -> Bool {
        groups.removeAll { now - $0.start >= $0.timing.duration }
        guard let textView,
              let layoutManager = textView.layoutManager as? AssistantMarkdownRevealLayoutManager else {
            groups.removeAll()
            drawnCharacters = nil
            return false
        }
        let length = textView.textStorage.length
        var runs: [AssistantMarkdownRevealLayoutManager.Run] = []
        var characters: NSRange?
        for group in groups {
            var display = displayRange(group.sourceRange)
            display.length = min(display.length, max(0, length - display.location))
            guard display.location < length, display.length > 0 else { continue }
            let glyphs = layoutManager.glyphRange(
                forCharacterRange: display,
                actualCharacterRange: nil
            )
            guard glyphs.length > 0 else { continue }
            if let last = runs.last, NSMaxRange(last.glyphs) > glyphs.location {
                // A cluster shared with the previous group: never draw a
                // glyph twice.
                let start = NSMaxRange(last.glyphs)
                guard start < NSMaxRange(glyphs) else { continue }
                runs.append(.init(
                    glyphs: NSRange(location: start, length: NSMaxRange(glyphs) - start),
                    alpha: group.timing.alpha(elapsed: now - group.start)
                ))
            } else {
                runs.append(.init(
                    glyphs: glyphs,
                    alpha: group.timing.alpha(elapsed: now - group.start)
                ))
            }
            characters = characters.map { NSUnionRange($0, display) } ?? display
        }
        layoutManager.revealRuns = runs
        let invalid = [drawnCharacters, characters].compactMap { $0 }
            .reduce(nil as NSRange?) { union, range in
                union.map { NSUnionRange($0, range) } ?? range
            }
        if let invalid {
            let clamped = NSIntersectionRange(invalid, NSRange(location: 0, length: length))
            if clamped.length > 0 {
                layoutManager.invalidateDisplay(forCharacterRange: clamped)
            }
        }
        drawnCharacters = characters
        return !groups.isEmpty
    }
}

// MARK: - The clock

/// One display link for every fading text view, running only while one is.
@MainActor
final class AssistantMarkdownRevealClock {
    static let shared = AssistantMarkdownRevealClock()

    private var animators: [ObjectIdentifier: Weak] = [:]
    private var link: CADisplayLink?

    private struct Weak {
        weak var animator: AssistantMarkdownRevealAnimator?
    }

    func add(_ animator: AssistantMarkdownRevealAnimator) {
        animators[ObjectIdentifier(animator)] = Weak(animator: animator)
        guard link == nil else { return }
        let link = CADisplayLink(
            target: AssistantMarkdownRevealClockTarget.shared,
            selector: #selector(AssistantMarkdownRevealClockTarget.tick(_:))
        )
        // `AssistantMarkdownReveal.framesPerSecond`: every frame is
        // composited under the glass. A request never lowers what something
        // else on screen asked for.
        link.preferredFrameRateRange = AssistantMarkdownReveal.frameRateRange
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    fileprivate func tick(now: CFTimeInterval) {
        for (key, entry) in animators {
            guard let animator = entry.animator, animator.tick(now: now) else {
                animators.removeValue(forKey: key)
                continue
            }
        }
        if animators.isEmpty {
            link?.invalidate()
            link = nil
        }
    }

    var isRunning: Bool { link != nil }
}

private final class AssistantMarkdownRevealClockTarget: NSObject {
    @MainActor static let shared = AssistantMarkdownRevealClockTarget()

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            AssistantMarkdownRevealClock.shared.tick(now: CACurrentMediaTime())
        }
    }
}
