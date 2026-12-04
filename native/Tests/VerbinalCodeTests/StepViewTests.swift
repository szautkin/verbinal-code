// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
@testable import VerbinalCode

/// What a step's camera sees (QA3-05): rays from the subject toward the camera, against everything else.
final class StepViewTests: XCTestCase {
    private let subject = [SIMD3<Float>(0, 1, 0), SIMD3<Float>(2, 1, 0)]
    private let overhead = StepView.Direction(azimuth: 0, elevation: .pi / 2 - 0.01)   // looking straight down

    func testNothingInTheWayIsFullyVisible() {
        let r = StepView.visibility(subject, back: StepView.back(overhead), eye: nil, occluders: [])
        XCTAssertEqual(r, .clear)
    }

    func testAPlateOverheadHidesWhatIsUnderIt() {
        // An upper tier's plate right over the subject, seen from above: both points are hidden, and it is named.
        let plate = StepView.Box(min: SIMD3(-3, 9.7, -3), max: SIMD3(3, 10, 3), name: "Human UI Shell")
        let r = StepView.visibility(subject, back: StepView.back(overhead), eye: nil, occluders: [plate])
        XCTAssertEqual(r.visible, 0)
        XCTAssertEqual(r.blockedBy, ["Human UI Shell"])
    }

    func testOnlyThePointsBehindTheBoxAreBlocked() {
        let disc = StepView.Box(min: SIMD3(-0.5, 5, -0.5), max: SIMD3(0.5, 6, 0.5), name: "Shell's packages")
        let r = StepView.visibility(subject, back: StepView.back(overhead), eye: nil, occluders: [disc])
        XCTAssertEqual(r.visible, 0.5, accuracy: 1e-6)
        XCTAssertEqual(r.blockedBy, ["Shell's packages"])
    }

    func testAnotherDirectionSeesPastTheSameBox() {
        // The disc that blocks the view from above is beside the line from a low angle on the far side.
        let disc = StepView.Box(min: SIMD3(-0.5, 5, -0.5), max: SIMD3(0.5, 6, 0.5), name: "packages")
        let low = StepView.Direction(azimuth: .pi / 2, elevation: 0.3)   // from +x, low
        let r = StepView.visibility([SIMD3(0, 1, 0)], back: StepView.back(low), eye: nil, occluders: [disc])
        XCTAssertEqual(r, .clear)
    }

    func testABoxBehindThePointNeverBlocksIt() {
        // Below the point, away from the camera: not in the way.
        let below = StepView.Box(min: SIMD3(-5, -6, -5), max: SIMD3(5, -5, 5), name: "below")
        XCTAssertEqual(StepView.visibility(subject, back: StepView.back(overhead), eye: nil, occluders: [below]), .clear)
    }

    func testPerspectiveStopsAtTheEye() {
        // A box beyond the eye (perspective) can't block; in orthographic the same line runs on and would.
        let beyond = StepView.Box(min: SIMD3(-1, 20, -1), max: SIMD3(1, 21, 1), name: "beyond")
        let back = StepView.back(overhead)
        let eye = SIMD3<Float>(0, 1, 0) + back * 10
        XCTAssertEqual(StepView.visibility([SIMD3(0, 1, 0)], back: back, eye: eye, occluders: [beyond]), .clear)
        XCTAssertEqual(StepView.visibility([SIMD3(0, 1, 0)], back: back, eye: nil, occluders: [beyond]).visible, 0)
    }

    func testTheBoxAPointSitsOnDoesNotBlockIt() {
        // A glyph's top centre lies ON its box's top face: the line starts a hair above it.
        let own = StepView.Box(min: SIMD3(-0.5, 0, -0.5), max: SIMD3(0.5, 1, 0.5), name: "own")
        XCTAssertEqual(StepView.visibility([SIMD3(0, 1, 0)], back: StepView.back(overhead), eye: nil, occluders: [own]), .clear)
    }

    func testBlockersAreNamedMostFirstAndAtMostThree() {
        let pts = (0..<10).map { SIMD3<Float>(Float($0) * 2, 1, 0) }
        let boxes = (0..<10).map { i -> StepView.Box in
            let name = i < 5 ? "A" : i < 8 ? "B" : i < 9 ? "C" : "D"
            return StepView.Box(min: SIMD3(Float(i) * 2 - 0.5, 4, -0.5), max: SIMD3(Float(i) * 2 + 0.5, 5, 0.5), name: name)
        }
        let r = StepView.visibility(pts, back: StepView.back(overhead), eye: nil, occluders: boxes)
        XCTAssertEqual(r.visible, 0)
        XCTAssertEqual(r.blockedBy, ["A", "B", "C"])
    }

    func testSamplesAreCappedEvenly() {
        let pts = (0..<1000).map { SIMD3<Float>(Float($0), 0, 0) }
        let s = StepView.samples(pts, cap: 10)
        XCTAssertEqual(s.count, 10)
        XCTAssertEqual(s.first?.x, 0)
        XCTAssertEqual(s.last?.x, 900)
        XCTAssertEqual(StepView.samples(Array(pts.prefix(5)), cap: 10).count, 5)
    }

    func testBackMatchesTheCameraEye() {
        let cam = Camera()
        cam.azimuth = 1.1; cam.elevation = 0.4; cam.distance = 30; cam.target = SIMD3(3, 2, -1)
        let back = StepView.back(.init(azimuth: cam.azimuth, elevation: cam.elevation))
        XCTAssertLessThan(simd_distance(cam.target + back * cam.distance, cam.eye), 1e-4)
    }
}
