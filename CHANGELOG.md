# Changelog

All notable changes to OrynMarkdown are listed here. Versions follow
[Semantic Versioning](https://semver.org); before 1.0 a minor version may
change the public API.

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
