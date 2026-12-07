// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import SwiftUI
import simd
import TestSupport
@testable import VerbinalCode

/// UX & connections polish for Blueprint Mode:
/// - fresh projects hide `.gitignore` / `·root` by defaulting to `.blueprint` layer until real source code exists
/// - planned ghosts render without heavy octagon slabs until real code lands in their bound folder
/// - ghost pills, `KEY`, and `SlabsPanel` speak architectural roles rather than raw `0 files · 0 LOC` / `bp-*` tags
/// - direct-manipulation connection helpers (`addAndConnectBlueprintPart`, target snapping, wire popovers)
/// - `BlueprintCardText.paths` folder binding & honest `TrackedTask.wentWrong` (cancelled ≠ failed)
@MainActor
final class BlueprintUXTests: XCTestCase {
    private var root: String!

    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpux-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    private func model(_ label: String, at dir: String, files: [FileEntry] = []) -> AppModel {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(defaults: ephemeralDefaults(label),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: dir + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: dir, name: label)
        m.repo = RepoModel(root: dir, files: files)
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }

    func testFreshBlueprintProjectDefaultsToBlueprintLayerAndHidesRootGitignore() throws {
        let dir = root + "/fresh"
        _ = try GitInit.createProject(at: dir, name: "fresh", summary: "Clean canvas", starter: BlueprintExamples.signup, git: nil)
        let files = [
            FileEntry(path: ".gitignore", loc: 4, bytes: 40),
            FileEntry(path: ".verbinal-code/architecture.json", loc: 30, bytes: 800),
            FileEntry(path: ".verbinal-code/overlay.json", loc: 5, bytes: 80),
            FileEntry(path: "spec/ARCHITECTURE.md", loc: 20, bytes: 400),
        ]
        XCTAssertFalse(AppModel.hasUserCodeFiles(files, excludedDirs: ["spec"]))
        XCTAssertTrue(AppModel.hasUserCodeFiles(files + [FileEntry(path: "src/Main.swift", loc: 12, bytes: 180)], excludedDirs: ["spec"]))

        let m = model("bpux-fresh", at: dir, files: files)
        m.overlay.excludedDirs.insert("spec")
        m.loadBlueprintFromRepo()
        XCTAssertEqual(m.blueprintLayer, .blueprint, "fresh architecture project with only .gitignore + spec/ opens in Blueprint layer")
        let nonBlueprintIslands = Set(m.effectivePartition.keyByFile.values).filter { BlueprintProjection.nodeID(ofSlab: $0) == nil }
        XCTAssertTrue(nonBlueprintIslands.isSubset(of: m.hiddenIslandsForBuild), "·root (.gitignore) is hidden on a fresh project")
        XCTAssertEqual(m.blueprintLayerHiddenIslands, nonBlueprintIslands)
        XCTAssertTrue(m.userHiddenIslands.isEmpty, "QA-BP-01: Blueprint layer filtering must not trigger the HiddenIslandsPill")
        XCTAssertEqual(m.userHiddenFileCount, 0)

        // Manually hiding a blueprint part DOES count in userHiddenIslands and restores on showAllIslands().
        let entrySlab = BlueprintProjection.slabID("entry_signup")
        m.setIslandHidden(entrySlab, true)
        XCTAssertEqual(m.userHiddenIslands, [entrySlab])
        m.showAllIslands()
        XCTAssertTrue(m.userHiddenIslands.isEmpty)

        // Even when a repo already contains real code files, opening a blueprint defaults to pure .blueprint
        // (Both is opt-in so raw code files never contaminate the architecture canvas).
        let withCode = model("bpux-code", at: dir, files: files + [FileEntry(path: "src/Main.swift", loc: 12, bytes: 180)])
        withCode.overlay.excludedDirs.insert("spec")
        withCode.loadBlueprintFromRepo()
        XCTAssertEqual(withCode.blueprintLayer, .blueprint)
    }

    func testGhostPartsOmitHeavyOctagonPlateUntilCodeLands() throws {
        let dir = root + "/ghostplate"
        let m = model("bpux-ghost", at: dir)
        var g = try BlueprintFixtures.signup()
        if let idx = g.nodes.firstIndex(where: { $0.id == "entry_signup" }) {
            g.nodes[idx].boundPaths = ["app/signup"]
        }
        m.applyBlueprint(g)

        var req1 = try XCTUnwrap(m.geometryBuildRequest())
        req1.blueprintShells = m.blueprintShellsForBuild
        let board1 = BoardScene.build(req1)
        let entrySlab = BlueprintProjection.slabID("entry_signup")
        let storeSlab = BlueprintProjection.slabID("account_store")
        XCTAssertFalse(board1.picks.contains { if case .base(entrySlab) = $0.target { return $0.backdrop }; return false },
                       "planned ghost part has no bulky solid octagon backdrop plate")
        XCTAssertTrue(board1.picks.contains { if case .base(entrySlab) = $0.target { return !$0.backdrop }; return false },
                      "ghost silhouette itself remains directly pickable")
        XCTAssertNotNil(board1.plateBounds[entrySlab], "bounds remain intact for framing, pills and drag")

        // Once code lands under app/signup and the user switches to Both (code + blueprint convergence),
        // entry_signup turns solid and gets its slab plate; account_store stays a ghost.
        m.blueprintLayer = .both
        m.repo = RepoModel(root: dir, files: [FileEntry(path: "app/signup/Form.swift", loc: 40, bytes: 420)])
        m.requestBoardRebuild()
        var req2 = try XCTUnwrap(m.geometryBuildRequest())
        req2.blueprintShells = m.blueprintShellsForBuild
        let board2 = BoardScene.build(req2)
        XCTAssertTrue(board2.picks.contains { if case .base(entrySlab) = $0.target { return $0.backdrop }; return false },
                      "implemented part materializes its solid island slab")
        XCTAssertFalse(board2.picks.contains { if case .base(storeSlab) = $0.target { return $0.backdrop }; return false },
                       "still-planned part keeps its clean ghost without heavy slab")
    }

    func testGhostPillsAndKeyHideRawSlabPlumbing() throws {
        let dir = root + "/pills"
        let m = model("bpux-pills", at: dir)
        var g = try BlueprintFixtures.signup()
        if let i = g.nodes.firstIndex(where: { $0.id == "entry_signup" }) { g.nodes[i].boundPaths = ["app/signup"] }
        if let j = g.nodes.firstIndex(where: { $0.id == "validate_access" }) { g.nodes[j].building = true }
        m.applyBlueprint(g)

        let entrySlab = BlueprintProjection.slabID("entry_signup")
        let validateSlab = BlueprintProjection.slabID("validate_access")
        let info = m.islandPillInfo()
        XCTAssertEqual(info[entrySlab]?.name, "△ Sign-Up Entry")
        XCTAssertEqual(info[entrySlab]?.statusDetail, "Planned")
        XCTAssertEqual(info[validateSlab]?.statusDetail, "Building…")

        var req = try XCTUnwrap(m.geometryBuildRequest())
        req.blueprintShells = m.blueprintShellsForBuild
        let board = BoardScene.build(req)
        let anchors = BoardLabels.islandAnchors(from: board, info: info)
        XCTAssertEqual(anchors.first(where: { $0.id == "island:" + entrySlab })?.detail, "Planned")
        XCTAssertEqual(anchors.first(where: { $0.id == "island:" + validateSlab })?.detail, "Building…")

        // KEY heights use clean role display names and never leak internal `blueprint` / `bp-*` tags.
        let heights = m.boardKeyEntries().filter { $0.id.hasPrefix("height:") }
        XCTAssertEqual(heights.count, 3)
        for h in heights {
            XCTAssertFalse(h.means.contains("blueprint"), "internal tag leaked into KEY: \(h.means)")
            XCTAssertFalse(h.means.contains("bp-"), "internal role tag leaked into KEY: \(h.means)")
        }
        XCTAssertEqual(heights.first(where: { $0.label == "height 20" })?.means, "Entry")
        XCTAssertEqual(heights.first(where: { $0.label == "height 0" })?.means, "Store")

        // After code lands: pure Blueprint mode shows compact "Built" badge; Both mode shows real file & LOC counts.
        m.repo = RepoModel(root: dir, files: [FileEntry(path: "app/signup/Form.swift", loc: 80, bytes: 800)])
        m.requestBoardRebuild()
        let pureInfo = m.islandPillInfo()
        XCTAssertEqual(pureInfo[entrySlab]?.statusDetail, "Built")

        m.blueprintLayer = .both
        let afterInfo = m.islandPillInfo()
        XCTAssertNil(afterInfo[entrySlab]?.statusDetail)
        let boardAfter = BoardScene.build(try XCTUnwrap(m.geometryBuildRequest()))
        let afterAnchors = BoardLabels.islandAnchors(from: boardAfter, info: afterInfo)
        XCTAssertEqual(afterAnchors.first(where: { $0.id == "island:" + entrySlab })?.detail, "1 file · 80 LOC")
    }

    func testAddAndConnectBlueprintPartChainsRightAndUndoesInOneStep() throws {
        let dir = root + "/chain"
        let m = model("bpux-chain", at: dir)
        m.addBlueprintPart("entry")
        m.flushHistory()

        let entrySlab = BlueprintProjection.slabID("entry")
        let entryX = try XCTUnwrap(m.overlay.slabs.first(where: { $0.id == entrySlab })?.centerX)

        let r = m.addAndConnectBlueprintPart(from: "entry", shapeID: "process")
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        XCTAssertEqual(m.blueprint?.nodes.map(\.id), ["entry", "process"])
        XCTAssertEqual(m.blueprint?.edges.count, 1)
        XCTAssertEqual(m.blueprint?.edges.first?.from, "entry")
        XCTAssertEqual(m.blueprint?.edges.first?.to, "process")
        XCTAssertEqual(m.blueprintLabelPrompt, m.blueprint?.edges.first?.id)

        let procSlab = BlueprintProjection.slabID("process")
        let procX = try XCTUnwrap(m.overlay.slabs.first(where: { $0.id == procSlab })?.centerX)
        XCTAssertGreaterThan(procX, entryX, "1-click chained part lands neatly to the right of its source")

        m.flushHistory()
        m.undoBoard()
        XCTAssertEqual(m.blueprint?.nodes.map(\.id), ["entry"], "one undo removes both the chained part and its wire")
        XCTAssertTrue(m.blueprint?.edges.isEmpty == true)
    }

    func testConnectionOverlayHelpersFolderParsingAndPopovers() throws {
        let positions: [String: CGPoint] = [
            "a": CGPoint(x: 100, y: 100),
            "b": CGPoint(x: 240, y: 100),
            "c": CGPoint(x: 400, y: 100),
        ]
        XCTAssertEqual(BlueprintConnectionsOverlay.nearestTarget(to: CGPoint(x: 255, y: 112), from: "a", positions: positions), "b")
        XCTAssertNil(BlueprintConnectionsOverlay.nearestTarget(to: CGPoint(x: 105, y: 102), from: "a", positions: positions), "never snaps back to source")
        XCTAssertNil(BlueprintConnectionsOverlay.nearestTarget(to: CGPoint(x: 320, y: 200), from: "a", positions: positions), "outside snap radius")

        XCTAssertEqual(BlueprintConnectionsOverlay.handlePosition(center: CGPoint(x: 100, y: 100), rightEdge: CGPoint(x: 110, y: 100)).x, 134)
        XCTAssertEqual(BlueprintConnectionsOverlay.handlePosition(center: CGPoint(x: 100, y: 100), rightEdge: CGPoint(x: 200, y: 100)).x, 200)
        XCTAssertEqual(BlueprintConnectionsOverlay.handlePosition(center: CGPoint(x: 100, y: 100), rightEdge: CGPoint(x: 200, y: 100), viewportWidth: 210).x, 190)

        // QA-BP-03: hide handle while its own BlueprintCard is pinned so it never bleeds through the card.
        XCTAssertFalse(BlueprintConnectionsOverlay.shouldShowHandle(
            for: "entry", slabID: "slab:bp-entry", hoveredBase: "slab:bp-entry", pinnedPlate: "slab:bp-entry",
            activePlate: "slab:bp-entry", quickMenuSourceID: nil, outgoingCount: 0, totalNodes: 2))
        XCTAssertTrue(BlueprintConnectionsOverlay.shouldShowHandle(
            for: "entry", slabID: "slab:bp-entry", hoveredBase: "slab:bp-entry", pinnedPlate: nil,
            activePlate: nil, quickMenuSourceID: nil, outgoingCount: 1, totalNodes: 2))

        // QA-BP-06: spoken labels on blueprint wires vs walkthrough hops.
        let unnamedWire = BoardLabelAnchor(id: "bpwire:e1", text: "name wire…", kind: .flow, point: .zero, size: 1, weight: 1)
        let namedWire = BoardLabelAnchor(id: "bpwire:e1", text: "→ SignupRequest", kind: .flow, point: .zero, size: 1, weight: 1)
        let flowHop = BoardLabelAnchor(id: "flow:0", text: "SyntaxTree", kind: .flow, point: .zero, size: 1, weight: 1)
        XCTAssertEqual(BoardLabelsOverlay.spoken(unnamedWire), "Unnamed wire — click to edit")
        XCTAssertEqual(BoardLabelsOverlay.spoken(namedWire), "→ SignupRequest wire — click to edit")
        XCTAssertEqual(BoardLabelsOverlay.spoken(flowHop), "SyntaxTree travels here")

        XCTAssertEqual(BlueprintCardText.paths(from: " ./src/signup/ , core/auth\n  lib/shared/ "),
                       ["src/signup", "core/auth", "lib/shared"])

        let dir = root + "/popovers"
        let m = model("bpux-popovers", at: dir)
        m.applyBlueprint(try BlueprintFixtures.signup())

        // QA-BP-07: humanized blueprint dependency rule labels in SlabsPanel.
        XCTAssertEqual(DependencyRulesSection.displayLabel("tag:bp-entry", model: m), "△ Entry")
        XCTAssertEqual(DependencyRulesSection.displayLabel("tag:account_store", model: m), "⌭ Account Store")
        XCTAssertEqual(DependencyRulesSection.displayLabel("tag:blueprint", model: m), "any blueprint part")
        XCTAssertEqual(DependencyRulesSection.displayLabel("tag:custom", model: m), "#custom")

        let edgeID = try XCTUnwrap(m.blueprint?.edges.first?.id)
        let quick = SnapshotHost.render(BlueprintQuickConnectPopover(model: m, sourceID: "entry_signup", close: {}),
                                        size: NSSize(width: 280, height: 340))
        let edge = SnapshotHost.render(BlueprintEdgePopover(model: m, edgeID: edgeID, close: {}),
                                       size: NSSize(width: 310, height: 280))
        let tightCard = SnapshotHost.render(
            BlueprintCard(model: m, nodeID: "account_store", pinned: true).environment(\.cardRoomHeight, 340),
            size: NSSize(width: 350, height: 360))
        if let quick, let edge, let tightCard {
            XCTAssertGreaterThan(EditorRender.lightPixels(quick), 50)
            XCTAssertGreaterThan(EditorRender.lightPixels(edge), 50)
            XCTAssertGreaterThan(EditorRender.lightPixels(tightCard), 50)
        }
    }

    func testCancelledLoadDoesNotCountAsFailed() {
        let registry = TaskRegistry()
        let superseded = registry.begin(.load, "Opening verbinal-code", by: .person)
        superseded.abandon()
        XCTAssertEqual(registry.task(superseded.id)?.progress, .cancelled)
        XCTAssertEqual(registry.task(superseded.id)?.wentWrong, false)
        XCTAssertEqual(registry.failedCount, 0)
        XCTAssertNil(ActivitySummary.failures(registry.tasks))

        let broken = registry.begin(.load, "Opening missing", by: .person)
        broken.fail("not found")
        XCTAssertEqual(registry.task(broken.id)?.wentWrong, true)
        XCTAssertEqual(registry.failedCount, 1)
        XCTAssertEqual(ActivitySummary.failures(registry.tasks), "1 failed")
    }

    func testEscapeClearsWiringAndBlueprintOverlays() {
        let m = model("bpux-esc", at: root + "/esc")
        m.blueprintWiringFrom = "entry"
        m.boardPointerPoint = CGPoint(x: 120, y: 240)
        m.blueprintEditingEdge = "e_a_b"
        m.blueprintCustomizeTarget = .node("entry")
        m.blueprintLabelPrompt = "e_a_b"
        let beforeTick = m.interactionResetTick

        m.clearAllInteraction()
        XCTAssertNil(m.blueprintWiringFrom)
        XCTAssertNil(m.boardPointerPoint)
        XCTAssertNil(m.blueprintEditingEdge)
        XCTAssertNil(m.blueprintCustomizeTarget)
        XCTAssertNil(m.blueprintLabelPrompt)
        XCTAssertGreaterThan(m.interactionResetTick, beforeTick)
    }
}
