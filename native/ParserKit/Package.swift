// swift-tools-version: 6.0
import PackageDescription

// ParserKit — the pure-Swift parsing/highlighting library Verbinal Code links.
//
// INVARIANT: only the library products below (all pure Swift) are vended. tree-sitter is added
// later ONLY as a dependency of a test-support `Oracle` target (differential validation oracle),
// so it can never enter a consumer's link graph. The shipped app contains zero tree-sitter.
//
// swift-syntax is pinned to the Swift-6.3-aligned major (603.x). It is a compiler-coupled pin:
// bump it in lockstep with the toolchain.
let package = Package(
    name: "ParserKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ParserKit", targets: ["ParserKit"]),
        .library(name: "SyntaxCore", targets: ["SyntaxCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", "603.0.0" ..< "604.0.0"),
        // Test-only differential oracle — used ONLY by the Oracle target (reachable only from
        // ConformanceTests). No library product exposes it, so the app never links tree-sitter.
        .package(url: "https://github.com/ChimeHQ/SwiftTreeSitter.git", from: "0.8.0"),
        .package(url: "https://github.com/tree-sitter/tree-sitter-json.git", from: "0.20.0"),
        // tree-sitter-python is VENDORED as the local `TreeSitterPython` C target (below) instead of
        // an SPM dependency: upstream's manifest gates scanner.c behind a relative-path fileExists
        // check that fails under Swift-6.3 SwiftPM, leaving the external scanner unlinked.
    ],
    targets: [
        // Pure-Swift, shipped.
        .target(name: "SyntaxCore"),
        .target(name: "SwiftSyntaxAdapter", dependencies: [
            "SyntaxCore",
            .product(name: "SwiftSyntax", package: "swift-syntax"),
            .product(name: "SwiftParser", package: "swift-syntax"),
            .product(name: "SwiftDiagnostics", package: "swift-syntax"),
            .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
        ]),
        .target(name: "ParserKit", dependencies: ["SyntaxCore", "SwiftSyntaxAdapter"]),

        // Dev-only harness (not a product): `swift run Bench <dir>` over real repos.
        .executableTarget(name: "Bench", dependencies: ["ParserKit"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),

        .testTarget(name: "ParserKitTests", dependencies: ["ParserKit"]),

        // Vendored tree-sitter grammars (C). Test-only: reachable only via Oracle below.
        .target(name: "TreeSitterPython",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterJavaScript",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterJava",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterGo",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterC",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterCpp",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterCSharp",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),
        .target(name: "TreeSitterRust",
                exclude: ["PROVENANCE.md"],
                publicHeadersPath: "include",
                cSettings: [.headerSearchPath(".")]),

        // Test-support: the tree-sitter oracle. Reachable ONLY from ConformanceTests — no product
        // depends on it, so the shipped app links zero tree-sitter (enforced by the pre-push nm scan).
        .target(name: "Oracle", dependencies: [
            .product(name: "SwiftTreeSitter", package: "SwiftTreeSitter"),
            .product(name: "TreeSitterJSON", package: "tree-sitter-json"),
            "TreeSitterPython",
            "TreeSitterJavaScript",
            "TreeSitterJava",
            "TreeSitterGo",
            "TreeSitterC",
            "TreeSitterCpp",
            "TreeSitterRust",
            "TreeSitterCSharp",
        ]),
        // The committed soundness corpus lives under Tests/ConformanceTests/Corpus and is made up of
        // real-extension source files (.c/.rs/.cs/…). Declaring it as a copied RESOURCE tells SwiftPM
        // those are data, not test sources to compile, and ships the tree to Bundle.module at runtime.
        .testTarget(name: "ConformanceTests", dependencies: ["ParserKit", "Oracle"],
                    resources: [.copy("Corpus")]),
    ]
)
