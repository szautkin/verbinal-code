// swift-tools-version: 5.9
import PackageDescription

// Verbinal Code — native macOS (N0 skeleton).
// Pure Swift + Metal. SwiftPM executable so it builds from the CLI (`swift run`)
// and opens directly in Xcode. See native/03-roadmap-solo.md.
let package = Package(
    name: "VerbinalCode",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "VerbinalCode",
            path: "Sources/VerbinalCode"
        )
    ]
)
