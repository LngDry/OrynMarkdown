// swift-tools-version: 6.2

import PackageDescription

/// The compiler settings the Oryn app target builds with. The renderer moved
/// here from the app unchanged, so it keeps the same isolation and language
/// rules: Swift 5 mode, MainActor by default, and Xcode's Approachable
/// Concurrency set (SWIFT_APPROACHABLE_CONCURRENCY) plus the features the app
/// enables on its own.
let appSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("BareSlashRegexLiterals"),
    .enableUpcomingFeature("DisableOutwardActorInference"),
    .enableUpcomingFeature("GlobalActorIsolatedTypesUsability"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InferSendableFromCaptures"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "OrynMarkdown",
    platforms: [
        // Oryn's deployment target. The renderer has only been built and
        // verified there; a lower floor needs its own verification.
        .iOS("26.5"),
    ],
    products: [
        .library(name: "OrynMarkdown", targets: ["OrynMarkdown"]),
        .library(name: "OrynMarkdownManifest", targets: ["OrynMarkdownManifest"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", .upToNextMinor(from: "0.8.0")),
    ],
    targets: [
        .target(
            name: "OrynMarkdown",
            dependencies: [
                "OrynMarkdownManifest",
                .product(name: "Markdown", package: "swift-markdown"),
                "OrynSwiftMath",
            ],
            swiftSettings: appSwiftSettings
        ),
        // SwiftMath 1.7.3 with Oryn's patches, renamed so an app that also
        // uses SwiftMath (its own, or through another library) can link both:
        // two packages named SwiftMath do not resolve, and two modules of one
        // name do not link. Not a product: only the
        // renderer uses it. Only Latin Modern Math ships; see ORYN-PATCHES.md.
        .target(
            name: "OrynSwiftMath",
            exclude: ["LICENSE", "ORYN-PATCHES.md", "README-UPSTREAM.md"],
            resources: [.copy("mathFonts.bundle")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Foundation only: the persisted render-manifest contract.
        .target(
            name: "OrynMarkdownManifest",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The renderer's tests. They need no app host; the few that need a
        // host app's window, pasteboard or disk cache run in Oryn's own
        // tests. The corpus baseline is read through #filePath, not as a
        // resource.
        .testTarget(
            name: "OrynMarkdownTests",
            dependencies: ["OrynMarkdown", "OrynMarkdownManifest", "OrynSwiftMath"],
            exclude: ["Fixtures"],
            swiftSettings: appSwiftSettings
        ),
    ]
)
