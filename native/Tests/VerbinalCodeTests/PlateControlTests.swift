import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// Moving plates (persisted per-module nudge, layered on the auto layout) + the plate base shape.
@MainActor
final class PlateControlTests: XCTestCase {
    private func repo() -> RepoModel {
        RepoModel(root: "/r", files: [FileEntry(path: "alpha/a.swift", loc: 30, bytes: 300),
                                      FileEntry(path: "beta/b.swift", loc: 30, bytes: 300)])
    }

    func testMovePlateAccumulatesAndAppliesToLayout() {
        let m = AppModel.shared
        let saved = (m.repo, m.overlay, m.platesEnabled, m.galaxyMode, m.basesMode)
        defer { m.repo = saved.0; m.overlay = saved.1; m.setPlatesEnabled(saved.2); m.setGalaxyMode(saved.3); m.setBasesMode(saved.4) }
        m.repo = repo(); m.overlay = SceneOverlay(); m.setGalaxyMode(false); m.setPlatesEnabled(true)
        m.setBasesMode(false)   // plate-offset keying is paradigm-module here; bases (the singleton DEFAULT) would key by base id and skip the nudge

        let offBefore = m.memberFileOffsets()["alpha/a.swift"] ?? .zero
        let elevBefore = m.memberFileElevations()["alpha/a.swift"] ?? 0
        m.movePlate("alpha", dx: 5, dy: 2, dz: -3)
        m.movePlate("alpha", dx: 1, dy: 0, dz: 0)   // accumulates → dx 6
        XCTAssertEqual(m.overlay.plateOffsets["alpha"], SIMD3<Float>(6, 2, -3))

        let offAfter = m.memberFileOffsets()["alpha/a.swift"] ?? .zero
        let elevAfter = m.memberFileElevations()["alpha/a.swift"] ?? 0
        XCTAssertEqual(offAfter.x - offBefore.x, 6, accuracy: 0.001, "ground X nudge applied")
        XCTAssertEqual(offAfter.y - offBefore.y, -3, accuracy: 0.001, "ground Z nudge applied (SIMD2.y = Z)")
        XCTAssertEqual(elevAfter - elevBefore, 2, accuracy: 0.001, "elevation nudge applied")

        m.resetPlateOffsets()
        XCTAssertTrue(m.overlay.plateOffsets.isEmpty, "reset clears the moves")
    }

    /// A6: Reset Plates is available whenever an island was moved — a slab move included (it read base nudges only).
    func testResetPlatesIsAvailableAfterOnlyASlabMove() {
        let m = AppModel(defaults: ephemeralDefaults("reset-plates"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = repo()
        XCTAssertFalse(m.hasPlateMoves, "nothing moved yet")
        let id = m.createSlab(name: "Alpha", rule: GroupRule(under: "alpha"))
        m.overlay.slabs[0].centerX = nil; m.overlay.slabs[0].centerZ = nil   // as created: not placed by hand
        XCTAssertFalse(m.hasPlateMoves)
        m.movePlate(id, dx: 4, dy: 0, dz: 0)
        XCTAssertTrue(m.overlay.plateOffsets.isEmpty, "a slab move is not a base nudge…")
        XCTAssertTrue(m.hasPlateMoves, "…but it is a move, so Reset Plates is on")
        m.resetPlateOffsets()
        XCTAssertFalse(m.hasPlateMoves)
    }

    func testMCPMovePlateAndShape() {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = (m.overlay, m.plateShape, m.repo, m.platesEnabled, m.basesMode)
        defer { m.overlay = saved.0; m.setPlateShape(saved.1); m.repo = saved.2; m.setPlatesEnabled(saved.3); m.setBasesMode(saved.4) }
        m.overlay = SceneOverlay(); m.repo = repo(); m.setBasesMode(false); m.setPlatesEnabled(true)
        XCTAssertTrue(actions.movePlate("alpha", 5, 0, 0).contains("moved"))
        XCTAssertEqual(m.overlay.plateOffsets["alpha"]?.x, 5)
        XCTAssertTrue(actions.movePlate("gamma", 5, 0, 0).hasPrefix(ToolOutcome.fail("nothing moved")), "no such plate: said, not stored")
        XCTAssertNil(m.overlay.plateOffsets["gamma"])
        XCTAssertTrue(actions.setPlateShape("octagon").contains("octagon"))
        XCTAssertEqual(m.plateShape, .octagon)
        XCTAssertTrue(actions.setPlateShape("bogus").contains("unknown"))
        XCTAssertTrue(actions.resetPlates().contains("cleared"))
        XCTAssertTrue(m.overlay.plateOffsets.isEmpty)
    }

    func testInteractivePlateDragSeam() {
        let m = AppModel.shared
        let saved = (m.repo, m.overlay, m.platesEnabled, m.galaxyMode, m.activePlateModule)
        defer { m.repo = saved.0; m.overlay = saved.1; m.setPlatesEnabled(saved.2); m.setGalaxyMode(saved.3); m.activePlateModule = saved.4 }
        m.repo = repo(); m.overlay = SceneOverlay(); m.setGalaxyMode(false); m.setPlatesEnabled(true)

        // Clicking a file box arms its plate (module) for a Move-drag, and exposes its member cages.
        m.selectPicked(.file("alpha/a.swift"), additive: false)
        XCTAssertEqual(m.activePlateModule, "alpha")
        XCTAssertEqual(Set(m.plateMembers("alpha")), ["alpha/a.swift"])

        // A committed drag nudges that plate's persisted ground offset (no Y from a ground drag).
        m.nudgeActivePlate(dx: 4, dz: -2)
        XCTAssertEqual(m.overlay.plateOffsets["alpha"], SIMD3<Float>(4, 0, -2))

        // With no plate layout showing, a pick does not arm a plate.
        m.setPlatesEnabled(false)
        m.selectPicked(.file("beta/b.swift"), additive: false)
        XCTAssertNil(m.activePlateModule)
    }

    func testPlateSelectionFocusesWithoutCameraJerk() {
        let m = AppModel.shared
        let saved = (m.repo, m.overlay, m.platesEnabled, m.galaxyMode, m.activePlateModule)
        defer { m.repo = saved.0; m.overlay = saved.1; m.setPlatesEnabled(saved.2); m.setGalaxyMode(saved.3); m.activePlateModule = saved.4 }
        m.repo = repo(); m.overlay = SceneOverlay(); m.setGalaxyMode(false); m.setPlatesEnabled(true)
        m.activePlateModule = nil; m.pendingPlateRecenter = false
        let v0 = m.sceneVersion

        // A plain board selection arms the plate + bumps sceneVersion (the focus VISUAL: selected pops,
        // others mute) but must NOT request a camera recenter — that "jerk away" from the clicked element
        // was the bug.
        m.selectPicked(.file("alpha/a.swift"), additive: false)
        XCTAssertEqual(m.activePlateModule, "alpha")
        XCTAssertFalse(m.pendingPlateRecenter, "a plain selection does not move the camera")
        XCTAssertGreaterThan(m.sceneVersion, v0)

        // Re-selecting the SAME plate (another of its files) does not re-trigger a rebuild.
        let v1 = m.sceneVersion
        m.selectPicked(.file("alpha/zzz.swift"), additive: false)
        XCTAssertEqual(m.sceneVersion, v1, "same plate → no re-focus / no rebuild")

        // EXPLICIT focus (context-menu "Select / focus" / MCP focus_plate) DOES request the one-shot
        // recenter — even when the plate is already selected.
        m.pendingPlateRecenter = false
        let v2 = m.sceneVersion
        m.focusPlate("alpha")
        XCTAssertTrue(m.pendingPlateRecenter, "explicit focus re-centres the camera")
        XCTAssertGreaterThan(m.sceneVersion, v2, "explicit focus rebuilds even if the plate is unchanged")
        m.focusPlate("beta")
        XCTAssertEqual(m.activePlateModule, "beta")
        XCTAssertTrue(m.pendingPlateRecenter)

        // A plain deselect (empty board click) clears focus WITHOUT a recenter.
        m.pendingPlateRecenter = false
        m.selectPicked(nil, additive: false)
        XCTAssertNil(m.activePlateModule)
        XCTAssertFalse(m.pendingPlateRecenter, "a plain deselect does not move the camera")

        // …but focusPlate(nil) (explicit) recentres on the whole scene.
        m.focusPlate(nil)
        XCTAssertTrue(m.pendingPlateRecenter)
    }

    // First-load framing: the whole repo footprint must sit inside the viewport (so users aren't lost), and
    // fill a good portion of it (not floating in empty space). Project the footprint corners and check NDC.
    func testFrameDistanceFitsRepoInView() {
        let cam = Camera()
        cam.target = SIMD3<Float>(0, 1.5, 0); cam.elevation = 0.5; cam.azimuth = 0.7; cam.isOrthographic = true
        for R: Float in [13, 25, 60, 120] {
            cam.distance = Camera.frameDistance(forExtent: R)
            let vp = cam.viewProjection(aspect: 1.6)   // a typical landscape window
            var worst: Float = 0
            for x: Float in [-R, R] {
                for z: Float in [-R, R] {
                    let c = vp * SIMD4<Float>(x, 0, z, 1)   // orthographic → w == 1, NDC = c.xy
                    worst = max(worst, abs(c.x), abs(c.y))
                }
            }
            XCTAssertLessThanOrEqual(worst, 1.0, "extent \(R): the whole footprint is inside the viewport")
            XCTAssertGreaterThan(worst, 0.4, "extent \(R): the footprint fills the view (not lost in empty space)")
        }
        XCTAssertEqual(Camera.frameDistance(forExtent: 1000), Camera.maxDistance, "a huge repo is capped")
    }

    func testCameraTargetGlide() {
        let cam = Camera()
        cam.target = .zero
        let goal = SIMD3<Float>(10, 2, -4)
        cam.glideTarget(to: goal, now: 100)
        cam.advanceAnimations(now: 100.2)               // mid-glide
        let mid = cam.target
        XCTAssertGreaterThan(simd_distance(mid, .zero), 0.1, "moved toward the goal")
        XCTAssertGreaterThan(simd_distance(mid, goal), 0.01, "not arrived yet")
        cam.advanceAnimations(now: 100.5)               // past the 0.4s duration → arrived
        XCTAssertEqual(simd_distance(cam.target, goal), 0, accuracy: 0.001)
        // Manual input cancels an in-progress glide so the user is never fought.
        cam.glideTarget(to: SIMD3<Float>(-5, 0, 0), now: 200)
        cam.orbit(dx: 1, dy: 0)
        let afterCancel = cam.target
        cam.advanceAnimations(now: 200.3)
        XCTAssertEqual(simd_distance(cam.target, afterCancel), 0, accuracy: 0.001, "glide cancelled by manual input")
    }

    func testContextMenuForPlate() {
        let m = AppModel.shared
        let saved = (m.repo, m.platesEnabled, m.galaxyMode)
        defer { m.repo = saved.0; m.setPlatesEnabled(saved.1); m.setGalaxyMode(saved.2) }
        m.repo = repo(); m.setGalaxyMode(false); m.setPlatesEnabled(true)

        // Right-clicking a plate element offers select / move-rotate / foundation-shape.
        let titles = (BoardViewport.contextMenu(target: .file("alpha/a.swift"))?.items ?? []).map(\.title)
        XCTAssertTrue(titles.contains { $0.contains("Plate") }, "plate header")
        XCTAssertTrue(titles.contains("Select / focus"))
        XCTAssertTrue(titles.contains { $0.contains("Move / rotate") })
        XCTAssertTrue(titles.contains { $0.contains("Foundation shape") })

        // With no plate layout AT ALL (plates + bases both off — bases now defaults on and is a plate
        // layout too), the plate actions are absent (just selection/layout).
        m.setPlatesEnabled(false)
        m.setBasesMode(false)
        let plain = (BoardViewport.contextMenu(target: .file("alpha/a.swift"))?.items ?? []).map(\.title)
        XCTAssertFalse(plain.contains("Select / focus"))
        XCTAssertTrue(plain.contains("Plates"), "layout toggle always present")
    }

    func testPlateSlabUsesChosenShape() {
        let r = repo()
        let offs = AppModel.plateFileOffsets(repo: r) ?? [:]
        let board = BoardScene.build(repo: r, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        XCTAssertEqual(board.instancesByClass[.octagon]?.count, 2, "one octagon slab per module (alpha, beta)")
        XCTAssertEqual(PlateShape.circle.shapeClass, .cylinder)
        XCTAssertEqual(PlateShape.rect.shapeClass, .prism)
    }
}
