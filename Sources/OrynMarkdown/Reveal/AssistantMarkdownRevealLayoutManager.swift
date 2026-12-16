import UIKit

// MARK: - Drawing

/// The text views' layout manager. It draws the glyphs of `revealRuns` with
/// that run's opacity and every other glyph as `NSLayoutManager` does; with
/// no runs, which is nearly always, it is `NSLayoutManager`.
nonisolated final class AssistantMarkdownRevealLayoutManager: NSLayoutManager {
    struct Run: Equatable {
        let glyphs: NSRange
        let alpha: CGFloat
    }

    /// Sorted by location and disjoint.
    var revealRuns: [Run] = []

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard !revealRuns.isEmpty, let context = UIGraphicsGetCurrentContext() else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        drawSplitting(glyphsToShow, in: context) { range in
            super.drawGlyphs(forGlyphRange: range, at: origin)
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard !revealRuns.isEmpty, let context = UIGraphicsGetCurrentContext() else {
            super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        drawSplitting(glyphsToShow, in: context) { range in
            super.drawBackground(forGlyphRange: range, at: origin)
        }
    }

    /// Each glyph of `range` drawn once: runs with their alpha on top of the
    /// context's own, the glyphs between them as they are.
    ///
    /// An inline formula is an image attachment, and UIKit draws an
    /// attachment's image at full alpha whatever the context's is, so the
    /// formula appeared whole while the words around it faded. A run that
    /// holds one is drawn into a transparency layer, which the context then
    /// composites with the run's alpha. Text alone does not need the layer.
    private func drawSplitting(
        _ range: NSRange,
        in context: CGContext,
        draw: (NSRange) -> Void
    ) {
        var cursor = range.location
        let end = NSMaxRange(range)
        for run in revealRuns {
            let start = max(run.glyphs.location, cursor)
            let stop = min(NSMaxRange(run.glyphs), end)
            guard start < stop else { continue }
            if cursor < start {
                draw(NSRange(location: cursor, length: start - cursor))
            }
            let glyphs = NSRange(location: start, length: stop - start)
            context.saveGState()
            context.setAlpha(run.alpha)
            if holdsAttachment(glyphs) {
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                draw(glyphs)
                context.endTransparencyLayer()
            } else {
                draw(glyphs)
            }
            context.restoreGState()
            cursor = stop
        }
        if cursor < end {
            draw(NSRange(location: cursor, length: end - cursor))
        }
    }

    private func holdsAttachment(_ glyphs: NSRange) -> Bool {
        guard let textStorage else { return false }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return characters.length > 0
            && NSMaxRange(characters) <= textStorage.length
            && textStorage.containsAttachments(in: characters)
    }
}
