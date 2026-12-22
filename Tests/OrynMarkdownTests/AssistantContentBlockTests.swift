import SwiftUI
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// Fences the app draws itself (`AssistantContentBlock`): when `parse` is
/// asked, what is shown for its answers, and that the view stays one view.
@MainActor
struct AssistantContentBlockTests {
    // MARK: What is shown

    private static func source(
        _ content: String,
        isComplete: Bool = false
    ) -> AssistantContentBlockSource {
        AssistantContentBlockSource(language: "poll", content: content, isComplete: isComplete)
    }

    /// Draws text that ends in "." and nothing else.
    private static func sentenceBlock(
        onParse: @escaping @MainActor (AssistantContentBlockSource) -> Void = { _ in }
    ) -> AssistantContentBlock {
        AssistantContentBlock("poll") { source -> String? in
            onParse(source)
            return source.content.hasSuffix(".") ? source.content : nil
        } content: { model, _ in
            Text(model)
        }
    }

    private static func name(_ presentation: AssistantContentBlockState.Presentation) -> String {
        switch presentation {
        case .content: "content"
        case .placeholder: "placeholder"
        case .code: "code"
        }
    }

    @Test func aBlockBeingWrittenIsNeverShownAsCode() {
        let state = AssistantContentBlockState()
        let block = Self.sentenceBlock()
        #expect(Self.name(state.presentation(of: Self.source("a"), in: block)) == "placeholder")
        #expect(Self.name(state.presentation(of: Self.source("a."), in: block)) == "content")
        // Does not parse again until it ends in a full stop.
        #expect(Self.name(state.presentation(of: Self.source("a. b"), in: block)) == "content")
        #expect(Self.name(state.presentation(of: Self.source("a. b."), in: block)) == "content")
    }

    /// The reopened answer only has the complete text, so that decides.
    @Test func aCompleteBlockThatDoesNotParseIsCode() {
        let block = Self.sentenceBlock()
        let streamed = AssistantContentBlockState()
        _ = streamed.presentation(of: Self.source("a."), in: block)
        let last = Self.source("a. b", isComplete: true)
        #expect(Self.name(streamed.presentation(of: last, in: block)) == "code")
        #expect(Self.name(AssistantContentBlockState().presentation(of: last, in: block)) == "code")
    }

    @Test func parseIsAskedOncePerChange() {
        var asked: [String] = []
        let state = AssistantContentBlockState()
        let block = Self.sentenceBlock { asked.append($0.content + ($0.isComplete ? "|" : "")) }
        for source in [
            Self.source("a"), Self.source("a"), Self.source("a."),
            Self.source("a."), Self.source("a.", isComplete: true),
            Self.source("a.", isComplete: true),
        ] {
            _ = state.presentation(of: source, in: block)
        }
        #expect(asked == ["a", "a.", "a.|"])
    }

    // MARK: What the stream hands over

    private static let answer = """
    结果如下：

    ```poll title
    一项
    ``两项``
    三项.
    ```

    后文。
    """

    /// A character at a time: the language is whole when the block appears
    /// and never changes, the content only grows, and it is closed once.
    @Test func theLanguageIsWholeWhenTheBlockAppears() throws {
        let session = AssistantStreamingMarkdownRenderSession(content: "", isFinal: false)
        var prefix = ""
        var owners = Set<ObjectIdentifier>()
        var contents: [String] = []
        var closed: [Bool] = []
        for character in Self.answer {
            prefix.append(character)
            session.update(content: prefix, isFinal: false)
            guard let code = session.renderBlocks.compactMap(\.stableCode).first else { continue }
            owners.insert(ObjectIdentifier(code))
            #expect(code.language == "poll")
            contents.append(code.code)
            closed.append(code.isClosed)
        }
        session.update(content: Self.answer, isFinal: true)
        let last = try #require(session.renderBlocks.compactMap(\.stableCode).first)
        owners.insert(ObjectIdentifier(last))
        #expect(owners.count == 1)
        #expect(contents.first == "一")
        #expect(zip(contents, contents.dropFirst()).allSatisfy { $1.hasPrefix($0) })
        #expect(last.code == "一项\n``两项``\n三项.")
        #expect(closed.first == false && closed.last == true)
        #expect(zip(closed, closed.dropFirst()).allSatisfy { !($0 && !$1) })
        let whole = try #require(zip(contents, closed).first { $1 }?.0)
        #expect(whole == last.code)
    }

    // MARK: The mounted view

    /// The answer in a window, updated the way a host updates it.
    private final class Host {
        /// Without a scene, which hostless tests do not have; the
        /// initializers that say so are deprecated.
        let window = (UIWindow.self as NSObject.Type).init() as! UIWindow
        private let controller: UIHostingController<AnyView>
        private let blocks: [AssistantContentBlock]

        init(blocks: [AssistantContentBlock]) {
            self.blocks = blocks
            controller = UIHostingController(rootView: AnyView(EmptyView()))
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
            window.rootViewController = controller
            window.isHidden = false
        }

        func show(_ content: String, isFinal: Bool) async {
            controller.rootView = AnyView(
                AssistantMarkdownDocumentTextView(
                    content: content,
                    isFinal: isFinal,
                    onVisibleContentReady: {}
                )
                .environment(\.assistantContentBlocks, blocks)
            )
            // The session prepares revisions off the main thread.
            for _ in 0..<4 {
                controller.view.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    /// Every view made for a block, and what each last drew.
    private final class Log {
        var parsed: [AssistantContentBlockSource] = []
        var viewCount = 0
        var drawn: [String] = []
    }

    private final class Identity {
        init(_ log: Log) { log.viewCount += 1 }
    }

    private struct Probe: View {
        let text: String
        let log: Log
        @State private var identity: Identity?

        var body: some View {
            Text(text)
                .onAppear { if identity == nil { identity = Identity(log) } }
                .onChange(of: text, initial: true) { log.drawn.append(text) }
        }
    }

    private static func lineBlock(_ language: String, _ log: Log) -> AssistantContentBlock {
        AssistantContentBlock(language) { source -> [String]? in
            log.parsed.append(source)
            // Only finished lines, as a host drawing rows would.
            var lines = source.content.components(separatedBy: "\n")
            if !source.isComplete { lines.removeLast() }
            return lines.isEmpty ? nil : lines
        } content: { lines, _ in
            Probe(text: lines.joined(separator: "/"), log: log)
        }
    }

    @Test func theViewIsOneViewFromItsFirstModelToTheEnd() async {
        let log = Log()
        let host = Host(blocks: [Self.lineBlock("POLL", log)])
        var prefix = ""
        for (index, character) in Self.answer.enumerated() {
            prefix.append(character)
            if index % 5 == 4 { await host.show(prefix, isFinal: false) }
        }
        await host.show(Self.answer, isFinal: true)

        #expect(log.viewCount == 1)
        #expect(log.drawn == ["一项", "一项/``两项``", "一项/``两项``/三项."])
        #expect(log.parsed.last == AssistantContentBlockSource(
            language: "poll", content: "一项\n``两项``\n三项.", isComplete: true
        ))
        #expect(log.parsed.filter(\.isComplete).count == 1)

        let reopened = Log()
        await Host(blocks: [Self.lineBlock("poll", reopened)]).show(Self.answer, isFinal: true)
        #expect(reopened.drawn == [log.drawn.last])
        #expect(reopened.parsed == [log.parsed.last])
    }

    /// The answer's last fence, closed or not when the answer ends.
    @Test(arguments: ["```poll\n一项\n二", "```poll\n一项\n二\n```"])
    func theEndOfTheAnswerCompletesTheBlock(_ markdown: String) async {
        let log = Log()
        let host = Host(blocks: [Self.lineBlock("poll", log)])
        await host.show(markdown, isFinal: false)
        #expect(log.parsed.last?.isComplete == markdown.hasSuffix("```"))
        await host.show(markdown, isFinal: true)
        #expect(log.parsed.last?.isComplete == true)
        #expect(log.drawn.last == "一项/二")
        #expect(log.viewCount == 1)
    }

    /// Inside a list item, where a block may be drawn by the document view.
    @Test func aFenceInsideAListItemIsRegisteredToo() async {
        let markdown = "1. 第一步\n\n   ```poll\n   一项\n   二项\n   ```\n\n2. 第二步"
        let log = Log()
        await Host(blocks: [Self.lineBlock("poll", log)]).show(markdown, isFinal: true)
        #expect(log.drawn == ["一项/二项"])

        let streamed = Log()
        let host = Host(blocks: [Self.lineBlock("poll", streamed)])
        for count in stride(from: 4, to: markdown.count, by: 4) {
            await host.show(String(markdown.prefix(count)), isFinal: false)
        }
        await host.show(markdown, isFinal: true)
        #expect(streamed.drawn.last == "一项/二项")
        #expect(streamed.parsed.last?.isComplete == true)
    }

    /// The parser reads ```` ```js ```` as javascript; both names answer.
    @Test func otherLanguagesAreNotAsked() async {
        let log = Log()
        let host = Host(blocks: [Self.lineBlock("poll", log), Self.lineBlock("py", log)])
        await host.show("```swift\nlet a = 1\n```\n\n```\n无语言\n```", isFinal: true)
        #expect(log.parsed.isEmpty)
        await Host(blocks: [Self.lineBlock("py", log)]).show("```py\nx\n```", isFinal: true)
        #expect(log.parsed.map(\.content) == ["x"])
    }
}
