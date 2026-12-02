import XCTest
@testable import VerbinalCode

/// What publishing/ tells the public — the privacy policy, the support page, the App Store form — stays what the app
/// does. Each test pins one published claim to the code that makes it true; when one fails, change the app back or
/// change the published text with it (publishing/README.md, "Claims and where they are true").
@MainActor
final class PublishedClaimsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static func text(_ path: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }
    private static let privacy = text("publishing/privacy-policy.md")
    private static let support = text("publishing/support.md")
    private static let storeForm = text("publishing/app-store-connect.md")

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appendingPathComponent(path))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], path)
    }

    func testThePublishedTextsAreThere() {
        XCTAssertTrue(Self.privacy.contains("# Privacy Policy for Verbinal Code"))
        XCTAssertTrue(Self.support.contains("support@verbinal.com"))
        XCTAssertTrue(Self.storeForm.contains("## App Review notes"))
    }

    /// “No internet access … does not request the macOS sandbox permission to make network connections.”
    func testNoNetworkEntitlementAndNoCollectedData() throws {
        let entitlements = try plist("native/VerbinalCode.entitlements")
        XCTAssertEqual(entitlements.keys.filter { $0.contains("network") }, [], "the policy says the app cannot reach the internet")
        let manifest = try plist("native/Packaging/PrivacyInfo.xcprivacy")
        XCTAssertEqual(manifest["NSPrivacyTracking"] as? Bool, false)
        XCTAssertEqual((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.count, 0, "the App Privacy answer is “no data collected”")
    }

    /// “Off by default. Nothing can connect until you turn on Allow external AI agents.”
    func testAssistantsAreOffUntilThePersonTurnsThemOn() {
        XCTAssertFalse(AppModel(defaults: ephemeralDefaults("published-claims")).mcpEnabled)
        XCTAssertTrue(Self.privacy.contains("**Off by default.**"))
    }

    /// “one hour unless you change it”.
    func testASessionEndsAfterAnHourWithoutCalls() {
        XCTAssertEqual(SessionApprovals.defaultIdleMinutes, 60)
        XCTAssertTrue(Self.privacy.contains("one hour unless you change it"))
    }

    /// The four kinds of change the published pages say go ahead without asking — and code edits ask.
    func testWhatGoesAheadWithoutAskingIsWhatThePagesSay() {
        XCTAssertEqual(ChangeKind.allCases.filter(\.allowedByDefault), [.layout, .notesMarks, .newFiles, .removeAssistantMade],
                       "privacy-policy.md, support.md and app-store-connect.md list these four — update them with the default")
        XCTAssertFalse(ChangeKind.editCode.allowedByDefault)
        for page in [Self.privacy, Self.support] {
            XCTAssertTrue(page.contains("new files"), "each page names new files among what goes ahead")
        }
    }

    /// “Logs are kept for 10 days and 10 MB in total” · “at most 200 entries”.
    func testRetentionIsWhatThePolicySays() {
        XCTAssertEqual(SessionLogStore.keepDays, 10)
        XCTAssertEqual(SessionLogStore.maxTotalBytes, 10_000_000)
        XCTAssertTrue(Self.privacy.contains("10 days and 10 MB"))
        XCTAssertTrue(Self.support.contains("kept for 10 days"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("published-claims-\(UUID()).json")
        XCTAssertEqual(AgentActivityHistory(file: file).cap, 200)
        XCTAssertTrue(Self.privacy.contains("at most 200 entries"))
    }

    /// The App Store's Support and Privacy URLs are the pages the app itself opens.
    func testTheStoreURLsAreTheOnesTheAppOpens() {
        XCTAssertTrue(Self.storeForm.contains("Support URL:** `\(AppLinks.help.absoluteString)`"))
        XCTAssertTrue(Self.storeForm.contains("Privacy Policy URL:** `\(AppLinks.privacy.absoluteString)`"))
        XCTAssertTrue(Self.privacy.contains("support@verbinal.com"))
        XCTAssertEqual(AppLinks.reportIssue.scheme, "mailto")
    }

    /// “macOS 14 Sonoma or later, on a Mac with Apple silicon.”
    func testTheRequirementsAreTheBuildSettings() {
        let project = Self.text("native/VerbinalCode.xcodeproj/project.pbxproj")
        XCTAssertTrue(project.contains("MACOSX_DEPLOYMENT_TARGET = 14.0;"))
        XCTAssertFalse(project.contains("MACOSX_DEPLOYMENT_TARGET = 13"), "the pages say macOS 14 or later")
        XCTAssertTrue(project.contains("ARCHS = arm64;"), "the pages say Apple silicon; a universal build changes them")
        XCTAssertTrue(Self.support.contains("macOS 14 Sonoma or later, on a Mac with Apple silicon"))
    }
}
