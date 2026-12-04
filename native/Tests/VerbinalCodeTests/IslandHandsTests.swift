import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// C6: building in 3-D by hand — raise, snap, nudge, several islands as one structure.
@MainActor
final class IslandHandsTests: XCTestCase {
    func testShiftRaisesOptionTumblesPlainMoves() {
        func intent(raise: Bool = false, option: Bool = false, rotate: Bool = false) -> BoardMTKView.PressIntent {
            BoardMTKView.pressIntent(resizeMode: false, moveMode: !rotate, rotateMode: rotate, moveFilesMode: false,
                                     hasActiveGroup: true, hasSlabCenter: false, shift: raise, option: option, raise: raise,
                                     onSlabPlate: true, hitSelectedFile: false)
        }
        XCTAssertEqual(intent(), .movePlate)
        XCTAssertEqual(intent(raise: true), .raisePlate, "⇧-drag raises")
        XCTAssertEqual(intent(option: true), .tumblePlate)
        XCTAssertEqual(intent(raise: true, rotate: true), .tumblePlate, "the Rotate tool still tumbles")
    }

    func testSnapLandsOnWholeUnitsOrAnotherIslandsLine() {
        let at = SIMD3<Float>(0, 0, 0)
        let free = IslandHands.snap(delta: SIMD3(3.3, 0, -1.8), from: at, others: [], axes: SIMD3(1, 0, 1))
        XCTAssertEqual(free.delta, SIMD3(3, 0, -2), "whole units")
        let others = [(name: "Core", center: SIMD3<Float>(10, 12, 40))]
        let up = IslandHands.snap(delta: SIMD3(0, 11.7, 0), from: at, others: others, axes: SIMD3(0, 1, 0))
        XCTAssertEqual(up.delta.y, 12, "to another island's height within reach")
        XCTAssertEqual(up.aligned.first?.name, "Core", "named, so the board can draw the guide and say it")
        let side = IslandHands.snap(delta: SIMD3(9.55, 0, 3), from: at, others: others, axes: SIMD3(1, 0, 1))
        XCTAssertEqual(side.delta.x, 10, "lined up with Core's x"); XCTAssertEqual(side.delta.z, 3)
    }

    func testAStructureTurnsAboutItsCentre() {
        let centers: [SIMD3<Float>] = [SIMD3(10, 0, 0), SIMD3(-10, 0, 0)]
        let q = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))
        let moves = IslandHands.structureMoves(centers: centers, pivot: .zero, rotation: q, translation: SIMD3(0, 5, 0))
        let after = zip(centers, moves).map { $0 + $1 }
        XCTAssertEqual(after[0].x, 0, accuracy: 1e-4); XCTAssertEqual(after[0].z, -10, accuracy: 1e-4)
        XCTAssertEqual(after[1].z, 10, accuracy: 1e-4)
        XCTAssertEqual(after[0].y, 5, accuracy: 1e-4, "and the move applies to all")
        let plain = IslandHands.structureMoves(centers: centers, pivot: .zero, rotation: simd_quatf(angle: 0, axis: SIMD3(0, 1, 0)), translation: SIMD3(2, 0, 0))
        XCTAssertEqual(plain, [SIMD3(2, 0, 0), SIMD3(2, 0, 0)])
    }

    func testArrowsNudgeRelativeToTheView() {
        func n(_ a: IslandHands.Arrow, _ s: Bool = false, _ o: Bool = false, az: Float = 0) -> SIMD3<Float> {
            IslandHands.nudge(a, shift: s, option: o, cameraAzimuth: az)
        }
        XCTAssertEqual(n(.right), SIMD3(1, 0, 0)); XCTAssertEqual(n(.up), SIMD3(0, 0, -1), "↑ = away from the viewer")
        XCTAssertEqual(n(.right, true), SIMD3(10, 0, 0), "⇧ ten times")
        XCTAssertEqual(n(.up, false, true), SIMD3(0, 1, 0), "⌥↑ raises")
        let turned = n(.right, az: .pi / 2)
        XCTAssertEqual(turned.x, 0, accuracy: 1e-5); XCTAssertEqual(turned.z, -1, accuracy: 1e-5)
    }

    func testIslandsInHandMoveTogetherAsOneStep() {
        let m = AppModel(defaults: ephemeralDefaults("hands"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: "/r", files: ["a/A.swift", "b/B.swift", "c/C.swift"].map { FileEntry(path: $0, loc: 40, bytes: 400) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        let a = m.createSlab(name: "A", rule: GroupRule(under: "a")), b = m.createSlab(name: "B", rule: GroupRule(under: "b"))
        m.workDidChangeByApp()
        m.activePlateModule = a
        m.toggleIslandInHand(b)
        XCTAssertEqual(m.islandsInHand, [a, b].sorted())
        m.nudgeIslandsInHand(SIMD3(0, 4, 0))
        m.flushHistory()
        XCTAssertEqual(m.islandLift(a), 4); XCTAssertEqual(m.islandLift(b), 4)
        XCTAssertEqual(m.boardHistory.undoSteps.count, 1, "one nudge of the structure, one step")
        m.toggleIslandInHand(b)
        XCTAssertEqual(m.islandsInHand, [a], "⇧-click again takes it out")
        m.toggleIslandInHand(b); m.activePlateModule = nil
        XCTAssertTrue(m.selectedIslands.isEmpty, "nothing in focus: nothing in hand")
    }

    func testTypedNumbersAreTheSameCallAsTheTool() {
        let mk = { () -> AppModel in
            let m = AppModel(defaults: self.ephemeralDefaults("numbers"), autoLoadOnInit: false, liveWatcher: false)
            m.repo = RepoModel(root: "/r", files: ["a/A.swift", "b/B.swift"].map { FileEntry(path: $0, loc: 40, bytes: 400) })
            m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
            m.setBasesMode(true); return m
        }
        let m1 = mk(), m2 = mk()
        let s1 = m1.createSlab(name: "S", rule: GroupRule(under: "a")), s2 = m2.createSlab(name: "S", rule: GroupRule(under: "a"))
        m1.setIslandPosition(s1, y: 7)                              // what the y field does
        _ = AppActions(model: m2).setIsland(["id": s2, "y": 7])    // what set_island does
        XCTAssertEqual(m1.islandLift(s1), m2.islandLift(s2))
        XCTAssertEqual(NumberField.format(3.14159), "3.1")
    }
}
