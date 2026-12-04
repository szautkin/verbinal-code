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
}

