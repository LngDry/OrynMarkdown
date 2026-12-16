import QuartzCore
import SwiftUI

/// A code block's text in the fade mode: code
/// appended while the answer streams fades in word by word, on the text's
/// timing, like prose. The code it starts with appears with the block's
/// card (`AssistantMarkdownRevealOnAppear`).
///
/// The text, its font and its layout are the plain code text's; a
/// `TextRenderer` only draws the fading runs with less opacity, so nothing
/// moves and selection, copying and the reader see ordinary text.
struct AssistantCodeRevealText: View {
    let code: String
    let timing: AssistantMarkdownReveal.Timing
    /// The fence's language, for syntax colours: the same colours the
    /// finished block shows, so nothing changes colour when the answer ends.
    var language: String? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.assistantCodeTheme) private var theme
    @State private var state = RevealState()
    @State private var restsAt: CFTimeInterval = 0
    @State private var syntax = AssistantCodeSyntaxStream()

    var body: some View {
        let runs = state.update(to: code, timing: timing)
        let colored = syntax.update(
            code: code, language: language,
            palette: AssistantCodePalette(theme: theme, dark: colorScheme == .dark)
        )
        let text: Text = if runs.isEmpty {
            colored.map { Text($0) } ?? Text(verbatim: code)
        } else if colored != nil {
            Self.text(code, runs: runs) { [syntax] in syntax.attributed(in: $0) }
        } else {
            Self.text(code, runs: runs)
        }
        let endsAt = runs.map { $0.start + timing.duration }.max() ?? 0
        TimelineView(.animation(
            minimumInterval: 1 / Double(AssistantMarkdownReveal.framesPerSecond),
            paused: endsAt <= restsAt
        )) { _ in
            text.textRenderer(
                AssistantCodeRevealRenderer(now: CACurrentMediaTime(), timing: timing)
            )
        }
        .task(id: endsAt) {
            let remaining = endsAt - CACurrentMediaTime()
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            restsAt = endsAt
        }
    }

    /// The code as one text, each fading run marked with its start; with
    /// `colored`, each piece in its syntax colours.
    static func text(
        _ code: String,
        runs: [RevealState.Run],
        colored: ((Range<Int>) -> AttributedString)? = nil
    ) -> Text {
        let utf16 = code.utf16
        func slice(_ from: Int, _ to: Int) -> String {
            let start = utf16.index(utf16.startIndex, offsetBy: from)
            let end = utf16.index(utf16.startIndex, offsetBy: to)
            return String(utf16[start..<end]) ?? ""
        }
        func piece(_ from: Int, _ to: Int) -> Text {
            guard let colored else { return Text(verbatim: slice(from, to)) }
            return Text(colored(from..<to))
        }
        guard !runs.isEmpty else { return piece(0, utf16.count) }
        var text = Text(verbatim: "")
        var cursor = 0
        for run in runs where run.range.lowerBound >= cursor && run.range.upperBound <= utf16.count {
            if run.range.lowerBound > cursor {
                text = Text("\(text)\(piece(cursor, run.range.lowerBound))")
            }
            let fading = piece(run.range.lowerBound, run.range.upperBound)
                .customAttribute(AssistantCodeRevealRun(start: run.start))
            text = Text("\(text)\(fading)")
            cursor = run.range.upperBound
        }
        if cursor < utf16.count {
            text = Text("\(text)\(piece(cursor, utf16.count))")
        }
        return text
    }

    /// Which runs of the code are fading, by UTF-16 offset.
    @MainActor
    final class RevealState {
        struct Run: Equatable {
            let range: Range<Int>
            let start: CFTimeInterval
        }

        private var known: String?
        private var runs: [Run] = []

        /// The runs still fading once the code is `code`. Code that
        /// extends what was shown fades in its new words; anything else --
        /// the first code, or an edit -- is shown as is.
        func update(
            to code: String,
            timing: AssistantMarkdownReveal.Timing,
            now: CFTimeInterval = CACurrentMediaTime()
        ) -> [Run] {
            runs.removeAll { now - $0.start >= timing.duration }
            if let known, code != known {
                if code.hasPrefix(known) {
                    let source = code as NSString
                    let start = (known as NSString).length
                    let groups = AssistantMarkdownReveal.wordGroups(
                        in: source,
                        range: NSRange(location: start, length: source.length - start)
                    ).filter { $0.length > 0 }
                    let starts = timing.starts(
                        count: groups.count,
                        at: now,
                        after: runs.map(\.start).max()
                    )
                    for (group, start) in zip(groups, starts) {
                        runs.append(Run(
                            range: group.location..<NSMaxRange(group),
                            start: start
                        ))
                    }
                } else {
                    runs.removeAll()
                }
            }
            known = code
            return runs
        }
    }
}

/// When a run of code began to fade.
struct AssistantCodeRevealRun: TextAttribute {
    let start: CFTimeInterval
}

/// Draws a code text with its fading runs at their opacity.
struct AssistantCodeRevealRenderer: TextRenderer {
    let now: CFTimeInterval
    let timing: AssistantMarkdownReveal.Timing

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                if let reveal = run[AssistantCodeRevealRun.self] {
                    var faded = context
                    faded.opacity = timing.alpha(elapsed: now - reveal.start)
                    faded.draw(run)
                } else {
                    context.draw(run)
                }
            }
        }
    }
}
