import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// `\text{常数}` drew as nothing: SwiftMath's parser drops characters
/// outside ASCII. These pin the spelling that gets them to its typesetter
/// and that they are drawn -- measured on the image, not on `canRender`,
/// which passed for the blank formulas too.
@MainActor
struct AssistantSwiftMathCJKTextTests {
    // MARK: Spelling

    @Test
    func formulasWithoutCJKAreUntouched() {
        for latex in [
            #"\frac{a}{b} + \sum_{i=1}^{n} x_i"#,
            #"\text{const} = \mathrm{tr}(A)"#,
            #"\begin{cases} a, & x > 0 \\ b, & x \le 0 \end{cases}"#,
            "é ü ж α ∬",
        ] {
            #expect(AssistantSwiftMathCJKText.prepare(latex) == latex)
        }
    }

    @Test
    func eachCharacterBecomesARegisteredCommand() {
        // 常 U+5E38, 数 U+6570.
        #expect(AssistantSwiftMathCJKText.prepare(#"= \text{常数}."#)
            == #"= \text{\orynufodi\orynugfha}."#)
        // A letter or a space after a command would join or vanish.
        #expect(AssistantSwiftMathCJKText.prepare(#"\text{常数 const}"#)
            == #"\text{\orynufodi\orynugfha{} const}"#)
        #expect(AssistantSwiftMathCJKText.prepare(#"\text{累计PVE}"#)
            == #"\text{\orynuhncp\orynuilkb{}PVE}"#)
        // Punctuation, full-width forms and scripts need no terminator.
        #expect(AssistantSwiftMathCJKText.prepare("常^2，")
            == #"\orynufodi^2\orynuppam"#)
    }

    // MARK: Drawing

    @Test
    func displayMathDrawsTheText() throws {
        let size: CGFloat = 22
        let blank = try #require(AssistantSwiftMathDisplayValidator.renderedImage(#"\Phi = ."#, pointSize: size))
        let text = try #require(AssistantSwiftMathDisplayValidator.renderedImage(#"\Phi = \text{常数}."#, pointSize: size))
        // Two ideographs are each about one em wide.
        #expect(text.size.width - blank.size.width > 1.5 * size)
        #expect(inkColumns(in: text) > inkColumns(in: blank) + Int(size))
    }

    @Test
    func aCasesRowKeepsItsWords() throws {
        let size: CGFloat = 22
        let words = try #require(AssistantSwiftMathDisplayValidator.renderedImage(
            "\\begin{cases}\n\\text{收敛,} & p > 1 \\\\\n\\text{发散,} & p \\le 1\n\\end{cases}",
            pointSize: size
        ))
        let commas = try #require(AssistantSwiftMathDisplayValidator.renderedImage(
            "\\begin{cases}\n\\text{,} & p > 1 \\\\\n\\text{,} & p \\le 1\n\\end{cases}",
            pointSize: size
        ))
        #expect(words.size.width - commas.size.width > 1.5 * size)
    }

    @Test
    func inlineMathDrawsTheTextAndCopiesTheOriginal() throws {
        let font = UIFont.systemFont(ofSize: 17)
        let attributed = try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
            latex: #"a = \text{常数}"#,
            baseFont: font,
            color: .label,
            paragraphStyle: NSParagraphStyle()
        ))
        let blank = try #require(AssistantSwiftMathInlineAttachmentRenderer.renderAttributed(
            latex: #"a = "#,
            baseFont: font,
            color: .label,
            paragraphStyle: NSParagraphStyle()
        ))
        let width = { (text: NSAttributedString) -> CGFloat in
            (text.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)?.image?.size.width ?? 0
        }
        #expect(width(attributed) - width(blank) > 1.5 * 17)
        let alternative = attributed.attribute(.assistantMathAlternativeText, at: 0, effectiveRange: nil) as? String
        #expect(alternative?.contains("常数") == true)
    }

    /// Registration writes SwiftMath's symbol table while other formulas are
    /// being parsed on the preparation workers.
    @Test
    func registeringWhileOtherFormulasParseIsSafe() async {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<64 {
                group.addTask {
                    // A character no other test uses, so each registers.
                    let scalar = Unicode.Scalar(0x4E00 + 0x1000 + UInt32(index))!
                    _ = AssistantSwiftMathDisplayValidator.renderedImage(
                        #"x_\#(index) = \text{\#(Character(scalar))}"#,
                        pointSize: 22
                    )
                    _ = AssistantSwiftMathDisplayValidator.renderedImage(
                        #"\frac{\#(index)}{2} + \sqrt{y}"#,
                        pointSize: 22
                    )
                }
            }
        }
    }

    private func inkColumns(in image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var columns = 0
        for x in 0..<width where (0..<height).contains(where: { pixels[($0 * width + x) * 4 + 3] > 0 }) {
            columns += 1
        }
        return columns / max(1, Int(image.scale))
    }
}
