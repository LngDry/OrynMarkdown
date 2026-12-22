# Changelog

All notable changes to OrynMarkdown are listed here. Versions follow
[Semantic Versioning](https://semver.org); before 1.0 a minor version may
change the public API.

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
