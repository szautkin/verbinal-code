// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
@testable import VerbinalCode

/// The drill-down: clicking an island focuses it (a fit, the island itself selected — not its files), the breadcrumb
/// says where you are, and Esc / step_out / a breadcrumb segment take you back the way you came.
@MainActor
final class FocusPathTests: XCTestCase {
    private func model() -> (AppModel, String) {
        let m = AppModel(defaults: ephemeralDefaults("focus-path"))
        let paths = (0..<40).map { "d\($0 % 4)/f\($0).swift" }
        m.setRepo(RepoModel(root: "/virtual-focus", files: paths.map { FileEntry(path: $0, loc: 50, bytes: 2000) }), watch: false)
        m.setBasesMode(true)
        return (m, m.basePartition.bases[0].id)
    }

    func testClickingAnIslandFocusesItWithoutSelectingItsFiles() {
        let (m, id) = model()
        m.selectPicked(.base(id), additive: false)
        XCTAssertEqual(m.focusPath.map(\.island), [id])
        XCTAssertEqual(m.focusPath.first?.level, .island)
        XCTAssertEqual(m.selection, [id], "the island itself, not its files")
        XCTAssertEqual(m.activePlateModule, id)
        m.selectPicked(.base(id), additive: true)
        XCTAssertGreaterThan(m.selection.count, 1, "⇧-click still adds the island's files")
    }

    func testEscStepsOutAndTheWaterLeavesTheFocus() {
        let (m, id) = model()
        m.focusIsland(id)
        m.moveMode = true
        m.escapePressed()
        XCTAssertFalse(m.moveMode, "Esc cancels a tool mode first…")
        XCTAssertTrue(m.focusPath.isEmpty, "…and that clears everything, as before")

        m.focusIsland(id)
        m.escapePressed()
        XCTAssertTrue(m.focusPath.isEmpty, "Esc steps out to the world")
        XCTAssertNil(m.activePlateModule)
        XCTAssertTrue(m.selection.isEmpty)

        m.focusIsland(id)
        m.selectPicked(nil, additive: false)
        XCTAssertTrue(m.focusPath.isEmpty, "a click on the water is back at the world too")
    }

    func testFocusingANeighbourKeepsOneLevelAndTheToolsSayWhereYouAre() throws {
        let (m, id) = model()
        let other = m.basePartition.bases[1].id
        m.focusIsland(id); m.focusIsland(other)
        XCTAssertEqual(m.focusPath.map(\.island), [other], "one island at a time — a neighbour replaces it")
        let a = AppActions(model: m)
        let view = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(a.currentView().utf8)) as? [String: Any])
        let focus = try XCTUnwrap(view["focus"] as? [[String: Any]])
        XCTAssertEqual(focus.first?["island"] as? String, other)
        XCTAssertEqual(a.stepOut(), "back to the world")
        XCTAssertEqual(a.stepOut(), "already at the world")
    }

    func testBackStepsOutOfAFocusFirst() {
        let (m, id) = model()
        m.focusIsland(id)
        XCTAssertTrue(m.navigateBack(), "B inside a focus steps out…")
        XCTAssertTrue(m.focusPath.isEmpty, "…so the breadcrumb never claims a place the camera has left")
    }
}

import SwiftUI
import AppKit
import TestSupport

/// Offscreen look at the breadcrumb (eyeballed at the path printed below).
final class FocusBreadcrumbSnapshotTests: XCTestCase {
    @MainActor
    func testTheBreadcrumbReadsWhereYouAre() throws {
        let m = AppModel(defaults: ephemeralDefaults("focus-crumb"))
        m.focusPath = [FocusStep(level: .island, island: "base:chrome", path: nil, name: "chrome", dissected: true, returnPose: nil),
                       FocusStep(level: .district, island: "base:chrome", path: "chrome/browser", name: "browser", returnPose: nil)]
        let out = (NSTemporaryDirectory() as NSString).appendingPathComponent("verbinal-breadcrumb.png")
        let view = FocusBreadcrumb(model: m).padding(16).background(Color(red: 0.12, green: 0.16, blue: 0.24))
        guard SnapshotHost.renderPNG(view, size: NSSize(width: 420, height: 70), to: out) != nil else { throw XCTSkip("no bitmap host") }
        print("[snapshot] \(out)")
    }
}
