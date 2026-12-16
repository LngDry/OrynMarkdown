import OrynSwiftMath
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// Pins the two changes that made formula-heavy threads open quickly
/// to "same pixels as before".
@MainActor
struct AssistantSwiftMathRenderingTests {
    private static let formulas = [
        #"\frac{a}{b}"#,
        #"x_i^2 + y_{ij}^{(k)}"#,
        #"\sum_{i=1}^{n} x_i"#,
        #"\int_0^1 f(x)\,dx"#,
        #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#,
        #"\mathbf{W}^\top \Sigma \mathbf{W}"#,
        #"\lambda_1 \ge \lambda_2 \ge \cdots \ge \lambda_p"#,
        #"\sqrt{\frac{1}{n}\sum_{i}(x_i-\bar{x})^2}"#,
        #"\mathrm{tr}(A) = \sum_i a_{ii}"#,
        #"\hat{\beta} = (X^\top X)^{-1} X^\top y"#,
        #"\left(\frac{x}{y}\right)^{2}"#,
        #"e^{i\pi} + 1 = 0"#,
    ]

    /// Every formula used to reload latin-modern through a fresh
    /// `MTFontManager`; it now copies one shared font to the requested size.
    /// The copy must typeset and rasterise identically, in both label modes.
    @Test
    func sharedFontRendersTheSamePixelsAsAFreshlyLoadedFont() throws {
        for (mode, size) in [
            (MTMathUILabelMode.text, CGFloat(17)),
            (.display, AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize),
        ] {
            for latex in Self.formulas {
                let fresh = try #require(render(
                    latex,
                    size: size,
                    mode: mode,
                    font: MTFontManager().font(
                        withName: MathFont.latinModernFont.rawValue,
                        size: size
                    )
                ), "\(latex) did not render with a freshly loaded font")
                let shared = try #require(render(
                    latex,
                    size: size,
                    mode: mode,
                    font: AssistantSwiftMathFont.latinModern(size: size)
                ), "\(latex) did not render with the shared font")

                #expect(fresh.size == shared.size, "\(latex) at \(size)")
                #expect(fresh.pngData() == shared.pngData(), "\(latex) at \(size)")
            }
        }
    }

    /// SwiftMath sizes its image from font metrics, and the denominator of
    /// `\frac{d}{dx}` reaches past them: its bottom row of pixels was cut off.
    /// Every formula here must keep all the ink a reference
    /// with a generous margin draws; one that only touches an edge keeps its
    /// natural size.
    @Test
    func formulasWhoseInkReachesTheImageEdgeKeepAllOfIt() throws {
        let displaySize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        for latex in [
            #"\frac{d}{dx}e^x=e^x."#,
            #"\frac{dy}{dt}=ky,"#,
            #"\int_0^1 f(x)\,dx"#,
            #"e=\sum_{k=0}^{\infty}\frac{1}{k!}"#,
        ] {
            let production = try #require(
                AssistantSwiftMathDisplayValidator.renderedImage(latex, pointSize: displaySize)
            )
            let reference = MTMathImage(
                latex: AssistantSwiftMathSourceNormalizer.normalize(latex),
                fontSize: displaySize,
                textColor: .black,
                labelMode: .display,
                textAlignment: .center
            )
            reference.font = AssistantSwiftMathFont.latinModern(size: displaySize)
            reference.contentInsets = MTEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
            let referenceImage = try #require(AssistantSwiftMathCJKText.parsing { reference.asImage() }.1)
            #expect(
                try inkUnits(production) >= inkUnits(referenceImage) - 1,
                "display \(latex)"
            )
        }

        // Touches its bottom edge but loses nothing: not padded.
        let touching = #"\int_0^1 f(x)\,dx"#
        let natural = MTMathImage(
            latex: AssistantSwiftMathSourceNormalizer.normalize(touching),
            fontSize: displaySize,
            textColor: .black,
            labelMode: .display,
            textAlignment: .center
        )
        natural.font = AssistantSwiftMathFont.latinModern(size: displaySize)
        let naturalImage = try #require(AssistantSwiftMathCJKText.parsing { natural.asImage() }.1)
        let touchingImage = try #require(
            AssistantSwiftMathDisplayValidator.renderedImage(touching, pointSize: displaySize)
        )
        #expect(AssistantSwiftMathEdgeInk.touchesTopOrBottom(naturalImage))
        #expect(touchingImage.size == naturalImage.size)
    }

    /// An italic glyph leans past SwiftMath's advance width: the crossbar of
    /// `周期为 $T$ 的函数` lost its right end (2026-10-03). Every
    /// inline formula keeps the ink a reference drawn with a generous margin
    /// draws, and one with no overhang keeps its natural width.
    @Test
    func inlineFormulasKeepTheInkThatLeansPastTheirWidth() throws {
        let font = UIFont.systemFont(ofSize: 17)
        func inline(_ latex: String) throws -> UIImage {
            let text = try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
                latex: latex,
                baseFont: font,
                color: .black,
                paragraphStyle: NSParagraphStyle()
            ))
            let attachment = try #require(
                text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment
            )
            return try #require(attachment.image)
        }
        for latex in ["T", "f(t)", "V", "f", "x^{T}"] {
            let reference = MathImage(
                latex: AssistantSwiftMathSourceNormalizer.normalize(latex),
                fontSize: 17,
                textColor: .black,
                labelMode: .text,
                textAlignment: .left
            )
            var padded = reference
            padded.contentInsets = MTEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
            let referenceImage = try #require(AssistantSwiftMathCJKText.parsing { padded.asImage() }.1)
            #expect(
                try inkUnits(inline(latex)) >= inkUnits(referenceImage) - 1,
                "inline \(latex)"
            )
        }
        var natural = MathImage(
            latex: "1", fontSize: 17, textColor: .black,
            labelMode: .text, textAlignment: .left
        )
        let upright = try #require(AssistantSwiftMathCJKText.parsing { natural.asImage() }.1)
        #expect(try inline("1").size.width <= upright.size.width)
    }

    /// A display formula's Unicode text is built when it is first read, not
    /// with its section, and reads the same as when it was built eagerly.
    @MainActor
    @Test
    func displayFormulaUnicodeTextIsBuiltOnFirstUse() throws {
        for latex in [#"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#, #"\sum_{k=1}^{n} k^3 = \left(\frac{n(n+1)}{2}\right)^2"#] {
            let sections = AssistantMarkdownPipeline.renderSections(
                from: "$$\n\(latex)\n$$",
                usesCompletionLayout: false
            )
            guard case .displayMath(let sectionLatex, let fallback)? = sections.first else {
                Issue.record("not a display formula: \(latex)")
                continue
            }
            #expect(!fallback.isBuilt)
            let eager = AssistantMarkdownAttributedTextRenderer.renderDisplayMath(sectionLatex)
            #expect(fallback.attributedText.isEqual(to: eager))
            #expect(fallback.isBuilt)
            let view = AssistantStableMathImageView()
            view.accessibilityText = fallback
            #expect(view.accessibilityLabel == eager.string)
        }
    }

    /// The vectorised alpha sum behind `hasMoreInk` counts exactly what a
    /// byte-by-byte sum counts.
    @Test
    func vectorisedInkSumMatchesAByteByByteSum() throws {
        for latex in [#"\int_0^1 f(x)\,dx"#, #"\sum_{n=0}^\infty a_n x^n"#, #"\frac{a}{b}"#, "x"] {
            let image = try #require(
                AssistantSwiftMathDisplayValidator.renderedImage(latex, pointSize: 22)
            )
            let cgImage = try #require(image.cgImage)
            var pixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try #require(CGContext(
                data: &pixels, width: cgImage.width, height: cgImage.height,
                bitsPerComponent: 8, bytesPerRow: cgImage.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            let expected = stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
            #expect(expected > 0)
            #expect(AssistantSwiftMathEdgeInk.totalAlpha(image) == expected, "\(latex)")
        }
    }

    /// A system of equations — `cases` rows with no `&` — is what LaTeX writes
    /// for the Lagrange/KKT shape, and SwiftMath 1.7.3 rejected every one of
    /// them with "cases environment can only have 2 columns". The formula then
    /// fell back to Unicode text, which also drops the braces, so it reached
    /// the screen as literal `\begincases …`.
    @Test
    func singleColumnCasesRowsRenderAfterNormalization() throws {
        let systems = [
            #"\begin{cases} a = 1 \\ b = 2 \end{cases}"#,
            // LaTeX's optional row spacing must survive the added column.
            #"\begin{cases} a = 1 \\[4pt] b = 2 \end{cases}"#,
            #"\begin{cases} a = 1 \\ b = 2 \\ c = 3 \end{cases}"#,
            // A trailing separator leaves an empty last row, which takes no
            // column: padding it would ask SwiftMath to draw a blank line.
            #"\begin{cases} a = 1 \\ b = 2 \\ \end{cases}"#,
            // Only the column-less row is padded.
            #"\begin{cases} a, & x > 0 \\ b = 2 \end{cases}"#,
            #"\begin{cases} f(x) = \frac{1}{2}\{a + b\} \\ g(x) = 0 \end{cases}"#,
            #"\begin{cases} a \\ b \end{cases} \text{ and } \begin{cases} c, & d \\ e, & f \end{cases}"#,
            #"\begin{cases} \nabla_x L = \nabla f(x) + \lambda \nabla g(x) = 0 \\ \partial L/\partial \lambda = g(x) = 0 \end{cases}"#,
        ]

        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        for latex in systems {
            let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
            let image = render(
                normalized,
                size: size,
                mode: .display,
                // `render` assigns this straight to `MTMathImage.font`, and
                // SwiftMath crashes rasterising with a nil font; production
                // always hands it this one.
                font: AssistantSwiftMathFont.latinModern(size: size)
            )
            #expect(image != nil, "SwiftMath still rejects \(normalized)")
        }
    }

    /// The padding may only reach rows that cannot render as they are. Sources
    /// that already have their two columns — both of the `cases` in the
    /// 105-reply corpus are of this kind — must come through byte-identical,
    /// which is what keeps this fix from touching formulas that work today.
    @Test
    func normalizationLeavesFormulasThatAlreadyRenderUntouched() throws {
        let untouched = [
            #"\begin{cases} a, & x > 0 \\ b, & x \le 0 \end{cases}"#,
            #"\begin{pmatrix} a & b \\ c & d \end{pmatrix}"#,
            #"\frac{a}{b} + \sum_{i=1}^{n} x_i"#,
            // The two the corpus actually contains, exactly as stored.
            "\\begin{cases}\n\\text{收敛,} & p > 1 \\\\\n\\text{发散,} & p \\le 1\n\\end{cases}",
            "\\begin{cases}\n\\text{收敛,} & p < 1 \\\\\n\\text{发散,} & p \\ge 1\n\\end{cases}",
        ]

        for latex in untouched {
            #expect(
                AssistantSwiftMathSourceNormalizer.normalize(latex) == latex,
                "normalization rewrote a formula that already rendered: \(latex)"
            )
        }
    }

    /// `\preceq` and `\not\equiv` rejected their whole
    /// formulas, which fell back to Unicode text (2026-10-01). The relations
    /// are registered commands now; each must put ink on the image, since
    /// SwiftMath accepts a character it then draws as nothing.
    @Test
    func registeredRelationsAndNegationsDrawTheirGlyphs() throws {
        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let font = AssistantSwiftMathFont.latinModern(size: size)
        func drawn(_ latex: String) -> UIImage? {
            render(AssistantSwiftMathSourceNormalizer.normalize(latex), size: size, mode: .display, font: font)
        }

        for name in AssistantSwiftMathSymbols.relations.keys.sorted() {
            let image = try #require(drawn("\\" + name), "SwiftMath rejects \\\(name)")
            #expect(try inkUnits(image) > 5, "\\\(name) drew nothing")
        }
        for operand in AssistantSwiftMathSymbols.negatedCommand.keys.sorted() {
            let image = try #require(drawn(#"a\not"# + operand + " b"), "\\not\(operand)")
            let plain = try #require(drawn("a b"))
            #expect(try inkUnits(image) > inkUnits(plain) + 5, "\\not\(operand) drew nothing")
        }

        let real = [
            #"\mu I\preceq \nabla^2 f(x)\preceq L I"#,
            "\\sum_{n=0}^{N-1}W_N^{nq}\n=\n\\begin{cases}\nN, & q\\equiv 0\\pmod N,\\\\\n0, & q\\not\\equiv 0\\pmod N.\n\\end{cases}",
            #"a \therefore b \because c"#,
        ]
        for latex in real {
            #expect(drawn(latex) != nil, "SwiftMath still rejects \(latex)")
        }
        // Negations the table does not know stay for SwiftMath to reject:
        // dropping `\not` would state the opposite.
        #expect(AssistantSwiftMathCompatibility.rewrite(#"a \not\vdash b"#) == #"a \not\vdash b"#)

        // The Unicode fallback, still the last resort, reads both whole.
        let unicode = AssistantMarkdownMathRenderer.renderUnicode(
            from: #"q\not\equiv 0\pmod N"#
        )
        #expect(unicode.contains("≢"))
        #expect(unicode.contains("mod"))
        #expect(!unicode.contains("±"))
    }

    /// `x_n \circledast y_n \xrightarrow{DFT} X_k \cdot Y_k` fell back to
    /// Unicode text that read `\circledast` as `\circ` and `ledast`
    /// (2026-10-15). The operators are registered commands now,
    /// and the labelled arrow carries its label above it in display style.
    @Test
    func circledOperatorsAndLabelledArrowsDraw() throws {
        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let font = AssistantSwiftMathFont.latinModern(size: size)
        func drawn(_ latex: String, mode: MTMathUILabelMode = .display) -> UIImage? {
            render(AssistantSwiftMathSourceNormalizer.normalize(latex), size: size, mode: mode, font: font)
        }

        let plain = try #require(drawn("a b"))
        for name in AssistantSwiftMathSymbols.binaryOperators.keys.sorted() {
            let image = try #require(drawn("a \\" + name + " b"), "SwiftMath rejects \\\(name)")
            #expect(try inkUnits(image) > inkUnits(plain) + 5, "\\\(name) drew nothing")
        }

        let real = #"x_n \circledast y_n \xrightarrow{\text{DFT}} X_k \cdot Y_k"#
        #expect(drawn(real) != nil, "SwiftMath still rejects \(real)")
        #expect(drawn(real, mode: .text) != nil)
        #expect(drawn(#"x_n \circledast y_n \xrightarrow{DFT} X_k \cdot Y_k"#) != nil)
        #expect(drawn(#"a \xrightarrow[n\to\infty]{f} b \xleftarrow{g} c"#) != nil)

        // Above, not beside: as tall as arrow and label stacked, no wider
        // than the wider of the two.
        let labelled = try #require(drawn(#"\xrightarrow{\text{DFT}}"#))
        let arrow = try #require(drawn(#"\;\longrightarrow\;"#))
        let label = try #require(drawn(#"\scriptstyle\text{DFT}"#))
        #expect(labelled.size.height > arrow.size.height + label.size.height * 0.5)
        #expect(labelled.size.width < arrow.size.width + label.size.width * 0.5)

        // The Unicode fallback, still the last resort, reads them whole.
        let unicode = AssistantMarkdownMathRenderer.renderUnicode(from: real)
        #expect(unicode.contains("⊛"))
        #expect(!unicode.contains("ledast"))
        #expect(!unicode.contains("xrightarrow"))
    }

    /// `array` used to become `matrix`: centred columns, an 18mu gap, text
    /// style. A derivation in `\begin{array}{rl}` lost its aligned equals
    /// signs (2026-10-01; the answer was deleted, this is it
    /// rebuilt from the screenshot). Each spelling must now draw exactly what
    /// its SwiftMath equivalent draws.
    @Test
    func tabularEnvironmentsDrawLikeTheirAlignedEquivalents() throws {
        let size = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let font = AssistantSwiftMathFont.latinModern(size: size)
        func drawn(_ latex: String) throws -> CGImage {
            let normalized = AssistantSwiftMathSourceNormalizer.normalize(latex)
            let image = render(normalized, size: size, mode: .display, font: font)
            return try #require(image?.cgImage, "SwiftMath rejects \(normalized)")
        }
        let pairs: [(written: String, equivalent: String)] = [
            (
                #"\begin{array}{rl} T(2^m) &= 2T(2^{m-1})+2^{m-1} \\ &= 4T(2^{m-2})+2\cdot 2^{m-2}+2^{m-1} \\ &= \frac{N}{2}\log_2 N. \end{array}"#,
                #"\begin{aligned} T(2^m) &= 2T(2^{m-1})+2^{m-1} \\ &= 4T(2^{m-2})+2\cdot 2^{m-2}+2^{m-1} \\ &= \frac{N}{2}\log_2 N. \end{aligned}"#
            ),
            (
                #"\begin{array}{rcl} a &=& b+c \\ &\le& d \end{array}"#,
                #"\begin{aligned} a &= b+c \\ &\le d \end{aligned}"#
            ),
            (
                #"|x| = \left\{ \begin{array}{ll} x, & x \ge 0 \\ -x, & x < 0 \end{array} \right."#,
                #"|x| = \begin{cases} x, & x \ge 0 \\ -x, & x < 0 \end{cases}"#
            ),
            (
                #"\begin{array}{l} a+b \\ c \end{array}"#,
                #"\begin{aligned} &a+b \\ &c \end{aligned}"#
            ),
            (
                // SwiftMath drops the space that ends a cell, and
                // `max` touched its objective. It moves to the next cell.
                #"\begin{aligned} \max_{w_1} \quad & w_1^T S w_1 \\ \text{s.t.} \quad & w_1^T w_1 = 1 \end{aligned}"#,
                #"\begin{aligned} \max_{w_1} & \quad w_1^T S w_1 \\ \text{s.t.} & \quad w_1^T w_1 = 1 \end{aligned}"#
            ),
            (
                // No `&`: LaTeX right-aligns the rows in the first column.
                #"\begin{aligned} a+b=c \\ d=e \end{aligned}"#,
                #"\begin{aligned} a+b=c& \\ d=e& \end{aligned}"#
            ),
            (
                // The provider shorthand is spelled out and stays `aligned`.
                #"\beginaligned T &= 2 \\ &= 4 \endaligned"#,
                #"\begin{aligned} T &= 2 \\ &= 4 \end{aligned}"#
            ),
            (
                // A typographic apostrophe or prime is a prime: SwiftMath
                // dropped `’` without a word, so `f’(\xi)` drew as `f(\xi)`
                // (15 formulas in the 2026-10-09 library census).
                #"f’(\xi) = \frac{f(b)-f(a)}{b-a}"#,
                #"f'(\xi) = \frac{f(b)-f(a)}{b-a}"#
            ),
            (
                #"y′′ + y′ = 0"#,
                #"y'' + y' = 0"#
            ),
            (
                // Smart punctuation makes a formula's `...` into `…`, which
                // SwiftMath dropped: `0, 1,..., N-1` drew as `0, 1,, N-1`
                // (2026-10-11 library census).
                #"k = 0, 1,…, N-1"#,
                #"k = 0, 1,\ldots, N-1"#
            ),
            (
                #"x_1,…x_n"#,
                #"x_1,\ldots x_n"#
            ),
            (
                #"a_1 + ⋯ + a_n"#,
                #"a_1 + \cdots + a_n"#
            ),
            (
                // Grok's derivations (2026-10-09): AMS `align*` and `align`
                // draw as `aligned`; neither swallows the `aligned` spelling.
                #"\begin{align*} T &= 2 \\ &= 4 \end{align*}"#,
                #"\begin{aligned} T &= 2 \\ &= 4 \end{aligned}"#
            ),
            (
                #"\begin{align} T &= 2 \\ &= 4 \end{align}"#,
                #"\begin{aligned} T &= 2 \\ &= 4 \end{aligned}"#
            ),
            (
                #"\begin{gathered} a+b=c \\ d=e \end{gathered}"#,
                #"\begin{gather} a+b=c \\ d=e \end{gather}"#
            ),
            (
                // Two equations per row. SwiftMath's `aligned` takes
                // two columns; each pair becomes its own.
                "\\begin{aligned}\nX[0] &= E[0]+W_8^0O[0],&\nX[4] &= E[0]-W_8^0O[0],\\\\\nX[1] &= E[1]+W_8^1O[1],&\nX[5] &= E[1]-W_8^1O[1].\n\\end{aligned}",
                #"\begin{aligned} X[0] &= E[0]+W_8^0O[0], \\ X[1] &= E[1]+W_8^1O[1], \end{aligned}\qquad \begin{aligned} X[4] &= E[0]-W_8^0O[0], \\ X[5] &= E[1]-W_8^1O[1]. \end{aligned}"#
            ),
        ]
        for (written, equivalent) in pairs {
            let comparison = try #require(
                compare(try drawn(written), try drawn(equivalent)),
                "sizes differ: \(AssistantSwiftMathSourceNormalizer.normalize(written)) vs \(AssistantSwiftMathSourceNormalizer.normalize(equivalent))"
            )
            #expect(comparison.mismatched == 0, "\(written) does not draw like \(equivalent)")
            #expect(comparison.inkedPixels > 100)
        }

        // Real tables and matrices keep the centred `matrix`.
        for table in [
            #"\begin{array}{c|c} x & y \\ \hline 1 & 2 \end{array}"#,
            #"\left(\begin{array}{cc|c} 1 & 2 & 3 \\ 4 & 5 & 6 \end{array}\right)"#,
        ] {
            #expect(AssistantSwiftMathCompatibility.rewrite(table).contains(#"\begin{matrix}"#), "\(table)")
            _ = try drawn(table)
        }
        // A two-column `aligned` that renders today is not touched.
        let plain = #"\begin{aligned} a &= b \\ &= c \end{aligned}"#
        #expect(AssistantSwiftMathCompatibility.rewrite(plain) == plain)
    }

    // MARK: - Helpers

    private func render(
        _ latex: String,
        size: CGFloat,
        mode: MTMathUILabelMode,
        font: MTFont?
    ) -> UIImage? {
        let renderer = MTMathImage(
            latex: latex,
            fontSize: size,
            textColor: .black,
            labelMode: mode,
            textAlignment: .left
        )
        renderer.font = font
        // Under the same lock as production: a registration on another test
        // writes the symbol table this parse reads.
        let (error, image) = AssistantSwiftMathCJKText.parsing { renderer.asImage() }
        return error == nil ? image : nil
    }

    // MARK: - Display equations placed by their baseline

    /// The lowest inked row of `image`, in points from its top.
    private func inkBottom(_ image: UIImage) throws -> CGFloat {
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The bitmap's first row is the image's top row.
        let lastRow = try #require((0..<height).last { row in
            (0..<width).contains { pixels[(row * width + $0) * 4 + 3] > 127 }
        })
        return CGFloat(lastRow + 1) / image.scale
    }

    /// The baseline worked out from `MathImage`'s layout is where the ink
    /// says it is: `x` and `ace` end on it (`+` would not: TeX's plus dips
    /// 1.5 pt below), `y` hangs below it.
    @Test
    func displayBaselineMatchesTheInk() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        for latex in ["x", "ace", #"\sum_{n=0}^{\infty} x"#] {
            let raster = try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
            )
            let baseline = try #require(raster.baselineFromTop, "\(latex)")
            if latex == #"\sum_{n=0}^{\infty} x"# {
                // The lower limit hangs below the baseline.
                #expect(try inkBottom(raster.image) > baseline + 4, "\(latex)")
            } else {
                let bottom = try inkBottom(raster.image)
                #expect(abs(bottom - baseline) <= 1, "\(latex): ink bottom \(bottom), baseline \(baseline), image \(raster.image.size)")
            }
        }
        let y = try #require(AssistantSwiftMathDisplayValidator.renderedDisplay("y", pointSize: pointSize))
        #expect(try inkBottom(y.image) > (try #require(y.baselineFromTop)) + 2)
        // Rows hang from their top.
        for latex in [#"\begin{cases} a & b \\ c & d \end{cases}"#, #"a \\ b"#] {
            let raster = try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
            )
            #expect(raster.baselineFromTop == nil, "\(latex)")
        }
    }

    /// `\sum_{n=0}` gaining `^{\infty}` used to push the sum and the page
    /// down (2026-10-04 recording). Every frame of the stream now keeps its
    /// baseline at the same height in the row, and the streamed row is as
    /// tall as the same equation reopened.
    @Test
    func streamedDisplayEquationKeepsItsBaselineAndItsRow() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        let frames = [
            #"\sum"#, #"\sum_{n}"#, #"\sum_{n=0}"#, #"\sum_{n=0}^{\infty}"#,
            #"\sum_{n=0}^{\infty} a_n"#, #"\sum_{n=0}^{\infty} a_n x^n"#,
        ]
        let streamed = AssistantStableMathImageView()
        var topSpaces: Set<CGFloat> = []
        for latex in frames {
            let raster = try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
            )
            let baseline = try #require(raster.baselineFromTop, "\(latex)")
            streamed.image = raster.image
            streamed.place(baselineFromTop: baseline, reservedAscent: reserved, reservedDescent: reservedDescent)
            streamed.frame = CGRect(origin: .zero, size: streamed.rowSize)
            streamed.layoutIfNeeded()
            // Where the baseline is in the row: the image's offset plus its
            // own baseline.
            let mask = try #require(streamed.layer.mask)
            topSpaces.insert((mask.frame.minY + baseline).rounded(.toNearestOrEven))
        }
        #expect(topSpaces == [reserved.rounded(.toNearestOrEven)], "\(topSpaces) reserved \(reserved)")

        let final = try #require(
            AssistantSwiftMathDisplayValidator.renderedDisplay(frames[frames.count - 1], pointSize: pointSize)
        )
        let reopened = AssistantStableMathImageView()
        reopened.image = final.image
        reopened.place(baselineFromTop: final.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
        #expect(reopened.rowSize == streamed.rowSize)
    }

    /// A subscript, a denominator or a sum's lower limit grew the row below
    /// the baseline, and the bottom-anchored page pushed the equation up with
    /// it -- 1,558 times in the 2026-10-08 phone corpus (`S = \frac{1}` alone
    /// 12 pt). While it is written, the row is the reserves above and below,
    /// whatever arrives; once settled it is the same row a reopen gets.
    @Test
    func streamedDisplayEquationRowDoesNotGrowBelowItsBaseline() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        let frames = [
            "S", "S =", #"S = \frac{1}{n}"#, #"S = \frac{1}{n} \sum_{i=1}"#,
            #"S = \frac{1}{n} \sum_{i=1}^{n} x_i"#, #"S = \frac{1}{n} \sum_{i=1}^{n} x_i x_i^T"#,
        ]
        let streamed = AssistantStableMathImageView()
        streamed.balancesBottom = false
        var heights: Set<CGFloat> = []
        var baselines: Set<CGFloat> = []
        for latex in frames {
            let raster = try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
            )
            let baseline = try #require(raster.baselineFromTop, "\(latex)")
            streamed.image = raster.image
            streamed.place(baselineFromTop: baseline, reservedAscent: reserved, reservedDescent: reservedDescent)
            heights.insert(streamed.rowSize.height)
            streamed.frame = CGRect(origin: .zero, size: streamed.rowSize)
            streamed.layoutIfNeeded()
            let mask = try #require(streamed.layer.mask)
            baselines.insert((mask.frame.minY + baseline).rounded(.toNearestOrEven))
        }
        #expect(heights == [reserved + reservedDescent], "\(heights)")
        #expect(baselines.count == 1, "\(baselines)")

        let final = try #require(
            AssistantSwiftMathDisplayValidator.renderedDisplay(frames[frames.count - 1], pointSize: pointSize)
        )
        let reopened = AssistantStableMathImageView()
        reopened.image = final.image
        reopened.place(baselineFromTop: final.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
        streamed.balancesBottom = true
        #expect(streamed.rowSize == reopened.rowSize)

        // Settling may make the row shorter; the height memory that keeps a
        // shrinking (fitted) row from moving the page must not hold it.
        let wide = CGSize(width: 300, height: reserved + reservedDescent + 10)
        streamed.balancesBottom = false
        _ = streamed.stabilized(wide, availableWidth: 300)
        streamed.balancesBottom = true
        let settled = CGSize(width: 300, height: reopened.rowSize.height)
        #expect(streamed.stabilized(settled, availableWidth: 300).height == ceil(settled.height))
    }

    /// Device recordings (2026-10-08/09): while a matrix or `cases` row was
    /// written, a superscript or a comma grew the whole equation about 3 pt
    /// and pushed it up the bottom-anchored page. Written, a row hung from
    /// its top keeps room below; settled it is the image again, unless it is
    /// the answer's last equation, which keeps the room it was written with.
    @Test
    func streamedRowsEquationKeepsItsHeightWhileARowGrows() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        let streams = [
            [
                #"X_c = \begin{pmatrix} x_1^\top - \bar{x}^\top \\ x_2^\top - \end{pmatrix}"#,
                #"X_c = \begin{pmatrix} x_1^\top - \bar{x}^\top \\ x_2^\top - \bar{x}^\top \end{pmatrix}"#,
            ],
            [
                #"f(x) = \begin{cases} x^2, & x<0 \\ 1, & x=0 \\ \sin x, & 0<x\le\pi \\ 0 \end{cases}"#,
                #"f(x) = \begin{cases} x^2, & x<0 \\ 1, & x=0 \\ \sin x, & 0<x\le\pi \\ 0, & x> \end{cases}"#,
            ],
        ]
        for frames in streams {
            let streamed = AssistantStableMathImageView()
            streamed.balancesBottom = false
            var heights: [CGFloat] = []
            var last: AssistantDisplayMathRaster?
            for latex in frames {
                let raster = try #require(
                    AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
                )
                #expect(raster.baselineFromTop == nil, "\(latex) hangs from its top")
                streamed.image = raster.image
                streamed.place(baselineFromTop: nil, reservedAscent: reserved, reservedDescent: reservedDescent)
                heights.append(streamed.rowSize.height)
                streamed.frame = CGRect(origin: .zero, size: streamed.rowSize)
                streamed.layoutIfNeeded()
                // The image stays at the top of its row.
                #expect(try #require(streamed.layer.mask).frame.minY == 0)
                last = raster
            }
            #expect(Set(heights).count == 1, "\(frames[0]): \(heights)")
            let image = try #require(last?.image)
            #expect(heights[0] >= image.size.height + 2)

            streamed.balancesBottom = true
            #expect(streamed.rowSize.height == image.size.height)
            streamed.keepsWrittenRoom = true
            #expect(streamed.rowSize.height == heights[0])
        }
    }

    /// The end of an answer used to pull the page down 3 pt: its last
    /// equation gave back the room it was written with. That equation keeps
    /// the larger room now, and a reopened answer computes the same row.
    @Test
    func answersLastEquationKeepsTheRoomItWasWrittenWith() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        let latex = #"\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}."#
        let raster = try #require(AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize))
        let streamed = AssistantStableMathImageView()
        streamed.balancesBottom = false
        streamed.keepsWrittenRoom = true
        streamed.image = raster.image
        streamed.place(baselineFromTop: raster.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
        let written = streamed.rowSize.height
        streamed.balancesBottom = true
        #expect(streamed.rowSize.height >= written)

        let reopened = AssistantStableMathImageView()
        reopened.keepsWrittenRoom = true
        reopened.image = raster.image
        reopened.place(baselineFromTop: raster.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
        #expect(reopened.rowSize == streamed.rowSize)
    }

    /// A minus after punctuation or a relation and a spacing command is a
    /// sign, as in TeX. SwiftMath kept it binary because the space was the
    /// atom before it: the census formula below asserted in Debug, and in
    /// Release the minus got binary spacing, about 4 pt (vendored patch 1).
    @Test
    func minusAfterASpacedCommaOrRelationIsASign() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        func width(_ latex: String) throws -> CGFloat {
            try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize),
                "\(latex)"
            ).image.size.width
        }
        // From the 2026-10-09 library census.
        _ = try width(#"x \sim \frac{\pi}{2} - \frac{4}{\pi}\sum_{n=1}^{\infty} \frac{\cos(2n-1)x}{(2n-1)^2},\qquad -\pi<x<\pi"#)

        let sign = try width(#"-\pi"#) - width(#"\pi"#)
        for (signed, unsigned) in [
            (#"a,\qquad -\pi"#, #"a,\qquad \pi"#),
            (#"x =\quad -1"#, #"x =\quad 1"#),
        ] {
            let grown = try width(signed) - width(unsigned)
            #expect(abs(grown - sign) <= 1, "\(signed): \(grown) vs \(sign)")
        }
        // Digits still fuse only when nothing is between them.
        #expect(try width(#"10\,000"#) - width("10000") >= 1.5)
    }

    /// `s_N = \sum_{n=0}` gaining `^N` outgrew the room above by about 1 pt
    /// 2026-10-09: a capital upper limit is taller than `\infty`.
    @Test
    func capitalUpperLimitStaysInsideTheRoomAbove() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        let streamed = AssistantStableMathImageView()
        streamed.balancesBottom = false
        var heights: Set<CGFloat> = []
        for latex in [#"s_N = \sum_{n=0}"#, #"s_N = \sum_{n=0}^{N} ar^n"#] {
            let raster = try #require(AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize))
            streamed.image = raster.image
            streamed.place(baselineFromTop: raster.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
            heights.insert(streamed.rowSize.height)
        }
        #expect(heights == [reserved + reservedDescent], "\(heights)")
    }

    /// The lowest and highest inked rows of `image`, in points from its top.
    private func inkTop(_ image: UIImage) throws -> CGFloat {
        let cgImage = try #require(image.cgImage)
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let firstRow = try #require((0..<height).first { row in
            (0..<width).contains { pixels[(row * width + $0) * 4 + 3] > 127 }
        })
        return CGFloat(firstRow) / image.scale
    }

    /// A short equation used to sit 21.6 pt below the paragraph before it and
    /// 8 pt above the one after it, the reserve all on top. Once it can no
    /// longer change, the room is matched below; while it is the streamed
    /// answer's last block, the row is the two reserves instead.
    @Test
    func settledShortDisplayEquationHasEqualRoomAboveAndBelow() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let reserved = AssistantDisplayMathPlacement.reservedAscent(pointSize: pointSize)
        let reservedDescent = AssistantDisplayMathPlacement.reservedDescent(pointSize: pointSize)
        for latex in ["E=mc^2", "a=b+c"] {
            let raster = try #require(
                AssistantSwiftMathDisplayValidator.renderedDisplay(latex, pointSize: pointSize)
            )
            let view = AssistantStableMathImageView()
            view.image = raster.image
            view.place(baselineFromTop: raster.baselineFromTop, reservedAscent: reserved, reservedDescent: reservedDescent)
            let settled = view.rowSize.height
            view.frame = CGRect(origin: .zero, size: view.rowSize)
            view.layoutIfNeeded()
            let mask = try #require(view.layer.mask)
            let above = mask.frame.minY + (try inkTop(raster.image))
            let below = settled - (mask.frame.minY + (try inkBottom(raster.image)))
            #expect(abs(above - below) <= 1.5, "\(latex): \(above) above, \(below) below")

            // While written: the reserves above and below the baseline.
            view.balancesBottom = false
            #expect(abs(view.rowSize.height - (reserved + reservedDescent)) < 0.01, "\(latex)")
        }
    }

    /// `\substack` becomes a matrix, and SwiftMath sets matrix cells in
    /// text style: the rows under a sum were body size, and `n\ \text{奇数}`
    /// ran into `n=1` (2026-10-04). Each row now carries
    /// `\scriptstyle`, so one row is drawn exactly as a plain subscript.
    @Test
    func substackRowsAreDrawnAtScriptSize() throws {
        let pointSize = AssistantMarkdownAttributedTextRenderer.displayMathBasePointSize
        let stacked = try #require(AssistantSwiftMathDisplayValidator.renderedImage(
            #"\sum_{\substack{n=1}} x"#, pointSize: pointSize
        ))
        let plain = try #require(AssistantSwiftMathDisplayValidator.renderedImage(
            #"\sum_{n=1} x"#, pointSize: pointSize
        ))
        #expect(abs(stacked.size.width - plain.size.width) <= 1)
        #expect(abs(stacked.size.height - plain.size.height) <= 1)
        // Two rows with Chinese text: 73 pt wide with body-size rows, 57 pt
        // at script size. The height hardly moves, since the row spacing
        // was already worked out at script size; that is why they overlapped.
        let chinese = try #require(AssistantSwiftMathDisplayValidator.renderedImage(
            #"\sum_{\substack{n=1 \\ n\ \text{奇数}}}^{\infty} \frac{1}{n^2}"#,
            pointSize: pointSize
        ))
        #expect(chinese.size.width < 65, "\(chinese.size)")
    }

    private func snapshot(_ view: UIView) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = view.window?.screen.scale ?? 3
        format.opaque = false
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        return image.cgImage
    }

    /// Mean luminance (0 black ... 1 white) of the pixels that are mostly
    /// opaque, and how many there are.
    private func inkLuminance(_ image: CGImage) -> (pixels: Int, luminance: Double)? {
        guard let bytes = rgba(image) else { return nil }
        var pixels = 0
        var total = 0.0
        for index in stride(from: 0, to: bytes.count, by: 4) where bytes[index + 3] > 191 {
            let alpha = Double(bytes[index + 3]) / 255
            let red = Double(bytes[index]) / 255 / alpha
            let green = Double(bytes[index + 1]) / 255 / alpha
            let blue = Double(bytes[index + 2]) / 255 / alpha
            total += 0.2126 * red + 0.7152 * green + 0.0722 * blue
            pixels += 1
        }
        return pixels == 0 ? (0, 0) : (pixels, total / Double(pixels))
    }

    /// Total alpha of an image, in fully opaque pixels.
    private func inkUnits(_ image: UIImage) throws -> Int {
        let cgImage = try #require(image.cgImage)
        let bytes = try #require(rgba(cgImage))
        return stride(from: 3, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1]) } / 255
    }

    private struct Comparison {
        var total: Int
        var mismatched: Int
        var inkedPixels: Int
        var maximumDifference: Int
        var mismatchedFraction: Double { Double(mismatched) / Double(max(total, 1)) }
    }

    private func compare(_ lhs: CGImage, _ rhs: CGImage) -> Comparison? {
        guard lhs.width == rhs.width, lhs.height == rhs.height,
              let left = rgba(lhs), let right = rgba(rhs) else {
            return nil
        }
        var result = Comparison(total: lhs.width * lhs.height, mismatched: 0,
                                inkedPixels: 0, maximumDifference: 0)
        for pixel in 0..<result.total {
            var worst = 0
            for channel in 0..<4 {
                let index = pixel * 4 + channel
                worst = max(worst, abs(Int(left[index]) - Int(right[index])))
            }
            result.maximumDifference = max(result.maximumDifference, worst)
            if worst > 3 { result.mismatched += 1 }
            if left[pixel * 4 + 3] > 0 { result.inkedPixels += 1 }
        }
        return result
    }

    private func rgba(_ image: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return drawn ? bytes : nil
    }
}
