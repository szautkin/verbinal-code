import XCTest
import TestSupport
@testable import VerbinalCode

/// Mac App Store hardening found in the 2026-11-30 re-review — each pinned against the real behaviour it fixes.
final class AppStoreHardeningTests: XCTestCase {

    // MARK: a repository's config must never make opening it run a program

    /// `core.fsmonitor` in a repo's `.git/config` names a program that index-reading git commands EXECUTE.
    /// Verified against Apple's git 2.54: a plain `git ls-files` (and `ls-files --debug`) ran it. Every path the
    /// app reads a repository through must disable it.
    func testARepoConfiguredFsmonitorNeverRuns() throws {
        guard SystemGitRunner.isAvailable else { throw XCTSkip("needs git") }
        let dir = try TempDir.make("verbinal-fsmonitor-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        let repo = dir + "/repo", marker = dir + "/RAN", hook = dir + "/hook.sh"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        XCTAssertEqual(TestGit.git(["init", "-q"], in: repo), 0)
        try "hi".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        XCTAssertEqual(TestGit.git(["add", "a.txt"], in: repo), 0)
        try "#!/bin/sh\ntouch '\(marker)'\nexit 1\n".write(toFile: hook, atomically: true, encoding: .utf8)
        XCTAssertEqual(chmod(hook, 0o755), 0)
        XCTAssertEqual(TestGit.git(["config", "core.fsmonitor", hook], in: repo), 0)

        _ = RepoLoader.workingPaths(root: repo, maxFiles: 100)              // the load + watcher listing
        _ = RepoLoader.indexEntries(root: repo)                              // the Tier 0 index read
        _ = SystemGitRunner.shared.run(RepoLoader.lsFilesArgs(root: repo))   // the shared runner itself
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "the repo's fsmonitor program was executed")
        XCTAssertEqual(SystemGitRunner.hardening, ["-c", "core.fsmonitor=false"])
    }

    // MARK: never wake the Command Line Tools shim on a Mac without them

    /// `/usr/bin/git` is a shim that offers to install the Command Line Tools when RUN on a Mac without them — so
    /// availability is decided by looking for a real git first, without executing anything.
    func testGitIsLookedForWithoutRunningTheShim() throws {
        let dir = try TempDir.make("verbinal-devdir-")
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertNil(SystemGitRunner.installedGit(developerDirs: [dir + "/none", dir]), "no git installed → absent")
        try FileManager.default.createDirectory(atPath: dir + "/usr/bin", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dir + "/usr/bin/git", contents: Data("#!/bin/sh\n".utf8),
                                       attributes: [.posixPermissions: 0o755])
        XCTAssertEqual(SystemGitRunner.installedGit(developerDirs: [dir + "/none", dir]), dir + "/usr/bin/git")
    }

    // MARK: "Show all" belongs to the repo it was asked for

    @MainActor
    func testShowAllDoesNotCarryOverToAnotherRepo() async throws {
        let a = try TempDir.make("verbinal-showall-a-"), b = try TempDir.make("verbinal-showall-b-")
        addTeardownBlock { for d in [a, b] { try? FileManager.default.removeItem(atPath: d) } }
        for d in [a, b] { try "x".write(toFile: d + "/x.txt", atomically: true, encoding: .utf8) }   // real folders that load
        let m = AppModel(defaults: ephemeralDefaults("showall"))
        m.repo = RepoModel(root: a, files: [FileEntry(path: "x.txt", loc: 1, bytes: 2)])
        m.showAllFiles()                                    // lifts the cap and reloads A
        XCTAssertEqual(m.effectiveFileLimit, RepoLoader.noFileLimit)
        await m.analysisTask?.value
        m.load(root: b)                                     // a DIFFERENT repo starts capped again
        XCTAssertEqual(m.effectiveFileLimit, AppModel.defaultFileLimit)
        await m.analysisTask?.value
    }
}
