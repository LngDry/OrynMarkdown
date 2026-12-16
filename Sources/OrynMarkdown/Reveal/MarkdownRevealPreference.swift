import Foundation

/// How a streaming answer's new text appears.
/// Settings chooses it; the Markdown text views read it when text arrives.
public nonisolated enum MarkdownRevealPreference {
    public enum Profile: String, CaseIterable, Sendable {
        /// New text is drawn at once.
        case off
        /// Microsoft SwiftStreamingMarkdown's paragraph fade: word by word,
        /// 0.5 s each, a batch's words starting within 0.1 s; a new display
        /// formula fades in whole.
        case wordByWord
    }

    public static let defaultsKey = "OrynMarkdownRevealProfile"
    public static let defaultProfile = Profile.wordByWord

    /// `ORYN_MD_REVEAL` at launch (`0`/`off`, `1`/`wordByWord`) wins,
    /// for measurement arms; then the setting.
    public static var current: Profile {
        if let launchOverride { return launchOverride }
        return UserDefaults.standard.string(forKey: defaultsKey)
            .flatMap(Profile.init(rawValue:)) ?? defaultProfile
    }

    private static let launchOverride: Profile? = {
        switch ProcessInfo.processInfo.environment["ORYN_MD_REVEAL"] {
        case "0", "off": .off
        case "1", "wordByWord", "microsoft": .wordByWord
        default: nil
        }
    }()
}
