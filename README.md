# OrynMarkdown

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FLngDry%2FOrynMarkdown%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/LngDry/OrynMarkdown)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FLngDry%2FOrynMarkdown%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/LngDry/OrynMarkdown)

A SwiftUI Markdown renderer for answers that are still being written. Feed it
the text received so far and it draws what is complete: paragraphs grow word
by word, tables and lists fill in place, code is highlighted as it arrives,
and an emphasis, link or formula that has not closed yet waits until it does,
so nothing on screen has to be taken back. Formulas are typeset with a
bundled copy of SwiftMath.

It was built for, and is used in, the Oryn app.

> **Status:** early. The public API is small and may still change before
> 1.0.

<p align="center">
  <img src="docs/images/ExampleStreaming.gif" width="260" alt="An answer streaming in the example app: finished words appear at once, the rest fades in">
  <img src="docs/images/ExampleMath.png" width="260" alt="Inline and display formulas: the quadratic formula, a piecewise function and a matrix">
  <img src="docs/images/ExampleCode.png" width="260" alt="Highlighted Swift and Python code blocks with copy buttons">
</p>

## Why OrynMarkdown

A Markdown view that simply re-renders the text on every update shows
whatever is half-written as raw syntax -- a `**` before its pair arrives,
`\frac{a}{` before the formula is complete -- and redraws it a moment later,
so the answer flickers and jumps while it streams. OrynMarkdown is built
around the opposite rule: **what is on screen is only added to.** A `*` that
starts a word is drawn as italics at once, and a lone `$` waits until what
follows shows whether it is a price or a formula. The one exception is a
`*` that starts a word and is never closed: it is shown as italics until
its line ends.

- **Formulas appear once, already typeset.** An inline formula is held until
  it is complete and then drawn whole, so its line wraps once and changes
  height once. A display formula is drawn when it is complete and revealed
  left to right (with the fade-in off, it is previewed typeset as it is
  written). Either way the LaTeX source is not shown while the formula is
  being written. Fractions, roots, matrices, cases, sums, integrals and
  limits are typeset by SwiftMath; what it cannot typeset falls back to
  readable Unicode.
- **Finished text stays still.** Paragraphs grow at their end, tables and
  lists fill in place, and code is highlighted as it arrives. What is
  already drawn does not reflow or change style.
- **The end of a stream is the reopened answer.** The last frame of a
  streamed answer is the same as rendering the complete text from scratch,
  so a conversation reopened later looks exactly as it did.
- **Written for how models write.** Before drawing it repairs common slips
  in model output, such as misplaced formula delimiters, Chinese text inside
  a formula, `\boxed`, and links followed directly by Chinese punctuation.
- **Checked frame by frame.** Changes are tested by replaying real model
  answers a few characters at a time, checking that every intermediate frame
  is the start of the finished answer, and comparing each frame with the
  previous version.

## Requirements

- iOS 26.5 or later
- Swift 6.2 toolchain (Xcode 26 or later)

## Installation

Swift Package Manager. In Xcode, choose File › Add Package Dependencies… and
enter `https://github.com/LngDry/OrynMarkdown`, or add it to `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/LngDry/OrynMarkdown.git", from: "0.3.0"),
],
targets: [
    .target(name: "YourApp", dependencies: [
        .product(name: "OrynMarkdown", package: "OrynMarkdown"),
    ]),
]
```

It depends on [swift-markdown](https://github.com/swiftlang/swift-markdown)
0.8.x, which the package manager fetches.

## Quick start

```swift
import SwiftUI
import OrynMarkdown

struct AnswerView: View {
    let text: String        // everything received so far; only grows at the end
    let isFinished: Bool    // true once the answer is complete; never goes back

    var body: some View {
        AssistantMarkdownDocumentTextView(
            content: text,
            isFinal: isFinished,
            onVisibleContentReady: {}
        )
    }
}
```

A finished document is the same call with `isFinal: true`.

## The streaming contract

The renderer keeps what it has already drawn and only adds to it. That is
what makes streaming smooth, and it asks three things of the caller:

1. **`content` is the whole text so far, and only grows at its end.** Pass
   the accumulated answer each time, not the new piece.
2. **To change text that was already sent** — a retry, an edit, a different
   document — give the view a new identity (for example `.id(runID)`) and
   start over. Do not pass the same view text that does not continue what it
   had.
3. **`isFinal` becomes `true` once** and stays `true`. The final rendering is
   the same as rendering the complete text from scratch.

Call it from the main thread, like any SwiftUI view.

## Options

| What | How | Without it |
| --- | --- | --- |
| Code colours | `.environment(\.assistantCodeTheme, .cyberpunk)` (`.xcode`, `.cyberpunk`, `.github`) | `.xcode` |
| Full-screen code reader | `.environment(\.assistantCodeReader, AssistantCodeReader { language, code in AnyView(…) })` | Code blocks have a copy button only |
| Code card background | `.environment(\.assistantCodeBlockSurface, AssistantCodeBlockSurface { radius in AnyView(…) })` | A light fill |
| Draw a fence language yourself | `.environment(\.assistantContentBlocks, […])`, see [Content blocks](#content-blocks) | Drawn as a code block |
| Fade-in of new words | `UserDefaults` key `MarkdownRevealPreference.defaultsKey`: `"off"` or `"wordByWord"` | `wordByWord` |
| Know when an update changed the drawing | `onStreamingVisibleUpdate:` (Oryn plays a haptic) | Not called |
| Know when the first content is drawn | `onVisibleContentReady:` | — |
| Draw only the end of a long answer | `visibleTailCharacterCount:` | The whole answer |
| Skip planning when reopening an answer | `manifest:` from `OrynMarkdownManifest` (experimental; its format may change) | Planned again |

OrynMarkdown writes nothing to disk and makes no network requests. Declarations
marked `@_spi(OrynHost)` are the Oryn app's own hooks and measurements; they
are not part of the public API and may change at any time.

## Content blocks

A fence whose language you register is drawn by your view instead of as a
code block -- a chart, a map, a card:

```swift
extension AssistantContentBlock {
    static let poll = AssistantContentBlock("poll") { source in
        Poll(json: source.content)      // nil: cannot be drawn (yet)
    } content: { poll, source in
        PollCard(poll: poll)
    }
}

AssistantMarkdownDocumentTextView(…)
    .environment(\.assistantContentBlocks, [.poll])
```

- **While the fence is being written** your parser is given what has arrived
  so far on every update. Return a model as soon as there is something to
  draw, or wait for `source.isComplete`. Until the first model a card with
  only the language's name holds the place, so JSON never flashes by; after
  it, an update that does not parse keeps the last model. A parser of more
  than one statement has to name its result: `{ source -> Poll? in … }`.
- **When it is complete** only the complete text counts. If it does not
  parse, the block is an ordinary code block.
- **The view is one view** from its first model to the end of the answer:
  its `@State` survives the updates.
- **It is data.** The renderer never runs what the model wrote, and makes no
  request for it.

What is already drawn should stay where it is here too: a view that adds
rows at its end streams well, one that rescales (a chart's axes) is better
drawn once, when `isComplete` is true. Like the rest of the answer, the view
is laid out without animation.

## Copying

What the reader can copy, without anything to set up:

- **Selected text**, one paragraph, list item or cell at a time. Formulas in
  it are written as LaTeX, `$…$`.
- **A display formula**: a long press on it offers its LaTeX.
- **A table**: the edit menu of text selected in any of its cells offers the
  whole table as CSV.
- **A code block**: its copy button.

For a "copy answer" button of your own, the Markdown source is the text you
passed in. The same without the marks, for a message or a note:

```swift
UIPasteboard.general.string = AssistantMarkdownPlainText.string(from: answer)
```

Lists keep their markers and depth, table cells are separated by tabs, and a
web link is followed by its address. A formula that fits in one line of Unicode
is written that way (`x²`, `∂L/∂x`, `(a+b)/c`); any other keeps its LaTeX.

Copied LaTeX is what the model wrote, except that spacing commands such as
`\,` are plain spaces.

## What it renders

- Paragraphs with **strong**, *emphasis*, ~~strikethrough~~, `inline code`
  and `http`/`https` links. A single line break is drawn as a line break, not
  as a space: a model that breaks a line means to. Text wrapped at a fixed
  column therefore shows those breaks too
- Headings (levels 4–6 are drawn as level 3)
- Ordered, unordered and task lists, nested
- Quotes
- Tables (GitHub Flavored Markdown). `:---:` and `---:` align the columns of
  a table with three or more; a table of two is drawn as labelled fields,
  which have no columns to align
- Fenced code blocks, highlighted for Swift, Python, JavaScript, TypeScript,
  JSON, shell, C, C++, Objective-C, Java, Kotlin, Go, Rust, HTML/XML, CSS,
  SQL, YAML and diffs; other languages are drawn as plain text
- Fenced blocks your app draws itself (see [Content blocks](#content-blocks))
- Thematic breaks
- Math: `$…$` and `\(…\)` inline, `$$…$$` and `\[…\]` on their own lines

## Not supported

- Images (their alt text is shown)
- Raw HTML
- Footnotes
- Links other than `http`/`https` (shown as text)
- Indenting what a list item holds besides nested lists: its further
  paragraphs, code blocks and display formulas are drawn at the left margin

## Known limitations of the math

Formulas are drawn by SwiftMath, which covers common LaTeX but not all of it.
OrynMarkdown rewrites the most frequent gaps before drawing (for example
`\boxed`, and CJK text inside a formula), and falls back to Unicode text
where a formula cannot be typeset. Still:

- A literal ampersand (`\&`) cannot be drawn inside a formula.
- `cases` and `aligned` take at most two columns.
- Unicode symbols SwiftMath does not know are dropped from a formula;
  OrynMarkdown maps the common ones (CJK text, typographic quotes and
  primes) before drawing.
- TeX written without delimiters (a bare `\frac{a}{b}` in a sentence) shows
  as typed while streaming; when the answer is final it is recognised by
  heuristics, which catch the common cases, not all of them.

## Example app

`Examples/OrynMarkdownDemo` shows the documents above as full text or streamed
a few characters at a time, with pause, finish and replay. Open
`OrynMarkdownDemo.xcodeproj` and run it on an iOS 26.5 simulator. It starts
streaming at launch with `-stream`, and `-sample overview|math|code|chinese`
picks the document.

## Used in Oryn

OrynMarkdown draws the answers in Oryn, an iPhone app for chatting with
language models. Both were recorded on an iPhone 16 Pro. In the first, a
model answers a prompt asking for an italic term, inline and display
formulas, a nested list, a table and a short function; it plays at
two-thirds speed. The second, at real speed, is a derivation of the fast
Fourier transform, dense with display formulas.

<p align="center">
  <img src="docs/images/OrynStreaming.gif" width="260" alt="An answer streaming in Oryn: a heading, a paragraph with an italic term and inline math, a display formula, a numbered list with nested bullets, a comparison table, and a Python function">
  <img src="docs/images/OrynFormulas.gif" width="260" alt="A derivation of the fast Fourier transform streaming in Oryn at real speed: sums with subscripts and superscripts, multi-line equations, boxed results and a recurrence">
</p>

## Contributing

Bug reports and pull requests are welcome; see
[CONTRIBUTING.md](CONTRIBUTING.md). Changes are listed in
[CHANGELOG.md](CHANGELOG.md).

## License

MIT, see [LICENSE](LICENSE). The bundled SwiftMath (`Sources/OrynSwiftMath`)
and the Latin Modern Math font keep their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

The code themes' names describe the look they approximate: `.xcode` follows
Xcode's default colours and `.github` GitHub's Primer colours (Light / Dark
Dimmed). OrynMarkdown is not affiliated with or endorsed by Apple or GitHub;
Xcode is a trademark of Apple Inc. and GitHub a trademark of GitHub, Inc.
`.cyberpunk` is based on the "1984 - Cyberpunk" theme by juanmnl (MIT).
