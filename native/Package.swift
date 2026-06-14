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
            path: "Sources/VerbinalCode"
        ),
        .testTarget(
            name: "VerbinalCodeTests",
            dependencies: ["VerbinalCode"],
            path: "Tests/VerbinalCodeTests"
        ),
    ]
)
