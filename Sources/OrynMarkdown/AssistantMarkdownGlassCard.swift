import SwiftUI

// The card under a table or a quote: the host's glass when it provides one
// (Oryn: the chat bubbles' and code blocks' `UIKitPanelGlass`, through
// `assistantCodeBlockSurface`), otherwise a flat fill. Tables since 12-12
// ("一张玻璃卡加细线"), quotes the same day, so nothing in an answer is a
// flat grey card next to a glass one.

private struct AssistantMarkdownGlassCard: ViewModifier {
    @Environment(\.assistantCodeBlockSurface) private var surface
    let cornerRadius: CGFloat
    let fallbackOpacity: Double

    /// The content is clipped to the card's outline, so a comparison table's
    /// sideways-scrolled columns stop there; the glass, and its shadow, stay
    /// outside the clip.
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(shape)
            .background {
                if let surface {
                    surface.makeBackground(cornerRadius)
                } else {
                    shape.fill(Color.secondary.opacity(fallbackOpacity))
                }
            }
    }
}

extension View {
    func assistantMarkdownGlassCard(cornerRadius: CGFloat, fallbackOpacity: Double) -> some View {
        modifier(AssistantMarkdownGlassCard(cornerRadius: cornerRadius, fallbackOpacity: fallbackOpacity))
    }
}
