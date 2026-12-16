# Third-party notices

OrynMarkdown's own code -- the OrynMarkdown and OrynMarkdownManifest sources
and the tests -- is under the MIT License in `LICENSE`. It builds on the
following work, each under its own license.

## Included in this repository

### SwiftMath 1.7.3, as `Sources/OrynSwiftMath`

- Source: https://github.com/mgriebling/SwiftMath
- License: MIT. Full text: `Sources/OrynSwiftMath/LICENSE`.
- Copyright (c) 2023 Computer Inspirations; based on iosMath, copyright (c)
  2013 MathChat.
- Modified: renamed to OrynSwiftMath, only Latin Modern Math kept, and the
  patches listed in `Sources/OrynSwiftMath/ORYN-PATCHES.md`.

### Latin Modern Math font, in `Sources/OrynSwiftMath/mathFonts.bundle`

- `latinmodern-math.otf`, by GUST e-foundry.
- License: GUST Font License. Full text:
  `Sources/OrynSwiftMath/mathFonts.bundle/GUST-FONT-LICENSE.txt`.
- `latinmodern-math.plist` (the font's math table, from SwiftMath / iosMath)
  is MIT: `Sources/OrynSwiftMath/mathFonts.bundle/LICENSE`.

### Code theme colours, in `Sources/OrynMarkdown/AssistantCodeSyntax.swift`

- `.cyberpunk` is based on the "1984 - Cyberpunk" theme from vs-1984,
  https://github.com/juanmnl/vs-1984, under the MIT License:

  > MIT License
  >
  > Copyright (c) 2019-present juanmnl
  >
  > Permission is hereby granted, free of charge, to any person obtaining a
  > copy of this software and associated documentation files (the
  > "Software"), to deal in the Software without restriction, including
  > without limitation the rights to use, copy, modify, merge, publish,
  > distribute, sublicense, and/or sell copies of the Software, and to
  > permit persons to whom the Software is furnished to do so, subject to
  > the following conditions:
  >
  > The above copyright notice and this permission notice shall be included
  > in all copies or substantial portions of the Software.
  >
  > THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
  > OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
  > MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
  > IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
  > CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
  > TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
  > SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

- `.github` uses colour values from GitHub's Primer design system
  (https://github.com/primer/primitives, MIT, Copyright (c) 2018 GitHub
  Inc.). `.xcode` approximates Xcode's default colours. Neither theme is
  affiliated with or endorsed by GitHub or Apple; GitHub and Xcode are
  trademarks of their owners.

## Fetched by Swift Package Manager

These are not copied into this repository; the package manager downloads
them.

### swift-markdown

- Source: https://github.com/swiftlang/swift-markdown
- License: Apache License 2.0 (see its LICENSE.txt and NOTICE.txt).
- Copyright (c) 2021 Apple Inc. and the Swift project authors.

### swift-cmark (cmark-gfm), a dependency of swift-markdown

- Source: https://github.com/swiftlang/swift-cmark
- License: BSD 2-Clause for cmark, with further notices for some files (see
  its COPYING).
- Copyright (c) 2014, John MacFarlane.
