import XCTest
@testable import VerbinalCode

/// Low-signal file detection + the noise-display modes (shrunk / real / hidden) that keep lockfiles and
/// other generated bloat from dwarfing real code in CodeWorld.
final class NoiseDisplayTests: XCTestCase {

    func testIsLowSignalPatterns() {
        for p in ["package-lock.json", "app/yarn.lock", "Cargo.lock", "go.sum", "Package.resolved",
                  "dist/app.min.js", "x/styles.min.css", "bundle.js.map", "__snapshots__/x.snap",
                  "api/user.pb.go", "proto/user_pb2.py", "model.freezed.dart", "schema.generated.swift"] {
            XCTAssertTrue(FileSignal.isLowSignal(p), "\(p) should be low-signal")
        }
        for p in ["src/App.swift", "main.ts", "components/Button.tsx", "lib/util.py", "README.md",
                  "config.json", "admin.json", "examine.js"] {
            XCTAssertFalse(FileSignal.isLowSignal(p), "\(p) should NOT be low-signal")
        }
    }

    func testLargeAssetsAndGlobalStylesAreLowSignal() {
        XCTAssertTrue(FileSignal.isLowSignal("app/globals.css"), "global stylesheet by name (any size)")
        XCTAssertTrue(FileSignal.isLowSignal(path: "app/globals.css", loc: 40))
        // big non-code asset/data/style → low-signal by SIZE
        XCTAssertTrue(FileSignal.isLowSignal(path: "styles/theme.css", loc: 600))
        XCTAssertTrue(FileSignal.isLowSignal(path: "data/cities.json", loc: 5000))
        XCTAssertTrue(FileSignal.isLowSignal(path: "assets/logo.svg", loc: 800))
        // small ones stay full-size
        XCTAssertFalse(FileSignal.isLowSignal(path: "components/Button.css", loc: 30))
        XCTAssertFalse(FileSignal.isLowSignal(path: "tsconfig.json", loc: 40))
        // real code is never size-dampened — even big + in an unparsed language
        XCTAssertFalse(FileSignal.isLowSignal(path: "server/main.go", loc: 2000))
        XCTAssertFalse(FileSignal.isLowSignal(path: "src/App.tsx", loc: 2000))
    }

    func testVisualLOCAndDampened() {
        XCTAssertEqual(FileSignal.visualLOC(path: "package-lock.json", loc: 18000, dampen: true), FileSignal.dampedCap)
        XCTAssertEqual(FileSignal.visualLOC(path: "package-lock.json", loc: 18000, dampen: false), 18000)
        XCTAssertEqual(FileSignal.visualLOC(path: "src/App.swift", loc: 200, dampen: true), 200)
        let files = [FileEntry(path: "src/App.swift", loc: 200, bytes: 2000),
                     FileEntry(path: "package-lock.json", loc: 18000, bytes: 600000)]
        let d = FileSignal.dampened(files, true)
        XCTAssertEqual(d.first { $0.path == "src/App.swift" }?.loc, 200)
        XCTAssertEqual(d.first { $0.path == "package-lock.json" }?.loc, FileSignal.dampedCap)
        XCTAssertEqual(FileSignal.dampened(files, false).map(\.loc), files.map(\.loc), "dampen=false is a no-op")
    }

    @MainActor
    func testDisplayRepoModes() {
        let m = AppModel.shared
        let savedRepo = m.repo, savedMode = m.noiseDisplay
        defer { m.repo = savedRepo; m.setNoiseDisplay(savedMode) }
        m.repo = RepoModel(root: "/r", files: [FileEntry(path: "src/App.swift", loc: 200, bytes: 4000),
                                               FileEntry(path: "package-lock.json", loc: 18000, bytes: 600000)])
        func lock() -> FileEntry? { m.displayRepo?.files.first { $0.path == "package-lock.json" } }
        func app() -> FileEntry? { m.displayRepo?.files.first { $0.path == "src/App.swift" } }

        m.setNoiseDisplay(.real)
        XCTAssertEqual(lock()?.loc, 18000); XCTAssertEqual(app()?.loc, 200)
        m.setNoiseDisplay(.shrunk)
        XCTAssertEqual(lock()?.loc, FileSignal.dampedCap, "lockfile shrunk")
        XCTAssertEqual(app()?.loc, 200, "real code unchanged")
        m.setNoiseDisplay(.hidden)
        XCTAssertNil(lock(), "lockfile hidden")
        XCTAssertEqual(m.displayRepo?.files.count, 1)
    }

    @MainActor
    func testMCPSetNoiseDisplay() {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = m.noiseDisplay; defer { m.setNoiseDisplay(saved) }
        XCTAssertTrue(actions.setNoiseDisplay("hidden").contains("hiding"))
        XCTAssertEqual(m.noiseDisplay, .hidden)
        XCTAssertEqual(actions.setNoiseDisplay("real"), "showing real LOC-based size for all files")
        XCTAssertEqual(actions.setNoiseDisplay("bogus"), ToolOutcome.fail("unknown mode: bogus — use shrunk | real | hidden"))
    }

    /// End to end: a giant lockfile gets a far smaller footprint than a modest code file under .shrunk,
    /// and a larger one under .real — proving the dampening flows into the actual board layout.
    func testLockfileFootprintShrinksOnBoard() {
        let files = [FileEntry(path: "src/App.swift", loc: 300, bytes: 6000),
                     FileEntry(path: "package-lock.json", loc: 18000, bytes: 600000)]
        func lockArea(_ dampen: Bool) -> Float {
            let board = BoardScene.build(repo: RepoModel(root: "/r", files: FileSignal.dampened(files, dampen)),
                                         functionsByFile: [:], importsByFile: [:], callEdges: [], externalRefs: [], mode: .file)
            // the lockfile pick AABB footprint (width × depth)
            for p in board.picks {
                if case .file("package-lock.json") = p.target { return (p.mx.x - p.mn.x) * (p.mx.z - p.mn.z) }
            }
            return 0
        }
        XCTAssertGreaterThan(lockArea(false), lockArea(true) * 4,
                             "the lockfile's real-size footprint dwarfs its shrunk one")
    }
}
