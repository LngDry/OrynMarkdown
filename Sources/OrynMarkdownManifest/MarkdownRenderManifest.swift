import Foundation

// The render manifest: which blocks a streamed answer committed, so a reopen
// replays the same block boundaries instead of re-segmenting the whole text.
//
// Its own module because it is a persisted contract, not renderer code: the
// host stores it (Oryn: inside `ResponseMetadata`, JSON in the V1 store),
// and the host's model layer can depend on it without importing UIKit or
// SwiftUI. Changing a stored name or the digest breaks every saved manifest,
// which then falls back to a full re-render; see `currentVersion`.

public enum MarkdownRenderCommitSource: String, Codable, Hashable, Sendable {
    case gfm
    case legacyRecovery
    case plainTextRecovery
}

public enum MarkdownRenderPresentationKind: String, Codable, Hashable, Sendable {
    case text
    case displayMath
    case unorderedList
    case orderedList
    case quote
    case divider
    case code
    case table
}

public struct MarkdownRenderCommit: Codable, Hashable, Sendable {
    public var id: String
    public var source: String
    public var parserSource: MarkdownRenderCommitSource
    public var presentationKind: MarkdownRenderPresentationKind
    /// How deep a list block sits under list items of the other kind, which
    /// its source alone no longer shows. Absent for every other block, so a
    /// manifest without such a list encodes as it did before.
    public var listDepth: Int?

    public init(
        id: String,
        source: String,
        parserSource: MarkdownRenderCommitSource,
        presentationKind: MarkdownRenderPresentationKind,
        listDepth: Int? = nil
    ) {
        self.id = id
        self.source = source
        self.parserSource = parserSource
        self.presentationKind = presentationKind
        self.listDepth = listDepth
    }
}

/// The block boundaries an answer was drawn with, to save next to its text.
/// With it, a reopened answer is restored with exactly those boundaries
/// instead of being split into blocks again. It counts only for the same text
/// and renderer version (`isCompatible(with:rendererVersion:)`).
public struct MarkdownRenderManifest: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var rendererVersion: String
    public var contentDigest: String
    public var commitDigest: String?
    public var commits: [MarkdownRenderCommit]
    public var committedPrefixViolationCount: Int

    public init(
        rendererVersion: String,
        content: String,
        commits: [MarkdownRenderCommit],
        committedPrefixViolationCount: Int = 0
    ) {
        self.version = Self.currentVersion
        self.rendererVersion = rendererVersion
        self.contentDigest = Self.digest(content)
        self.commits = commits
        self.commitDigest = Self.digest(commits)
        self.committedPrefixViolationCount = committedPrefixViolationCount
    }

    public func isCompatible(with content: String, rendererVersion: String) -> Bool {
        version == Self.currentVersion
            && self.rendererVersion == rendererVersion
            && contentDigest == Self.digest(content)
            && commitDigest == Self.digest(commits)
            && !commits.isEmpty
    }

    private static func digest(_ commits: [MarkdownRenderCommit]) -> String {
        let canonical = commits.map { commit in
            var fields = [
                String(commit.id.utf8.count), commit.id,
                String(commit.source.utf8.count), commit.source,
                commit.parserSource.rawValue,
                commit.presentationKind.rawValue
            ]
            if let listDepth = commit.listDepth {
                fields.append("listDepth=\(listDepth)")
            }
            return fields.joined(separator: "\u{001F}")
        }.joined(separator: "\u{001E}")
        return digest(canonical)
    }

    private static func digest(_ content: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in content.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
