import Foundation

/// A formula in copied text.
nonisolated enum AssistantMarkdownFormulaText {
    /// The formula's LaTeX without the typography Markdown gives a formula
    /// too: `f'` arrives as `f’` and `...` as `…`, which TeX does not read.
    /// Spacing commands (`\,`) are plain spaces by the time a formula is
    /// drawn, and stay so.
    static func latex(_ drawn: String) -> String {
        var latex = drawn.trimmingCharacters(in: .whitespacesAndNewlines)
        guard latex.contains(where: { "’′″‴…⋯".contains($0) }) else { return latex }
        for (typographic, plain) in [("’", "'"), ("′", "'"), ("″", "''"), ("‴", "'''")] {
            latex = latex.replacingOccurrences(of: typographic, with: plain)
        }
        for (dots, command) in [("…", #"\\ldots"#), ("⋯", #"\\cdots"#)] {
            // A letter after the command would become part of its name.
            latex = latex
                .replacingOccurrences(
                    of: dots + "(?=[A-Za-z])", with: command + " ", options: .regularExpression
                )
                .replacingOccurrences(of: dots, with: command, options: .regularExpression)
        }
        return latex
    }

    /// The LaTeX between the delimiters most apps read.
    static func source(_ drawn: String, isDisplay: Bool) -> String {
        let latex = latex(drawn)
        return isDisplay ? "$$\(latex)$$" : "$\(latex)$"
    }

    /// One line of Unicode where that says exactly what the formula says
    /// (`F=GMm/r²`, `90°`, `(a+b)/(2c)`), and the LaTeX otherwise.
    ///
    /// Stricter than `AssistantMarkdownMathRenderer.renderUnicode`, which
    /// always returns something close, for a label or a search: it writes
    /// `\frac{a+b}{c}` as `a+b⁄c` and drops the arrow of `\vec{F}`. Copied
    /// text is used as if it were the formula. When in doubt, brackets; when
    /// brackets do not help, the LaTeX.
    static func readable(_ drawn: String, isDisplay: Bool) -> String {
        let latex = latex(drawn)
        // `\\P` is a row break before a P, or a doubly escaped `\P`.
        let isAmbiguous = latex.range(
            of: #"\\\\[A-Za-z](?![A-Za-z])"#,
            options: .regularExpression
        ) != nil
        var reader = AssistantFormulaReader(
            AssistantMarkdownMathRenderer.normalizedProviderEscapes(in: latex)
        )
        guard !isAmbiguous,
              let text = reader.terms().flatMap(AssistantFormulaTerm.line),
              !text.isEmpty else {
            return source(drawn, isDisplay: isDisplay)
        }
        return text
    }
}

/// What a formula is made of, as far as one line of text can write it.
/// Braces draw nothing and leave no term: what is in them is read as if it
/// stood there without them, which is also how it is typeset.
private nonisolated indirect enum AssistantFormulaTerm {
    case letter(String)
    case number(String)
    /// Raised or lowered characters, belonging to what is before them.
    case script(String, isRaised: Bool)
    /// `sin`, `log`: a name with an argument.
    case function(String)
    /// Upright text.
    case word(String)
    /// `+`, `=`, `→`: ends a term on both sides.
    case sign(String)
    /// `·`, `×`: a fraction may follow it as it is.
    case times(String)
    case opening(String)
    case closing(String)
    /// A comma or a semicolon.
    case separator(String)
    case fullStop(String)
    /// `!` and `'`: apply to what is before them.
    case mark(String)
    /// `∂`, `∇`: apply to what is after them.
    case prefix(String)
    /// Anything else, such as `|` and `∑`: nothing is assumed about it.
    case other(String)
    /// `{}` before a script: what the script stands on instead of the term
    /// before it (`2\,{}^{1}H`).
    case base
    /// - Parameter endsCommand: it follows a command's name, where TeX needs
    ///   it to end the name; it does not say that a space was meant.
    case space(endsCommand: Bool)
    /// `\quad`: parts two formulas.
    case gap
    case fraction([AssistantFormulaTerm], [AssistantFormulaTerm])
    case root([AssistantFormulaTerm])

    static func line(_ terms: [AssistantFormulaTerm]) -> String? {
        var result = ""
        // Whether the last term but spaces has one before it.
        var isSpaced = false
        for (index, term) in terms.enumerated() {
            let before = terms[..<index].last { !$0.isSpace }
            let after = terms[(index + 1)...].first { !$0.isSpace }
            if case .function? = terms[..<index].last(where: { !$0.isSpace && !$0.isScript }),
               term.isBracketed, after?.isMultiplied == true {
                // `\cos\frac{a}{b}t` is not cos(a/b) times t.
                return nil
            }
            guard var text = term.text(before: before, after: after) else { return nil }
            switch term {
            case .base:
                // `2{}^{1}H` would read as a power of 2.
                if result.last?.isWhitespace == false, before?.endsATerm == false { return nil }
            case .space(let endsCommand):
                // `\log _2`, and the space at the start of a group. After a
                // sign a script belongs to what follows: `+ ^4_2He`.
                if after?.isScript == true, before?.endsATerm != true { continue }
                if result.isEmpty || result.last?.isWhitespace == true { continue }
                if endsCommand, let before, let after {
                    // `\pi r` is πr and `n\times n` n×n, but `n \times n`
                    // and `U \Sigma V` keep the spaces on both sides.
                    // `\sin -x` is no difference.
                    let rest = terms[(index + 1)...]
                    let isMeant = before.isFunction && after.isBinary ? true
                        : before.isBinary ? isSpaced
                        : after.isBinary ? isFollowedBySpace(in: rest)
                        : before.isOpening ? isSpacedAtItsEnd(rest)
                        : before.isFactor && isSpacedProduct(terms[..<index], rest)
                    if !isMeant { continue }
                }
            case .gap:
                while result.last == " " { result.removeLast() }
            default:
                if result.last?.isWhitespace == false,
                   before?.isApart(from: term) == true {
                    result += " "
                }
                isSpaced = result.last?.isWhitespace == true
                // `x \text{ and }`: the text brings its own space.
                if isSpaced { text = String(text.drop(while: \.isWhitespace)) }
            }
            result += text
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Whether the first term of `rest` that is not a space has one after it.
    private static func isFollowedBySpace(
        in rest: ArraySlice<AssistantFormulaTerm>
    ) -> Bool {
        guard let index = rest.firstIndex(where: { !$0.isSpace }) else { return false }
        return rest[(index + 1)...].first?.isSpace == true
    }

    /// `\langle x \rangle` keeps both of its spaces.
    private static func isSpacedAtItsEnd(_ rest: ArraySlice<AssistantFormulaTerm>) -> Bool {
        guard let end = rest.firstIndex(where: \.isClosing), end > rest.startIndex else {
            return false
        }
        return rest[end - 1].isSpace
    }

    /// Whether other factors of the product around a space are written apart.
    private static func isSpacedProduct(
        _ before: ArraySlice<AssistantFormulaTerm>,
        _ after: ArraySlice<AssistantFormulaTerm>
    ) -> Bool {
        func hasSpace(_ terms: some Sequence<AssistantFormulaTerm>) -> Bool {
            var isAfterSpace = false
            for term in terms {
                if case .space(endsCommand: false) = term {
                    isAfterSpace = true
                } else if !term.isSpace {
                    guard term.isFactor else { return false }
                    if isAfterSpace { return true }
                }
            }
            return false
        }
        return hasSpace(before.reversed()) || hasSpace(after)
    }

    private func text(
        before: AssistantFormulaTerm?,
        after: AssistantFormulaTerm?
    ) -> String? {
        switch self {
        case .letter(let text), .number(let text), .function(let text), .word(let text),
             .sign(let text), .times(let text), .opening(let text), .closing(let text),
             .separator(let text), .fullStop(let text), .mark(let text), .prefix(let text),
             .other(let text):
            return text
        case .script(let text, let isRaised):
            // `x^a^b` is an error in TeX and would read as x to the ab.
            if case .script(_, isRaised)? = before { return nil }
            return text
        case .base:
            return ""
        case .space:
            return " "
        case .gap:
            return "  "
        case .fraction(let numerator, let denominator):
            return Self.fraction(numerator, denominator, before: before, after: after)
        case .root(let content):
            return Self.root(content, before: before, after: after)
        }
    }

    // MARK: Fractions and roots

    private static func fraction(
        _ numerator: [AssistantFormulaTerm],
        _ denominator: [AssistantFormulaTerm],
        before: AssistantFormulaTerm?,
        after: AssistantFormulaTerm?
    ) -> String? {
        // `2\frac{1}{3}` is two and a third, and in some hands two times a
        // third: neither `2(1/3)` nor `2 1/3` says both.
        if case .number? = before, isNumber(numerator), isNumber(denominator) { return nil }
        guard var over = line(numerator), !over.isEmpty,
              var under = line(denominator), !under.isEmpty else { return nil }
        // `x\frac{1}{3}` is not x1/3, `a\div\frac{b}{c}` not a÷b/c.
        let startsATerm = before?.endsATerm ?? true
        if over == "1", under == "2", startsATerm {
            switch after {
            case .script?, .mark?, .number?: break
            default: return "½"
            }
        }
        if case .root(let content)? = only(numerator) {
            guard let content = line(content) else { return nil }
            over = "√(\(content))"
        } else if !isProduct(numerator) {
            over = "(\(over))"
        }
        // `dx/dt`, but `v/(dt)`: there `dt` may be a product.
        if !isAtom(denominator), !isDerivative(numerator, denominator) {
            under = "(\(under))"
        }
        let text = over + "/" + under
        return startsATerm && after?.startsATerm ?? true ? text : "(\(text))"
    }

    private static func root(
        _ content: [AssistantFormulaTerm],
        before: AssistantFormulaTerm?,
        after: AssistantFormulaTerm?
    ) -> String? {
        // `x³√2` reads as a cube root.
        if case .script(_, isRaised: true)? = before { return nil }
        guard let text = line(content), !text.isEmpty else { return nil }
        // `√x²` reads as the square of the root, too.
        let isBare = isAtom(content)
            && !content.contains { if case .script(_, isRaised: true) = $0 { true } else { false } }
        if after?.appliesToTheTermBefore == true {
            return isBare ? "(√\(text))" : "(√(\(text)))"
        }
        if case .times? = after, isBare { return "√" + text }
        return isBare && after?.startsATerm ?? true ? "√" + text : "√(\(text))"
    }

    /// Whether a fraction may follow without brackets.
    private var endsATerm: Bool {
        switch self {
        case .sign, .times, .opening, .separator, .gap: true
        default: false
        }
    }

    /// Whether a fraction may stand before it without brackets.
    private var startsATerm: Bool {
        switch self {
        case .sign, .closing, .separator, .fullStop, .gap: true
        default: false
        }
    }

    private var appliesToTheTermBefore: Bool {
        switch self {
        case .script, .mark: true
        default: false
        }
    }

    /// Written in brackets of its own when something follows it.
    private var isBracketed: Bool {
        switch self {
        case .fraction, .root: true
        default: false
        }
    }

    /// Whether it multiplies a term right before it.
    private var isMultiplied: Bool {
        switch self {
        case .letter, .number, .fraction, .root, .opening, .prefix: true
        default: false
        }
    }

    private static func only(_ terms: [AssistantFormulaTerm]) -> AssistantFormulaTerm? {
        let terms = terms.filter { !$0.isSpace }
        return terms.count == 1 ? terms[0] : nil
    }

    private static func isNumber(_ terms: [AssistantFormulaTerm]) -> Bool {
        if case .number? = only(terms) { true } else { false }
    }

    /// `GMm`, `x₀`, `∞`, `∂L`: needs no brackets above a fraction line.
    private static func isProduct(_ terms: [AssistantFormulaTerm]) -> Bool {
        isAtom(terms) || terms.allSatisfy {
            switch $0 {
            case .letter, .number, .script, .prefix, .space(endsCommand: true): true
            default: false
            }
        }
    }

    /// One number, symbol or pair of brackets with its scripts, or the root of
    /// one: needs no brackets below a fraction line or under a root.
    private static func isAtom(_ terms: [AssistantFormulaTerm]) -> Bool {
        let terms = afterBrackets(terms.filter { !$0.isSpace })
        guard let first = terms.first,
              terms.dropFirst().allSatisfy({ if case .script = $0 { true } else { false } }) else {
            return false
        }
        switch first {
        case .letter, .number: return true
        // `\text{A+B}` and `\text{m/s}` are upright, but not one thing.
        case .word(let text):
            return terms.count == 1 && text.allSatisfy { $0.isLetter || $0.isNumber }
        case .other(let text): return terms.count == 1 && text == "∞"
        case .root(let content): return terms.count == 1 && isAtom(content)
        default: return false
        }
    }

    /// `terms` with the brackets it begins with, and all in them, as one
    /// symbol: `(1-x)ᵏ` is as much one thing as `xᵏ`.
    private static func afterBrackets(_ terms: [AssistantFormulaTerm]) -> [AssistantFormulaTerm] {
        guard terms.first?.isOpening == true else { return terms }
        var depth = 0
        for (index, term) in terms.enumerated() {
            if term.isOpening { depth += 1 }
            if term.isClosing { depth -= 1 }
            if depth == 0 { return [.letter("()")] + terms[(index + 1)...] }
        }
        return terms
    }

    private static func isDerivative(
        _ numerator: [AssistantFormulaTerm],
        _ denominator: [AssistantFormulaTerm]
    ) -> Bool {
        func isMark(_ term: AssistantFormulaTerm?) -> Bool {
            switch term {
            case .letter("d")?, .letter("Δ")?, .prefix("∂")?: true
            default: false
            }
        }
        return isProduct(numerator) && isMark(numerator.first)
            && isMark(denominator.first) && isAtom(Array(denominator.dropFirst()))
    }

    // MARK: Spaces

    fileprivate var isSpace: Bool {
        if case .space = self { true } else { false }
    }

    fileprivate var isScript: Bool {
        if case .script = self { true } else { false }
    }

    private var isFunction: Bool {
        if case .function = self { true } else { false }
    }

    private var isOpening: Bool {
        if case .opening = self { true } else { false }
    }

    private var isClosing: Bool {
        if case .closing = self { true } else { false }
    }

    private var isFactor: Bool {
        switch self {
        case .letter, .number, .script, .fraction, .root: true
        default: false
        }
    }

    /// Stands between two things, with a space on both sides or on neither.
    private var isBinary: Bool {
        switch self {
        case .sign, .times: true
        case .other(let text): !"∀∃∄∠∑∏∐∫∬∭∮¬∞∅%$#&_".contains(text)
        default: false
        }
    }

    /// `\sin\theta` is two words, `N\log N` three. Upright text is set
    /// close (`n\text{th}`, `\text{H}_2\text{SO}_4`), but `5\text{kg}` is
    /// easier to read apart, and `½ kg` has to be.
    private func isApart(from next: AssistantFormulaTerm) -> Bool {
        switch (self, next) {
        case (.function, .sign("-")), (.function, .sign("−")): true
        case (.function, _): next.isOperand || next.isFunction || next.startsWithWord
        case (_, .function): endsWithWord || isOperand || isEndOfOperand
        case (.word, _): endsWithWord && next.isOperand
        case (.number, .word), (.root, .word), (.fraction, .word), (.mark, .word):
            next.startsWithWord
        default: false
        }
    }

    private var startsWithWord: Bool {
        if case .word(let text) = self { text.first?.isLetter == true } else { false }
    }

    private var endsWithWord: Bool {
        if case .word(let text) = self { text.last?.isLetter == true } else { false }
    }

    /// Read as a whole only with spaces around it.
    fileprivate var isName: Bool {
        switch self {
        case .function: true
        case .word(let text): text.count > 1
        default: false
        }
    }

    fileprivate var isSeveralWords: Bool {
        if case .word(let text) = self { text.contains(where: \.isWhitespace) } else { false }
    }

    fileprivate var uprightText: String? {
        switch self {
        case .letter(let text), .number(let text), .word(let text): text
        default: nil
        }
    }

    private var isOperand: Bool {
        switch self {
        case .letter, .number, .root, .prefix: true
        default: false
        }
    }

    private var isEndOfOperand: Bool {
        switch self {
        case .script(let text, _): text != "°"
        case .closing, .fraction, .mark: true
        default: false
        }
    }
}

/// Reads LaTeX left to right. Every method returns nil for a formula one line
/// of Unicode cannot write, and for anything it does not know.
private nonisolated struct AssistantFormulaReader {
    private let characters: [Character]
    private var index = 0
    private var depth = 0
    /// Whether the last command read was upright text.
    private var isAfterUpright = false

    /// Braces and arguments within each other. No formula fit for one line
    /// has more, and each level is a call on the stack.
    private static let maximumDepth = 16

    init(_ latex: String) {
        characters = Array(latex)
    }

    private var next: Character? {
        index < characters.count ? characters[index] : nil
    }

    private mutating func skipSpaces() {
        while let character = next, character.isWhitespace { index += 1 }
    }

    /// Everything up to the end, or in a group up to its closing brace.
    mutating func terms(inGroup: Bool = false) -> [AssistantFormulaTerm]? {
        var terms: [AssistantFormulaTerm] = []
        while let character = next {
            if character == "}" {
                index += 1
                return inGroup ? terms : nil
            }
            if character.isWhitespace {
                let endsCommand = isAfterCommandName
                skipSpaces()
                // `\partial L` is ∂L, `\partial^2 f` ∂²f.
                if !isAfterPrefix(terms) { terms.append(.space(endsCommand: endsCommand)) }
                continue
            }
            isAfterUpright = false
            guard let more = term() else { return nil }
            // `\mathrm{Na}\mathrm{Cl}` is one word.
            if isAfterUpright, more.count == 1, case .word(let start)? = terms.last,
               let end = more[0].uprightText {
                terms[terms.count - 1] = .word(start + end)
            } else {
                terms += more
            }
        }
        return inGroup ? nil : terms
    }

    /// Whether the characters just read are a command's name.
    private var isAfterCommandName: Bool {
        var start = index
        while start > 0, characters[start - 1].isASCII, characters[start - 1].isLetter {
            start -= 1
        }
        return start < index && start > 0 && characters[start - 1] == "\\"
    }

    private func isAfterPrefix(_ terms: [AssistantFormulaTerm]) -> Bool {
        let last = terms.last { if case .script = $0 { false } else { true } }
        if case .prefix? = last { return true } else { return false }
    }

    /// The terms of a group, or one term.
    private mutating func term() -> [AssistantFormulaTerm]? {
        guard let character = next else { return nil }
        if character.isASCII, character.isNumber {
            return [.number(number())]
        }
        for (characters, isRaised) in Self.typedScripts where characters.contains(character) {
            return [.script(run(of: characters), isRaised: isRaised)]
        }
        index += 1
        switch character {
        case "\\":
            return command()
        case "{":
            guard let terms = nested({ $0.terms(inGroup: true) }) else { return nil }
            return terms.isEmpty && (next == "^" || next == "_") ? [.base] : terms
        case "^":
            return script(AssistantMarkdownMathRenderer.superscriptMap, isRaised: true)
        case "_":
            return script(AssistantMarkdownMathRenderer.subscriptMap, isRaised: false)
        case "}", "&", "%", "#", "$":
            return nil
        default:
            return [Self.symbol(character)]
        }
    }

    private mutating func nested(
        _ read: (inout Self) -> [AssistantFormulaTerm]?
    ) -> [AssistantFormulaTerm]? {
        guard depth < Self.maximumDepth else { return nil }
        depth += 1
        defer { depth -= 1 }
        return read(&self)
    }

    /// Scripts written as such: `x²`.
    private static let typedScripts: [(Set<Character>, isRaised: Bool)] = [
        (Set("⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ"), true),
        (Set("₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎"), false)
    ]

    private mutating func run(of characters: Set<Character>) -> String {
        var text = ""
        while let character = next, characters.contains(character) {
            text.append(character)
            index += 1
        }
        return text
    }

    /// `10.5` is one number.
    private mutating func number() -> String {
        var text = ""
        while let character = next {
            let isDigit = character.isASCII && character.isNumber
            let isPoint = character == "." && index + 1 < characters.count
                && characters[index + 1].isASCII && characters[index + 1].isNumber
            guard isDigit || isPoint else { break }
            text.append(character)
            index += 1
        }
        return text
    }

    /// The one term or group a command or a script applies to; of `12` only
    /// the 1.
    private mutating func argument() -> [AssistantFormulaTerm]? {
        skipSpaces()
        guard let character = next, character != "^", character != "_" else { return nil }
        if character.isASCII, character.isNumber {
            index += 1
            return [.number(String(character))]
        }
        return nested { $0.term() }
    }

    private mutating func script(
        _ map: [Character: Character],
        isRaised: Bool
    ) -> [AssistantFormulaTerm]? {
        // Scripts have no spaces: in `e^{\ln x}` the name would run into x.
        guard let terms = argument(),
              terms.allSatisfy({ !$0.isName || terms.count == 1 && !$0.isSeveralWords }),
              let operand = AssistantFormulaTerm.line(terms),
              !operand.isEmpty else { return nil }
        if isRaised, operand == "∘" { return [.script("°", isRaised: true)] }
        var text = ""
        for character in operand where !character.isWhitespace {
            // The map keeps a few letters as they are, for want of a raised
            // or lowered form.
            guard let mapped = map[character], mapped != character else { return nil }
            text.append(mapped)
        }
        return [.script(text, isRaised: isRaised)]
    }

    private mutating func command() -> [AssistantFormulaTerm]? {
        guard let first = next else { return nil }
        guard first.isASCII, first.isLetter else {
            index += 1
            switch first {
            case "{": return [.opening("{")]
            case "}": return [.closing("}")]
            case "%", "$", "#", "&", "_": return [.other(String(first))]
            case ",", ";", ":", " ", ">": return [.space(endsCommand: false)]
            case "!": return []
            case "|": return [.other("‖")]
            default: return nil
            }
        }
        var name = ""
        while let character = next, character.isASCII, character.isLetter {
            name.append(character)
            index += 1
        }
        switch name {
        case "text", "textrm", "mathrm", "operatorname":
            return upright(name)
        case "mathbb":
            // `\mathbb{R^n}`: the letters are blackboard, their scripts not.
            guard let terms = argument() else { return nil }
            var result: [AssistantFormulaTerm] = []
            for term in terms {
                switch term {
                case .letter(let letter):
                    guard letter.count == 1,
                          let symbol = AssistantMarkdownMathRenderer.blackboard(letter) else {
                        return nil
                    }
                    result.append(.letter(symbol))
                case .script:
                    result.append(term)
                default:
                    return nil
                }
            }
            return result
        case "vec", "hat", "bar", "dot", "ddot":
            guard let terms = argument(), terms.count == 1, case .letter(let letter) = terms[0],
                  letter.count == 1, let accent = Self.accents[name] else { return nil }
            return [.letter(letter + accent)]
        case "frac", "dfrac", "tfrac":
            guard let numerator = argument(), let denominator = argument() else { return nil }
            return [.fraction(numerator, denominator)]
        case "sqrt":
            skipSpaces()
            guard next != "[", let content = argument() else { return nil }
            return [.root(content)]
        case "left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
             "biggl", "biggr", "Biggl", "Biggr", "bigm", "Bigm", "biggm", "Biggm":
            // Sizes the delimiter that follows; `\left.` has none.
            skipSpaces()
            guard let delimiter = next, "()[]|/\\".contains(delimiter) else { return nil }
            return []
        case "lVert", "lvert":
            return [.opening(name == "lVert" ? "‖" : "|")]
        case "rVert", "rvert":
            return [.closing(name == "rVert" ? "‖" : "|")]
        // Two letters each, where the renderer's fallback has one or has them
        // the other way round.
        case "epsilon":
            return [.letter("ϵ")]
        case "phi":
            return [.letter("ϕ")]
        case "varphi":
            return [.letter("φ")]
        case "displaystyle", "textstyle", "limits", "nolimits":
            return []
        case "quad", "qquad":
            return [.gap]
        case "xrightarrow", "xleftarrow":
            return nil
        default:
            guard let symbol = AssistantMarkdownMathRenderer.symbol(ofCommand: name) else {
                return nil
            }
            if symbol == name { return [.function(name)] }
            return symbol.count == 1 ? symbol.first.map { [Self.symbol($0)] } : nil
        }
    }

    /// `\text` keeps its spaces; the others may hold a formula
    /// (`\mathrm{CO_2}`).
    private mutating func upright(_ command: String) -> [AssistantFormulaTerm]? {
        skipSpaces()
        guard next == "{",
              let end = characters[index...].firstIndex(of: "}") else { return nil }
        let content = String(characters[(index + 1)..<end])
            .replacingOccurrences(of: "~", with: " ")
        if !content.contains(where: { "\\{$^_".contains($0) }) {
            index = end + 1
            if content.isEmpty { return [] }
            if command == "operatorname" { return [.function(content)] }
            isAfterUpright = true
            if content.allSatisfy({ $0.isASCII && $0.isNumber }) { return [.number(content)] }
            guard content.count == 1, let character = content.first, character != " " else {
                return [.word(content)]
            }
            // `\text{+}` is a sign.
            return [Self.symbol(character)]
        }
        guard command == "mathrm" else { return nil }
        index += 1
        return nested { $0.terms(inGroup: true) }
    }

    private static let accents = [
        "vec": "\u{20D7}", "hat": "\u{0302}", "bar": "\u{0304}",
        "dot": "\u{0307}", "ddot": "\u{0308}"
    ]

    private static func symbol(_ character: Character) -> AssistantFormulaTerm {
        let text = String(character)
        switch character {
        case "+", "-", "−", "±", "∓", "=", "<", ">", "≤", "≥", "≠", "≈", "≡", "≅", "∼", "≃",
             "→", "←", "⇒", "⇐", "⇔", "↔", "↦", "⟶", "⟵", "⟷", "∈", "∉", "∝", "≪", "≫":
            return .sign(text)
        case "·", "×":
            return .times(text)
        case "(", "[", "⟨", "⌈", "⌊":
            return .opening(text)
        case ")", "]", "⟩", "⌉", "⌋":
            return .closing(text)
        case ",", ";", "，", "；":
            return .separator(text)
        case ".", "。":
            return .fullStop(text)
        case "!", "'", "’", "′":
            return .mark(text)
        case "∂", "∇":
            return .prefix(text)
        case "~":
            return .space(endsCommand: false)
        default:
            if character.isWhitespace { return .space(endsCommand: false) }
            return character.isLetter ? .letter(text) : .other(text)
        }
    }
}
