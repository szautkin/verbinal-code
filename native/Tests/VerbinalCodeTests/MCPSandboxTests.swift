import XCTest
import Foundation
@testable import VerbinalCode

/// The sandbox-aware sidecar + real-home resolution that lets the MCP bridge find the running app's
/// socket under App Store sandboxing (App Group container) while still working in unsandboxed dev builds.
final class MCPSandboxTests: XCTestCase {

    /// `read(directories:)` probes in order, first non-empty hit wins; a missing dir yields nil.
    func testSidecarReadProbesDirectoriesInOrder() throws {
        let fm = FileManager.default
        let a = fm.temporaryDirectory.appendingPathComponent("verbinal-sc-a-\(getpid())", isDirectory: true)
        let b = fm.temporaryDirectory.appendingPathComponent("verbinal-sc-b-\(getpid())", isDirectory: true)
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: a); try? fm.removeItem(at: b) }

        // Only b has a sidecar — probing [a, b] still finds it; the newline is trimmed.
        try Data("/tmp/verbinal.sock\n".utf8).write(to: b.appendingPathComponent(MCPSidecar.fileName))
        XCTAssertEqual(MCPSidecar.read(directories: [a, b]), "/tmp/verbinal.sock")

        // First hit wins: a's value shadows b's.
        try Data("/tmp/first.sock".utf8).write(to: a.appendingPathComponent(MCPSidecar.fileName))
        XCTAssertEqual(MCPSidecar.read(directories: [a, b]), "/tmp/first.sock")

        // No sidecar anywhere → nil.
        let empty = fm.temporaryDirectory.appendingPathComponent("verbinal-sc-empty-\(getpid())", isDirectory: true)
        XCTAssertNil(MCPSidecar.read(directories: [empty]))
    }

    /// An empty / whitespace-only sidecar is treated as absent (never returned as a socket path).
    func testSidecarIgnoresEmptyFile() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("verbinal-sc-blank-\(getpid())", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try Data("   \n".utf8).write(to: dir.appendingPathComponent(MCPSidecar.fileName))
        XCTAssertNil(MCPSidecar.read(directories: [dir]))
    }

    /// The suggested socket path must fit Darwin's 104-byte `sockaddr_un.sun_path`.
    func testSuggestedSocketPathFitsSunPath() {
        XCTAssertLessThanOrEqual(MCPSidecar.suggestedSocketPath().utf8.count, 104)
    }

    /// The app's `write()` and the bridge's default `read()` must resolve to the same directories — otherwise the
    /// bridge can't find the running app's socket. Checked without touching them: this test used to write the REAL
    /// file and then delete it, so every test run cut the person's running app off from their assistants (QA pass 4).
    func testTheBridgeLooksWhereTheAppWrites() {
        let hosts = MCPSidecar.hostCandidates(), reads = MCPSidecar.candidateDirectories()
        XCTAssertFalse(hosts.isEmpty)
        XCTAssertEqual(Array(reads.prefix(hosts.count)), hosts, "the bridge probes every place the app may write, first")
    }

    /// The real write → read → clear round trip, in a folder of its own (the harness override), never the person's.
    func testSidecarWriteThenDefaultReadRoundTrips() throws {
        let dir = NSTemporaryDirectory() + "verbinal-sidecar-\(getpid())"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        setenv("VERBINAL_MCP_DIR", dir, 1)
        defer { unsetenv("VERBINAL_MCP_DIR"); try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertEqual(MCPSidecar.candidateDirectories().map(\.path), [dir], "only its own folder")
        let path = "/tmp/verbinal-roundtrip-\(getpid()).sock"
        MCPSidecar.write(socketPath: path)
        XCTAssertEqual(MCPSidecar.read(), path)
        MCPSidecar.clear()
        XCTAssertNil(MCPSidecar.read())
    }

    /// App Group id is team-ID-prefixed (a macOS requirement) and matches the entitlements bundle id.
    func testAppGroupIdentifierShape() {
        XCTAssertTrue(MCPSidecar.appGroupID.hasSuffix(MCPSidecar.appBundleID),
                      "App Group should be <TEAMID>.\(MCPSidecar.appBundleID)")
        XCTAssertEqual(MCPSidecar.appGroupID, "A4ABW5VD88." + MCPSidecar.appBundleID, "App Group is exactly <TEAMID>.<bundleID>")
    }

    /// `realHomeDirectory` (passwd-derived) is the REAL `~`, never an app container — that's the whole
    /// point of using `getpwuid` instead of `homeDirectoryForCurrentUser` in a sandbox.
    func testRealHomeIsNotAContainerPath() {
        let home = MCPIntegrationService.realHomeDirectory.path
        XCTAssertFalse(home.isEmpty)
        XCTAssertFalse(home.contains("/Library/Containers/"),
                       "passwd home is the real ~, not the sandbox container")
    }
}
