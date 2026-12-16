import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// Pins the reuse rules behind `AssistantMarkdownTextViewPool`. A recycled view
/// has to be indistinguishable from a fresh one -- same pixels -- and must not
/// carry the previous conversation with it.
@MainActor
struct AssistantMarkdownTextViewPoolTests {
    private static func text(_ string: String) -> NSAttributedString {
        NSAttributedString(
            string: string,
            attributes: [
                .font: UIFont.preferredFont(forTextStyle: .body),
                .foregroundColor: UIColor.label
            ]
        )
    }

    private func snapshot(_ textView: UITextView, width: CGFloat) -> CGImage? {
        textView.textContainer.size = CGSize(
            width: width,
            height: CGFloat.greatestFiniteMagnitude
        )
        let height = textView.sizeThatFits(
            CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height
        textView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        textView.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(bounds: textView.bounds, format: format)
            .image { context in textView.layer.render(in: context.cgContext) }
            .cgImage
    }

    private func bytes(_ image: CGImage) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.draw(
                image,
                in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
            )
            return true
        }
        return drawn ? buffer : nil
    }

    @Test
    func aReusedViewDrawsWhatAFreshlyBuiltOneDraws() throws {
        AssistantMarkdownTextViewPool.resetForTesting()
        let previous = Self.text("A page that was open before, with its own wrapping.")
        let wanted = Self.text(
            "The paragraph under test, long enough to wrap across several lines "
            + "so the reused view has to lay out from scratch rather than keep "
            + "the line fragments it already had."
        )

        // A view that has carried another page's text, been handed back, and
        // been served to the next open.
        let recycled = AssistantMarkdownTextViewPool.borrow(attributedText: previous)
        _ = snapshot(recycled, width: 240)
        AssistantMarkdownTextViewPool.give(back: recycled)
        #expect(AssistantMarkdownTextViewPool.pooledCount == 1)
        let reused = AssistantMarkdownTextViewPool.borrow(attributedText: wanted)
        #expect(reused === recycled, "the pool did not serve the next borrow")

        let fresh = AssistantMarkdownTextViewFactory.makeTextView(attributedText: wanted)

        let left = try #require(snapshot(reused, width: 240))
        let right = try #require(snapshot(fresh, width: 240))
        #expect(left.width == right.width && left.height == right.height,
                "reused \(left.width)x\(left.height), fresh \(right.width)x\(right.height)")
        let leftBytes = try #require(bytes(left))
        let rightBytes = try #require(bytes(right))
        #expect(leftBytes == rightBytes, "a reused view drew different pixels")
        #expect(leftBytes.contains { $0 > 0 }, "nothing was drawn")
    }

    @Test
    func aViewHandedBackCarriesNoTextFromThePreviousPage() {
        AssistantMarkdownTextViewPool.resetForTesting()
        let view = AssistantMarkdownTextViewPool.borrow(
            attributedText: Self.text("secret from the previous conversation")
        )
        let coordinator = AssistantMarkdownTextViewCoordinator(
            urlOpener: SystemAssistantMarkdownURLOpener(),
            updatePolicy: .protectedRichText
        )
        view.delegate = coordinator
        AssistantMarkdownTextViewPool.give(back: view)

        #expect(view.attributedText.length == 0)
        #expect(view.delegate == nil, "a pooled view still points at its old coordinator")
        #expect(view.contentOffset == .zero)
    }

    @Test
    func theCapacityFollowsTheLargestPageSeen() {
        AssistantMarkdownTextViewPool.resetForTesting()
        // One page larger than the starting capacity of 64.
        let page = (0..<100).map { index in
            AssistantMarkdownTextViewPool.borrow(attributedText: Self.text("block \(index)"))
        }
        #expect(AssistantMarkdownTextViewPool.pooledCount == 0)
        for view in page {
            AssistantMarkdownTextViewPool.give(back: view)
        }
        #expect(AssistantMarkdownTextViewPool.pooledCount == 100,
                "the pool kept only part of a page it had just handed out")

        let next = (0..<100).map { index in
            AssistantMarkdownTextViewPool.borrow(attributedText: Self.text("next \(index)"))
        }
        let identities = Set(page.map(ObjectIdentifier.init))
        #expect(next.allSatisfy { identities.contains(ObjectIdentifier($0)) },
                "the next page was not served from the pool")
    }

    @Test
    func handingTheSameViewBackTwiceDoesNotDuplicateIt() {
        AssistantMarkdownTextViewPool.resetForTesting()
        let view = AssistantMarkdownTextViewPool.borrow(attributedText: Self.text("once"))
        AssistantMarkdownTextViewPool.give(back: view)
        AssistantMarkdownTextViewPool.give(back: view)
        #expect(AssistantMarkdownTextViewPool.pooledCount == 1)
    }

    @Test
    func memoryPressureEmptiesThePool() async {
        AssistantMarkdownTextViewPool.resetForTesting()
        let view = AssistantMarkdownTextViewPool.borrow(attributedText: Self.text("held"))
        AssistantMarkdownTextViewPool.give(back: view)
        #expect(AssistantMarkdownTextViewPool.pooledCount == 1)

        NotificationCenter.default.post(
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        for _ in 0..<50 where AssistantMarkdownTextViewPool.pooledCount != 0 {
            await Task.yield()
        }
        #expect(AssistantMarkdownTextViewPool.pooledCount == 0,
                "idle views survived a memory warning")
    }
}
