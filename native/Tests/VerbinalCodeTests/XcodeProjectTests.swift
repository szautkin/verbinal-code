import XCTest
@testable import VerbinalCode

/// The app's identity is set in Xcode (target ▸ Signing & Capabilities / General) but also spelled out where Xcode
/// can't reach: the entitlements' App Group and the two Swift constants the sandboxed app and its `mcp` bridge use
/// at run time. These tests fail the moment any of them disagree, naming the file to change.
final class XcodeProjectTests: XCTestCase {

    private static let native = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Every value of `key` in the project's build configurations (Debug + Release of every level).
    private func settings(_ key: String) throws -> Set<String> {
        let pbx = try String(contentsOf: Self.native.appendingPathComponent("VerbinalCode.xcodeproj/project.pbxproj"),
                             encoding: .utf8)
        let re = try NSRegularExpression(pattern: "\\b\(key) = \"?([^\";]+)\"?;")
        return Set(re.matches(in: pbx, range: NSRange(pbx.startIndex..., in: pbx)).compactMap {
            Range($0.range(at: 1), in: pbx).map { String(pbx[$0]) }
        })
    }

    private func plist(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.native.appendingPathComponent(relativePath))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testIdentityAgreesEverywhere() throws {
        let bundleIDs = try settings("PRODUCT_BUNDLE_IDENTIFIER"), teams = try settings("DEVELOPMENT_TEAM")
        XCTAssertEqual(bundleIDs.count, 1, "one bundle id across configurations: \(bundleIDs)")
        XCTAssertEqual(teams.count, 1, "one team across configurations: \(teams)")
        let bundleID = try XCTUnwrap(bundleIDs.first), team = try XCTUnwrap(teams.first)

        XCTAssertEqual(MCPSidecar.appBundleID, bundleID,
                       "MCP/MCPServer.swift appBundleID must match the Xcode target's Bundle Identifier")
        XCTAssertEqual(AppContainer.appGroupID, "\(team).\(bundleID)",
                       "MetaRepo/AppContainer.swift appGroupID must be <team>.<bundle id> of the Xcode target")
        let groups = try plist("VerbinalCode.entitlements")["com.apple.security.application-groups"] as? [String]
        XCTAssertEqual(groups, [AppContainer.appGroupID], "VerbinalCode.entitlements App Group")
    }

    /// The target really uses the files the rest of the repo maintains, and the version is one App Store
    /// Connect accepts (one to three dot-separated whole numbers).
    func testTheTargetIsWiredToTheRepoFiles() throws {
        XCTAssertEqual(try settings("INFOPLIST_FILE"), ["Packaging/Info.plist"])
        XCTAssertEqual(try settings("CODE_SIGN_ENTITLEMENTS"), ["VerbinalCode.entitlements"])
        // The project level keeps Xcode's `$(TARGET_NAME)` default; the target's own literal value is the app's name.
        XCTAssertEqual(try settings("PRODUCT_NAME").filter { !$0.hasPrefix("$(") }, ["Verbinal Code"],
                       "the app is “Verbinal Code”, with the space")
        let versions = try settings("MARKETING_VERSION")
        XCTAssertEqual(versions.count, 1, "one version across configurations: \(versions)")
        XCTAssertNotNil(try XCTUnwrap(versions.first).range(of: #"^[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression))

        let info = try plist("Packaging/Info.plist")
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "$(PRODUCT_BUNDLE_IDENTIFIER)")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, "$(MARKETING_VERSION)")
        XCTAssertEqual(info["CFBundleVersion"] as? String, "$(CURRENT_PROJECT_VERSION)")
        XCTAssertEqual(info["ITSAppUsesNonExemptEncryption"] as? Bool, false)
        XCTAssertEqual(try plist("VerbinalCode.entitlements")["com.apple.security.app-sandbox"] as? Bool, true)
    }
}
