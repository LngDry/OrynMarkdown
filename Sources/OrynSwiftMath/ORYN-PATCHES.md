# OrynSwiftMath: SwiftMath in Oryn

This is SwiftMath 1.7.3 (https://github.com/mgriebling/SwiftMath, tag `1.7.3`,
commit `fa8244ed032f4a1ade4cb0571bf87d2f1a9fd2d7`, MIT licence, see `LICENSE`),
copied in on 2026-10-09 so it can carry the patch below. `img/` and
`EXAMPLES.md` from the upstream repository are left out.

Since 2026-12-14 it is the `OrynSwiftMath` target of the OrynMarkdown
package (it was the `SwiftMath` package under `Vendor/SwiftMath`). The module
is renamed so an app that also uses SwiftMath can link both; nothing else in
the code changed for that. What changed in the copy:

- `Sources/SwiftMath/` is this directory; upstream's `LICENSE` sits next to
  it unchanged and upstream's `README.md` is `README-UPSTREAM.md`.
- `mathFonts.bundle` keeps only Latin Modern Math (`latinmodern-math.otf`,
  its `.plist` and `GUST-FONT-LICENSE.txt`) plus the bundle's own `LICENSE`.
  The renderer draws every formula in it (`AssistantSwiftMathFont`), and the
  other 13 fonts were 6.4 MB of the 7.4. `MathFont` still lists them: asking
  for one of them fails as for a missing file.
- Upstream's `Package.swift` and `Tests/` are left out (their font tests need
  the removed fonts). Oryn's own tests cover what it draws
  (`AssistantSwiftMathRenderingTests`, the Markdown corpus).

To upgrade: replace this directory's sources with the new release's
`Sources/SwiftMath/`, keep only the fonts above, run upstream's own tests on
the release before copying it in, then apply every patch listed here again.
Each one is marked in the source with a `// Oryn patch:` comment.

## Patches

1. `Sources/SwiftMath/MathRender/MTMathList.swift`, `MTMathList.finalized`:
   a space (`\quad`, `\,` …) or style command no longer becomes the previous
   atom when a binary operator is classified. In `x,\qquad -\pi` the minus
   stayed binary after the comma; the typesetter asserted in Debug
   ("Invalid space between Punctuation and Binary Operator",
   `MTTypesetter.swift:810`) and gave the minus binary spacing in Release,
   about 4 pt too wide.
   **Fixed upstream in 1.8.0** (2026-12-02) by `9679419` (2026-11-25, "Apply
   TeX's atom rules inside environments"), the same way: `prevNode` skips
   style, size and space atoms, and a separate `lastAdded` fuses numbers.
   Checked 12-14 on macOS: `x,\qquad -\pi` gives a binary minus and the
   Debug assertion on 1.7.3, a unary minus and no assertion on 1.8.0. So
   this patch needs no upstream PR, and goes away if Oryn moves to 1.8.0
   (153 upstream commits since 1.7.3: a Markdown task of its own, with the
   full corpus regression).

## Warnings left as they are

`MathBundle/MathFont.swift` calls `CTFontManagerRegisterGraphicsFont` and
`CTFontManagerUnregisterGraphicsFont`, both deprecated since iOS 18; they are
the package's only two build warnings. Upstream 1.8.0 makes the same calls.
They are left alone: the font is drawn through
`CTFontCreateWithGraphicsFont`, so the registration may well be unneeded, but
dropping it changes how CoreText sees the font process-wide, and only pixel
tests could say it is safe. SwiftPM cannot silence warnings for one target
without `unsafeFlags`, which would stop the package being used as a
dependency.
