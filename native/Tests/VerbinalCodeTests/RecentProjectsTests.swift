import XCTest
import TestSupport
@testable import VerbinalCode

/// What the project switcher offers and how it names it — after the QA harnesses filled it with twenty-five
/// "verbinal-code" and "pointer-repo" items, most of them folders that no longer existed, none telling which was which.
final class RecentProjectsTests: XCTestCase {
    private func project(_ name: String, _ root: String, opened: TimeInterval) -> ProjectMeta {
        ProjectMeta(id: UUID().uuidString, name: name, repoRoot: root,
                    createdAt: Date(timeIntervalSince1970: 0), lastOpenedAt: Date(timeIntervalSince1970: opened))
    }

    func testOffersOnlyFoldersThatStillExistNewestFirst() {
        let gone = project("verbinal-code", "/tmp/verbinal-qa-scene-x/verbinal-code", opened: 30)
        let mine = project("verbinal-code", "/Users/me/projects/verbinal-code", opened: 10)
        let other = project("glaciarius", "/Users/me/projects/glaciarius", opened: 20)
        let shown = RecentProjects.visible([mine, gone, other]) { $0 != gone.repoRoot }
        XCTAssertEqual(shown.map(\.repoRoot), [other.repoRoot, mine.repoRoot], "the deleted folder is left out; newest first")
    }

    func testTheListIsShort() {
        let many = (0..<25).map { project("p\($0)", "/r/p\($0)", opened: TimeInterval($0)) }
        let shown = RecentProjects.visible(many) { _ in true }
        XCTAssertEqual(shown.count, RecentProjects.limit)
        XCTAssertEqual(shown.first?.name, "p24", "the ten most recent, newest first")
    }

    func testSameNamesSayWhereTheyLive() {
        let home = "/Users/me"
        let a = project("verbinal-code", "/Users/me/projects/verbinal-code", opened: 2)
        let b = project("verbinal-code", "/Volumes/work/verbinal-code", opened: 1)
        let c = project("glaciarius", "/Users/me/projects/glaciarius", opened: 3)
        let t = RecentProjects.titles([a, b, c], home: home)
        XCTAssertEqual(t[a.id], "verbinal-code — ~/projects")
        XCTAssertEqual(t[b.id], "verbinal-code — /Volumes/work")
        XCTAssertEqual(t[c.id], "glaciarius", "a name nothing else shares stays just the name")
        XCTAssertNotEqual(t[a.id], t[b.id])
    }

    func testAFolderDirectlyInHomeReadsTilde() {
        XCTAssertEqual(RecentProjects.where_("/Users/me/repo", home: "/Users/me"), "~")
        XCTAssertEqual(RecentProjects.where_("/Users/meg/repo", home: "/Users/me"), "/Users/meg", "a prefix of home's name is not home")
    }

    /// A development harness keeps its projects to itself; the packaged app never reads the variable.
    func testHarnessProjectsStayOutOfThePersonsList() {
        let env = ["VERBINAL_PROJECTS_DIR": "/tmp/harness-run/projects"]
        XCTAssertEqual(ProjectStore.developmentBase(environment: env, packaged: false)?.path, "/tmp/harness-run/projects")
        XCTAssertNil(ProjectStore.developmentBase(environment: env, packaged: true), "the packaged app ignores it")
        XCTAssertNil(ProjectStore.developmentBase(environment: [:], packaged: false), "unset: the app's own store")
        XCTAssertNil(ProjectStore.developmentBase(environment: ["VERBINAL_PROJECTS_DIR": ""], packaged: false))
    }

    /// …and its settings: a QA run's view toggles never reach the person's app.
    func testHarnessSettingsStayOutOfThePersonsApp() {
        let env = ["VERBINAL_DEFAULTS_SUITE": "/tmp/harness-run/settings"]
        XCTAssertEqual(AppDefaults.developmentSuite(environment: env, packaged: false), "/tmp/harness-run/settings")
        XCTAssertNil(AppDefaults.developmentSuite(environment: env, packaged: true), "the packaged app ignores it")
        XCTAssertNil(AppDefaults.developmentSuite(environment: [:], packaged: false), "unset: the standard store")
    }

    /// …and its MCP socket: a QA run's app took over the file the person's assistants read (QA pass 4), so their
    /// bridges reached the test app, and nothing once it quit.
    func testHarnessMCPSocketStaysOutOfThePersonsApp() {
        let env = ["VERBINAL_MCP_DIR": "/tmp/harness-run/mcp"]
        XCTAssertEqual(AppDefaults.developmentMCPDirectory(environment: env, packaged: false)?.path, "/tmp/harness-run/mcp")
        XCTAssertNil(AppDefaults.developmentMCPDirectory(environment: env, packaged: true), "the packaged app ignores it")
        XCTAssertNil(AppDefaults.developmentMCPDirectory(environment: [:], packaged: false), "unset: the shared folders")
    }
}
