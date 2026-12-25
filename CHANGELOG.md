# Changelog

All notable changes to OrynMarkdown are listed here. Versions follow
[Semantic Versioning](https://semver.org); before 1.0 a minor version may
change the public API.

## 0.3.0

- Added: `AssistantMarkdownPlainText.string(from:)`, an answer as text
  without markup, for a copy that is read as it is.
- Added: a long press on a display formula offers to copy its LaTeX. With
  VoiceOver it is an action of the formula.
- Added: the edit menu of text selected in a table offers to copy the whole
  table as CSV.
- Changed: copying selected text writes the formulas in it as LaTeX
  (`$E=mc^2$`). They used to be missing from the copy.
- Fixed: a web address written out in the text was read as prose, so the one
  shown, copied and opened could be another: `v1...v2` got an ellipsis,
  `a--b` a dash, `Ohm's_law` ended at the quote, `__init__` lost its
  underscores, and `watch?v=a_b` and `?$filter=a&$select=b` were read as
  formulas, also in `[title](address)`.
- Fixed: a bare link in parentheses took in the `)` and the Chinese text
  right after it.
- Fixed: the readable form of `\frac{3}{2}`, used where a formula cannot be
  typeset and by VoiceOver, was `¾`.

## 0.2.1

- Fixed: a list nested in an item after a blank line (a loose list) was drawn
  at the top level. It is indented as without the blank line, also after a
  paragraph, a code block or a display formula of the item.
- Fixed: in `1. a` / `   - b` / `     - c`, `c` was drawn beside `b`; and an
  item back at the outer level was drawn beside the last nested one when both
  lists were numbered, or both bulleted.
- Fixed: lists nested in or around a list written with `*`, `+` or `1)` lost
  their depth, and an item after a nested list could run into its last item.
- Fixed: a code block with a blank line in it lost part of its indentation
  when it stood right under an indented list item.
- Fixed: a table with an empty cell at the start of its header
  (`| | A | B |`) was shown as its source text, and an empty cell at the start
  of any other row moved that row's cells one column to the left.
- Fixed: a table whose first row has a single cell was held back while
  streaming until two more rows had arrived.
- Changed: a single line break inside a paragraph, a list item or a quote is
  drawn as a line break. It was drawn as a space, which ran the text under a
  bold title into the title. CommonMark allows both. Text wrapped at a fixed
  column now shows its breaks; join such lines before passing them.
- Changed: lines broken inside one paragraph, also by a hard break, stand
  closer together than two paragraphs do: 6 pt instead of 15, and no extra
  space inside a list item.
- Changed: a table of three or more columns with an empty corner and Chinese
  headers gives its first column, the row names, less width when it is too
  wide for its card, so that three columns fit on a phone.

## 0.2.0

- Table column alignment: `:---:` and `---:` in the divider row centre and
  right-align the columns of tables with three or more. While such a table
  is being written, a cell of a centred or right-aligned column appears when
  it is complete, since growing in place would move what is already shown.
- Where a table is wider than its card, right-aligned columns take only the
  width a number needs, so a table of a name and two numbers fits a phone.
  The other columns, 148 pt until now, may be narrower too. A table that
  still scrolls sideways fades out at its trailing edge, with the next column
  showing there where there is room.
- Content blocks: register a fence language with `assistantContentBlocks`
  and draw it with your own view, while it is being written and after
  (`AssistantContentBlock`, `AssistantContentBlockSource`).
- Fixed: a table row whose first cell holds a formula or code span with a
  pipe (`| $|x|$ |`) was briefly shown cut at that pipe while streaming.

## 0.1.0

The first public release.

- `AssistantMarkdownDocumentTextView` renders Markdown that is still being
  written: pass the text received so far. Unfinished emphasis is drawn in
  its final style at once, and an unfinished link or formula waits until it
  closes, so what is on screen is only added to (see "Why OrynMarkdown" and
  "The streaming contract" in the README).
- GitHub Flavored Markdown blocks: paragraphs, headings, ordered, unordered
  and task lists (nested), quotes, tables, fenced code and thematic breaks.
- Math with `$…$`, `\(…\)`, `$$…$$` and `\[…\]`, typeset by a bundled copy of
  SwiftMath with the Latin Modern Math font.
- Code highlighting for common languages, with the `.xcode`, `.github` and
  `.cyberpunk` themes, a copy button and an optional full-screen reader.
- `OrynMarkdownManifest`: an experimental, storable plan that lets a finished
  answer reopen without being planned again.
- An example app, `Examples/OrynMarkdownDemo`.

Known limitations are listed in the README under "Not supported" and "Known
limitations of the math".
