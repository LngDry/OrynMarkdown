import SwiftUI
import Testing
import UIKit
@_spi(OrynHost) @testable import OrynMarkdown

/// Syntax colours for code blocks (12-09, `AssistantCodeSyntax`): what each
/// language's lexer calls each piece, the invariants every token list keeps,
/// and that colouring never changes the text or its layout.
@MainActor
struct AssistantCodeSyntaxTests {
    private typealias Kind = AssistantCodeSyntax.Kind

    /// Each token's text and kind.
    private func pieces(_ code: String, _ language: String) -> [(String, Kind)] {
        let source = code as NSString
        return AssistantCodeSyntax.tokens(in: code, language: language).map {
            (source.substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)), $0.kind)
        }
    }

    private func kind(of text: String, in code: String, _ language: String) -> Kind? {
        pieces(code, language).first { $0.0 == text }?.1
    }

    @Test func swiftKeywordsTypesCallsStringsCommentsAndAttributes() {
        let code = """
        @MainActor func load(_ url: URL) async throws -> Data {
            let name = "hi \\"there\\"" // note
            #if DEBUG
            return try await fetch(url, 0x1F, 1_000.5)
            #endif
        }
        """
        #expect(kind(of: "@MainActor", in: code, "swift") == .attribute)
        #expect(kind(of: "func", in: code, "swift") == .keyword)
        #expect(kind(of: "load", in: code, "swift") == .definition)
        #expect(kind(of: "URL", in: code, "swift") == .type)
        #expect(kind(of: "async", in: code, "swift") == .keyword)
        #expect(kind(of: "Data", in: code, "swift") == .type)
        #expect(kind(of: "\"hi \\\"there\\\"\"", in: code, "swift") == .string)
        #expect(kind(of: "// note", in: code, "swift") == .comment)
        #expect(kind(of: "#if", in: code, "swift") == .attribute)
        #expect(kind(of: "fetch", in: code, "swift") == .function)
        #expect(kind(of: "0x1F", in: code, "swift") == .number)
        #expect(kind(of: "1_000.5", in: code, "swift") == .number)
        #expect(kind(of: "name", in: code, "swift") == nil)
    }

    @Test func pythonDecoratorsDefinitionsAndTripleQuotes() {
        let code = """
        @dataclass
        class Point:
            \"\"\"A point.\"\"\"
            def norm(self) -> float:  # length
                return True
        """
        #expect(kind(of: "@dataclass", in: code, "python") == .attribute)
        #expect(kind(of: "Point", in: code, "py") == .definition)
        #expect(kind(of: "\"\"\"A point.\"\"\"", in: code, "python") == .string)
        #expect(kind(of: "norm", in: code, "python") == .definition)
        #expect(kind(of: "self", in: code, "python") == .literal)
        #expect(kind(of: "float", in: code, "python") == .type)
        #expect(kind(of: "# length", in: code, "python") == .comment)
        #expect(kind(of: "True", in: code, "python") == .literal)
    }

    @Test func javascriptTemplatesAndTypeScriptTypes() {
        let code = "const total = sum(`a\n${b}`) // done\ninterface User { id: string }"
        #expect(kind(of: "const", in: code, "ts") == .keyword)
        #expect(kind(of: "sum", in: code, "ts") == .function)
        #expect(kind(of: "`a\n${b}`", in: code, "ts") == .string)
        #expect(kind(of: "// done", in: code, "ts") == .comment)
        #expect(kind(of: "User", in: code, "typescript") == .definition)
        #expect(kind(of: "string", in: code, "typescript") == .type)
        #expect(kind(of: "string", in: code, "javascript") == nil)
    }

    @Test func jsonKeysValuesAndLiterals() {
        let code = #"{"name": "Oryn", "count": -12.5e3, "ok": true, "none": null}"#
        #expect(kind(of: #""name""#, in: code, "json") == .property)
        #expect(kind(of: #""Oryn""#, in: code, "json") == .string)
        #expect(kind(of: "12.5e3", in: code, "json") == .number)
        #expect(kind(of: "true", in: code, "json") == .literal)
        #expect(kind(of: "null", in: code, "json") == .literal)
    }

    @Test func yamlKeysCommentsAndValues() {
        let code = """
        # settings
        name: "Oryn"
        items:
          - id: 3
            enabled: true # on
        url: http://example.com#top
        """
        #expect(kind(of: "# settings", in: code, "yaml") == .comment)
        #expect(kind(of: "name", in: code, "yaml") == .property)
        #expect(kind(of: "\"Oryn\"", in: code, "yaml") == .string)
        #expect(kind(of: "id", in: code, "yml") == .property)
        #expect(kind(of: "3", in: code, "yaml") == .number)
        #expect(kind(of: "true", in: code, "yaml") == .literal)
        #expect(kind(of: "# on", in: code, "yaml") == .comment)
        #expect(kind(of: "url", in: code, "yaml") == .property)
        #expect(!pieces(code, "yaml").contains { $0.0 == "#top" })
    }

    @Test func shellCommentsVariablesAndKeywords() {
        let code = """
        #!/bin/bash
        if [ -n "$HOME" ]; then echo ${PATH} $1 # list
        fi
        """
        #expect(kind(of: "#!/bin/bash", in: code, "bash") == .comment)
        #expect(kind(of: "if", in: code, "sh") == .keyword)
        #expect(kind(of: "\"$HOME\"", in: code, "shell") == .string)
        #expect(kind(of: "${PATH}", in: code, "zsh") == .variable)
        #expect(kind(of: "$1", in: code, "bash") == .variable)
        #expect(kind(of: "# list", in: code, "bash") == .comment)
    }

    @Test func cIncludesCharactersAndObjectiveCAtWords() {
        let code = "#include <stdio.h>\nint main(void) { char c = '\\n'; return NULL; }"
        #expect(kind(of: "#include", in: code, "c") == .attribute)
        #expect(kind(of: "<stdio.h>", in: code, "c") == .string)
        #expect(kind(of: "int", in: code, "c") == .keyword)
        #expect(kind(of: "main", in: code, "c") == .function)
        #expect(kind(of: "'\\n'", in: code, "cpp") == .string)
        #expect(kind(of: "NULL", in: code, "c") == .literal)

        let objc = "@interface Box : NSObject\n@property (nonatomic) NSString *name;\n@end"
        #expect(kind(of: "@interface", in: objc, "objc") == .keyword)
        #expect(kind(of: "@property", in: objc, "objective-c") == .keyword)
        #expect(kind(of: "NSObject", in: objc, "objc") == .type)
    }

    @Test func rustMacrosAttributesAndLifetimes() {
        let code = """
        #[derive(Debug)]
        fn longest<'a>(x: &'a str) -> &'a str { println!("{}", 'c'); x }
        """
        #expect(kind(of: "#[derive(Debug)]", in: code, "rust") == .attribute)
        #expect(kind(of: "longest", in: code, "rs") == .definition)
        #expect(kind(of: "str", in: code, "rust") == .type)
        #expect(kind(of: "println!", in: code, "rust") == .function)
        #expect(kind(of: "'c'", in: code, "rust") == .string)
        // A lifetime is not the start of a string.
        #expect(!pieces(code, "rust").contains { $0.1 == .string && $0.0.hasPrefix("'a") })
    }

    @Test func goReceiverIsNotTheDeclaredName() {
        let code = "func (r *Reader) Next() string { return `raw` }"
        #expect(kind(of: "r", in: code, "go") == nil)
        #expect(kind(of: "Reader", in: code, "go") == .type)
        #expect(kind(of: "Next", in: code, "go") == .function)
        #expect(kind(of: "string", in: code, "go") == .type)
        #expect(kind(of: "`raw`", in: code, "go") == .string)
    }

    @Test func javaKotlinAnnotationsAndDeclarations() {
        let java = "@Override public void run() { String s = \"x\"; }"
        #expect(kind(of: "@Override", in: java, "java") == .attribute)
        #expect(kind(of: "void", in: java, "java") == .keyword)
        #expect(kind(of: "run", in: java, "java") == .function)
        #expect(kind(of: "String", in: java, "java") == .type)

        let kotlin = "data class User(val id: Int)\nfun greet() = println(\"hi\")"
        #expect(kind(of: "class", in: kotlin, "kotlin") == .keyword)
        #expect(kind(of: "User", in: kotlin, "kt") == .definition)
        #expect(kind(of: "greet", in: kotlin, "kotlin") == .definition)
    }

    @Test func sqlKeywordsAreCaseInsensitive() {
        let code = "SELECT COUNT(*) FROM users WHERE name = 'a' -- all\nCREATE TABLE t (id INT);"
        #expect(kind(of: "SELECT", in: code, "sql") == .keyword)
        #expect(kind(of: "COUNT", in: code, "sql") == .function)
        #expect(kind(of: "FROM", in: code, "sql") == .keyword)
        #expect(kind(of: "'a'", in: code, "sql") == .string)
        #expect(kind(of: "-- all", in: code, "sql") == .comment)
        #expect(kind(of: "INT", in: code, "sql") == .type)
        #expect(kind(of: "users", in: code, "sql") == nil)
    }

    @Test func markupTagsAttributesStringsAndEntities() {
        let code = "<!-- top -->\n<a href=\"/x\" data-id='2'>Tom &amp; Jerry</a>"
        #expect(kind(of: "<!-- top -->", in: code, "html") == .comment)
        #expect(kind(of: "a", in: code, "html") == .tag)
        #expect(kind(of: "href", in: code, "html") == .attribute)
        #expect(kind(of: "data-id", in: code, "xml") == .attribute)
        #expect(kind(of: "\"/x\"", in: code, "html") == .string)
        #expect(kind(of: "&amp;", in: code, "html") == .literal)
        #expect(kind(of: "Tom", in: code, "html") == nil)
    }

    @Test func cssSelectorsPropertiesAndValues() {
        let code = "@media print { .card > p { color: #fff; margin: 12px 1.5em !important; } }"
        #expect(kind(of: "@media", in: code, "css") == .keyword)
        #expect(kind(of: "color", in: code, "css") == .property)
        #expect(kind(of: "#fff", in: code, "css") == .number)
        #expect(kind(of: "12px", in: code, "css") == .number)
        #expect(kind(of: "1.5em", in: code, "scss") == .number)
        #expect(kind(of: "!important", in: code, "css") == .keyword)

        let selector = ".card > p { color: red; }"
        #expect(kind(of: ".card", in: selector, "css") == .tag)
        #expect(kind(of: "p", in: selector, "css") == .tag)
        #expect(kind(of: "red", in: selector, "css") == nil)
    }

    @Test func diffLines() {
        let code = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same"
        #expect(kind(of: "--- a/x", in: code, "diff") == .meta)
        #expect(kind(of: "@@ -1 +1 @@", in: code, "diff") == .meta)
        #expect(kind(of: "-old", in: code, "diff") == .removed)
        #expect(kind(of: "+new", in: code, "patch") == .added)
        #expect(kind(of: " same", in: code, "diff") == nil)
    }

    @Test func unterminatedStringsStopAtTheLineAndCommentsRunToTheEnd() {
        let code = "let a = \"open\nlet b = 1 /* rest\nof it"
        #expect(kind(of: "\"open", in: code, "swift") == .string)
        #expect(kind(of: "let", in: code, "swift") == .keyword)
        #expect(kind(of: "/* rest\nof it", in: code, "swift") == .comment)
    }

    /// No language, an unknown one or code past the limit stays plain.
    @Test func unknownLanguagesAndLongCodeStayPlain() {
        #expect(AssistantCodeSyntax.tokens(in: "let x = 1", language: nil).isEmpty)
        #expect(AssistantCodeSyntax.tokens(in: "let x = 1", language: "brainfuck").isEmpty)
        #expect(AssistantCodeSyntax.attributedCode("let x = 1", language: nil, dark: false) == nil)
        #expect(AssistantCodeSyntax.attributedCode("plain words", language: "swift", dark: false) == nil)
        let long = String(repeating: "let x = 1\n", count: AssistantCodeSyntax.maximumLength / 10 + 1)
        #expect(AssistantCodeSyntax.tokens(in: long, language: "swift").isEmpty)
        #expect(AssistantCodeSyntax.grammar(for: " Swift ") != nil)
    }

    /// Every list is in order, inside the code, never empty or overlapping,
    /// and never splits a surrogate pair.
    @Test(arguments: [
        ("swift", "let 名前 = \"😀 ok\" // 👍 done\nfunc 走() {}"),
        ("python", "s = '😀' # 🎉\ndef f(): pass"),
        ("javascript", "const e = `😀${x}`; /* 👍 */"),
        ("json", #"{"😀": "👍", "n": 1}"#),
        ("yaml", "😀: 👍 # 🎉\nk: v"),
        ("bash", "echo \"😀\" $HOME # 👍"),
        ("c", "char *s = \"😀\"; // 👍"),
        ("rust", "let s = \"😀\"; // 👍\nfn f<'a>() {}"),
        ("html", "<p title=\"😀\">👍 &amp;</p><!-- 🎉 -->"),
        ("css", ".a::after { content: \"😀\"; } /* 👍 */"),
        ("sql", "SELECT '😀' -- 👍"),
        ("diff", "+😀\n-👍\n 🎉"),
    ])
    func tokensAreOrderedInsideAndWhole(language: String, code: String) {
        let units = Array(code.utf16)
        let tokens = AssistantCodeSyntax.tokens(in: code, language: language)
        #expect(!tokens.isEmpty)
        var previousEnd = 0
        for token in tokens {
            #expect(!token.range.isEmpty)
            #expect(token.range.lowerBound >= previousEnd)
            #expect(token.range.upperBound <= units.count)
            for edge in [token.range.lowerBound, token.range.upperBound] where edge < units.count {
                #expect(!UTF16.isTrailSurrogate(units[edge]), "\(language) splits at \(edge)")
            }
            previousEnd = token.range.upperBound
        }
    }

    /// The coloured text is the code, character for character, with only
    /// foreground colours on it.
    @Test func colouringKeepsTheTextAndAddsOnlyColour() throws {
        let code = "func f() -> String { return \"😀\" } // 👍"
        let colored = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", dark: false))
        #expect(String(colored.characters) == code)
        var stripped = colored
        stripped.swiftUI.foregroundColor = nil
        #expect(stripped == AttributedString(code))
        #expect(colored.runs.contains {
            $0[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] != nil
        })

        let dark = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", dark: true))
        #expect(String(dark.characters) == code)
        #expect(dark != colored)
    }

    /// Cyberpunk (12-11) is one dark set whatever the appearance, apart
    /// from Xcode's two; the same code keeps its text and its stream
    /// colours match the whole code coloured at once.
    @Test @MainActor func cyberpunkIsOneSetApartFromXcodes() throws {
        #expect(AssistantCodePalette(theme: .xcode, dark: false) == .xcodeLight)
        #expect(AssistantCodePalette(theme: .xcode, dark: true) == .xcodeDark)
        #expect(AssistantCodePalette(theme: .cyberpunk, dark: false) == .cyberpunk)
        #expect(AssistantCodePalette(theme: .cyberpunk, dark: true) == .cyberpunk)
        #expect(AssistantCodeTheme.xcode.cardBackground(dark: false) == nil)
        #expect(AssistantCodeTheme.cyberpunk.cardBackground(dark: false) != nil)
        #expect(AssistantCodeTheme.cyberpunk.forcesDarkAppearance)

        let code = "struct A { let s = \"x\"; func f() -> Int { 1 } } // done"
        let cyberpunk = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .cyberpunk))
        let light = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .xcodeLight))
        let dark = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .xcodeDark))
        #expect(String(cyberpunk.characters) == code)
        #expect(cyberpunk != light)
        #expect(cyberpunk != dark)
        #expect(AssistantCodeSyntaxPalette.color(.keyword, palette: .cyberpunk)
            == AssistantCodeSyntaxPalette.color(.number, palette: .cyberpunk))

        let stream = AssistantCodeSyntaxStream()
        #expect(stream.update(code: code, language: "swift", palette: .cyberpunk) == cyberpunk)
    }

    /// GitHub (12-11) follows the appearance on the block's glass, with
    /// its own plain text, and colours apart from Xcode's.
    @Test @MainActor func githubFollowsTheAppearanceOnTheGlass() throws {
        #expect(AssistantCodePalette(theme: .github, dark: false) == .githubLight)
        #expect(AssistantCodePalette(theme: .github, dark: true) == .githubDark)
        #expect(AssistantCodeTheme.github.cardBackground(dark: false) == nil)
        #expect(AssistantCodeTheme.github.cardBackground(dark: true) == nil)
        #expect(AssistantCodeTheme.github.plainText(dark: false) != nil)
        #expect(AssistantCodeTheme.github.plainText(dark: false)
            != AssistantCodeTheme.github.plainText(dark: true))
        #expect(!AssistantCodeTheme.github.forcesDarkAppearance)

        let code = "struct A { let s = \"x\"; func f() -> Int { 1 } } // done"
        let light = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .githubLight))
        let dark = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .githubDark))
        let xcode = try #require(AssistantCodeSyntax.attributedCode(code, language: "swift", palette: .xcodeLight))
        #expect(String(light.characters) == code)
        #expect(light != dark)
        #expect(light != xcode)
        #expect(AssistantCodeSyntaxStream().update(code: code, language: "swift", palette: .githubDark) == dark)
    }

    /// Each stretch of text with its colour, adjacent stretches of one
    /// colour joined: how two coloured texts are compared.
    private func colourRuns(_ text: AttributedString?) -> [String] {
        guard let text else { return ["<plain>"] }
        var runs: [(String, Color?)] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let colour = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
            if let last = runs.last, last.1 == colour {
                runs[runs.count - 1].0 += piece
            } else {
                runs.append((piece, colour))
            }
        }
        return runs.map { piece, colour in
            (colour.map { String(describing: $0) } ?? "-") + "|" + piece
        }
    }

    /// The colours of `code` lexed from the top, without the cache.
    private func fromTheTop(_ code: String, _ language: String, dark: Bool = false) -> AttributedString? {
        let tokens = AssistantCodeSyntax.tokens(in: code, language: language)
        guard !tokens.isEmpty else { return nil }
        return AssistantCodeSyntax.attributed(
            code, tokens: tokens, range: 0..<(code as NSString).length, dark: dark
        )
    }

    nonisolated private static let streamedSamples: [(String, String)] = [
        ("swift", """
        /* header
           spans lines */
        @MainActor func
        load(_ url: URL) async throws -> Data {
            let s = \"\"\"
            multi "line" 😀
            \"\"\"
            return try await fetch(url, 0x1F, 1.5e3) // done
        }
        #if DEBUG
        struct Café: View {}
        #endif
        """),
        ("python", """
        @dataclass
        class Point:
            \"\"\"Docs
            over lines.\"\"\"
            def norm(self) -> float:  # length
                return f"{self.x}" if True else None
        """),
        ("typescript", """
        const t = `a
        ${b} c`;
        interface User { id: string } // 👍
        function go(x: number): void { return; }
        """),
        ("json", """
        {
          "name": "Oryn",
          "list": [1, -2.5e3, true, null],
          "nested": { "k": "v" }
        }
        """),
        ("yaml", """
        # settings
        name: "Oryn"
        items:
          - id: 3
            enabled: true # on
        url: http://example.com#top
        """),
        ("bash", """
        #!/bin/bash
        for f in *.txt; do
          echo "$f ${HOME}" # each
        done
        """),
        ("cpp", """
        #include <vector>
        namespace ecs {
        // counter
        EntityID Entity::s_next = 0;
        Entity::Entity() : m_id(s_next++), m_on(true) { char c = 'x'; }
        }
        """),
        ("rust", """
        #[derive(Debug)]
        fn longest<'a>(x: &'a str) -> &'a str {
            println!("{}", 'c'); /* block
            comment */ x
        }
        """),
        ("go", "func (r *Reader) Next() string {\n\treturn `raw\nlines`\n}\n"),
        ("html", """
        <!-- a comment
        over lines -->
        <a href="/x"
           data-id='2'>Tom &amp; Jerry</a>
        """),
        ("css", """
        @media print {
          .card > p {
            color: #fff; /* white
            ish */ margin: 12px !important;
          }
        }
        """),
        ("sql", """
        SELECT COUNT(*) -- all
        FROM users
        WHERE name = 'a' /* or
        b */;
        """),
        ("diff", "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same\n"),
    ]

    /// Code that grows a few characters at a time, as an answer streams,
    /// has exactly the colours of the same code lexed from the top, after
    /// every update -- so nothing changes colour when the answer ends.
    @Test(arguments: streamedSamples)
    func streamedCodeMatchesLexingFromTheTop(language: String, code: String) {
        for steps in [[1], [3, 7, 2], [13, 5, 1, 29], [40]] {
            let stream = AssistantCodeSyntaxStream()
            let characters = Array(code)
            var count = 0
            var step = 0
            while count < characters.count {
                count = min(characters.count, count + steps[step % steps.count])
                step += 1
                let prefix = String(characters[..<count])
                let streamed = stream.update(code: prefix, language: language, dark: false)
                #expect(
                    colourRuns(streamed) == colourRuns(fromTheTop(prefix, language)),
                    "\(language) after \(count) characters, steps \(steps)"
                )
            }
        }
    }

    /// A piece of the streamed code -- a fading run, or what comes before
    /// it -- has the colours of the same piece of the whole.
    @Test func piecesOfStreamedCodeMatchTheWhole() throws {
        let code = Self.streamedSamples[0].1
        let stream = AssistantCodeSyntaxStream()
        let length = (code as NSString).length
        for end in Array(stride(from: 40, through: length, by: 37)) + [length] {
            let prefix = (code as NSString).substring(to: end)
            _ = stream.update(code: prefix, language: "swift", dark: false)
            let whole = try #require(fromTheTop(prefix, "swift"))
            for range in [0..<end, 0..<(end / 2), (end / 3)..<end, (end - 5)..<end] {
                let expected = AssistantCodeSyntax.attributed(
                    prefix,
                    tokens: AssistantCodeSyntax.tokens(in: prefix, language: "swift"),
                    range: range,
                    dark: false
                )
                #expect(colourRuns(stream.attributed(in: range)) == colourRuns(expected), "\(range) of \(end)")
            }
            #expect(colourRuns(stream.attributed(in: 0..<end)) == colourRuns(whole))
        }
    }

    /// Code that does not extend the last -- an edit, a new language, the
    /// other appearance -- is coloured afresh.
    @Test func anEditStartsOver() {
        let stream = AssistantCodeSyntaxStream()
        _ = stream.update(code: "let a = 1\nlet b = \"x\"", language: "swift", dark: false)
        let edited = "var z = 2 // now\n"
        #expect(colourRuns(stream.update(code: edited, language: "swift", dark: false))
            == colourRuns(fromTheTop(edited, "swift")))
        #expect(colourRuns(stream.update(code: edited, language: "swift", dark: true))
            == colourRuns(fromTheTop(edited, "swift", dark: true)))
        #expect(stream.update(code: edited, language: nil, dark: true) == nil)
        #expect(stream.update(code: "", language: "swift", dark: false) == nil)
    }

    /// Colour does not move a glyph: the plain and coloured code lay out
    /// to the same size, and so do the fading pieces of a streaming block.
    @Test func colouredCodeLaysOutLikeThePlainCode() throws {
        let code = """
        @MainActor final class Store {
            func load(_ id: Int) async throws -> [String] { // fetch
                try await client.get("/items/\\(id)", 0x10)
            }
        }
        """
        func size(_ text: Text) throws -> CGSize {
            let renderer = ImageRenderer(content: text
                .font(AssistantMarkdownStyle.codeFont)
                .fixedSize()
            )
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            return CGSize(width: image.width, height: image.height)
        }
        let plain = try size(Text(verbatim: code))
        let colored = try size(Text(try #require(
            AssistantCodeSyntax.attributedCode(code, language: "swift", dark: false)
        )))
        #expect(colored == plain)

        let tokens = AssistantCodeSyntax.tokens(in: code, language: "swift")
        let runs: [AssistantCodeRevealText.RevealState.Run] = [.init(range: 40..<60, start: 0)]
        let fading = try size(AssistantCodeRevealText.text(code, runs: runs) {
            AssistantCodeSyntax.attributed(code, tokens: tokens, range: $0, dark: false)
        })
        #expect(fading == plain)
    }
}
