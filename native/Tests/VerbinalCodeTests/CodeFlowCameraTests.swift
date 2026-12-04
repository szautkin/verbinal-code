// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// C1 (QA3-05, X-4): a walk-through step is seen from its own direction — so it looks the same however it is reached —
/// and is framed once the board it shows is built.
@MainActor
final class CodeFlowCameraTests: XCTestCase {
    /// A board with one box per file: a/A.swift at x 0…2, b/B.swift at x 20…22.
    private final class BoxProxy: BoardRenderProxy {
        func snapshotPNG(width: Int, height: Int) -> Data? { nil }
        func focusPoint(forID id: String) -> SIMD3<Float>? { nil }
        func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? { nil }
        func walkerVisit(forID id: String) {}
        func viewportCenterOnBoard() -> SIMD2<Float> { .zero }
        func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)] { [] }
        func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool { false }
        func setPlateRadius(_ module: String, _ radius: Float) -> Bool { false }
        func flashIsland(_ key: String) {}
        func flashNode(_ id: String) {}
        /// File a's glyph, and whatever else the test stands on the board.
        var others: [BoardPickBox] = []
        func pickBoxes() -> [BoardPickBox] {
            [BoardPickBox(mn: SIMD3(0, 0, 0), mx: SIMD3(2, 3, 2), target: .file("a/A.swift"), island: "base:a")] + others
        }
        func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo, any = false
            for id in ids {
                let x: Float? = id == "file:a/A.swift" ? 0 : id == "file:b/B.swift" ? 20 : nil
                guard let x else { continue }
                lo = simd_min(lo, SIMD3(x, 0, 0)); hi = simd_max(hi, SIMD3(x + 2, 3, 2)); any = true
            }
            return any ? (lo, hi) : nil
        }
    }

    private var root: String!
    private let proxy = BoxProxy()
    private let camera = Camera()   // strong: the model's references are weak

    override func setUp() async throws {
        root = try TempDir.make("verbinal-flowcam-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("flowcam"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "flowcam")
        m.repo = RepoModel(root: root, files: ["a/A.swift", "b/B.swift"].map { FileEntry(path: $0, loc: 40, bytes: 400) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        camera.azimuth = 0.7; camera.elevation = 0.5
        m.boardCamera = camera
        m.boardRenderProxy = proxy
        m.boardAppliedVersion = m.sceneVersion   // the board on screen is current
        return m
    }
    private let flow: [String: Any] = [
        "title": "Views",
        "steps": [
            ["title": "1", "focus": "file:a/A.swift"],
            ["title": "2", "focus": "file:b/B.swift", "camera": ["azimuth": 200, "elevation": 60]],
            ["title": "3", "highlight": ["file:a/A.swift", "file:b/B.swift"]],
        ],
    ]
    private func landed() -> Camera.Pose {
        camera.advanceAnimations(now: CACurrentMediaTime() + 5)
        return Camera.Pose(target: camera.target, distance: camera.distance, azimuth: camera.azimuth, elevation: camera.elevation)
    }
    private func same(_ a: Camera.Pose, _ b: Camera.Pose, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(simd_distance(a.target, b.target), 1e-3, "target", file: file, line: line)
        XCTAssertEqual(a.distance, b.distance, accuracy: 1e-3, file: file, line: line)
        XCTAssertEqual(a.azimuth, b.azimuth, accuracy: 1e-4, file: file, line: line)
        XCTAssertEqual(a.elevation, b.elevation, accuracy: 1e-4, file: file, line: line)
    }

    func testAStepLooksTheSameHoweverItIsReached() {
        let m = model()
        let a = AppActions(model: m)
        XCTAssertFalse(ToolOutcome.isFailure(a.presentCodeFlow(flow)))
        let first = landed()
        XCTAssertEqual(first.azimuth, 0.7, accuracy: 1e-4, "the walk-through's own view: where it opened from")
        _ = a.codeFlowStep("2")
        let two = landed()
        XCTAssertEqual(two.azimuth * 180 / .pi, 200, accuracy: 0.01, "step 2 has a camera of its own")
        XCTAssertEqual(two.elevation * 180 / .pi, 60, accuracy: 0.01)
        camera.azimuth = 2.9; camera.elevation = 1.2   // and the person orbits somewhere else
        _ = a.codeFlowStep("1")
        same(landed(), first)   // QA3-05: 1 → 2 → 1 is step 1 as it was
    }

    func testAStepWaitsForTheBoardItShows() {
        let m = model()
        let a = AppActions(model: m)
        m.boardAppliedVersion = m.sceneVersion - 1   // a build is on its way
        _ = a.presentCodeFlow(flow)
        XCTAssertEqual(m.codeFlow?.frameWhenBuilt, true, "framed against the old board, step 1 would aim at the wrong place (X-4)")
        let before = landed()
        XCTAssertEqual(before.target, Camera().target, "the camera hasn't moved yet")
        m.boardAppliedVersion = m.sceneVersion       // the viewport applied it…
        m.codeFlow?.frameWhenBuilt = false
        a.frameCurrentCodeFlowStep()                 // …and frames the step
        XCTAssertNotEqual(landed().target, before.target)
    }

    func testUseThisViewKeepsTheCamerasDirectionForTheStep() {
        let m = model()
        let a = AppActions(model: m)
        _ = a.presentCodeFlow(flow)
        camera.azimuth = -.pi / 2; camera.elevation = 0.6
        let r = a.codeFlowStep(nil, useCurrentView: true)
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        XCTAssertEqual(m.codeFlow?.index, 0, "without a step it stays")
        XCTAssertEqual(m.codeFlow?.spec.steps[0].camera, .init(azimuth: 270, elevation: 34.4))
    }

    func testACameraIsCheckedLikeEveryOtherKey() {
        var bad = flow
        bad["steps"] = [["title": "1", "camera": ["azimuth": 10, "elevation": 120]],
                        ["title": "2", "camera": ["azimuth": 10, "elevation": 30, "zoom": 2]]]
        let problems = CodeFlowSpec.problems(in: bad)
        XCTAssertTrue(problems.contains { $0.hasPrefix("steps[0].camera.elevation is 120.0") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("unknown key `steps[1].camera.zoom`") }, "\(problems)")
    }

    // C2: something stands between the step and the camera — the walk-through's view turns as little as it takes.
    private func blockOverhead() {
        // A raised plate right on the line from A's top toward the camera's opening direction (azimuth 0.7, elevation
        // 0.5), between it and the eye (the fit puts the eye at least 6 away).
        let back = StepView.back(.init(azimuth: 0.7, elevation: 0.5)), on = SIMD3<Float>(1, 3, 1) + back * 3
        proxy.others = [BoardPickBox(mn: on - SIMD3(1.2, 0.2, 1.2), mx: on + SIMD3(1.2, 0.2, 1.2), target: .base("base:b"), island: "base:b")]
    }

    func testABlockedStepTurnsAsLittleAsItTakesToSeeItAll() throws {
        blockOverhead(); defer { proxy.others = [] }
        let m = model()
        let a = AppActions(model: m)
        _ = a.presentCodeFlow(["title": "t", "steps": [["title": "1", "focus": "file:a/A.swift"]]])
        let v = try XCTUnwrap(m.codeFlow?.view)
        XCTAssertEqual(v.report.visible, 1, "seen whole from the direction chosen")
        XCTAssertFalse(v.own)
        XCTAssertNotEqual(v.direction, StepView.Direction(azimuth: 0.7, elevation: 0.5), "turned off the blocked line")
        XCTAssertEqual(StepView.candidates(around: .init(azimuth: 0.7, elevation: 0.5)).first, .init(azimuth: 0.7, elevation: 0.5))
        let landedPose = landed()
        XCTAssertEqual(landedPose.azimuth, v.direction.azimuth, accuracy: 1e-4, "the camera goes where the search said")
    }

    func testAStepsOwnCameraIsKeptAndTheBlockReported() throws {
        blockOverhead(); defer { proxy.others = [] }
        let m = model()
        _ = AppActions(model: m).presentCodeFlow(["title": "t", "steps": [["title": "1", "focus": "file:a/A.swift",
                                                                           "camera": ["azimuth": 0.7 * 180 / Double.pi, "elevation": 0.5 * 180 / Double.pi]]]])
        let v = try XCTUnwrap(m.codeFlow?.view)
        XCTAssertTrue(v.own)
        XCTAssertLessThan(v.report.visible, 1)
        XCTAssertEqual(v.report.blockedBy, ["b"], "the author is told what is in the way")
    }

    func testTheSearchTriesTheNearestTurnsFirst() {
        let d = StepView.Direction(azimuth: 0, elevation: 0.5)
        let c = StepView.candidates(around: d)
        XCTAssertEqual(c.count, 21)
        XCTAssertEqual(c[1].azimuth * 180 / .pi, 20, accuracy: 1e-3)
        XCTAssertEqual(c[2].azimuth * 180 / .pi, -20, accuracy: 1e-3)
        XCTAssertEqual(c[7].elevation - d.elevation, 10 * .pi / 180, accuracy: 1e-5, "then a little higher")
        XCTAssertTrue(c.allSatisfy { $0.elevation <= 85 * .pi / 180 + 1e-5 })
        // The first that sees it all wins; otherwise the one that sees the most.
        let seen: [Float] = [0.2, 0.7, 1.0, 1.0]
        XCTAssertEqual(StepView.choose(Array(c.prefix(4)), see: { d in .init(visible: seen[c.firstIndex(of: d)!], blockedBy: []) })?.direction, c[2])
        XCTAssertEqual(StepView.choose(Array(c.prefix(2)), see: { d in .init(visible: seen[c.firstIndex(of: d)!], blockedBy: []) })?.direction, c[1])
    }
}
