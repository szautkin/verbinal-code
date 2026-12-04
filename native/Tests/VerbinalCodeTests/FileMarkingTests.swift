import XCTest
import SwiftUI
import AppKit
import simd
import TestSupport
@testable import VerbinalCode

/// The file-MARKING story (P1-P3 of dev_info/file-marking-ux-plan.md): shape marks actually render,
/// the bulk Mark verbs mutate sprays/styles in one batch, and marks.json round-trips through the
/// committable repo store with the same echo-guard rules as the overlay.
@MainActor
final class FileMarkingTests: XCTestCase {
    private var repoRoot: URL!

    override func setUp() {
        super.setUp()
        repoRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VerbinalMarks-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: repoRoot, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: repoRoot); super.tearDown() }

    private func makeModel() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("marks"))
        m.repo = RepoModel(root: repoRoot.path, files: [
            FileEntry(path: "src/a.ts", loc: 120, bytes: 1200),
            FileEntry(path: "src/b.ts", loc: 80, bytes: 800),
            FileEntry(path: "lib/x.ts", loc: 60, bytes: 600),
        ])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        return m
    }

    // MARK: P2 — a file SHAPE override renders as that shape (it was silently ignored before)

    func testFileShapeOverrideEmitsTheShapeInBothViewModes() {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "a.ts", loc: 100, bytes: 1000),
                                                 FileEntry(path: "b.ts", loc: 100, bytes: 1000)])
        var legend = BoardLegend.default
        legend.instanceOverrides["a.ts"] = PrimitiveStyle(shape: .cone)
        for mode in [ViewMode.file, ViewMode.function] {
            let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:],
                                         callEdges: [], externalRefs: [], legend: legend, mode: mode)
            XCTAssertEqual(board.instancesByClass[.cone]?.count, 1,
                           "\(mode): the shape-marked file emits exactly one cone")
            let conePick = board.picks.first { $0.shape == .cone && NodeID.of($0.target) == "file:a.ts" }
            XCTAssertNotNil(conePick, "\(mode): the cone is pickable AS the file")
            let bPick = board.picks.first { NodeID.of($0.target) == "file:b.ts" }
            XCTAssertEqual(bPick?.shape, .prism, "\(mode): an unmarked file keeps the default box")
        }
    }

    /// A colour mark paints the WHOLE body solid — a marked multi-function file emits ONE box in the
    /// mark colour instead of its zebra-tinted function stripes ("could we also color the full body?").
    func testColorMarkPaintsTheFullBodySolid() {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "a.ts", loc: 200, bytes: 2000)])
        func fn(_ i: Int) -> FunctionSymbol {
            FunctionSymbol(name: "f\(i)", filePath: "a.ts", startLine: i * 10, endLine: i * 10 + 8, kind: .impure, isAsync: false, isExported: true)
        }
        let fns = ["a.ts": (0..<6).map(fn)]
        var legend = BoardLegend.default
        legend.instanceOverrides["a.ts"] = PrimitiveStyle(color: SIMD3<Float>(1, 0, 0))
        let marked = BoardScene.build(repo: repo, functionsByFile: fns, importsByFile: [:],
                                      callEdges: [], externalRefs: [], legend: legend, mode: .file)
        let plain = BoardScene.build(repo: repo, functionsByFile: fns, importsByFile: [:],
                                     callEdges: [], externalRefs: [], legend: .default, mode: .file)
        let markedPick = marked.picks.first { NodeID.of($0.target) == "file:a.ts" }!
        let plainPick = plain.picks.first { NodeID.of($0.target) == "file:a.ts" }!
        XCTAssertEqual(markedPick.count, 1, "the marked file is ONE solid box…")
        XCTAssertEqual(plainPick.count, 6, "…where the unmarked file keeps its six function stripes")
        let inst = marked.instancesByClass[.prism]![markedPick.local]
        XCTAssertEqual(inst.color, SIMD4<Float>(1, 0, 0, 1), "…painted the mark colour over the FULL body")
    }

    // MARK: P1 — the bulk Mark verbs (one batch over the selection)

    func testBulkSprayColorShapeAndClear() {
        let m = makeModel()
        let ids: Set<String> = ["file:src/a.ts", "file:src/b.ts"]
        m.sprayFiles(ids, colorIndex: 3)
        XCTAssertEqual(m.sprays["src/a.ts"], SprayTag(text: "A.", colorIndex: 3), "initials auto-derive from the filename")
        XCTAssertEqual(m.sprays["src/b.ts"]?.colorIndex, 3)
        m.sprayFiles(["file:src/a.ts"], colorIndex: nil)
        XCTAssertNil(m.sprays["src/a.ts"], "nil clears the spray")

        m.setFilesColor(ids, SIMD3<Float>(1, 0, 0))
        m.setFilesShape(ids, .shard)
        XCTAssertEqual(m.legend.instanceOverrides["src/a.ts"]?.color, SIMD3<Float>(1, 0, 0))
        XCTAssertEqual(m.legend.instanceOverrides["src/b.ts"]?.shape, .shard)
        m.setFilesShape(ids, nil)
        XCTAssertNil(m.legend.instanceOverrides["src/a.ts"]?.shape, "shape cleared…")
        XCTAssertNotNil(m.legend.instanceOverrides["src/a.ts"]?.color, "…but the colour mark survives")
        m.setFilesColor(ids, nil)
        XCTAssertNil(m.legend.instanceOverrides["src/a.ts"], "an all-clear entry is dropped, not kept empty")
    }

    // MARK: P3 — marks.json: determinism, echo guard, dual-write + adoption

    func testMarksShardRoundTripEchoGuardAndDeterminism() throws {
        let store = RepoOverlayStore()
        let root = repoRoot.path
        var marks = RepoMarks()
        marks.sprays = ["src/a.ts": SprayTag(text: "AA", colorIndex: 2)]
        marks.fileStyles = ["src/a.ts": PrimitiveStyle(shape: .cone, color: SIMD3<Float>(1, 0, 0))]
        XCTAssertEqual(RepoOverlayStore.encode(marks), RepoOverlayStore.encode(marks), "byte-deterministic")
        store.saveMarks(marks, root: root)
        XCTAssertEqual(store.loadMarks(root: root), marks, "round-trips losslessly")
        XCTAssertNil(store.loadMarksIfExternallyChanged(root: root), "our own write is not an external change")

        var theirs = marks
        theirs.sprays["lib/x.ts"] = SprayTag(text: "XX", colorIndex: 5)
        try RepoOverlayStore.encode(theirs)!.write(to: RepoOverlayStore.url(root: root, file: RepoOverlayStore.marksFileName))
        XCTAssertEqual(store.loadMarksIfExternallyChanged(root: root), theirs, "a foreign write is adopted")

        store.remove(root: root)
        XCTAssertNil(store.loadMarks(root: root), "remove() clears the marks shard with the overlay")
    }

    /// Offscreen render of the pinned file card with the new MARK section (colour swatches + shape picker)
    /// above SPRAY — written to /tmp/verbinal-file-card.png for eyeballing.
    func testFileCardRendersMarkSection() throws {
        let m = makeModel()
        m.legend.instanceOverrides["src/a.ts"] = PrimitiveStyle(shape: .cone, color: SIMD3<Float>(0.95, 0.25, 0.25))
        m.sprays["src/a.ts"] = SprayTag(text: "AB", colorIndex: 2)
        let size = NSSize(width: 300, height: 470)
        let host = NSHostingView(rootView:
            ScreenCard(path: "src/a.ts", repo: m.repo!, model: m)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        host.displayIfNeeded()
        guard let rep = EditorRender.offscreenRep(for: host) else { throw XCTSkip("host cannot rasterize a bitmap") }
        if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-file-card.png"))
            print("[file-card] wrote /tmp/verbinal-file-card.png px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }

    /// Offscreen render of the pinned island card in its editable form (colour well + rename + purpose) for a slab —
    /// written to /tmp/verbinal-slab-card.png for eyeballing the spacing.
    func testSlabCardRendersEditableChrome() throws {
        let m = makeModel()
        m.repo = RepoModel(root: repoRoot.path, files: ["a", "b", "c", "d"].map { FileEntry(path: "s/\($0).swift", loc: 40, bytes: 400) })
        m.setBasesMode(true)
        let id = m.createSlab(name: "Slab 3", rule: GroupRule(under: "s"))
        let size = NSSize(width: 320, height: 520)
        let host = NSHostingView(rootView:
            IslandCard(model: m, key: id, pinned: true)
                .frame(width: size.width, height: size.height)
                .background(Color(red: 0.11, green: 0.12, blue: 0.14))
                .preferredColorScheme(.dark))
        host.frame = NSRect(origin: .zero, size: size)
        host.wantsLayer = true
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
        host.displayIfNeeded()
        guard let rep = EditorRender.offscreenRep(for: host) else { throw XCTSkip("host cannot rasterize a bitmap") }
        if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: "/tmp/verbinal-slab-card.png"))
            print("[slab-card] wrote /tmp/verbinal-slab-card.png px=\(rep.pixelsWide)x\(rep.pixelsHigh)")
        }
    }

    func testModelDualWritesMarksAndAdoptsExternalOnes() throws {
        let m = makeModel()
        m.projectStore.activate(repoRoot: repoRoot.path, name: "t")
        m.setRepoStorage(true)   // writes overlay.json AND marks.json

        m.sprayFiles(["file:src/a.ts"], colorIndex: 1)
        m.setFilesShape(["file:src/a.ts"], .sphere)
        m.flushOverlaySave()     // land the debounced marks write now
        let onDisk = m.projectStore.repoStore.loadMarks(root: repoRoot.path)
        XCTAssertEqual(onDisk?.sprays["src/a.ts"]?.colorIndex, 1, "sprays dual-write to marks.json")
        XCTAssertEqual(onDisk?.fileStyles["src/a.ts"]?.shape, .sphere, "file styles dual-write too")

        // A teammate's marks arrive (different spray + a colour on another file) → adopted live.
        var theirs = onDisk!
        theirs.sprays["src/b.ts"] = SprayTag(text: "WIP", colorIndex: 0)
        theirs.fileStyles["lib/x.ts"] = PrimitiveStyle(color: SIMD3<Float>(0, 1, 0))
        try RepoOverlayStore.encode(theirs)!
            .write(to: RepoOverlayStore.url(root: repoRoot.path, file: RepoOverlayStore.marksFileName))
        m.applyRepoChanges([RepoOverlayStore.marksRelPath], structural: false)
        XCTAssertEqual(m.sprays["src/b.ts"]?.text, "WIP", "a pulled spray applies live")
        XCTAssertEqual(m.legend.instanceOverrides["lib/x.ts"]?.color, SIMD3<Float>(0, 1, 0), "…and a pulled colour mark")
        XCTAssertEqual(m.legend.instanceOverrides["src/a.ts"]?.shape, .sphere, "existing marks survive the merge")
    }
}
