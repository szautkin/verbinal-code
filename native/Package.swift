// swift-tools-version: 5.9
import PackageDescription

// Verbinal Code — native macOS. Pure Swift + Metal. SwiftPM executable so it builds from
// the CLI (`swift run`) and opens directly in Xcode. See native/03-roadmap-solo.md and
// native/05-status-and-forward-plan.md.
//
// Depends on the local ParserKit package for syntax highlighting + diagnostics. Only ParserKit's
// pure-Swift library products link here; tree-sitter lives only in ParserKit's test targets, so
// the shipped executable contains none of it. The app stays on the Swift 5 language mode.
let package = Package(
    name: "VerbinalCode",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "ParserKit"),
    ],
    targets: [
        .executableTarget(
            name: "VerbinalCode",
            dependencies: [
                .product(name: "ParserKit", package: "ParserKit"),
            ],
            path: "Sources/VerbinalCode",
            // The Dock/About icon for the bare SPM binary (no .app bundle → no Info.plist icon):
            // main.swift sets NSApp.applicationIconImage from this at launch. The signed .app uses
            // Packaging/Assets.xcassets (AppIcon) via the Xcode target instead.
            resources: [.copy("Resources/AppIcon.icns"), .copy("Resources/Sounds")]
        ),
        // Test-only helpers shared across the suite (git shell-out, temp dirs, offscreen-render
        // pixel counting, JSON-RPC). XCTest is available to library targets on Apple platforms, so
        // these may use XCTUnwrap. Pure Foundation/AppKit/XCTest — no VerbinalCode symbols, so it
        // doesn't depend on the (non-importable) executable target. Not in the shipped executable.
        .target(
            name: "TestSupport",
            path: "Sources/TestSupport"
        ),
        .testTarget(
            name: "VerbinalCodeTests",
            dependencies: ["VerbinalCode", "TestSupport"],
            path: "Tests/VerbinalCodeTests",
            exclude: ["Fixtures"]   // read by path from the source tree (golden files), never bundled
        ),
    ]
)
