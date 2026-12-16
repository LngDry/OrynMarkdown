import SwiftUI
import UIKit

struct AssistantCodeBlockView: View {
    private static let copiedResetDelay: Duration = .milliseconds(1_200)

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.assistantMarkdownRevealScope) private var revealScope
    @Environment(\.assistantCodeReader) private var codeReader
    @Environment(\.assistantCodeBlockSurface) private var surface
    @Environment(\.assistantCodeTheme) private var theme

    let language: String?
    let code: String

    @State private var isCopied = false
    @State private var isReaderPresented = false
    @State private var resetTask: Task<Void, Never>?
    /// Syntax colours, kept across the updates of a streaming block.
    @State private var syntax = AssistantCodeSyntaxStream()

    var body: some View {
        VStack(alignment: .leading, spacing: AssistantMarkdownStyle.codeBodySpacing) {
            HStack(spacing: AssistantMarkdownStyle.codeHeaderSpacing) {
                if let language {
                    Text(AssistantCodeLanguageName.display(language))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .offset(
                            y: AssistantMarkdownStyle
                                .codeLanguageOpticalVerticalOffset
                        )
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    if codeReader != nil {
                        Button {
                            isReaderPresented = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(Self.controlFont)
                                .foregroundStyle(.primary)
                                .frame(width: Self.controlWidth, height: Self.controlHeight)
                                .contentShape(Rectangle().inset(by: -6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand code")
                    }

                    Button(action: copyCode) {
                        Image(
                            systemName: isCopied
                                ? "checkmark"
                                : "rectangle.portrait.on.rectangle.portrait"
                        )
                            .font(Self.controlFont)
                            .foregroundStyle(isCopied ? Color.green : Color.primary)
                            .frame(width: Self.controlWidth, height: Self.controlHeight)
                            .contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isCopied ? "Code copied" : "Copy code")
                }
                // The glyph, not its frame, lines up with the code.
                .padding(.trailing, -5)
            }
            .padding(.horizontal, AssistantMarkdownStyle.codeBlockHorizontalPadding)

            // The side padding is inside the scrolled content (user,
            // 2026-12-11): at rest the code starts where it did, and
            // scrolled it runs on to the card's edge instead of being cut
            // off 26 pt inside it.
            ScrollView(.horizontal, showsIndicators: false) {
                codeText
                    .font(AssistantMarkdownStyle.codeFont)
                    .foregroundStyle(theme.plainText(dark: colorScheme == .dark) ?? .primary)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.bottom, 1)
                    .padding(.horizontal, AssistantMarkdownStyle.codeBlockHorizontalPadding)
            }
        }
        .padding(.top, AssistantMarkdownStyle.codeBlockTopPadding)
        .padding(.bottom, AssistantMarkdownStyle.codeBlockBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Scrolled code stops at the card's rounded outline; the background
        // (and the glass's shadow) is outside the clip.
        .clipShape(
            RoundedRectangle(
                cornerRadius: AssistantMarkdownStyle.codeBlockCornerRadius,
                style: .continuous
            )
        )
        // A theme on its own dark card draws the header in the dark
        // appearance too, and so does the reader it opens.
        .environment(\.colorScheme, theme.forcesDarkAppearance ? .dark : colorScheme)
        .background {
            if let fill = theme.cardBackground(dark: colorScheme == .dark) {
                RoundedRectangle(
                    cornerRadius: AssistantMarkdownStyle.codeBlockCornerRadius,
                    style: .continuous
                )
                .fill(fill)
            } else if let surface {
                surface.makeBackground(AssistantMarkdownStyle.codeBlockCornerRadius)
            } else {
                RoundedRectangle(
                    cornerRadius: AssistantMarkdownStyle.codeBlockCornerRadius,
                    style: .continuous
                )
                .fill(codeBlockBackground)
            }
        }
        .assistantMarkdownRevealsOnAppear("code")
        .fullScreenCover(isPresented: $isReaderPresented) {
            codeReader?.makeView(language, code)
                .environment(\.assistantCodeTheme, theme)
                .environment(\.colorScheme, theme.forcesDarkAppearance ? .dark : colorScheme)
        }
        .onDisappear {
            resetTask?.cancel()
        }
    }

    /// In a live answer with the fade mode on, appended code fades in word
    /// by word (`AssistantCodeRevealText`); otherwise the text, in syntax
    /// colours when its language is one `AssistantCodeSyntax` knows.
    @ViewBuilder
    private var codeText: some View {
        if revealScope != nil, let timing = AssistantMarkdownReveal.timing {
            AssistantCodeRevealText(code: code, timing: timing, language: language)
        } else if let colored = syntax.update(
            code: code, language: language,
            palette: AssistantCodePalette(theme: theme, dark: colorScheme == .dark)
        ) {
            Text(colored)
        } else {
            Text(verbatim: code)
        }
    }

    /// The thin outline symbols of the history list, on no backing (user,
    /// 2026-10-09). Never `glassSurface`:
    ///
    /// these two buttons were the only Liquid Glass that recurs with content,
    /// and a long answer mounts one pair per code block -- 80 of them at once
    /// in the 40-code-block conversation, because the timeline is eager past
    /// the arrival page. Measured on a device, same conversation, fully expanded
    /// at rendered=20,105, changing only this:
    ///
    ///     glass, interactive     634.6 ms/s main thread   186.9 ms/s hitch
    ///     glass, non-interactive 641.7                    162.9
    ///     flat fill              344.5                      1.6
    ///
    /// Dropping `.interactive()` while keeping the glass changed nothing, so
    /// the cost is the glass itself. For scale: a 44-message conversation with
    /// no code blocks already ran at 1.94 ms/s of hitch on this same timeline,
    /// so this was the entire difference between the two.
    /// A size below the history list's `.title3`: at that size the two
    /// symbols outweighed the language label (user, 2026-10-09).
    private static let controlFont = Font.callout.weight(.thin)
    /// The frame lays out no taller than the label, so the header is only
    /// as tall as its text; the tap area reaches past it to 40 x 34 pt.
    private static let controlWidth: CGFloat = 30
    private static let controlHeight: CGFloat = 22

    /// Text in the label colour on the cards' fill (user, 2026-10-10, after
    /// trying a black card and the chat bubble's gray).
    private var codeBlockBackground: Color {
        Self.background(for: colorScheme)
    }

    /// The table cards' fill in both appearances (user, 2026-10-10), so a
    /// code block and the cards around it read as one family.
    static func background(for colorScheme: ColorScheme) -> Color {
        Color.secondary.opacity(AssistantMarkdownStyle.tableCardBackgroundOpacity)
    }

    private func copyCode() {
        UIPasteboard.general.string = code

        withAnimation(.snappy) {
            isCopied = true
        }

        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: Self.copiedResetDelay)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.snappy) {
                    isCopied = false
                }
            }
        }
    }
}

/// How a code block names its language: the language's own spelling
/// (TypeScript, Objective-C, JSON), not what the model wrote after the
/// fence (`ts`, `objc`, `json`) (user, 2026-10-10). A name not listed keeps
/// what the model wrote with its first letter in capitals.
@_spi(OrynHost) public enum AssistantCodeLanguageName {
    public static func display(_ language: String) -> String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        if let known = names[trimmed.lowercased()] { return known }
        guard let first = trimmed.first else { return trimmed }
        return first.uppercased() + trimmed.dropFirst()
    }

    private static let names: [String: String] = [
        "asm": "Assembly", "assembly": "Assembly",
        "bash": "Bash", "sh": "Shell", "shell": "Shell", "zsh": "Zsh",
        "fish": "Fish", "console": "Console", "shell-session": "Shell",
        "powershell": "PowerShell", "ps1": "PowerShell", "pwsh": "PowerShell",
        "bat": "Batch", "batch": "Batch", "cmd": "Batch",
        "c": "C", "cpp": "C++", "c++": "C++", "cc": "C++", "cxx": "C++",
        "h": "C", "hpp": "C++",
        "cs": "C#", "csharp": "C#", "c#": "C#", "fsharp": "F#", "f#": "F#",
        "objc": "Objective-C", "objective-c": "Objective-C",
        "objectivec": "Objective-C", "objective-cpp": "Objective-C++",
        "objc++": "Objective-C++",
        "swift": "Swift", "kotlin": "Kotlin", "kt": "Kotlin",
        "java": "Java", "scala": "Scala", "groovy": "Groovy", "dart": "Dart",
        "go": "Go", "golang": "Go", "rust": "Rust", "rs": "Rust",
        "zig": "Zig", "nim": "Nim", "v": "V",
        "javascript": "JavaScript", "js": "JavaScript", "mjs": "JavaScript",
        "cjs": "JavaScript", "jsx": "JSX",
        "typescript": "TypeScript", "ts": "TypeScript", "tsx": "TSX",
        "coffeescript": "CoffeeScript", "coffee": "CoffeeScript",
        "python": "Python", "py": "Python", "python3": "Python",
        "ipython": "IPython", "jupyter": "Jupyter",
        "ruby": "Ruby", "rb": "Ruby", "php": "PHP", "perl": "Perl", "pl": "Perl",
        "lua": "Lua", "r": "R", "julia": "Julia", "matlab": "MATLAB",
        "octave": "Octave", "haskell": "Haskell", "hs": "Haskell",
        "elixir": "Elixir", "ex": "Elixir", "erlang": "Erlang",
        "clojure": "Clojure", "ocaml": "OCaml", "elm": "Elm",
        "lisp": "Lisp", "scheme": "Scheme", "racket": "Racket",
        "fortran": "Fortran", "cobol": "COBOL", "pascal": "Pascal",
        "vb": "Visual Basic", "vbnet": "VB.NET", "vba": "VBA",
        "solidity": "Solidity", "move": "Move", "verilog": "Verilog",
        "vhdl": "VHDL", "cuda": "CUDA", "glsl": "GLSL", "hlsl": "HLSL",
        "metal": "Metal", "wgsl": "WGSL",
        "html": "HTML", "xml": "XML", "svg": "SVG", "css": "CSS",
        "scss": "SCSS", "sass": "Sass", "less": "Less",
        "vue": "Vue", "svelte": "Svelte", "astro": "Astro",
        "json": "JSON", "jsonc": "JSONC", "json5": "JSON5",
        "yaml": "YAML", "yml": "YAML", "toml": "TOML", "ini": "INI",
        "csv": "CSV", "tsv": "TSV", "sql": "SQL", "mysql": "MySQL",
        "postgresql": "PostgreSQL", "postgres": "PostgreSQL", "psql": "PostgreSQL",
        "sqlite": "SQLite", "plsql": "PL/SQL", "graphql": "GraphQL", "gql": "GraphQL",
        "proto": "Protobuf", "protobuf": "Protobuf",
        "markdown": "Markdown", "md": "Markdown", "latex": "LaTeX", "tex": "TeX",
        "dockerfile": "Dockerfile", "docker": "Dockerfile", "makefile": "Makefile",
        "make": "Makefile", "cmake": "CMake", "nginx": "Nginx",
        "terraform": "Terraform", "hcl": "HCL", "nix": "Nix",
        "diff": "Diff", "patch": "Diff", "git": "Git", "regex": "Regex",
        "http": "HTTP", "mermaid": "Mermaid", "plantuml": "PlantUML",
        "text": "Text", "txt": "Text", "plaintext": "Text", "plain": "Text",
        "log": "Log", "applescript": "AppleScript", "swiftui": "SwiftUI",
        "wasm": "WebAssembly", "wat": "WebAssembly",
    ]
}

/// The full-screen reader a code block's expand button opens, given the
/// block's language and code. The host provides it, since a reader is page
/// chrome (Oryn: `AssistantCodeReaderView`, set where an answer's document
/// view is built). Without one the block shows only its copy button.
public struct AssistantCodeReader {
    public let makeView: @MainActor (_ language: String?, _ code: String) -> AnyView

    public init(
        makeView: @escaping @MainActor (_ language: String?, _ code: String) -> AnyView
    ) {
        self.makeView = makeView
    }
}

/// What a code block's card is drawn with, behind its header and code. The
/// host provides it (Oryn, 12-09: the chat bubbles' glass); without one the
/// card is the table cards' fill (`AssistantCodeBlockView.background(for:)`).
/// Only the backing changes: the block's layout and text do not.
public struct AssistantCodeBlockSurface {
    public let makeBackground: @MainActor (_ cornerRadius: CGFloat) -> AnyView

    public init(
        makeBackground: @escaping @MainActor (_ cornerRadius: CGFloat) -> AnyView
    ) {
        self.makeBackground = makeBackground
    }
}

extension EnvironmentValues {
    /// The full-screen code reader (`AssistantCodeReader`); none unless the
    /// app sets one.
    @Entry public var assistantCodeReader: AssistantCodeReader? = nil
    /// What code cards are drawn on (`AssistantCodeBlockSurface`); the
    /// table cards' fill unless the app sets one.
    @Entry public var assistantCodeBlockSurface: AssistantCodeBlockSurface? = nil
    /// The code blocks' colours (`AssistantCodeTheme`); Xcode's unless the
    /// app sets one.
    @Entry public var assistantCodeTheme: AssistantCodeTheme = .xcode
}
