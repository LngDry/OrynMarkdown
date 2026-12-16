import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// Links read in the paragraph's own colour with a faint underline, not the
/// accent blue (user, 2026-10-05). They stay tappable.
struct AssistantMarkdownLinkStyleTests {
    private func linkRuns(_ source: String) -> [(color: UIColor?, underline: Int?, underlineColor: UIColor?, url: Any?)] {
        let attributed = AssistantMarkdownAttributedTextRenderer.render(
            AssistantGFMMarkdownAdapter.parse(source)
        )
        var runs: [(UIColor?, Int?, UIColor?, Any?)] = []
        attributed.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            guard value != nil else { return }
            let attributes = attributed.attributes(at: range.location, effectiveRange: nil)
            runs.append((
                attributes[.foregroundColor] as? UIColor,
                attributes[.underlineStyle] as? Int,
                attributes[.underlineColor] as? UIColor,
                value
            ))
        }
        return runs
    }

    @Test(arguments: [
        "可参考 [Kimi K3 技术博客](https://www.kimi.com/blog/kimi-k3) 或其他。",
        "可参考 [**Hugging Face 模型页**](https://huggingface.co/moonshotai) 。",
    ])
    func linksUseTheTextColourWithAFaintUnderline(source: String) throws {
        let runs = linkRuns(source)
        let run = try #require(runs.first)
        #expect(run.url != nil)
        #expect(run.color == UIColor.label)
        #expect(run.underline == NSUnderlineStyle.single.rawValue)
        #expect(run.underlineColor == UIColor.label.withAlphaComponent(AssistantMarkdownStyle.linkUnderlineAlpha))
    }
}
