import XCTest
@testable import VerbinalCode

/// The version shown in About is never typed in code: the app reads its own Info.plist, which Xcode fills from the
/// target's Version (MARKETING_VERSION) and the build phase stamps with the automatic build number + commit.
final class AppInfoTests: XCTestCase {

    func testAPackagedAppReportsItsStampedVersion() {
        let v = AppInfo.version(info: ["CFBundleShortVersionString": "0.0.1", "CFBundleVersion": "812",
                                       "VerbinalGitCommit": "9ffdf0c1a2"])
        XCTAssertEqual(v, AppInfo.Version(marketing: "0.0.1", build: "812", commit: "9ffdf0c1a2"))
        XCTAssertEqual(v.display, "0.0.1 (812)")
    }

    /// A bare `swift run` binary has no bundle plist — it says so instead of inventing a number.
    func testAnUnpackagedRunSaysDevelopmentBuild() {
        let v = AppInfo.version(info: nil)
        XCTAssertEqual(v.display, "development build")
        XCTAssertEqual(v.build, "dev")
        XCTAssertNil(v.commit)
    }
}
