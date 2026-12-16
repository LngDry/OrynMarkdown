import Foundation

enum AssistantMarkdownTextScanner {
    nonisolated static func isCodeFence(_ line: String) -> Bool {
        AssistantMarkdownLexicalScanner.isCodeFenceLine(line)
    }
}

extension Substring {
    nonisolated func droppingMarkdownInvisiblePrefix() -> Substring {
        drop { character in
            character.isWhitespace
                || character == "\u{FEFF}"
                || character == "\u{200B}"
                || character == "\u{200C}"
                || character == "\u{200D}"
                || character == "\u{2060}"
        }
    }
}

extension Character {
    nonisolated var isLikelyCJK: Bool {
        unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(Int(scalar.value))
                || (0x3400...0x4DBF).contains(Int(scalar.value))
        }
    }
}
