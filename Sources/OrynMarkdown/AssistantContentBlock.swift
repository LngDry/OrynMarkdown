import SwiftUI

/// A fenced block the app draws itself: a chart, a map, a card.
///
/// Register the fence's language and the answer shows your view where it
/// would have shown a code block:
///
/// ```swift
/// extension AssistantContentBlock {
///     static let poll = AssistantContentBlock("poll") { source in
///         Poll(json: source.content)          // nil: cannot be drawn (yet)
///     } content: { poll, source in
///         PollCard(poll: poll)
///     }
/// }
///
/// AssistantMarkdownDocumentTextView(…)
///     .environment(\.assistantContentBlocks, [.poll])
/// ```
///
/// While the fence is being written, `parse` is given what has arrived so
/// far on every update. Return a model as soon as there is something to draw,
/// or wait for `source.isComplete`. Until the first model a card with only
/// the language's name holds the place; after it, an update that does not
/// parse keeps the last model. The view is one view from its first model to
/// the end of the answer, so its `@State` -- a selection, a sort order -- is
/// kept as more arrives.
///
/// Once the fence is complete only the complete text counts: if it does not
/// parse, the block is drawn as an ordinary code block, in a streamed answer
/// and a reopened one alike.
///
/// The content is data written by a model. The renderer never runs it, and
/// makes no request for it; what `content` does with it is the app's choice.
///
/// Keep a registration in a `static let`. One made anew in a view's `body`
/// works, but parses again on every update. Like the rest of the answer, the
/// view is laid out without animation.
public struct AssistantContentBlock {
    fileprivate typealias MakeView = @MainActor (AssistantContentBlockSource) -> AnyView

    fileprivate let id = UUID()
    fileprivate let languages: Set<String>
    /// The view for a source, with its parsed model inside; nil when the
    /// source does not parse.
    fileprivate let resolve: @MainActor (AssistantContentBlockSource) -> MakeView?

    /// - Parameters:
    ///   - languages: The words after the opening fence this block answers
    ///     to, in any letter case.
    ///   - parse: Turns the fence's content into what `content` draws, or
    ///     nil. Called on the main thread, once per change of the content.
    ///   - content: The view.
    public init<Model, Content: View>(
        _ languages: String...,
        parse: @escaping @MainActor (AssistantContentBlockSource) -> Model?,
        @ViewBuilder content: @escaping @MainActor (Model, AssistantContentBlockSource) -> Content
    ) {
        self.init(languages: languages, parse: parse, content: content)
    }

    /// The same, for languages listed elsewhere.
    public init<Model, Content: View>(
        languages: [String],
        parse: @escaping @MainActor (AssistantContentBlockSource) -> Model?,
        @ViewBuilder content: @escaping @MainActor (Model, AssistantContentBlockSource) -> Content
    ) {
        // The parser renames a few languages (`js`, `py`); a registration
        // answers to the name it will be asked for as well.
        self.languages = Set(languages.flatMap { language in
            let language = language.lowercased()
            let parsed = AssistantMarkdownCodeFenceScanner.language(from: "```" + language)
            return [language, language == "python3" ? "python" : parsed ?? language]
        })
        resolve = { source in
            guard let model = parse(source) else { return nil }
            return { AnyView(content(model, $0)) }
        }
    }
}

/// What a registered fence holds so far.
public nonisolated struct AssistantContentBlockSource: Equatable, Sendable {
    /// The language the model wrote after the fence; a few short names are
    /// spelled out (`py` is `python`).
    public let language: String
    /// The text between the fences, without them.
    public let content: String
    /// Whether that is all of it: the closing fence has arrived, something
    /// follows the block, or the answer is over.
    public let isComplete: Bool

    public init(language: String, content: String, isComplete: Bool) {
        self.language = language
        self.content = content
        self.isComplete = isComplete
    }
}

extension EnvironmentValues {
    /// The fence languages the app draws itself (`AssistantContentBlock`);
    /// none unless the app sets some. The first that names a language is
    /// used.
    @Entry public var assistantContentBlocks: [AssistantContentBlock] = []
}

/// What a registered fence shows now, and the last model that parsed.
@MainActor
final class AssistantContentBlockState {
    enum Presentation {
        case content(AnyView)
        /// Still being written, nothing parsed yet.
        case placeholder
        /// Complete and not drawable: the ordinary code block.
        case code
    }

    private var registrationID: UUID?
    private var source: AssistantContentBlockSource?
    private var makeView: AssistantContentBlock.MakeView?

    func presentation(
        of source: AssistantContentBlockSource,
        in block: AssistantContentBlock
    ) -> Presentation {
        if source != self.source || block.id != registrationID {
            let parsed = block.resolve(source)
            // A finished block shows what its whole text parses to, not what
            // part of it did: that is what the reopened answer shows.
            if parsed != nil || source.isComplete {
                makeView = parsed
            }
            self.source = source
            registrationID = block.id
        }
        if let makeView { return .content(makeView(source)) }
        return source.isComplete ? .code : .placeholder
    }
}

/// A fenced block: the app's own view when its language is registered, the
/// code block otherwise.
struct AssistantFencedBlockView: View {
    @Environment(\.assistantContentBlocks) private var contentBlocks

    let language: String?
    let code: String
    let isComplete: Bool

    var body: some View {
        if let language,
           let block = contentBlocks.first(where: {
               $0.languages.contains(language.lowercased())
           }) {
            AssistantContentBlockView(
                block: block,
                source: AssistantContentBlockSource(
                    language: language,
                    content: code,
                    isComplete: isComplete
                )
            )
        } else {
            AssistantCodeBlockView(language: language, code: code)
        }
    }
}

private struct AssistantContentBlockView: View {
    let block: AssistantContentBlock
    let source: AssistantContentBlockSource

    @State private var state = AssistantContentBlockState()

    var body: some View {
        switch state.presentation(of: source, in: block) {
        case .content(let view):
            view
                .frame(maxWidth: .infinity, alignment: .leading)
                .assistantMarkdownRevealsOnAppear("content")
        case .placeholder:
            AssistantContentBlockPlaceholderView(language: source.language)
        case .code:
            AssistantCodeBlockView(language: source.language, code: source.content)
        }
    }
}

/// A code card's header without its code, so a block that turns out not to
/// be drawable gains its code under the same header.
private struct AssistantContentBlockPlaceholderView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.assistantCodeBlockSurface) private var surface

    let language: String

    var body: some View {
        Text(AssistantCodeLanguageName.display(language))
            .font(.callout.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, AssistantMarkdownStyle.codeBlockHorizontalPadding)
            .padding(.top, AssistantMarkdownStyle.codeBlockTopPadding)
            .padding(.bottom, AssistantMarkdownStyle.codeBlockBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if let surface {
                    surface.makeBackground(AssistantMarkdownStyle.codeBlockCornerRadius)
                } else {
                    RoundedRectangle(
                        cornerRadius: AssistantMarkdownStyle.codeBlockCornerRadius,
                        style: .continuous
                    )
                    .fill(AssistantCodeBlockView.background(for: colorScheme))
                }
            }
            .assistantMarkdownRevealsOnAppear("code")
    }
}
