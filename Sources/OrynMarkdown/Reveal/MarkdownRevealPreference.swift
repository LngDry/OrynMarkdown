import Foundation

/// How a streaming answer's new text appears: a `Profile`'s raw value, stored
/// in `UserDefaults.standard` under `defaultsKey`. It is read whenever new text
/// arrives. With Reduce Motion on, new text is drawn at once either way.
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

    /// The profile in effect: the stored one, or `defaultProfile` if none is
    /// stored. The launch environment variable `ORYN_MD_REVEAL` (`0` or `off`,
    /// `1` or `wordByWord`) overrides both, for comparing the two.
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
