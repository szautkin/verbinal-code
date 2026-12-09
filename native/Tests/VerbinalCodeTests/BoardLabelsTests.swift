import XCTest
import simd
@testable import VerbinalCode

/// QA-06: the board names its sky channels, packages and best-connected files without a hover — only those big
/// enough on screen, never two names on top of each other, never over the board's own chrome.
final class BoardLabelsTests: XCTestCase {
    private func board() -> BuiltBoard {
        var b = BuiltBoard(instancesByClass: [:], picks: [
            PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3(9, 8, -1), mx: SIMD3(11, 10, 1), target: .channel(.network)),
            PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3(4, -3, 4), mx: SIMD3(6, -2, 6),
                      target: .package(module: "Metal", external: true, importers: 12)),
        ], fileRegions: [], dirRegions: [])
        b.fileFaces = ["src/Hub.swift": FileFace(center: SIMD3(0, 2, 0), halfX: 1, halfZ: 1),
                       "src/Leaf.swift": FileFace(center: SIMD3(0.4, 2, 0), halfX: 1, halfZ: 1)]
        let seg = LineSeg(a: .zero, b: SIMD3(1, 1, 1), color: .one)
        b.linksBySelectable = ["src/Hub.swift#run": [seg, seg, seg], "src/Leaf.swift": [seg]]
        return b
    }

    func testEveryKindIsNamedWithItsOwnName() {
        let a = BoardLabels.anchors(from: board())
        XCTAssertEqual(a.map(\.kind), [.channel, .package, .file, .file], "precedence: channels, packages, files")
        XCTAssertEqual(a[0].text, ExternalChannel.network.displayName)
        XCTAssertEqual(a[1].text, "Metal")
        XCTAssertEqual(a[2].text, "Hub.swift", "the best-connected file first (its functions' links count)")
    }

    /// A flat top-down projection: 1 world unit = `scale` points, the origin at the view's centre.
    private func place(scale: CGFloat, avoid: [CGRect] = []) -> [BoardLabels.Placed] {
        let size = CGSize(width: 800, height: 600)
        return BoardLabels.place(BoardLabels.anchors(from: board()), viewport: size, avoid: avoid,
                                 project: { CGPoint(x: 400 + CGFloat($0.x) * scale, y: 300 + CGFloat($0.z) * scale) },
                                 pointsPerUnit: { _ in scale })
    }

    func testNothingIsNamedUntilItIsBigEnoughToMatter() {
        XCTAssertTrue(place(scale: 2).isEmpty, "far away: no names")
        let mid = place(scale: 12).map(\.anchor.kind)
        XCTAssertTrue(mid.contains(.channel) && !mid.contains(.file), "mid-zoom: the channel, not yet the files")
        XCTAssertTrue(place(scale: 30).contains { $0.anchor.kind == .file }, "closer: the files too")
    }

    func testNoTwoNamesOverlapAndTheChromeStaysClear() {
        let chrome = CGRect(x: 0, y: 0, width: 800, height: 120)
        let placed = place(scale: 30, avoid: [chrome])
        for i in placed.indices {
            XCTAssertFalse(placed[i].rect.intersects(chrome), "\(placed[i].anchor.text) covers the chrome")
            for j in placed.indices where j > i { XCTAssertFalse(placed[i].rect.intersects(placed[j].rect)) }
        }
        let files = placed.filter { $0.anchor.kind == .file }.map(\.anchor.text)
        XCTAssertEqual(files.first, "Hub.swift", "two files 0.4 apart: the better-connected one keeps the spot")
        XCTAssertFalse(files.contains("Leaf.swift"))
    }

    /// The bounded selection picks exactly what labelling every file and sorting them picked.
    func testTheLandmarkSelectionMatchesAFullSort() {
        var rng = SystemRandomNumberGenerator()
        for trial in 0..<20 {
            var faces: [String: FileFace] = [:], degree: [String: Int] = [:]
            let n = [5, 300, 301, 2_000][trial % 4]
            for i in 0..<n {
                let path = "d\(Int.random(in: 0..<9, using: &rng))/f\(Int.random(in: 0..<100_000, using: &rng))_\(i).swift"
                faces[path] = FileFace(center: .zero, halfX: 1, halfZ: 1)
                if Int.random(in: 0..<4, using: &rng) == 0 { degree[path] = Int.random(in: 0..<6, using: &rng) }
            }
            let naive = faces.keys.map { (w: degree[$0] ?? 0, path: $0) }
                .sorted { (-$0.w, $0.path) < (-$1.w, $1.path) }.prefix(BoardLabels.maxFileCandidates).map(\.path)
            XCTAssertEqual(BoardLabels.topFiles(faces, degree: degree, limit: BoardLabels.maxFileCandidates), Array(naive))
        }
    }

    /// A big island's folders are named like a map's districts: big ones only, not the island itself, not a folder that
    /// only passes everything through — and each once it is big enough on screen.
    func testABigIslandsFoldersAreNamedAsDistrictsByZoom() {
        var b = BuiltBoard(instancesByClass: [:], picks: [], fileRegions: [], dirRegions: [])
        func put(_ dir: String, _ n: Int, x: Float, z: Float) {
            for i in 0..<n { b.fileFaces["\(dir)/f\(i).cc"] = FileFace(center: SIMD3(x + Float(i % 10), 1, z + Float(i / 10)), halfX: 0.4, halfZ: 0.4) }
        }
        put("third_party/blink/renderer/core", 900, x: 0, z: 0)
        put("third_party/blink/renderer/platform", 700, x: 20, z: 0)
        put("third_party/skia/src", 600, x: 0, z: 200)        // skia → src passes everything through: skia only
        put("third_party/tiny/x", 12, x: 50, z: 50)            // too small to name
        put("chrome/browser/ui", 400, x: 300, z: 0)            // chrome/browser is an island of its own here
        let d = BoardLabels.districtAnchors(from: b, islandRoots: ["third_party", "chrome/browser"], minFaces: 100)
        // blink/renderer holds all of blink, skia/src all of skia, browser/ui all of its island: pass-throughs, no new
        // name; tiny is under 30 files; chrome/browser is an island, named by its pill.
        // …and deeper districts are named as deep as the tint goes: renderer's core and platform split it 900 / 700.
        XCTAssertEqual(Set(d.map(\.id)), ["dir:third_party/blink", "dir:third_party/skia",
                                          "dir:third_party/blink/renderer/core", "dir:third_party/blink/renderer/platform"])
        let blink = try! XCTUnwrap(d.first { $0.id == "dir:third_party/blink" })
        XCTAssertEqual(blink.text, "blink"); XCTAssertEqual(blink.detail, "1,600 files"); XCTAssertEqual(blink.kind, .district)

        // Named by zoom: blink's buildings span ~90 units — named at 2 pt/unit (~180 pt on screen), not at 1 (~90 pt).
        XCTAssertEqual(blink.size, 89.8, accuracy: 0.01)
        func shown(_ ppu: CGFloat) -> Bool {
            BoardLabels.place([blink], viewport: CGSize(width: 2000, height: 2000),
                              project: { _ in CGPoint(x: 1000, y: 1000) }, pointsPerUnit: { _ in ppu }).count == 1
        }
        XCTAssertFalse(shown(1)); XCTAssertTrue(shown(2))
    }

    func testAHugeBoardHandsTheOverlayOnlyItsLandmarks() {
        var b = board()
        for i in 0..<2_000 { b.fileFaces["big/f\(i).swift"] = FileFace(center: .zero, halfX: 1, halfZ: 1) }
        XCTAssertEqual(BoardLabels.anchors(from: b).filter { $0.kind == .file }.count, BoardLabels.maxFileCandidates)
    }

    /// A package hangs under its island: from above, the plate hides it — so it isn't named (a name for something
    /// you can't see misleads). Beside the island, or seen from below, it is.
    func testAPackageHiddenUnderItsIslandIsNotNamed() {
        let plate = BoardLabels.Plate(minX: -10, maxX: 10, minZ: -10, maxZ: 10, y: 0)
        let under = SIMD3<Float>(2, -3, 1), beside = SIMD3<Float>(16, -3, 0)
        let above = SIMD3<Float>(0, 30, 30), below = SIMD3<Float>(0, -30, 30)
        XCTAssertTrue(BoardLabels.hidden(under, from: above, by: [plate]))
        XCTAssertFalse(BoardLabels.hidden(beside, from: SIMD3(40, 30, 0), by: [plate]))
        XCTAssertFalse(BoardLabels.hidden(under, from: below, by: [plate]))
    }

    /// While a step has the spotlight, only its own files' names (and the hop names) stay.
    func testOnlyTheSpotlitNamesStayDuringAStep() {
        let a = [BoardLabelAnchor(id: "flow:0", text: "SyntaxTree", kind: .flow, point: .zero, size: 1, weight: 1),
                 BoardLabelAnchor(id: "ch:timer", text: "Timer", kind: .channel, point: .zero, size: 1, weight: 1),
                 BoardLabelAnchor(id: "pkg:simd", text: "simd", kind: .package, point: .zero, size: 1, weight: 1),
                 BoardLabelAnchor(id: "file:a/In.swift", text: "In.swift", kind: .file, point: .zero, size: 1, weight: 1),
                 BoardLabelAnchor(id: "file:b/Out.swift", text: "Out.swift", kind: .file, point: .zero, size: 1, weight: 1)]
        XCTAssertEqual(BoardLabels.spotlit(a, files: nil).count, 5, "no step: every name")
        XCTAssertEqual(BoardLabels.spotlit(a, files: ["a/In.swift"]).map(\.text), ["SyntaxTree", "In.swift"])
    }

    /// A name never sits under the walk-through bar (it showed through the bar's material, over the caption).
    @MainActor
    func testANameKeepsClearOfTheWalkThroughBar() {
        let cam = Camera(); cam.target = .zero; cam.distance = 20; cam.elevation = 0.6; cam.azimuth = 0
        let a = [BoardLabelAnchor(id: "file:a.swift", text: "a.swift", kind: .file, point: .zero, size: 20, weight: 1)]
        let viewport = CGSize(width: 1000, height: 700)
        XCTAssertEqual(BoardLabelsOverlay.placed(a, plates: [], camera: cam, viewport: viewport).count, 1, "shown in open board")
        let bar = CGRect(x: 300, y: 250, width: 400, height: 200)   // over the board's centre, where the name hangs
        XCTAssertEqual(BoardLabelsOverlay.placed(a, plates: [], camera: cam, viewport: viewport, avoid: [bar]).count, 0)
    }

    // MARK: island pills (B1, QA3-02 / spec A)

    private func islandBoard() -> BuiltBoard {
        var b = BuiltBoard.empty
        b.plateBounds = ["slab:a": Rect(x: 0, z: 0, w: 10, d: 8), "base:b": Rect(x: 20, z: 0, w: 6, d: 6)]
        b.plateCenters = ["slab:a": SIMD3(5, 17.5, 4), "base:b": SIMD3(23, 1.5, 3)]   // a raised to 16, b on the water
        return b
    }
    private let info: [String: BoardLabels.IslandInfo] = [
        "slab:a": .init(name: "Human UI Shell", files: 59, loc: 5383, color: SIMD3(0.5, 0.3, 0.9), breaks: true),
        "base:b": .init(name: "core", files: 1, loc: 412, color: SIMD3(0.4, 0.4, 0.4)),
    ]

    func testEveryIslandOnTheBoardHasAPillAtItsOwnHeight() throws {
        let pills = BoardLabels.islandAnchors(from: islandBoard(), info: info)
        XCTAssertEqual(pills.map(\.id), ["island:slab:a", "island:base:b"], "one each, the bigger first")
        let a = try XCTUnwrap(pills.first)
        XCTAssertEqual(a.kind, .island)
        XCTAssertEqual(a.point.y, 16.3, accuracy: 1e-4, "at the raised island's own top, not on the water below it")
        XCTAssertEqual(a.rim, 5, "half the plate's span")
        // It hangs on the rim nearest the viewer, whichever side that is.
        XCTAssertEqual(BoardLabels.rimPoint(a, eye: SIMD3(5, 40, 100)), SIMD3(5, 16.3, 9))
        XCTAssertEqual(BoardLabels.rimPoint(a, eye: SIMD3(-100, 40, 4)), SIMD3(0, 16.3, 4))
        XCTAssertEqual(BoardLabels.rimPoint(a, eye: nil), a.point)
        XCTAssertEqual(a.detail, "59 files · 5.4k LOC")
        XCTAssertTrue(a.alert)
        XCTAssertEqual(pills[1].detail, "1 file · 412 LOC")
        XCTAssertEqual(pills[1].point.y, 0.3, accuracy: 1e-4)
    }

    func testAHiddenIslandHasNoPill() {
        var b = islandBoard(); b.plateBounds["base:b"] = nil; b.plateCenters["base:b"] = nil   // BoardScene.hiding drops its plate
        XCTAssertEqual(BoardLabels.islandAnchors(from: b, info: info).map(\.id), ["island:slab:a"])
    }

    func testPillsStayUnderASpotlightAndAreNamedFirst() {
        let pills = BoardLabels.islandAnchors(from: islandBoard(), info: info)
        let file = BoardLabelAnchor(id: "file:x.swift", text: "x.swift", kind: .file, point: .zero, size: 9, weight: 1)
        XCTAssertEqual(BoardLabels.spotlit(pills + [file], files: ["y.swift"]).map(\.kind), [.island, .island],
                       "islands orient the person; the file the step isn't about goes")
        XCTAssertLessThan(BoardLabelAnchor.Kind.island, .channel)
        XCTAssertLessThan(BoardLabelAnchor.Kind.flow, .island)
    }

    func testALongNameAndItsNumbersFitThePillAndPillsNeverOverlap() {
        let long = BoardLabelAnchor(id: "island:x", text: String(repeating: "N", count: 30), kind: .island, point: .zero,
                                    size: 40, weight: 1, detail: "123 files · 12.3k LOC")
        let w = BoardLabels.labelSize(long.text, kind: .island, detail: long.detail).width
        XCTAssertGreaterThan(w, CGFloat(30 + 21) * 6.0, "room for the name and its numbers")
        // Two islands whose pills would land on the same spot: the first (bigger) one wins it, the other waits.
        let a = BoardLabelAnchor(id: "island:a", text: "Alpha", kind: .island, point: .zero, size: 40, weight: 2, detail: "2 files · 10 LOC")
        let b = BoardLabelAnchor(id: "island:b", text: "Beta", kind: .island, point: SIMD3(0.1, 0, 0), size: 40, weight: 1, detail: "1 file · 5 LOC")
        let placed = BoardLabels.place([a, b], viewport: CGSize(width: 800, height: 600),
                                       project: { CGPoint(x: 400 + CGFloat($0.x) * 10, y: 300) }, pointsPerUnit: { _ in 10 })
        XCTAssertEqual(placed.map(\.anchor.id), ["island:a"])
    }

    func testAnIslandOnScreenKeepsItsNameOnScreen() throws {
        // Its point is just inside the left edge; the pill would hang half off it — it slides in instead of vanishing.
        let a = BoardLabelAnchor(id: "island:a", text: "Human UI Shell", kind: .island, point: .zero, size: 40, weight: 1,
                                 detail: "59 files · 5.4k LOC")
        let placed = BoardLabels.place([a], viewport: CGSize(width: 800, height: 600),
                                       project: { _ in CGPoint(x: 20, y: 300) }, pointsPerUnit: { _ in 10 })
        let rect = try XCTUnwrap(placed.first?.rect)
        XCTAssertEqual(rect.minX, 4, "against the edge, whole")
        let file = BoardLabelAnchor(id: "file:a", text: "AVeryLongFileName.swift", kind: .file, point: .zero, size: 40, weight: 1)
        XCTAssertTrue(BoardLabels.place([file], viewport: CGSize(width: 800, height: 600),
                                        project: { _ in CGPoint(x: 20, y: 300) }, pointsPerUnit: { _ in 10 }).isEmpty,
                      "other names keep the old rule: on screen whole, or not at all")
    }

    func testAnIslandUnderAnotherIsNotNamedOnTopOfIt() {
        // Core Types on the water, App Orchestrator raised right over it and wider: seen from above, the lower pill would
        // sit on the upper island (pass-3 capture) — it waits until the person can see its island.
        let under = BoardLabelAnchor(id: "island:low", text: "Core Types", kind: .island, point: SIMD3(0, 0.3, 0), size: 40,
                                     weight: 2, detail: "21 files · 2.1k LOC", rim: 2)
        let plateAbove = BoardLabels.Plate(minX: -6, maxX: 6, minZ: -6, maxZ: 6, y: 12)
        let placed = BoardLabels.place([under], viewport: CGSize(width: 800, height: 600), eye: SIMD3(0, 40, 4), plates: [plateAbove],
                                       project: { _ in CGPoint(x: 400, y: 300) }, pointsPerUnit: { _ in 10 })
        XCTAssertTrue(placed.isEmpty)
        // An upper island over only the near side: the pill moves to a side the person can see.
        let nearSideOnly = BoardLabels.Plate(minX: -6, maxX: 6, minZ: 1, maxZ: 6, y: 12)
        var seenAt: SIMD3<Float>?
        let moved = BoardLabels.place([under], viewport: CGSize(width: 800, height: 600), eye: SIMD3(0, 40, 4), plates: [nearSideOnly],
                                      project: { p in seenAt = p; return CGPoint(x: 400, y: 300) }, pointsPerUnit: { _ in 10 })
        XCTAssertEqual(moved.count, 1, "named from a side in sight")
        XCTAssertLessThan(seenAt?.z ?? 99, 1, "not the covered near rim (z 2)")
        XCTAssertEqual(BoardLabels.place([under], viewport: CGSize(width: 800, height: 600), eye: SIMD3(0, 40, 4), plates: [],
                                         project: { _ in CGPoint(x: 400, y: 300) }, pointsPerUnit: { _ in 10 }).count, 1)
    }

    func testTheStepsIslandsAreNamedFirst() {
        let a = BoardLabelAnchor(id: "island:a", text: "A", kind: .island, point: .zero, size: 1, weight: 9)
        let b = BoardLabelAnchor(id: "island:b", text: "B", kind: .island, point: .zero, size: 1, weight: 1)
        XCTAssertEqual(BoardLabelsOverlay.stepFirst([a, b], ["b"]).map(\.id), ["island:b", "island:a"])
        XCTAssertEqual(BoardLabelsOverlay.stepFirst([a, b], nil).map(\.id), ["island:a", "island:b"])
    }
}
