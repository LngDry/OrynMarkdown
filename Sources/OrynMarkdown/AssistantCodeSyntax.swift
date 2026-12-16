import Foundation
import SwiftUI

/// Syntax colours for fenced code (user, 12-09): a hand-written lexer, the
/// way highlight.js and Prism work, in Swift and for the common languages
/// only (`grammar(for:)`). It splits code into runs of one kind -- keyword,
/// string, comment... -- and the views colour those runs.
///
/// Only the colour changes: no weight, no italics. Every glyph keeps its
/// advance and every line its height, so a highlighted block lays out
/// exactly as the plain one did and the timeline's heights do not move.
///
/// A fence with no language, or one not listed, stays plain: nothing is
/// guessed. So does code past `maximumLength`.
@_spi(OrynHost) nonisolated public enum AssistantCodeSyntax {
    enum Kind: UInt8, Sendable, CaseIterable {
        case keyword, literal, string, comment, number, type, function
        /// The name a `func`, `class`, `def`... introduces, where it is
        /// defined; uses elsewhere are `function` or `type`.
        case definition
        case attribute, property, tag, variable
        case added, removed, meta
    }

    /// One run of `kind`, in UTF-16 offsets of the code.
    struct Token: Equatable, Sendable {
        let range: Range<Int>
        let kind: Kind
    }

    /// Longer code is left plain: about 1,000 lines of 50 characters.
    static let maximumLength = 50_000

    /// The runs of `code` in `language`, in order and not overlapping;
    /// empty for a language not listed or code past `maximumLength`.
    static func tokens(in code: String, language: String?) -> [Token] {
        guard let grammar = grammar(for: language) else { return [] }
        let units = Array(code.utf16)
        guard !units.isEmpty, units.count <= maximumLength else { return [] }
        var lexer = AssistantCodeLexer(units: units, grammar: grammar)
        return lexer.run()
    }

    /// The code as coloured text, or nil when nothing in it is coloured
    /// (the caller then keeps its plain `Text(verbatim:)`). Remembered for
    /// the same code, language and appearance.
    public static func attributedCode(
        _ code: String,
        language: String?,
        palette: AssistantCodePalette
    ) -> AttributedString? {
        guard let snapshot = snapshot(code, language: language, palette: palette),
              !snapshot.tokens.isEmpty else { return nil }
        return snapshot.attributed
    }

    /// Xcode's colours in the given appearance.
    public static func attributedCode(
        _ code: String,
        language: String?,
        dark: Bool
    ) -> AttributedString? {
        attributedCode(code, language: language, palette: dark ? .xcodeDark : .xcodeLight)
    }

    static func attributed(
        _ code: String,
        tokens: [Token],
        range: Range<Int>,
        dark: Bool
    ) -> AttributedString {
        attributed(code, tokens: tokens, range: range, palette: dark ? .xcodeDark : .xcodeLight)
    }

    /// One code lexed from the top: what a streaming view goes on from.
    nonisolated final class Snapshot: NSObject, @unchecked Sendable {
        let units: [UInt16]
        let tokens: [Token]
        let checkpoints: [AssistantCodeLexer.Checkpoint]
        let attributed: AttributedString

        init(
            units: [UInt16],
            tokens: [Token],
            checkpoints: [AssistantCodeLexer.Checkpoint],
            attributed: AttributedString
        ) {
            self.units = units
            self.tokens = tokens
            self.checkpoints = checkpoints
            self.attributed = attributed
        }
    }

    /// `code` lexed and coloured from the top, remembered; nil for a
    /// language not listed or code past `maximumLength`.
    static func snapshot(_ code: String, language: String?, palette: AssistantCodePalette) -> Snapshot? {
        guard let grammar = grammar(for: language) else { return nil }
        let key = "\(palette.rawValue)\u{1}\(language ?? "")\u{1}\(code)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let units = Array(code.utf16)
        guard units.count <= maximumLength else { return nil }
        var lexer = AssistantCodeLexer(units: units, grammar: grammar)
        lexer.run()
        let snapshot = Snapshot(
            units: units,
            tokens: lexer.tokens,
            checkpoints: lexer.checkpoints,
            attributed: attributed(code, tokens: lexer.tokens, range: 0..<units.count, palette: palette)
        )
        cache.setObject(snapshot, forKey: key, cost: units.count * 8)
        return snapshot
    }

    /// `range` of `code` (UTF-16 offsets) with `tokens` coloured; the rest
    /// carries no colour, so it takes the text's own.
    static func attributed(
        _ code: String,
        tokens: [Token],
        range: Range<Int>,
        palette: AssistantCodePalette
    ) -> AttributedString {
        let source = code as NSString
        var result = AttributedString()
        var cursor = range.lowerBound
        func plain(_ upper: Int) {
            guard upper > cursor else { return }
            result += AttributedString(source.substring(
                with: NSRange(location: cursor, length: upper - cursor)
            ))
            cursor = upper
        }
        // The first token that ends after the range starts.
        var low = 0, high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].range.upperBound <= range.lowerBound {
                low = middle + 1
            } else {
                high = middle
            }
        }
        for token in tokens[low...] {
            guard token.range.lowerBound < range.upperBound else { break }
            let start = max(token.range.lowerBound, range.lowerBound)
            let end = min(token.range.upperBound, range.upperBound)
            let color = AssistantCodeSyntaxPalette.color(token.kind, palette: palette)
            plain(start)
            var piece = AttributedString(source.substring(
                with: NSRange(location: start, length: end - start)
            ))
            piece.swiftUI.foregroundColor = color
            result += piece
            cursor = end
        }
        plain(range.upperBound)
        return result
    }

    /// NSCache is safe to use from any thread.
    nonisolated(unsafe) private static let cache: NSCache<NSString, Snapshot> = {
        let cache = NSCache<NSString, Snapshot>()
        cache.countLimit = 256
        cache.totalCostLimit = 8 * 1_048_576
        return cache
    }()
}

/// Syntax colours for code that grows while an answer streams: each update
/// lexes again only from the last line it had (`AssistantCodeLexer.Checkpoint`)
/// and colours only what follows, so the cost of an update follows what
/// arrived, not the block's length. A code view keeps one in `@State`;
/// the code it starts with, or any code that does not extend the last,
/// comes whole from `AssistantCodeSyntax.snapshot`. The result is the same
/// as colouring the code from the top (`AssistantCodeSyntaxTests`).
@MainActor
final class AssistantCodeSyntaxStream {
    private var code: String?
    private var codeUTF8Count = 0
    private var language: String?
    private var palette = AssistantCodePalette.xcodeLight
    private var grammar: AssistantCodeGrammar?
    private var units: [UInt16] = []
    private var tokens: [AssistantCodeSyntax.Token] = []
    private var checkpoints: [AssistantCodeLexer.Checkpoint] = []
    /// The last checkpoint at or before the code's last line start: where
    /// the next update lexes from.
    private var resume: AssistantCodeLexer.Checkpoint?
    /// The coloured code before `resume`, kept between updates; nil until
    /// the first update that extends the code.
    private var head: AttributedString?
    private var headEnd = 0
    private var whole = AttributedString()

    /// The code in syntax colours, or nil when nothing in it is coloured.
    func update(code: String, language: String?, palette: AssistantCodePalette) -> AttributedString? {
        if code == self.code, language == self.language, palette == self.palette {
            return colored
        }
        if let previous = self.code, language == self.language, palette == self.palette,
           let grammar, let resume,
           code.utf8.count > codeUTF8Count, code.utf8.starts(with: previous.utf8) {
            extend(to: code, grammar: grammar, from: resume)
        } else {
            start(code: code, language: language, palette: palette)
        }
        return colored
    }

    /// Xcode's colours in the given appearance.
    func update(code: String, language: String?, dark: Bool) -> AttributedString? {
        update(code: code, language: language, palette: dark ? .xcodeDark : .xcodeLight)
    }

    /// `range` of the code last given, coloured: a fading run of it, or
    /// what comes before the first one (`AssistantCodeRevealText`).
    func attributed(in range: Range<Int>) -> AttributedString {
        guard let code, !range.isEmpty else { return AttributedString() }
        if let head {
            // Past the head: coloured from the tokens, as long as the range.
            if range.lowerBound >= headEnd {
                return AssistantCodeSyntax.attributed(code, tokens: tokens, range: range, palette: palette)
            }
            if range.lowerBound == 0, range.upperBound >= headEnd {
                return head + AssistantCodeSyntax.attributed(
                    code, tokens: tokens, range: headEnd..<range.upperBound, palette: palette
                )
            }
        }
        // Inside what is already coloured: cut it out.
        let view = whole.utf16
        let start = view.index(view.startIndex, offsetBy: range.lowerBound)
        let end = view.index(start, offsetBy: range.count)
        return AttributedString(whole[start..<end])
    }

    private var colored: AttributedString? {
        grammar == nil || tokens.isEmpty ? nil : whole
    }

    private func start(code: String, language: String?, palette: AssistantCodePalette) {
        self.code = code
        codeUTF8Count = code.utf8.count
        self.language = language
        self.palette = palette
        head = nil
        headEnd = 0
        guard let snapshot = AssistantCodeSyntax.snapshot(code, language: language, palette: palette) else {
            grammar = nil
            units = []
            tokens = []
            checkpoints = []
            resume = nil
            whole = AttributedString()
            return
        }
        grammar = AssistantCodeSyntax.grammar(for: language)
        units = snapshot.units
        tokens = snapshot.tokens
        checkpoints = snapshot.checkpoints
        whole = snapshot.attributed
        resume = Self.resumePoint(checkpoints, units)
    }

    private func extend(to code: String, grammar: AssistantCodeGrammar, from resume: AssistantCodeLexer.Checkpoint) {
        let added = code[code.utf8.index(code.utf8.startIndex, offsetBy: codeUTF8Count)...]
        guard units.count + added.utf16.count <= AssistantCodeSyntax.maximumLength else {
            start(code: code, language: language, palette: palette)
            return
        }
        // The colours before the resume point stay as they were.
        if head == nil || headEnd != resume.offset {
            head = headEnd == 0 && resume.offset == 0 ? AttributedString() : attributed(in: 0..<resume.offset)
            headEnd = resume.offset
        }
        units.append(contentsOf: added.utf16)
        var lexer = AssistantCodeLexer(
            units: units,
            grammar: grammar,
            resumingAt: resume,
            tokens: tokens,
            checkpoints: checkpoints
        )
        lexer.run()
        self.code = code
        codeUTF8Count = code.utf8.count
        tokens = lexer.tokens
        checkpoints = lexer.checkpoints
        let tail = AssistantCodeSyntax.attributed(
            code, tokens: tokens, range: headEnd..<units.count, palette: palette
        )
        whole = (head ?? AttributedString()) + tail
        // Move the head up to the new resume point.
        let next = Self.resumePoint(checkpoints, units)
        if let next, next.offset > headEnd, let head {
            self.head = head + AssistantCodeSyntax.attributed(
                code, tokens: tokens, range: headEnd..<next.offset, palette: palette
            )
            headEnd = next.offset
        }
        self.resume = next
    }

    /// The last checkpoint at or before the start of the code's last line.
    static func resumePoint(
        _ checkpoints: [AssistantCodeLexer.Checkpoint],
        _ units: [UInt16]
    ) -> AssistantCodeLexer.Checkpoint? {
        var lineStart = units.count
        while lineStart > 0, units[lineStart - 1] != 0x0A { lineStart -= 1 }
        return checkpoints.last { $0.offset <= lineStart }
    }
}

/// Which colours a code block draws in (user, 12-11): Xcode's default
/// themes, following the appearance, or Cyberpunk, an Xcode port of the
/// "1984 - Cyberpunk" theme by juanmnl (https://github.com/juanmnl/vs-1984,
/// MIT; see THIRD_PARTY_NOTICES.md), which is dark only and brings its
/// own navy card in either appearance. The names say which look a theme
/// approximates; none is affiliated with Apple or GitHub. GitHub (Light / Dark Dimmed), added
/// the same day, follows the appearance on the block's glass. (Catppuccin
/// and Rosé Pine were tried on the phone that day and dropped.)
nonisolated public enum AssistantCodeTheme: String, CaseIterable, Sendable {
    case xcode
    case cyberpunk
    case github

    /// The card's own fill, where the theme has one; nil keeps the
    /// block's surface.
    public func cardBackground(dark: Bool) -> Color? {
        switch self {
        case .xcode, .github: nil
        case .cyberpunk: AssistantCodeSyntaxPalette.p3(0x0D0F2F)
        }
    }

    /// The code's uncoloured text, where the theme sets it.
    public func plainText(dark: Bool) -> Color? {
        switch self {
        case .xcode: nil
        case .cyberpunk: AssistantCodeSyntaxPalette.p3(0xF1F1F1)
        case .github: AssistantCodeSyntaxPalette.sRGB(dark ? 0xADBAC7 : 0x1F2328)
        }
    }

    /// A theme drawn on its own dark card reads the rest of the block (the
    /// header, the reader) in the dark appearance.
    public var forcesDarkAppearance: Bool { self == .cyberpunk }
}

/// One set of colours: a theme in one appearance.
@_spi(OrynHost) nonisolated public enum AssistantCodePalette: Int, Sendable {
    case xcodeLight
    case xcodeDark
    case cyberpunk
    case githubLight
    case githubDark

    public init(theme: AssistantCodeTheme, dark: Bool) {
        switch theme {
        case .xcode: self = dark ? .xcodeDark : .xcodeLight
        case .cyberpunk: self = .cyberpunk
        case .github: self = dark ? .githubDark : .githubLight
        }
    }
}

/// The colours of each kind: Xcode's default light and dark themes, the
/// look an iPhone user already reads code in. (12-09 the user compared
/// three Oryn-toned sets on the phone -- ink, ink with keywords, muted --
/// and kept these for now.) Cyberpunk's are its OKLCH values converted to
/// Display P3; diff lines, which it does not colour, take its green
/// caret, pink and lavender.
nonisolated enum AssistantCodeSyntaxPalette {
    static func color(_ kind: AssistantCodeSyntax.Kind, palette: AssistantCodePalette) -> Color {
        switch palette {
        case .xcodeLight: sRGB(lightHex(kind))
        case .xcodeDark: sRGB(darkHex(kind))
        case .cyberpunk: p3(cyberpunkHex(kind))
        case .githubLight: sRGB(githubLightHex(kind))
        case .githubDark: sRGB(githubDarkHex(kind))
        }
    }

    static func color(_ kind: AssistantCodeSyntax.Kind, dark: Bool) -> Color {
        color(kind, palette: dark ? .xcodeDark : .xcodeLight)
    }

    static func sRGB(_ hex: Int) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    static func p3(_ hex: Int) -> Color {
        Color(
            .displayP3,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    private static func lightHex(_ kind: AssistantCodeSyntax.Kind) -> Int {
        switch kind {
        case .keyword, .literal: 0x9B2393
        case .string: 0xC41A16
        case .comment: 0x5D6C79
        case .number: 0x1C00CF
        case .type, .tag: 0x3900A0
        case .function: 0x326D74
        case .definition: 0x0F68A0
        case .attribute: 0x815F03
        case .property, .variable: 0x0F68A0
        case .added: 0x1A7F37
        case .removed: 0xCF222E
        case .meta: 0x8250DF
        }
    }

    private static func darkHex(_ kind: AssistantCodeSyntax.Kind) -> Int {
        switch kind {
        case .keyword, .literal: 0xFF7AB2
        case .string: 0xFF8170
        case .comment: 0x7F8C98
        case .number: 0xD9C97C
        case .type, .tag: 0xDABAFF
        case .function: 0x67B7A4
        case .definition: 0x41A1C0
        case .attribute: 0xCC9768
        case .property, .variable: 0x4EB0CC
        case .added: 0x3FB950
        case .removed: 0xF85149
        case .meta: 0xD2A8FF
        }
    }

    /// Cyberpunk: keyword, number and declarations pink; strings violet;
    /// types blue; attributes, properties and variables lavender; calls
    /// near-white; comments grey.
    private static func cyberpunkHex(_ kind: AssistantCodeSyntax.Kind) -> Int {
        switch kind {
        case .keyword, .literal, .number, .definition: 0xEA39AC
        case .string: 0xD286F5
        case .comment: 0x666B75
        case .type, .tag: 0x69BBF9
        case .function: 0xFCFCFC
        case .attribute, .property, .variable: 0x98A1F8
        case .added: 0xC0F176
        case .removed: 0xEA39AC
        case .meta: 0x98A1F8
        }
    }

    /// GitHub Light (Primer): keywords red, strings navy, constants blue,
    /// functions purple, types orange, tags green.
    private static func githubLightHex(_ kind: AssistantCodeSyntax.Kind) -> Int {
        switch kind {
        case .keyword: 0xCF222E
        case .literal, .number, .property, .variable: 0x0550AE
        case .string: 0x0A3069
        case .comment: 0x6E7781
        case .type, .attribute: 0x953800
        case .function, .definition, .meta: 0x8250DF
        case .tag, .added: 0x116329
        case .removed: 0x82071E
        }
    }

    /// GitHub Dark Dimmed.
    private static func githubDarkHex(_ kind: AssistantCodeSyntax.Kind) -> Int {
        switch kind {
        case .keyword, .removed: 0xF47067
        case .literal, .number, .property, .variable: 0x6CB6FF
        case .string: 0x96D0FF
        case .comment: 0x768390
        case .type, .attribute: 0xF69D50
        case .function, .definition, .meta: 0xDCBDFB
        case .tag, .added: 0x8DDB8C
        }
    }
}

// MARK: - Grammars

/// What the lexer looks for in one language family.
nonisolated struct AssistantCodeGrammar: Sendable {
    enum Mode: Sendable { case code, json, yaml, markup, css, diff }

    var mode = Mode.code
    var keywords: Set<String> = []
    var literals: Set<String> = []
    var builtinTypes: Set<String> = []
    /// Keywords whose next identifier is the name of a function or a type.
    var functionDeclarations: Set<String> = []
    var typeDeclarations: Set<String> = []
    var lineComments: [String] = []
    var blockComments: [(open: String, close: String)] = []
    /// Single-line strings with backslash escapes.
    var quotes: Set<UInt16> = [0x22]
    /// `'` is a character literal (C, Rust...): a string only when it
    /// closes within a few characters, so a Rust lifetime is not one.
    var singleQuoteIsCharacter = false
    /// Strings that may span lines: `"""`, `'''`, a backtick template.
    var multilineStrings: [String] = []
    var caseInsensitiveKeywords = false
    var capitalizedAreTypes = true
    var callsAreFunctions = true
    /// `@name`: a decorator or annotation (`attribute`), or in
    /// Objective-C a keyword (`@interface`).
    var atWords: AssistantCodeSyntax.Kind? = nil
    /// `#name`: Swift's `#if`, C's `#include`.
    var hashDirectives = false
    /// `#` starts a comment only at the start of a word (shell, YAML).
    var hashCommentNeedsWordStart = false
    /// `$name`, `${...}`: shell variables.
    var dollarVariables = false
    /// `name!`: a Rust macro call.
    var bangMacros = false
    /// `#[...]`: a Rust attribute.
    var bracketAttributes = false
    var identifierExtras: Set<UInt16> = []
}

nonisolated extension AssistantCodeSyntax {
    static func grammar(for language: String?) -> AssistantCodeGrammar? {
        guard let language else { return nil }
        let name = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch name {
        case "swift": return Grammars.swift
        case "python", "py", "python3", "ipython", "pyw": return Grammars.python
        case "javascript", "js", "mjs", "cjs", "jsx", "node": return Grammars.javascript
        case "typescript", "ts", "tsx", "mts", "cts": return Grammars.typescript
        case "json", "jsonc", "json5", "geojson": return Grammars.json
        case "bash", "sh", "shell", "zsh", "console", "shell-session", "ksh": return Grammars.shell
        case "c", "h": return Grammars.c
        case "cpp", "c++", "cc", "cxx", "hpp", "hxx", "hh": return Grammars.cpp
        case "objc", "objective-c", "objectivec", "objective-cpp", "objc++", "m", "mm":
            return Grammars.objectiveC
        case "java": return Grammars.java
        case "kotlin", "kt", "kts": return Grammars.kotlin
        case "go", "golang": return Grammars.go
        case "rust", "rs": return Grammars.rust
        case "html", "htm", "xhtml", "xml", "svg", "plist", "xaml", "vue": return Grammars.markup
        case "css", "scss", "less", "sass": return Grammars.css
        case "sql", "mysql", "postgresql", "postgres", "psql", "sqlite", "plsql", "tsql":
            return Grammars.sql
        case "yaml", "yml": return Grammars.yaml
        case "diff", "patch", "udiff": return Grammars.diff
        default: return nil
        }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    nonisolated private enum Grammars {
        static let swift = AssistantCodeGrammar(
            keywords: words("""
                associatedtype class deinit enum extension fileprivate func import init inout \
                internal let open operator private precedencegroup protocol public rethrows \
                static struct subscript typealias var break case catch continue default defer \
                do else fallthrough for guard if in repeat return throw switch where while as is \
                try await async throws some any actor nonisolated isolated mutating nonmutating \
                override final lazy weak unowned required convenience dynamic indirect optional \
                get set willSet didSet consuming borrowing sending package macro then
                """),
            literals: words("true false nil self Self super"),
            functionDeclarations: ["func"],
            typeDeclarations: words("class struct enum protocol extension actor typealias associatedtype"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            multilineStrings: ["\"\"\""],
            atWords: .attribute,
            hashDirectives: true
        )

        static let python = AssistantCodeGrammar(
            keywords: words("""
                and as assert async await break class continue def del elif else except finally \
                for from global if import in is lambda nonlocal not or pass raise return try \
                while with yield match case
                """),
            literals: words("True False None self cls"),
            builtinTypes: words("int float str bool list dict set tuple bytes object complex frozenset"),
            functionDeclarations: ["def"],
            typeDeclarations: ["class"],
            lineComments: ["#"],
            quotes: [0x22, 0x27],
            multilineStrings: ["\"\"\"", "'''"],
            atWords: .attribute
        )

        private static let javascriptKeywords = words("""
            break case catch class const continue debugger default delete do else export \
            extends finally for function if import in instanceof let new return super switch \
            throw try typeof var void while with yield async await of static get set from as
            """)

        static let javascript = AssistantCodeGrammar(
            keywords: javascriptKeywords,
            literals: words("true false null undefined this NaN Infinity"),
            functionDeclarations: ["function"],
            typeDeclarations: ["class"],
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            multilineStrings: ["`"],
            atWords: .attribute,
            identifierExtras: [0x24]
        )

        static let typescript: AssistantCodeGrammar = {
            var grammar = javascript
            grammar.keywords.formUnion(words("""
                interface type enum implements namespace declare readonly abstract private \
                protected public keyof infer is satisfies module override
                """))
            grammar.builtinTypes = words("string number boolean any unknown never void object symbol bigint")
            grammar.typeDeclarations.formUnion(["interface", "type", "enum"])
            return grammar
        }()

        static let json = AssistantCodeGrammar(
            mode: .json,
            literals: words("true false null"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            capitalizedAreTypes: false,
            callsAreFunctions: false
        )

        static let shell = AssistantCodeGrammar(
            keywords: words("""
                if then else elif fi for while until do done case esac in function select \
                return break continue local export readonly declare unset shift source alias \
                set trap exit eval exec
                """),
            literals: words("true false"),
            functionDeclarations: ["function"],
            lineComments: ["#"],
            quotes: [0x22, 0x27],
            capitalizedAreTypes: false,
            callsAreFunctions: false,
            hashCommentNeedsWordStart: true,
            dollarVariables: true,
            identifierExtras: [0x2D]
        )

        private static let cKeywords = words("""
            auto break case char const continue default do double else enum extern float for \
            goto if inline int long register restrict return short signed sizeof static struct \
            switch typedef union unsigned void volatile while _Bool bool
            """)

        static let c = AssistantCodeGrammar(
            keywords: cKeywords,
            literals: words("true false NULL"),
            typeDeclarations: words("struct enum union"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            singleQuoteIsCharacter: true,
            hashDirectives: true
        )

        static let cpp: AssistantCodeGrammar = {
            var grammar = c
            grammar.keywords.formUnion(words("""
                alignas alignof and asm catch class constexpr consteval constinit const_cast \
                co_await co_return co_yield decltype delete dynamic_cast explicit export friend \
                mutable namespace new noexcept not operator or private protected public \
                reinterpret_cast requires static_assert static_cast template thread_local throw \
                try typeid typename using virtual xor override final concept
                """))
            grammar.literals.formUnion(["nullptr", "this"])
            grammar.typeDeclarations.formUnion(["class", "namespace"])
            return grammar
        }()

        static let objectiveC: AssistantCodeGrammar = {
            var grammar = cpp
            grammar.keywords.formUnion(words("id instancetype nonatomic atomic strong copy assign readonly readwrite nullable nonnull"))
            grammar.literals.formUnion(words("nil Nil YES NO self super"))
            grammar.atWords = .keyword
            return grammar
        }()

        static let java = AssistantCodeGrammar(
            keywords: words("""
                abstract assert boolean break byte case catch char class const continue default \
                do double else enum extends final finally float for goto if implements import \
                instanceof int interface long native new package private protected public return \
                short static strictfp super switch synchronized throw throws transient try void \
                volatile while var record sealed permits yield
                """),
            literals: words("true false null this super"),
            typeDeclarations: words("class interface enum record"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            singleQuoteIsCharacter: true,
            multilineStrings: ["\"\"\""],
            atWords: .attribute
        )

        static let kotlin = AssistantCodeGrammar(
            keywords: words("""
                as break class continue do else for fun if in interface is object package return \
                throw try typealias typeof val var when while by catch constructor finally get \
                import init set where abstract annotation companion const crossinline data enum \
                expect actual external final infix inline inner internal lateinit noinline open \
                operator out override private protected public reified sealed suspend tailrec \
                vararg value
                """),
            literals: words("true false null this super"),
            functionDeclarations: ["fun"],
            typeDeclarations: words("class interface object typealias"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            singleQuoteIsCharacter: true,
            multilineStrings: ["\"\"\""],
            atWords: .attribute
        )

        static let go = AssistantCodeGrammar(
            keywords: words("""
                break case chan const continue default defer else fallthrough for func go goto \
                if import interface map package range return select struct switch type var
                """),
            literals: words("true false nil iota"),
            builtinTypes: words("""
                bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 \
                rune string uint uint8 uint16 uint32 uint64 uintptr any
                """),
            functionDeclarations: ["func"],
            typeDeclarations: ["type"],
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            singleQuoteIsCharacter: true,
            multilineStrings: ["`"]
        )

        static let rust = AssistantCodeGrammar(
            keywords: words("""
                as async await break const continue crate dyn else enum extern fn for if impl in \
                let loop match mod move mut pub ref return static struct super trait type unsafe \
                use where while union macro_rules
                """),
            literals: words("true false self Self"),
            builtinTypes: words("""
                i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str
                """),
            functionDeclarations: ["fn"],
            typeDeclarations: words("struct enum trait type union"),
            lineComments: ["//"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            singleQuoteIsCharacter: true,
            bangMacros: true,
            bracketAttributes: true
        )

        static let markup = AssistantCodeGrammar(mode: .markup, capitalizedAreTypes: false, callsAreFunctions: false)

        static let css = AssistantCodeGrammar(
            mode: .css,
            keywords: ["!important"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            capitalizedAreTypes: false,
            identifierExtras: [0x2D]
        )

        static let sql = AssistantCodeGrammar(
            keywords: words("""
                select from where insert into values update set delete create table drop alter \
                add column primary key foreign references index view join inner left right outer \
                full cross on as and or not is in exists between like ilike limit offset order by \
                group having distinct union all case when then else end begin commit rollback \
                transaction with returning default unique check constraint if replace asc desc \
                database schema grant revoke truncate natural using over partition window cascade
                """),
            literals: words("true false null"),
            builtinTypes: words("""
                int integer bigint smallint tinyint decimal numeric real float double varchar \
                char text boolean bool date time timestamp timestamptz datetime interval blob \
                json jsonb uuid serial bigserial
                """),
            lineComments: ["--"],
            blockComments: [("/*", "*/")],
            quotes: [0x22, 0x27],
            caseInsensitiveKeywords: true,
            capitalizedAreTypes: false
        )

        static let yaml = AssistantCodeGrammar(
            mode: .yaml,
            literals: words("true false null yes no on off True False Null Yes No"),
            lineComments: ["#"],
            quotes: [0x22, 0x27],
            capitalizedAreTypes: false,
            callsAreFunctions: false,
            hashCommentNeedsWordStart: true
        )

        static let diff = AssistantCodeGrammar(mode: .diff)
    }
}

// MARK: - Lexer

/// One pass over the code's UTF-16 units. Token edges fall only next to
/// ASCII characters (a quote, a newline, an operator) or around a whole
/// identifier, and any unit from U+0080 up counts as part of an identifier,
/// so no edge ever splits a surrogate pair.
nonisolated struct AssistantCodeLexer {
    /// A line start the lexer reached outside any token, with all it knew
    /// there. Lexing on from it gives the same tokens as lexing from the
    /// top: no token crosses it, and nothing before it looks past the line
    /// break in front of it (only multi-line comments and strings span
    /// lines, and a line start inside one is never a checkpoint). So code
    /// that grows while an answer streams is lexed again only from its last
    /// line (`AssistantCodeSyntaxStream`).
    struct Checkpoint: Equatable, Sendable {
        let offset: Int
        /// Tokens before `offset`; they all end before it.
        let tokenCount: Int
        let pendingDeclaration: AssistantCodeSyntax.Kind?
        let braceDepth: Int
    }

    let units: [UInt16]
    let grammar: AssistantCodeGrammar
    private(set) var tokens: [AssistantCodeSyntax.Token] = []
    private(set) var checkpoints: [Checkpoint] = []
    private var index = 0
    /// The last keyword was `func`, `class`...: the next identifier names one.
    private var pendingDeclaration: AssistantCodeSyntax.Kind?
    private var braceDepth = 0

    init(units: [UInt16], grammar: AssistantCodeGrammar) {
        self.units = units
        self.grammar = grammar
    }

    /// Lexing that goes on from `checkpoint`, one of `checkpoints` from a
    /// run over code these units extend, with that run's tokens and
    /// checkpoints before it.
    init(
        units: [UInt16],
        grammar: AssistantCodeGrammar,
        resumingAt checkpoint: Checkpoint,
        tokens: [AssistantCodeSyntax.Token],
        checkpoints: [Checkpoint]
    ) {
        self.units = units
        self.grammar = grammar
        self.tokens = Array(tokens.prefix(checkpoint.tokenCount))
        self.checkpoints = checkpoints.filter { $0.offset < checkpoint.offset }
        index = checkpoint.offset
        pendingDeclaration = checkpoint.pendingDeclaration
        braceDepth = checkpoint.braceDepth
    }

    @discardableResult
    mutating func run() -> [AssistantCodeSyntax.Token] {
        switch grammar.mode {
        case .diff: scanDiff()
        case .markup: scanMarkup()
        default: scanCode()
        }
        return tokens
    }

    /// Records a checkpoint when `index` starts a line, once per line.
    /// True when it did: the caller is at a fresh line start.
    @discardableResult
    private mutating func markLineStart() -> Bool {
        guard index == 0 || units[index - 1] == Self.newline else { return false }
        if let last = checkpoints.last, last.offset >= index { return false }
        checkpoints.append(Checkpoint(
            offset: index,
            tokenCount: tokens.count,
            pendingDeclaration: pendingDeclaration,
            braceDepth: braceDepth
        ))
        return true
    }

    // MARK: Characters

    private static let newline: UInt16 = 0x0A
    private static let backslash: UInt16 = 0x5C

    private func unit(_ at: Int) -> UInt16? {
        at < units.count ? units[at] : nil
    }

    private static func isLetter(_ u: UInt16) -> Bool {
        (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F || u >= 0x80
    }

    private static func isDigit(_ u: UInt16) -> Bool { u >= 0x30 && u <= 0x39 }

    private static func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 || u == 0x0D }

    private func isIdentifierPart(_ u: UInt16) -> Bool {
        Self.isLetter(u) || Self.isDigit(u) || grammar.identifierExtras.contains(u)
    }

    private func isIdentifierStart(_ u: UInt16) -> Bool {
        Self.isLetter(u) || (grammar.identifierExtras.contains(u) && u != 0x2D)
    }

    private func matches(_ text: String, at position: Int) -> Bool {
        var offset = position
        for u in text.utf16 {
            guard offset < units.count, units[offset] == u else { return false }
            offset += 1
        }
        return true
    }

    /// Whether `position` starts a word: the line's start or after a space.
    private func isWordStart(_ position: Int) -> Bool {
        guard position > 0 else { return true }
        let previous = units[position - 1]
        return Self.isSpace(previous) || previous == Self.newline
    }

    private func endOfLine(from position: Int) -> Int {
        var end = position
        while end < units.count, units[end] != Self.newline { end += 1 }
        return end
    }

    private func word(_ range: Range<Int>) -> String {
        String(decoding: units[range], as: UTF16.self)
    }

    private mutating func add(_ range: Range<Int>, _ kind: AssistantCodeSyntax.Kind) {
        guard !range.isEmpty else { return }
        if let last = tokens.last, last.kind == kind, last.range.upperBound == range.lowerBound {
            tokens[tokens.count - 1] = .init(range: last.range.lowerBound..<range.upperBound, kind: kind)
        } else {
            tokens.append(.init(range: range, kind: kind))
        }
    }

    // MARK: Code

    private mutating func scanCode() {
        while index < units.count {
            if markLineStart(), grammar.mode == .yaml {
                scanYAMLKey()
                guard index < units.count else { break }
            }
            let u = units[index]
            if u == Self.newline {
                index += 1
                continue
            }
            if scanComment() || scanString() { continue }
            if Self.isDigit(u) {
                scanNumber()
                continue
            }
            if isIdentifierStart(u) {
                scanIdentifier()
                continue
            }
            if scanSigil(u) { continue }
            if grammar.mode == .css {
                if u == 0x7B { braceDepth += 1 }
                if u == 0x7D { braceDepth = max(0, braceDepth - 1) }
            }
            // `func (r *T) Name`, `fun <T> name`: punctuation before the
            // name means the next identifier is not the one declared.
            if !Self.isSpace(u) { pendingDeclaration = nil }
            index += 1
        }
    }

    private mutating func scanComment() -> Bool {
        for marker in grammar.lineComments where matches(marker, at: index) {
            if marker == "#", grammar.hashCommentNeedsWordStart, !isWordStart(index) { continue }
            let end = endOfLine(from: index)
            add(index..<end, .comment)
            index = end
            return true
        }
        for pair in grammar.blockComments where matches(pair.open, at: index) {
            var end = index + pair.open.utf16.count
            while end < units.count, !matches(pair.close, at: end) { end += 1 }
            end = min(units.count, end + pair.close.utf16.count)
            add(index..<end, .comment)
            index = end
            return true
        }
        return false
    }

    private mutating func scanString() -> Bool {
        for delimiter in grammar.multilineStrings where matches(delimiter, at: index) {
            let length = delimiter.utf16.count
            var end = index + length
            while end < units.count, !matches(delimiter, at: end) {
                end += units[end] == Self.backslash ? 2 : 1
            }
            end = min(units.count, end + length)
            emitString(index..<end)
            index = end
            return true
        }
        let u = units[index]
        guard grammar.quotes.contains(u) else { return false }
        if u == 0x27, grammar.singleQuoteIsCharacter {
            // 'a', '\n', '\u{1F600}': closes within a few characters.
            var end = index + 1
            while end < units.count, end - index <= 12, units[end] != 0x27, units[end] != Self.newline {
                end += units[end] == Self.backslash ? 2 : 1
            }
            guard end < units.count, units[end] == 0x27, end - index <= (units[index + 1] == Self.backslash ? 12 : 3) else {
                return false
            }
            add(index..<(end + 1), .string)
            index = end + 1
            return true
        }
        var end = index + 1
        while end < units.count, units[end] != u, units[end] != Self.newline {
            end += units[end] == Self.backslash ? 2 : 1
        }
        end = min(units.count, end < units.count && units[end] == u ? end + 1 : end)
        emitString(index..<end)
        index = end
        return true
    }

    /// A JSON or YAML string followed by `:` is a key.
    private mutating func emitString(_ range: Range<Int>) {
        if grammar.mode == .json || grammar.mode == .yaml {
            var next = range.upperBound
            while next < units.count, Self.isSpace(units[next]) { next += 1 }
            if next < units.count, units[next] == 0x3A {
                add(range, .property)
                return
            }
        }
        add(range, .string)
    }

    private mutating func scanNumber() {
        var end = index + 1
        let hex = units[index] == 0x30 && (unit(end) == 0x78 || unit(end) == 0x58)
        while end < units.count {
            let u = units[end]
            if Self.isDigit(u) || u == 0x5F || (hex && Self.isLetter(u) && u < 0x80) {
                end += 1
            } else if u == 0x2E, let next = unit(end + 1), Self.isDigit(next) {
                end += 1
            } else if (u == 0x65 || u == 0x45), !hex,
                      let next = unit(end + 1),
                      Self.isDigit(next) || ((next == 0x2B || next == 0x2D) && unit(end + 2).map(Self.isDigit) == true) {
                end += 2
            } else if Self.isLetter(u), u < 0x80 {
                // A suffix: 10u, 1.5f, 100px, 2em.
                end += 1
            } else if u == 0x25, grammar.mode == .css {
                end += 1
                break
            } else {
                break
            }
        }
        add(index..<end, .number)
        index = end
    }

    private mutating func scanIdentifier() {
        let start = index
        var end = index + 1
        while end < units.count, isIdentifierPart(units[end]) { end += 1 }
        index = end
        let text = word(start..<end)
        let key = grammar.caseInsensitiveKeywords ? text.lowercased() : text

        if grammar.mode == .css {
            classifyCSSWord(start..<end)
            return
        }
        if grammar.mode == .json || grammar.mode == .yaml {
            if grammar.literals.contains(text) { add(start..<end, .literal) }
            return
        }
        if let declared = pendingDeclaration {
            pendingDeclaration = nil
            if !grammar.keywords.contains(key) {
                add(start..<end, declared)
                return
            }
        }
        if grammar.keywords.contains(key) {
            add(start..<end, .keyword)
            if grammar.functionDeclarations.contains(key) {
                pendingDeclaration = .definition
            } else if grammar.typeDeclarations.contains(key) {
                pendingDeclaration = .definition
            }
            return
        }
        if grammar.literals.contains(key) {
            add(start..<end, .literal)
            return
        }
        if grammar.builtinTypes.contains(key) {
            add(start..<end, .type)
            return
        }
        if grammar.bangMacros, unit(end) == 0x21, unit(end + 1) != 0x3D {
            add(start..<(end + 1), .function)
            index = end + 1
            return
        }
        if grammar.callsAreFunctions, unit(end) == 0x28 {
            add(start..<end, .function)
            return
        }
        let first = units[start]
        if grammar.capitalizedAreTypes, first >= 0x41, first <= 0x5A {
            add(start..<end, .type)
        }
    }

    /// `@name`, `#name`, `#[...]`, `$name`.
    private mutating func scanSigil(_ u: UInt16) -> Bool {
        let next = unit(index + 1)
        if u == 0x40, let kind = grammar.atWords, let next, isIdentifierStart(next) {
            var end = index + 2
            while end < units.count, isIdentifierPart(units[end]) { end += 1 }
            add(index..<end, kind)
            index = end
            return true
        }
        if u == 0x23, grammar.bracketAttributes, next == 0x5B {
            var end = index + 2
            var depth = 1
            while end < units.count, units[end] != Self.newline {
                if units[end] == 0x5B { depth += 1 }
                if units[end] == 0x5D {
                    depth -= 1
                    if depth == 0 { end += 1; break }
                }
                end += 1
            }
            add(index..<end, .attribute)
            index = end
            return true
        }
        if u == 0x23, grammar.hashDirectives, let next, Self.isLetter(next) {
            var end = index + 2
            while end < units.count, isIdentifierPart(units[end]) { end += 1 }
            let directive = word((index + 1)..<end)
            add(index..<end, .attribute)
            index = end
            // #include <stdio.h> / #import <Foundation/Foundation.h>
            if directive == "include" || directive == "import" {
                var cursor = index
                while cursor < units.count, Self.isSpace(units[cursor]) { cursor += 1 }
                if unit(cursor) == 0x3C {
                    var close = cursor + 1
                    while close < units.count, units[close] != 0x3E, units[close] != Self.newline { close += 1 }
                    if unit(close) == 0x3E {
                        add(cursor..<(close + 1), .string)
                        index = close + 1
                    }
                }
            }
            return true
        }
        if u == 0x24, grammar.dollarVariables, let next {
            var end = index + 1
            if next == 0x7B {
                while end < units.count, units[end] != 0x7D, units[end] != Self.newline { end += 1 }
                end = min(units.count, end + 1)
            } else if Self.isLetter(next) {
                end += 1
                while end < units.count, Self.isLetter(units[end]) || Self.isDigit(units[end]) { end += 1 }
            } else if Self.isDigit(next) || [0x40, 0x2A, 0x23, 0x3F, 0x24, 0x21].contains(next) {
                end += 1
            } else {
                return false
            }
            add(index..<end, .variable)
            index = end
            return true
        }
        if grammar.mode == .css {
            // .class, #id, @media.
            if (u == 0x2E || u == 0x23), braceDepth == 0, let next, isIdentifierStart(next) || next == 0x2D {
                var end = index + 1
                while end < units.count, isIdentifierPart(units[end]) { end += 1 }
                add(index..<end, .tag)
                index = end
                return true
            }
            if u == 0x23, braceDepth > 0, let next, Self.isDigit(next) || Self.isLetter(next) {
                // #fff, #1a2b3c
                var end = index + 1
                while end < units.count, isIdentifierPart(units[end]) { end += 1 }
                add(index..<end, .number)
                index = end
                return true
            }
            if u == 0x40, let next, Self.isLetter(next) {
                var end = index + 1
                while end < units.count, isIdentifierPart(units[end]) { end += 1 }
                add(index..<end, .keyword)
                index = end
                return true
            }
            if u == 0x21, matches("!important", at: index) {
                let end = index + 10
                add(index..<end, .keyword)
                index = end
                return true
            }
        }
        return false
    }

    // MARK: CSS

    private mutating func classifyCSSWord(_ range: Range<Int>) {
        if braceDepth == 0 {
            add(range, .tag)
            return
        }
        var next = range.upperBound
        while next < units.count, Self.isSpace(units[next]) { next += 1 }
        if unit(next) == 0x3A {
            add(range, .property)
        } else if unit(range.upperBound) == 0x28 {
            add(range, .function)
        }
    }

    // MARK: YAML

    /// `key:` at a line's start, after its indent and any `- `.
    private mutating func scanYAMLKey() {
        var cursor = index
        while cursor < units.count, Self.isSpace(units[cursor]) { cursor += 1 }
        if unit(cursor) == 0x2D, let next = unit(cursor + 1), Self.isSpace(next) {
            cursor += 2
            while cursor < units.count, Self.isSpace(units[cursor]) { cursor += 1 }
        }
        guard let first = unit(cursor), first != 0x23, first != 0x22, first != 0x27, first != Self.newline else {
            return
        }
        var end = cursor
        while end < units.count, units[end] != Self.newline, units[end] != 0x3A, units[end] != 0x23 {
            end += 1
        }
        guard unit(end) == 0x3A, unit(end + 1).map({ Self.isSpace($0) || $0 == Self.newline }) ?? true else {
            return
        }
        var keyEnd = end
        while keyEnd > cursor, Self.isSpace(units[keyEnd - 1]) { keyEnd -= 1 }
        add(cursor..<keyEnd, .property)
        index = end
    }

    // MARK: Markup

    private mutating func scanMarkup() {
        while index < units.count {
            markLineStart()
            if matches("<!--", at: index) {
                var end = index + 4
                while end < units.count, !matches("-->", at: end) { end += 1 }
                end = min(units.count, end + 3)
                add(index..<end, .comment)
                index = end
                continue
            }
            if units[index] == 0x3C, let next = unit(index + 1),
               Self.isLetter(next) || next == 0x2F || next == 0x21 || next == 0x3F {
                scanTag()
                continue
            }
            if units[index] == 0x26 {
                // &amp; &#160;
                var end = index + 1
                while end < units.count, end - index < 10, isIdentifierPart(units[end]) || units[end] == 0x23 { end += 1 }
                if unit(end) == 0x3B {
                    add(index..<(end + 1), .literal)
                    index = end + 1
                    continue
                }
            }
            index += 1
        }
    }

    private mutating func scanTag() {
        // `<`, `</`, `<!`, `<?` and the name.
        var cursor = index + 1
        if let u = unit(cursor), u == 0x2F || u == 0x21 || u == 0x3F { cursor += 1 }
        var nameEnd = cursor
        while nameEnd < units.count, isIdentifierPart(units[nameEnd]) || units[nameEnd] == 0x2D || units[nameEnd] == 0x3A || units[nameEnd] == 0x2E {
            nameEnd += 1
        }
        let kind: AssistantCodeSyntax.Kind = units[index + 1] == 0x21 || units[index + 1] == 0x3F ? .meta : .tag
        add(cursor..<nameEnd, kind)
        index = nameEnd
        while index < units.count, units[index] != 0x3E {
            let u = units[index]
            if u == 0x22 || u == 0x27 {
                var end = index + 1
                while end < units.count, units[end] != u { end += 1 }
                end = min(units.count, end + 1)
                add(index..<end, .string)
                index = end
            } else if isIdentifierStart(u) {
                var end = index + 1
                while end < units.count, isIdentifierPart(units[end]) || units[end] == 0x2D || units[end] == 0x3A || units[end] == 0x2E {
                    end += 1
                }
                add(index..<end, .attribute)
                index = end
            } else if u == 0x3C {
                // A `<` before this tag closed: leave it to the main loop.
                return
            } else {
                index += 1
            }
        }
        index = min(units.count, index + 1)
    }

    // MARK: Diff

    private mutating func scanDiff() {
        while index < units.count {
            markLineStart()
            let end = endOfLine(from: index)
            let line = index..<end
            let kind: AssistantCodeSyntax.Kind? =
                matches("+++", at: index) || matches("---", at: index) || matches("@@", at: index)
                    || matches("diff ", at: index) || matches("index ", at: index) ? .meta
                : units[index] == 0x2B ? .added
                : units[index] == 0x2D ? .removed
                : nil
            if let kind, !line.isEmpty { add(line, kind) }
            index = end + 1
        }
    }
}
