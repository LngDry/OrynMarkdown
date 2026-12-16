import SwiftUI
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// New text of a streaming answer fades in where it is drawn, and nowhere
/// else: the text, its layout and its frozen
/// separators are the same with the effect on or off.
@MainActor
struct AssistantMarkdownRevealTests {
    private static func coordinator() -> AssistantMarkdownTextViewCoordinator {
        AssistantMarkdownTextViewCoordinator(urlOpener: SystemAssistantMarkdownURLOpener())
    }

    private static func text(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: UIFont.systemFont(ofSize: 17),
            .foregroundColor: UIColor.black,
        ])
    }

    private static func runs(of textView: UITextView) -> [AssistantMarkdownRevealLayoutManager.Run] {
        (textView.layoutManager as? AssistantMarkdownRevealLayoutManager)?.revealRuns ?? []
    }

    /// The glyphs the runs cover together; nil for none.
    private static func covered(by runs: [AssistantMarkdownRevealLayoutManager.Run]) -> NSRange? {
        runs.map(\.glyphs).reduce(nil as NSRange?) { union, range in
            union.map { NSUnionRange($0, range) } ?? range
        }
    }

    /// A text view laid out at 320 points, and its coordinator, with the
    /// default profile chosen.
    private static func mounted(
        _ string: String,
        scope: AssistantMarkdownRevealScope?,
        containerStart: CFTimeInterval? = nil
    ) -> (UITextView, AssistantMarkdownTextViewCoordinator) {
        UserDefaults.standard.removeObject(forKey: MarkdownRevealPreference.defaultsKey)
        let textView = AssistantMarkdownTextViewFactory.makeTextView(attributedText: text(string))
        let coordinator = coordinator()
        textView.delegate = coordinator
        coordinator.installInitialSource(text(string))
        textView.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        _ = textView.sizeThatFits(CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
        coordinator.recordMeasurement(width: 320, height: 200)
        coordinator.beginReveal(scope: scope, containerStart: containerStart, in: textView)
        return (textView, coordinator)
    }

    /// SwiftStreamingMarkdown's paragraph fade: its timing, and the values
    /// its curve gives (the 2026-10-14 report computed them from its
    /// source).
    @Test
    func wordByWordIsSwiftStreamingMarkdownsParagraphFade() {
        let timing = AssistantMarkdownReveal.Timing.wordByWord
        #expect(timing.duration == 0.5)
        #expect(timing.stagger == 0.1)
        #expect(timing.alpha(elapsed: 0) == 0)
        #expect(timing.alpha(elapsed: timing.duration) == 1)
        #expect(timing.alpha(elapsed: 10) == 1)
        #expect(abs(timing.alpha(elapsed: 0.1) - 0.1424) < 0.0001)
        #expect(abs(timing.alpha(elapsed: 0.25) - 0.5375) < 0.0001)
        #expect(abs(timing.alpha(elapsed: 0.4) - 0.9056) < 0.0001)
        var previous: CGFloat = 0
        for step in 1...20 {
            let alpha = timing.alpha(elapsed: timing.duration * Double(step) / 20)
            #expect(alpha >= previous)
            previous = alpha
        }

        func groups(_ text: String) -> [String] {
            let string = text as NSString
            return AssistantMarkdownReveal.wordGroups(
                in: string,
                range: NSRange(location: 0, length: string.length)
            ).map { string.substring(with: $0) }
        }
        #expect(groups("Hello world!") == ["Hello", " ", "world", "!"])
        #expect(groups("，。") == ["，。"])
        #expect(groups("你好，世界！").joined() == "你好，世界！")
        #expect(groups("你好，世界！").count > 1)
    }

    @Test
    func aScopeKnowsTheLongestTextAlreadyShown() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: true)
        #expect(scope.shownLength(of: "anything") == 8)
        scope.endBaseline()
        #expect(scope.shownLength(of: "第一段") == 0)
        scope.recordShown("第一")
        scope.recordShown("第一段")
        scope.recordShown("别的")
        #expect(scope.shownLength(of: "第一段继续写") == 3)
        #expect(scope.shownLength(of: "第二段") == 0)
    }

    @Test
    func aSourceRangeMovesUpByTheSeparatorsFrozenAtOrBeforeIt() {
        let coordinator = Self.coordinator()
        coordinator.installInitialSource(Self.text("abcdefghij"))
        coordinator.recordFrozenSourceLineBreak(at: 3)
        coordinator.recordFrozenSourceLineBreak(at: 6)
        // Display: abc⏎def⏎ghij
        #expect(coordinator.displayRange(forSourceRange: NSRange(location: 0, length: 3)) == NSRange(location: 0, length: 3))
        #expect(coordinator.displayRange(forSourceRange: NSRange(location: 3, length: 3)) == NSRange(location: 4, length: 3))
        #expect(coordinator.displayRange(forSourceRange: NSRange(location: 2, length: 6)) == NSRange(location: 2, length: 8))
        #expect(coordinator.displayRange(forSourceRange: NSRange(location: 8, length: 2)) == NSRange(location: 10, length: 2))
    }

    @Test
    func onlyALiveAnswerFadesAndOnlyWhatWasNotSeen() {
        let (completed, _) = Self.mounted("已经写完的回答", scope: nil)
        #expect(Self.runs(of: completed).isEmpty)

        let baseline = AssistantMarkdownRevealScope(startsInBaseline: true)
        let (resumed, _) = Self.mounted("打开时已经写了一半", scope: baseline)
        #expect(Self.runs(of: resumed).isEmpty)

        let live = AssistantMarkdownRevealScope(startsInBaseline: false)
        live.recordShown("前半句")
        let (remounted, _) = Self.mounted("前半句，后半句", scope: live)
        let runs = Self.runs(of: remounted)
        #expect(Self.covered(by: runs) == NSRange(location: 3, length: 4))
        #expect(runs.first?.alpha == 0)
    }

    @Test
    func theInstantSettingFadesNothing() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: false)
        UserDefaults.standard.set(MarkdownRevealPreference.Profile.off.rawValue, forKey: MarkdownRevealPreference.defaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: MarkdownRevealPreference.defaultsKey) }
        let textView = AssistantMarkdownTextViewFactory.makeTextView(attributedText: Self.text("新写的字"))
        let coordinator = Self.coordinator()
        coordinator.installInitialSource(Self.text("新写的字"))
        coordinator.beginReveal(scope: scope, in: textView)
        #expect(Self.runs(of: textView).isEmpty)
    }

    @Test
    func theWordByWordSettingFadesEachWordOnItsOwnClock() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: false)
        UserDefaults.standard.set(MarkdownRevealPreference.Profile.wordByWord.rawValue, forKey: MarkdownRevealPreference.defaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: MarkdownRevealPreference.defaultsKey) }
        let textView = AssistantMarkdownTextViewFactory.makeTextView(attributedText: Self.text("Hello world"))
        textView.textContainer.size = CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude)
        let coordinator = Self.coordinator()
        coordinator.installInitialSource(Self.text("Hello world"))
        coordinator.beginReveal(scope: scope, in: textView)
        let runs = Self.runs(of: textView)
        #expect(runs.map(\.glyphs) == [
            NSRange(location: 0, length: 5),
            NSRange(location: 5, length: 1),
            NSRange(location: 6, length: 5),
        ])
        #expect(runs.allSatisfy { $0.alpha == 0 })
    }

    @Test
    func anAppendFadesAndAnEditOrASelectionEndsTheFade() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: true)
        let (textView, coordinator) = Self.mounted("第一句。", scope: scope)
        scope.endBaseline()
        #expect(Self.runs(of: textView).isEmpty)

        AssistantMarkdownTextViewUpdater.apply(Self.text("第一句。第二句"), to: textView, coordinator: coordinator)
        #expect(Self.covered(by: Self.runs(of: textView)) == NSRange(location: 4, length: 3))
        #expect(textView.textStorage.string.replacingOccurrences(of: "\u{2028}", with: "") == "第一句。第二句")

        // Rewriting the tail ends what fades from there on; words before
        // the rewrite keep fading.
        AssistantMarkdownTextViewUpdater.apply(Self.text("第一句。第二段"), to: textView, coordinator: coordinator)
        #expect(Self.runs(of: textView).allSatisfy { NSMaxRange($0.glyphs) <= 6 })

        AssistantMarkdownTextViewUpdater.apply(Self.text("第一句。第二段，第三句"), to: textView, coordinator: coordinator)
        #expect(!Self.runs(of: textView).isEmpty)
        textView.selectedRange = NSRange(location: 0, length: 2)
        coordinator.textViewDidChangeSelection(textView)
        #expect(Self.runs(of: textView).isEmpty)
    }

    /// A restyle -- a bold span closing over the tail -- with new words
    /// after it: the restyled words keep fading on their clock and the new
    /// ones fade in, instead of the whole patch appearing at once while the
    /// words before it still fade (user, 2026-10-15).
    @Test
    func aRestyleKeepsTheFadeAndItsNewWordsFadeIn() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: true)
        let (textView, coordinator) = Self.mounted("第一句。", scope: scope)
        scope.endBaseline()
        AssistantMarkdownTextViewUpdater.apply(Self.text("第一句。第二句"), to: textView, coordinator: coordinator)
        let before = Self.covered(by: Self.runs(of: textView))
        #expect(before == NSRange(location: 4, length: 3))

        let restyled = NSMutableAttributedString(attributedString: Self.text("第一句。第二句，第三句"))
        restyled.addAttribute(
            .font,
            value: UIFont.boldSystemFont(ofSize: 17),
            range: NSRange(location: 4, length: 3)
        )
        AssistantMarkdownTextViewUpdater.apply(restyled, to: textView, coordinator: coordinator)
        let runs = Self.runs(of: textView)
        // The restyled words still fade, and so do the new ones.
        #expect(runs.contains { $0.glyphs.location <= 4 && NSMaxRange($0.glyphs) > 4 })
        #expect(Self.covered(by: runs).map(NSMaxRange) == 11)
    }

    @Test
    func leavingRecordsWhatWasShownAndDrawsItOpaque() {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: false)
        let (textView, coordinator) = Self.mounted("一段新写的文字", scope: scope)
        #expect(!Self.runs(of: textView).isEmpty)

        MarkdownSelectableTextView.dismantleUIView(textView, coordinator: coordinator)

        #expect(Self.runs(of: textView).isEmpty)
        #expect(scope.shownLength(of: "一段新写的文字，再多一点") == 7)
    }

    /// The fade mode holds an unfinished display formula -- nothing of it
    /// painted, no raw TeX in the literal lane -- until it closes. Without
    /// the flag it is previewed as before.
    @Test
    func theFadeModeHoldsADisplayFormulaUntilItCloses() {
        func hasDisplayFormula(_ session: AssistantStreamingMarkdownRenderSession) -> Bool {
            session.renderItems.contains { $0.markdown.contains("$$") }
        }
        let open = "推导如下。\n\n$$\n\\frac{a}{b} + "
        let closed = open + "c\n$$\n\n结束。"

        let held = AssistantStreamingMarkdownRenderSession(
            content: "",
            isFinal: false,
            previewsUnfinishedDisplayMath: false
        )
        held.update(content: open, isFinal: false)
        #expect(!hasDisplayFormula(held))
        #expect(!held.displayablePendingLiteralTail.contains("frac"))
        #expect(held.renderItems.map(\.markdown).joined().contains("推导如下"))
        held.update(content: closed, isFinal: false)
        #expect(hasDisplayFormula(held))

        let previewed = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        previewed.update(content: open, isFinal: false)
        #expect(hasDisplayFormula(previewed))
    }

    /// A new display equation is unveiled once, left to right, where it
    /// stays; one already shown, or grown from one, is not.
    @Test
    func aNewDisplayEquationIsUnveiledOnce() throws {
        let scope = AssistantMarkdownRevealScope(startsInBaseline: false)
        #expect(scope.claimFirstAppearance(of: "displayMath:x^2", now: 10))
        // Both `ViewThatFits` candidates of one appearance unveil.
        #expect(scope.claimFirstAppearance(of: "displayMath:x^2", now: 10.01))
        // Mounted again later, or grown: already seen.
        #expect(!scope.claimFirstAppearance(of: "displayMath:x^2", now: 12))
        #expect(!scope.claimFirstAppearance(of: "displayMath:x^2 + y^2", now: 12))
        #expect(!AssistantMarkdownRevealScope(startsInBaseline: true).claimFirstAppearance(of: "displayMath:z"))

        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 20)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 20))
        }
        let view = AssistantRevealingMathImageView()
        view.image = image
        view.place(baselineFromTop: nil, reservedAscent: 0, reservedDescent: 0)
        let mask = try #require(view.glyphMask.mask as? CAGradientLayer)
        #expect(mask.animation(forKey: "assistantMarkdownUnveil") == nil)
        view.frame = CGRect(x: 0, y: 0, width: 100, height: 20)
        view.layoutIfNeeded()
        #expect(mask.animation(forKey: "assistantMarkdownUnveil") != nil)
        // On the text's time: as long as a word's fade, along its curve.
        let timing = AssistantMarkdownReveal.Timing.wordByWord
        let sweep = AssistantRevealingMathImageView.sweep(timing: timing)
        #expect(sweep.duration == timing.duration)
        let leading = (sweep.values as? [[NSNumber]] ?? []).map { $0[0].doubleValue }
        #expect(leading.first == -Double(AssistantRevealingMathImageView.edgeWidth))
        #expect(leading.last == 1)
        #expect(leading == leading.sorted())
        // A quarter of the way in, the edge has covered what a word's
        // opacity has: the curve starts slowly.
        let quarter = Double(timing.alpha(elapsed: timing.duration / 4))
        let edge = Double(AssistantRevealingMathImageView.edgeWidth)
        #expect(abs(leading[5] - (-edge + (1 + edge) * quarter)) < 1e-9)
        #expect(mask.frame == view.glyphMask.bounds)
    }

    /// A part that is not text -- a code card, a table row, a list item --
    /// fades in once, under its block's key; a text view mounted with it
    /// leaves the text it starts with to that fade, and later text fades on
    /// its own.
    @Test
    func aBlockPartFadesOnceAndCarriesTheTextItAppearsWith() {
        #expect(AssistantMarkdownRevealOnAppear.appearsWithContainer(10, now: 10.05))
        #expect(!AssistantMarkdownRevealOnAppear.appearsWithContainer(10, now: 10.5))
        #expect(!AssistantMarkdownRevealOnAppear.appearsWithContainer(nil, now: 10))

        let scope = AssistantMarkdownRevealScope(startsInBaseline: false)
        let (covered, coordinator) = Self.mounted(
            "first words",
            scope: scope,
            containerStart: CACurrentMediaTime()
        )
        #expect(Self.runs(of: covered).isEmpty)
        // Mounted on its own, the same text fades.
        let (alone, _) = Self.mounted("first words", scope: AssistantMarkdownRevealScope(startsInBaseline: false))
        #expect(!Self.runs(of: alone).isEmpty)
        // Text that arrives later is its own.
        coordinator.revealAppended(NSRange(location: 5, length: 6), in: covered)
        #expect(!Self.runs(of: covered).isEmpty)

        // The part's key ends with a mark, so `item.1` is not `item.10`.
        #expect(scope.claimFirstAppearance(of: "part:b:item.1|", now: 10))
        #expect(scope.claimFirstAppearance(of: "part:b:item.10|", now: 10))
        #expect(!scope.claimFirstAppearance(of: "part:b:item.1|", now: 12))
    }

    /// Batches arrive faster than one spreads its words: a new batch's
    /// words start after the last word already fading, so no later word is
    /// ever darker than an earlier one, and the spread never ends more than
    /// a stagger after now (user, 2026-10-15).
    @Test
    func laterWordsNeverStartBeforeEarlierOnes() {
        let timing = AssistantMarkdownReveal.Timing.wordByWord
        let spread: [CFTimeInterval] = timing.starts(count: 3, at: 10, after: nil)
        let expected: [CFTimeInterval] = [10, 10 + 0.1 / 3, 10 + 0.2 / 3]
        #expect(zip(spread, expected).allSatisfy { abs($0 - $1) < 1e-9 })
        // The previous batch's last word starts at 10.05; this batch comes
        // at 10.03.
        let next: [CFTimeInterval] = timing.starts(count: 2, at: 10.03, after: 10.05)
        #expect(next.first == 10.05)
        #expect(next == next.sorted())
        let bound: CFTimeInterval = 10.03 + timing.stagger
        #expect((next.last ?? 0) <= bound)

        var last: CFTimeInterval?
        var all: [CFTimeInterval] = []
        for batch in 0..<40 {
            let now: CFTimeInterval = Double(batch) * 0.03
            let starts: [CFTimeInterval] = timing.starts(count: 3, at: now, after: last)
            all += starts
            last = starts.last
            let limit: CFTimeInterval = now + timing.stagger
            #expect((starts.last ?? 0) <= limit)
        }
        #expect(all == all.sorted())
    }

    /// Every part of the fade mode animates at one rate, 30 unless a
    /// measurement overrides it, and asks for exactly that rate: given a
    /// range the system picks any rate in it.
    @Test
    func theFadeModeAnimatesAtOneFixedRate() {
        let range = AssistantMarkdownReveal.frameRateRange
        #expect(AssistantMarkdownReveal.framesPerSecond == 30)
        #expect(range.minimum == 30 && range.maximum == 30 && range.preferred == 30)
    }

    /// Code appended to a live code block fades in word by word; the code
    /// it starts with, and code an edit replaced, do not.
    @Test
    func appendedCodeFadesWordByWord() {
        let timing = AssistantMarkdownReveal.Timing.wordByWord
        let state = AssistantCodeRevealText.RevealState()
        #expect(state.update(to: "let a = 1", timing: timing, now: 0).isEmpty)

        let runs = state.update(to: "let a = 1\nlet b = 2", timing: timing, now: 1)
        #expect(!runs.isEmpty)
        #expect(runs.first?.range.lowerBound == 9)
        #expect(runs.last?.range.upperBound == ("let a = 1\nlet b = 2" as NSString).length)
        // The batch's words start within the stagger.
        #expect(runs.first?.start == 1)
        #expect(runs.allSatisfy { $0.start < 1 + timing.stagger })

        // Still fading, then done.
        #expect(!state.update(to: "let a = 1\nlet b = 2", timing: timing, now: 1.2).isEmpty)
        #expect(state.update(to: "let a = 1\nlet b = 2", timing: timing, now: 2).isEmpty)

        // An edit is shown as is.
        _ = state.update(to: "let a = 1\nlet b = 2\nlet", timing: timing, now: 3)
        #expect(state.update(to: "let z = 0", timing: timing, now: 3.1).isEmpty)
    }

    /// The fading run is drawn lighter, the rest as plain text.
    @Test
    func aFadingRunOfCodeIsDrawnWithItsOpacity() throws {
        let timing = AssistantMarkdownReveal.Timing.wordByWord
        func ink(at elapsed: CFTimeInterval?) throws -> (left: Int, right: Int) {
            let runs: [AssistantCodeRevealText.RevealState.Run] = elapsed == nil
                ? [] : [.init(range: 5..<10, start: 0)]
            let view = AssistantCodeRevealText.text("MMMMMMMMMM", runs: runs)
                .font(.system(size: 20, design: .monospaced))
                .foregroundStyle(.black)
                .textRenderer(AssistantCodeRevealRenderer(now: elapsed ?? 0, timing: timing))
                .fixedSize()
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            let width = image.width, height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            var left = 0, right = 0
            for y in 0..<height {
                for x in 0..<width {
                    let alpha = Int(bytes[(y * width + x) * 4 + 3])
                    if x < width / 2 { left += alpha } else { right += alpha }
                }
            }
            return (left / 255, right / 255)
        }
        let plain = try ink(at: nil)
        let fading = try ink(at: 0.1)
        let done = try ink(at: 1)
        #expect(fading.left == plain.left)
        #expect(fading.right < plain.right / 2)
        #expect(done.right == plain.right)
    }

    /// An inline formula is an image attachment, which UIKit draws at full
    /// alpha whatever the context's is; in a run it fades all the same.
    @Test
    func anAttachmentInARunIsDrawnWithItsOpacity() throws {
        let square = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let attachment = NSTextAttachment()
        attachment.image = square
        attachment.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        let text = NSMutableAttributedString(attributedString: Self.text("MM"))
        text.append(NSAttributedString(attachment: attachment))
        let textView = AssistantMarkdownTextViewFactory.makeTextView(attributedText: text)
        let layoutManager = try #require(textView.layoutManager as? AssistantMarkdownRevealLayoutManager)
        textView.textContainer.size = CGSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textView.textContainer)
        let glyphs = layoutManager.glyphRange(for: textView.textContainer)
        let square2 = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: 2, length: 1),
            in: textView.textContainer
        )

        func ink(alpha: CGFloat?) -> Int {
            layoutManager.revealRuns = alpha.map {
                [.init(glyphs: NSRange(location: 2, length: 1), alpha: $0)]
            } ?? []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 40), format: format).image { _ in
                layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            }
            let data = image.cgImage!.dataProvider!.data! as Data
            let bytesPerRow = image.cgImage!.bytesPerRow
            var count = 0
            for y in 0..<40 {
                for x in Int(square2.minX + 2)..<min(200, Int(square2.maxX - 2))
                    where data[y * bytesPerRow + x * 4 + 3] > 20 {
                    count += 1
                }
            }
            return count
        }

        #expect(ink(alpha: nil) > 0)
        #expect(ink(alpha: 0) == 0)
        layoutManager.revealRuns = []
    }

    /// The layout manager draws a run with its opacity and every other glyph
    /// as before, each glyph once.
    @Test
    func aRunIsDrawnWithItsOpacity() throws {
        let textView = AssistantMarkdownTextViewFactory.makeTextView(
            attributedText: Self.text("MMMMMMMMMMWWWWWWWWWW")
        )
        let layoutManager = try #require(textView.layoutManager as? AssistantMarkdownRevealLayoutManager)
        textView.textContainer.size = CGSize(width: 1_000, height: CGFloat.greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textView.textContainer)
        let glyphs = layoutManager.glyphRange(for: textView.textContainer)
        let split = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: 0, length: 10),
            in: textView.textContainer
        ).maxX
        let size = CGSize(width: 400, height: 40)

        func ink(alpha: CGFloat?) -> (left: Int, right: Int) {
            layoutManager.revealRuns = alpha.map {
                [.init(glyphs: NSRange(location: 10, length: 10), alpha: $0)]
            } ?? []
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            }
            let data = image.cgImage!.dataProvider!.data! as Data
            let bytesPerRow = image.cgImage!.bytesPerRow
            var left = 0, right = 0
            for y in 0..<Int(size.height) {
                for x in 0..<Int(size.width) where data[y * bytesPerRow + x * 4 + 3] > 0 {
                    // Two points either side of the split are neither: anti-
                    // aliasing reaches across it.
                    if CGFloat(x) < split - 2 { left += 1 } else if CGFloat(x) > split + 2 { right += 1 }
                }
            }
            return (left, right)
        }

        let opaque = ink(alpha: nil)
        let hidden = ink(alpha: 0)
        let half = ink(alpha: 0.5)
        #expect(opaque.left > 0 && opaque.right > 0)
        #expect(hidden.left == opaque.left)
        #expect(hidden.right == 0)
        #expect(half.right > 0)
        layoutManager.revealRuns = []
    }
}
