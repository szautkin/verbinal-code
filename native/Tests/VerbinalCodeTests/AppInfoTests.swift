import XCTest
@testable import VerbinalCode

/// The version shown in About is never typed twice: the packaged app reads what make-app.sh stamped into its
/// Info.plist; an unpackaged run falls back to `AppInfo.marketingVersion`, the one place a release bumps it.
final class AppInfoTests: XCTestCase {

    func testAPackagedAppReportsItsStampedVersion() {
        let v = AppInfo.version(info: ["CFBundleShortVersionString": "0.0.1", "CFBundleVersion": "812",
                                       "VerbinalGitCommit": "9ffdf0c1a2"])
        XCTAssertEqual(v, AppInfo.Version(marketing: "0.0.1", build: "812", commit: "9ffdf0c1a2"))
        XCTAssertEqual(v.display, "0.0.1 (812)")
    }

    func testAnUnpackagedRunFallsBackToTheMarketingVersion() {
        let v = AppInfo.version(info: nil)
        XCTAssertEqual(v.marketing, AppInfo.marketingVersion)
        XCTAssertEqual(v.build, "dev")
        XCTAssertNil(v.commit)
    }

    /// make-app.sh reads the version straight out of AppInfo.swift with a pattern; App Store Connect accepts one to
    /// three dot-separated whole numbers. Pin both, so an innocent edit can't break packaging or upload.
    func testTheMarketingVersionLineIsWhatPackagingReads() throws {
        let src = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/VerbinalCode/App/AppInfo.swift")
        let text = try String(contentsOf: src, encoding: .utf8)
        let line = try NSRegularExpression(pattern: #"^[ \t]*static let marketingVersion = "([0-9]+(\.[0-9]+){0,2})""#,
                                           options: .anchorsMatchLines)
        let hits = line.matches(in: text, range: NSRange(text.startIndex..., in: text))
        XCTAssertEqual(hits.count, 1, "make-app.sh expects exactly one `static let marketingVersion = \"x.y.z\"` line")
        if let h = hits.first, let r = Range(h.range(at: 1), in: text) {
            XCTAssertEqual(String(text[r]), AppInfo.marketingVersion)
        }
    }
}
