import QuartzCore
import UIKit

/// A live answer's new display equation in the fade mode:
/// it appears where it stays, whole, and is
/// unveiled left to right.
///
/// The fade mode holds an equation until it is written
/// (`previewsUnfinishedDisplayMath`), so the first raster this view shows is
/// the finished one, in its final place. A soft-edged gradient masks the
/// equation's pixels and sweeps across once; nothing moves and nothing is
/// drawn twice. Rows, heights and placement are the base class's.
///
/// The sweep keeps the text's time: it lasts as long as a word takes to fade
/// in and advances along the same curve, so the edge crosses the equation
/// the way a word's opacity rises (user, 2026-10-16: the unveil was 0.6 s,
/// ease-in-out, unlike everything else).
final class AssistantRevealingMathImageView: AssistantStableMathImageView {
    /// The soft edge, as a share of the equation's width.
    static let edgeWidth: CGFloat = 0.25

    /// Hides the equation until its first layout starts the sweep; nil once
    /// the sweep is over.
    private var unveilMask: CAGradientLayer?
    private var hasStartedUnveil = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        let mask = CAGradientLayer()
        mask.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        // Fully clear until the sweep starts.
        mask.locations = [NSNumber(value: -Double(Self.edgeWidth)), 0]
        mask.actions = ["bounds": NSNull(), "position": NSNull(), "locations": NSNull()]
        glyphMask.mask = mask
        unveilMask = mask
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layoutRaster() {
        super.layoutRaster()
        guard let unveilMask else { return }
        unveilMask.frame = glyphMask.bounds
        guard !hasStartedUnveil, glyphMask.bounds.width > 0, image != nil else { return }
        hasStartedUnveil = true
        let timing = AssistantMarkdownReveal.timing ?? .wordByWord
        let sweep = Self.sweep(timing: timing)
        unveilMask.locations = [1, NSNumber(value: 1 + Double(Self.edgeWidth))]
        unveilMask.add(sweep, forKey: "assistantMarkdownUnveil")
        DispatchQueue.main.asyncAfter(deadline: .now() + timing.duration) { [weak self] in
            self?.endUnveil()
        }
    }

    /// The edge's path: from just left of the equation to just past it, its
    /// progress the word fade's opacity at each moment.
    static func sweep(timing: AssistantMarkdownReveal.Timing) -> CAKeyframeAnimation {
        let edge = Double(edgeWidth)
        let steps = 20
        let sweep = CAKeyframeAnimation(keyPath: "locations")
        sweep.values = (0...steps).map { step -> [NSNumber] in
            let progress = Double(timing.alpha(elapsed: timing.duration * Double(step) / Double(steps)))
            let leading = -edge + (1 + edge) * progress
            return [NSNumber(value: leading), NSNumber(value: leading + edge)]
        }
        sweep.keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        sweep.duration = timing.duration
        sweep.preferredFrameRateRange = AssistantMarkdownReveal.frameRateRange
        return sweep
    }

    /// Drops the mask: the equation is drawn exactly as the base class
    /// draws it from here on.
    private func endUnveil() {
        guard unveilMask != nil else { return }
        glyphMask.mask = nil
        unveilMask = nil
    }
}
