import QuartzCore
import UIKit

// The fade mode: a live answer's new text and formulas fade in as they
// arrive. Everything it does is switched by
// one value, `AssistantMarkdownReveal.timing` -- the Settings choice, off
// under Reduce Motion -- and applies only to an answer that was streaming
// when its view appeared, which carries an `AssistantMarkdownRevealScope`.
// With the mode off, or for any other answer, none of this runs and every
// view is drawn as before.
//
// - Text: `AssistantMarkdownRevealLayoutManager` draws fading glyphs with
//   extra transparency; `AssistantMarkdownRevealAnimator` and its clock say
//   which and how much. The text, its layout, its frozen line breaks, the
//   parser and the ledger never see the effect.
// - Display formulas: held until written (`previewsUnfinishedDisplayMath`
//   on the session), then `AssistantRevealingMathImageView` unveils each new
//   one where it stays, left to right.
// - The page: `ChatMatrixStreamingGlide` shows the bottom anchor's jump to
//   each new line as a glide.

/// Whether new text fades in, and how (`MarkdownRevealPreference`).
@MainActor
@_spi(OrynHost) public enum AssistantMarkdownReveal {
    /// One group of new text: when it starts, how long it takes, and its
    /// opacity curve -- SwiftStreamingMarkdown's paragraph fade.
    public nonisolated struct Timing: Equatable, Sendable {
        public let duration: CFTimeInterval
        /// The spread of start times across one batch's groups.
        let stagger: CFTimeInterval

        static let wordByWord = Timing(duration: 0.5, stagger: 0.1)

        /// When each of a batch's `count` groups starts: in order, spread
        /// over the stagger, and never before `previous`, the last start
        /// already given out. A batch spreads its words over 0.1 s, but
        /// batches arrive every 30-50 ms while streaming; without the floor a
        /// batch's first word started before the previous batch's last one,
        /// and the text faded unevenly, a later word darker than the one
        /// before it (user, 2026-10-15). The spread ends at most one stagger
        /// after `now`, so the starts never drift behind the stream.
        func starts(
            count: Int,
            at now: CFTimeInterval,
            after previous: CFTimeInterval?
        ) -> [CFTimeInterval] {
            guard count > 0 else { return [] }
            let first = max(now, previous ?? now)
            let last = max(first, now + stagger * Double(count - 1) / Double(count))
            guard count > 1 else { return [first] }
            return (0..<count).map { index in
                first + (last - first) * Double(index) / Double(count - 1)
            }
        }

        /// Opacity `elapsed` seconds into a group:
        /// `0.3u + 2.4u² − 1.7u³` (`ParagraphAnimation.swift`).
        func alpha(elapsed: CFTimeInterval) -> CGFloat {
            let u = CGFloat(min(1, max(0, elapsed / duration)))
            // The curve ends at 1; floating point would leave it a hair
            // short.
            guard u < 1 else { return 1 }
            return min(1, max(0, 0.3 * u + 2.4 * u * u - 1.7 * u * u * u))
        }
    }

    /// The frame rate the fade mode's fades animate at: the text clock, the
    /// block fades, the code text and the equation unveil -- not the page
    /// glide, which a whole page moving at 30 made stutter
    /// (`ChatMatrixStreamingGlide`). Each frame is composited by the render server under
    /// the glass -- at 60 the fade mode cost backboardd ~150 ms/s more and
    /// the GPU ~48% instead of ~15% -- and the
    /// cost follows the frame count. `ORYN_MD_REVEAL_FPS` at launch
    /// overrides it, for measurement arms.
    nonisolated static let framesPerSecond: Float = {
        if let raw = ProcessInfo.processInfo.environment["ORYN_MD_REVEAL_FPS"],
           let value = Float(raw), value >= 10 {
            return value
        }
        return 30
    }()

    /// One rate, not a range: given a range, the system picks any rate in
    /// it, and two runs of one configuration measured 23 and 9 fps.
    nonisolated static var frameRateRange: CAFrameRateRange {
        CAFrameRateRange(
            minimum: framesPerSecond,
            maximum: framesPerSecond,
            preferred: framesPerSecond
        )
    }

    /// How new text fades in now; nil when it does not (the setting is off,
    /// or Reduce Motion is on).
    public static var timing: Timing? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        switch MarkdownRevealPreference.current {
        case .off: return nil
        case .wordByWord: return .wordByWord
        }
    }

    /// `range` of `text` as SwiftStreamingMarkdown groups it: each localized
    /// word, and each run of spaces or punctuation between words, its own
    /// group; the whole range when it holds no word
    /// (`NSAttributedString+.swift`).
    static func wordGroups(in text: NSString, range: NSRange) -> [NSRange] {
        var groups: [NSRange] = []
        var cursor = range.location
        text.enumerateSubstrings(in: range, options: [.byWords, .localized]) { _, word, _, _ in
            if word.location > cursor {
                groups.append(NSRange(location: cursor, length: word.location - cursor))
            }
            groups.append(word)
            cursor = NSMaxRange(word)
        }
        guard !groups.isEmpty else { return [range] }
        if cursor < NSMaxRange(range) {
            groups.append(NSRange(location: cursor, length: NSMaxRange(range) - cursor))
        }
        return groups
    }
}
