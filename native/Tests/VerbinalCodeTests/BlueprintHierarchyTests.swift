// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// Tests for Hierarchical C4 Containers, Web Full-Stack Shape Pack (`route`, `client_state`, `middleware`, `endpoint`),
/// Quiet Overview Wire Labels, 3D Container Platforms/Monoliths, and Always-In-Viewport Framing
/// (`dev_info/qa_reports/blueprint-hierarchical-architecture-plan.md`).
@MainActor
final class BlueprintHierarchyTests: XCTestCase {
    private var root: String!

    override func setUp() async throws {
        root = try TempDir.make("verbinal-bphierarchy-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }

    private func model(_ label: String, at dir: String) -> AppModel {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(defaults: ephemeralDefaults(label),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: dir + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: dir, name: label)
        m.repo = RepoModel(root: dir, files: [])
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        m.workDidChangeByApp()
        return m
    }

    private func call(_ m: AppModel, _ name: String, _ args: [String: Any] = [:]) -> String {
        VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
    }

    func testContainerModelRoundTripsAndRegistersWebFullStackShapePack() throws {
        let dir = root + "/pack"
        let m = model("bph-pack", at: dir)

        let packRes = call(m, "register_shape_pack", ["pack": "web_fullstack"])
        XCTAssertFalse(ToolOutcome.isFailure(packRes), packRes)
        XCTAssertNotNil(m.shapeCatalog["route"])
        XCTAssertNotNil(m.shapeCatalog["client_state"])
        XCTAssertNotNil(m.shapeCatalog["middleware"])
        XCTAssertNotNil(m.shapeCatalog["endpoint"])

        // Add containers & verify schema round-trip + canonical ordering.
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
            "id": "backend", "name": "Backend", "subtitle": "ASP.NET Core API", "color": "#3B82F6", "elevation": 5, "order": 1,
        ])))
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
            "id": "frontend", "name": "Frontend", "subtitle": "React + TypeScript", "color": "#8B5CF6", "elevation": 10, "order": 0,
        ])))
        let g = try XCTUnwrap(m.blueprint)
        XCTAssertEqual(g.containers.map(\.id), ["frontend", "backend"], "containers sort canonically by (order, id)")

        let data = try BlueprintStore.encode(g)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(BlueprintGraph.problems(in: raw), [])
        let decoded = try JSONDecoder().decode(BlueprintGraph.self, from: data)
        XCTAssertEqual(decoded, g.canonical)

        // Unknown container is rejected cleanly.
        let bad = call(m, "add_blueprint_node", ["id": "x", "shapeID": "route", "name": "Home", "container": "missing"])
        XCTAssertTrue(ToolOutcome.isFailure(bad))
    }

    func testFullStackBlogpostContainersLayoutAuditAndC4DetailSwitching() throws {
        let dir = root + "/fullstack"
        let m = model("bph-fullstack", at: dir)
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "register_shape_pack", ["pack": "web_fullstack"])))

        // 1. High-level C4 Level 1 Containers (Frontend → Backend → Data).
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
            "id": "frontend", "name": "Frontend", "subtitle": "React + TypeScript SPA", "color": "#8B5CF6", "elevation": 10, "order": 0,
        ])))
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
            "id": "backend", "name": "Backend", "subtitle": "ASP.NET Core API", "color": "#3B82F6", "elevation": 5, "order": 1,
        ])))
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
            "id": "data", "name": "Data & Security", "subtitle": "EF Core · Crypto", "color": "#10B981", "elevation": 0, "order": 2,
        ])))

        // 2. Frontend: Routes → Client State / API Client.
        let parts: [(id: String, shape: String, name: String, container: String)] = [
            ("route_feed", "route", "/ (Blog Feed)", "frontend"),
            ("route_studio", "route", "/studio (Post Editor)", "frontend"),
            ("route_login", "route", "/login (Sign In)", "frontend"),
            ("frontend_client", "client_state", "Auth & API Client", "frontend"),
            ("mw_auth", "middleware", "JWT & Error Middleware", "backend"),
            ("ep_posts", "endpoint", "/api/posts Endpoints", "backend"),
            ("ep_auth", "endpoint", "/api/auth Endpoints", "backend"),
            ("svc_posts", "process", "BlogPost Service", "backend"),
            ("svc_identity", "process", "Identity Service", "backend"),
            ("store_posts", "store", "BlogPosts DB (EF Core)", "data"),
            ("store_users", "store", "Users DB (EF Core)", "data"),
            ("ext_crypto", "external", "Argon2 & JWT Provider", "data"),
        ]
        for p in parts {
            let r = call(m, "add_blueprint_node", [
                "id": p.id, "shapeID": p.shape, "name": p.name, "container": p.container,
                "intent": "Implements \(p.name) inside \(p.container).",
            ])
            XCTAssertFalse(ToolOutcome.isFailure(r), r)
        }
        let wires: [(String, String, String, String)] = [
            ("route_feed", "frontend_client", "FeedQuery", "call"),
            ("route_studio", "frontend_client", "PostMutation", "call"),
            ("route_login", "frontend_client", "LoginSubmit", "call"),
            ("frontend_client", "mw_auth", "HttpRequest", "call"),
            ("mw_auth", "ep_posts", "PostsHttpCtx", "call"),
            ("mw_auth", "ep_auth", "AuthHttpCtx", "call"),
            ("ep_posts", "svc_posts", "PostCommand", "call"),
            ("ep_auth", "svc_identity", "AuthCommand", "call"),
            ("svc_posts", "store_posts", "PostEntityOp", "call"),
            ("svc_identity", "store_users", "UserEntityOp", "call"),
            ("svc_identity", "ext_crypto", "HashAndSign", "call"),
        ]
        for (a, b, lbl, kind) in wires {
            let r = call(m, "connect_blueprint_nodes", [
                "from": a, "to": b, "label": lbl, "payloadType": lbl, "kind": kind, "errorPolicy": "Map to ProblemDetails",
            ])
            XCTAssertFalse(ToolOutcome.isFailure(r), r)
        }

        // Verify left→right container terrace ordering and clean 3D platforms in BoardScene.
        let platforms = m.blueprintPlatformsForBuild
        XCTAssertEqual(platforms.map(\.id), ["frontend", "backend", "data"])
        XCTAssertLessThan(platforms[0].maxX, platforms[1].minX, "Frontend sits cleanly west of Backend")
        XCTAssertLessThan(platforms[1].maxX, platforms[2].minX, "Backend sits cleanly west of Data")
        XCTAssertEqual(platforms[0].y, 10, accuracy: 0.1)
        XCTAssertEqual(platforms[1].y, 5, accuracy: 0.1)
        XCTAssertEqual(platforms[2].y, 0, accuracy: 0.1)

        // Detailed C4 Level 2 audit: clean verdict, 3/3 container headers, 12/12 component names, 0 off-screen, 0 crossings!
        let auditDetailedRaw = call(m, "audit_blueprint_composition")
        let auditDetailed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(auditDetailedRaw.utf8)) as? [String: Any])
        XCTAssertEqual(auditDetailed["verdict"] as? String, "clean", auditDetailedRaw)
        XCTAssertEqual(auditDetailed["visibleContainerHeaders"] as? Int, 3, auditDetailedRaw)
        XCTAssertEqual(auditDetailed["visibleComponentLabels"] as? Int, 12, auditDetailedRaw)
        XCTAssertEqual((auditDetailed["offScreenParts"] as? [String]) ?? ["x"], [], auditDetailedRaw)
        XCTAssertEqual((auditDetailed["occludedPairs"] as? [[String: Any]])?.count, 0, auditDetailedRaw)
        XCTAssertEqual(auditDetailed["forwardWireCrossings"] as? Int, 0, auditDetailedRaw)

        // Switch to C4 Level 1 Overview (all containers collapsed to monoliths).
        let ovRes = call(m, "set_blueprint_detail", ["level": "overview"])
        XCTAssertFalse(ToolOutcome.isFailure(ovRes), ovRes)
        XCTAssertTrue(m.blueprint?.containers.allSatisfy(\.collapsed) == true)
        for p in parts {
            XCTAssertTrue(m.overlay.hiddenIslands.contains(BlueprintProjection.slabID(p.id)), "\(p.id) hidden when container collapsed")
        }

        // BoardScene emits 3 solid monoliths (`cappedPrism`) and hides internal child ghosts.
        var req = try XCTUnwrap(m.geometryBuildRequest())
        req.blueprintShells = m.blueprintShellsForBuild
        req.blueprintPlatforms = m.blueprintPlatformsForBuild
        let boardL1 = BoardScene.build(req)
        XCTAssertEqual(boardL1.instancesByClass[.cappedPrism]?.count, 3, "3 collapsed container monoliths")

        let auditL1Raw = call(m, "audit_blueprint_composition")
        let auditL1 = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(auditL1Raw.utf8)) as? [String: Any])
        XCTAssertEqual(auditL1["verdict"] as? String, "clean", auditL1Raw)
        XCTAssertEqual(auditL1["visibleContainerHeaders"] as? Int, 3, auditL1Raw)
        XCTAssertEqual(auditL1["parts"] as? Int, 0, "collapsed children are hidden at Level 1")

        // Switch back to Detailed (Level 2) → all children unhide cleanly.
        XCTAssertFalse(ToolOutcome.isFailure(call(m, "set_blueprint_detail", ["level": "detailed"])))
        XCTAssertTrue(m.blueprint?.containers.allSatisfy { !$0.collapsed } == true)
        XCTAssertTrue(m.overlay.hiddenIslands.isEmpty)
    }

    func testQuietOverviewWireFilteringAndAlwaysInViewportGuard() throws {
        let g = BlueprintGraph(
            project: BlueprintProjectMeta(name: "quiet"),
            nodes: [
                BlueprintNode(id: "a", shapeID: "view", name: "A", intent: "View A"),
                BlueprintNode(id: "b", shapeID: "entry", name: "B", intent: "Entry B"),
                BlueprintNode(id: "c", shapeID: "store", name: "C", intent: "Store C"),
            ],
            edges: [
                BlueprintEdge(id: "e_ab", from: "a", to: "b", label: "Req"),
                BlueprintEdge(id: "e_bc", from: "b", to: "c", label: "Save"),
            ]
        )
        let flowAnchors = [
            BoardLabelAnchor(id: "bpwire:e_ab", text: "→ Req", kind: .flow, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "bpwire:e_bc", text: "→ Save", kind: .flow, point: .zero, size: 1, weight: 1),
            BoardLabelAnchor(id: "bpcontainerwire:container:frontend>backend", text: "→ HTTPS", kind: .flow, point: .zero, size: 1, weight: 2),
        ]

        // When Connections switch is OFF, wire pills stay strictly OFF — even when a part or container is selected/hovered.
        let calm = BoardLabelsOverlay.visibleFlowAnchors(flowAnchors, graph: g, isCodeFlow: false,
                                                         showAllWireLabels: false, focusedSlab: nil, editingEdgeID: nil)
        XCTAssertTrue(calm.isEmpty, "when Connections switch is OFF, zero wire pills show")

        let hoveredA = BoardLabelsOverlay.visibleFlowAnchors(flowAnchors, graph: g, isCodeFlow: false,
                                                             showAllWireLabels: false, focusedSlab: BlueprintProjection.slabID("a"), editingEdgeID: nil)
        XCTAssertTrue(hoveredA.isEmpty, "selecting/hovering a part must not leak wire pills when Connections is OFF")

        let hoveredFront = BoardLabelsOverlay.visibleFlowAnchors(flowAnchors, graph: g, isCodeFlow: false,
                                                                 showAllWireLabels: false, focusedSlab: BlueprintProjection.containerKey("frontend"), editingEdgeID: nil)
        XCTAssertTrue(hoveredFront.isEmpty, "selecting/hovering a container must not leak wire pills when Connections is OFF")

        // Only the wire actively being edited shows when Connections is OFF.
        let editing = BoardLabelsOverlay.visibleFlowAnchors(flowAnchors, graph: g, isCodeFlow: false,
                                                            showAllWireLabels: false, focusedSlab: nil, editingEdgeID: "e_ab")
        XCTAssertEqual(editing.map(\.id), ["bpwire:e_ab"])

        // Explicit showAllWireLabels=true or active CodeFlow shows all wire pills.
        let all = BoardLabelsOverlay.visibleFlowAnchors(flowAnchors, graph: g, isCodeFlow: false,
                                                        showAllWireLabels: true, focusedSlab: nil, editingEdgeID: nil)
        XCTAssertEqual(all.count, 3)

        // Always-in-viewport clipping detection: zoomed closely on origin clips a distant part at z=160; fitPose clears clipping.
        let cam = Camera()
        cam.target = .zero; cam.distance = 80
        cam.azimuth = BlueprintLayout.heroDirection.azimuth; cam.elevation = BlueprintLayout.heroDirection.elevation
        let vp = CGSize(width: 1100, height: 760)
        let safe = CGRect(x: 28, y: 100, width: 1044, height: 470)
        let lo = SIMD3<Float>(-20, 0, -20), hi = SIMD3<Float>(20, 10, 160)
        XCTAssertTrue(AppModel.isBoxClipped(boxMin: lo, boxMax: hi, camera: cam, viewport: vp, safe: safe),
                      "distant part outside current zoom is detected as clipped")
        let pose = cam.fitPose(boxMin: lo, boxMax: hi, inside: safe, viewport: vp,
                               azimuth: BlueprintLayout.heroDirection.azimuth, elevation: BlueprintLayout.heroDirection.elevation)
        cam.target = pose.target; cam.distance = pose.distance
        XCTAssertFalse(AppModel.isBoxClipped(boxMin: lo, boxMax: hi, camera: cam, viewport: vp, safe: safe),
                       "after fitting, all 8 corners stay cleanly inside the safe viewport")
    }

    func testSceneAwareZoomOutUnboundedForWideMultiContainerBlueprints() {
        let cam = Camera()
        cam.sceneRadius = 520   // e.g. 4-container, 23-part system spanning ~900 world units
        XCTAssertGreaterThan(cam.effectiveMaxDistance, 1500,
                             "effectiveMaxDistance must scale beyond the old 400 cap for wide blueprints")

        cam.distance = 390
        cam.targetDistance = 390
        // Simulate wheel zoom-out (negative delta) well past the old 400 cap.
        for _ in 0..<15 { cam.zoom(-20) }
        XCTAssertGreaterThan(cam.targetDistance, 700,
                             "zooming out on a wide blueprint must pass 400 smoothly instead of getting stuck")

        // Fitting a 900-unit wide scene must NOT clamp at 400 and must keep all 8 corners inside the viewport.
        let vp = CGSize(width: 1200, height: 760)
        let safe = CGRect(x: 24, y: 80, width: 1152, height: 560)
        let lo = SIMD3<Float>(-450, 0, -140), hi = SIMD3<Float>(450, 24, 140)
        let pose = cam.fitPose(boxMin: lo, boxMax: hi, inside: safe, viewport: vp,
                               azimuth: BlueprintLayout.heroDirection.azimuth, elevation: BlueprintLayout.heroDirection.elevation)
        XCTAssertGreaterThan(pose.distance, 450, "fitPose on a 900-unit blueprint must exceed the old 400 clamp")
        cam.target = pose.target; cam.distance = pose.distance; cam.targetDistance = pose.distance
        XCTAssertFalse(AppModel.isBoxClipped(boxMin: lo, boxMax: hi, camera: cam, viewport: vp, safe: safe),
                       "wide 4-container architecture must fit completely inside the viewport with zero clipping")
    }

    func testDirectDraggingOfBlueprintContainersExpandedAndCollapsed() throws {
        let dir = root + "/drag"
        let m = model("bph-drag", at: dir)
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "drag-containers"),
            containers: [
                BlueprintContainer(id: "frontend", name: "Science Portal", subtitle: "React", color: "#A855F7", elevation: 18, order: 0),
                BlueprintContainer(id: "backend", name: "Session Control", subtitle: "Spring Boot", color: "#3B82F6", elevation: 8, order: 1),
            ],
            nodes: [
                BlueprintNode(id: "launch", shapeID: "route", name: "Launch Bench", intent: "Launch UI", container: "frontend"),
                BlueprintNode(id: "client", shapeID: "client_state", name: "Portal Client", intent: "API Client", container: "frontend"),
                BlueprintNode(id: "api", shapeID: "endpoint", name: "Session API", intent: "REST API", container: "backend"),
            ],
            edges: [
                BlueprintEdge(id: "e1", from: "launch", to: "client", label: "Submit"),
                BlueprintEdge(id: "e2", from: "client", to: "api", label: "ApiRequest"),
            ]
        ))

        let frontKey = BlueprintProjection.containerKey("frontend")
        // 1. Container platform is recognized as draggable (enables open-hand cursor & direct drag).
        XCTAssertEqual(m.islandPlateUnder(.base(frontKey)), frontKey)
        XCTAssertTrue(m.isIslandKey(frontKey))
        XCTAssertEqual(m.islandDisplayName(frontKey), "Science Portal")

        // 2. Grabbing an expanded container puts the container AND all its member slabs in hand together.
        m.grabActivePlateForMove(frontKey)
        let inHand = Set(m.islandsInHand)
        XCTAssertTrue(inHand.contains(frontKey))
        XCTAssertTrue(inHand.contains(BlueprintProjection.slabID("launch")))
        XCTAssertTrue(inHand.contains(BlueprintProjection.slabID("client")))
        XCTAssertFalse(inHand.contains(BlueprintProjection.slabID("api")),
                       "dragging Science Portal must NOT grab Session Control's members")

        // 3. Moving an expanded container atomically shifts all member slabs + live platform bounds together.
        let beforePlat = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "frontend" })
        let beforeLaunch = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("launch") })
        let beforeClient = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("client") })
        let beforeApi = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("api") })

        m.movePlate(frontKey, dx: 45, dy: 0, dz: -25)

        let afterPlat = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "frontend" })
        let afterLaunch = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("launch") })
        let afterClient = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("client") })
        let afterApi = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("api") })

        XCTAssertEqual(afterLaunch.centerX ?? 0, (beforeLaunch.centerX ?? 0) + 45, accuracy: 0.01)
        XCTAssertEqual(afterLaunch.centerZ ?? 0, (beforeLaunch.centerZ ?? 0) - 25, accuracy: 0.01)
        XCTAssertEqual(afterClient.centerX ?? 0, (beforeClient.centerX ?? 0) + 45, accuracy: 0.01)
        XCTAssertEqual(afterClient.centerZ ?? 0, (beforeClient.centerZ ?? 0) - 25, accuracy: 0.01)
        XCTAssertEqual(afterPlat.centerX, beforePlat.centerX + 45, accuracy: 0.01)
        XCTAssertEqual(afterPlat.centerZ, beforePlat.centerZ - 25, accuracy: 0.01)
        XCTAssertEqual(afterApi.centerX ?? 0, beforeApi.centerX ?? 0, accuracy: 0.01, "sibling container stays put")

        // 4. Collapsing to Level 1 and moving the collapsed monolith also shifts its live platform coordinates.
        m.setBlueprintContainersCollapsed(true)
        let beforeCollapsed = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "frontend" })
        XCTAssertTrue(beforeCollapsed.collapsed)
        m.movePlate(frontKey, dx: -30, dy: 0, dz: 18)
        let afterCollapsed = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "frontend" })
        XCTAssertEqual(afterCollapsed.centerX, beforeCollapsed.centerX - 30, accuracy: 0.01)
        XCTAssertEqual(afterCollapsed.centerZ, beforeCollapsed.centerZ + 18, accuracy: 0.01)

        // 5. KEY height tier descriptions show clean human-readable container names (never raw "container-frontend").
        m.setBlueprintContainersCollapsed(false)
        let keyMeans = m.boardKeyEntries().map(\.means).joined(separator: " | ")
        XCTAssertTrue(keyMeans.contains("Science Portal"), "KEY should show human-readable container name, got: \(keyMeans)")
        XCTAssertFalse(keyMeans.contains("container-frontend"), "KEY must hide internal container-* projection tags")
    }

    func testResponsiveBoardChromeLayoutNeverOverflows() {
        // Wide viewport: full minimap + desktop controls + full key.
        let wideMap = BoardChromeLayout.minimapMode(boardWidth: 1440, islandCount: 12, userCollapsed: false)
        XCTAssertEqual(wideMap, .full)
        XCTAssertFalse(BoardChromeLayout.useCompactKey(boardWidth: 1440))
        XCTAssertFalse(BoardChromeLayout.useCompactDockControls(boardWidth: 1440))

        // Medium viewport: compact 112pt minimap.
        let medMap = BoardChromeLayout.minimapMode(boardWidth: 960, islandCount: 12, userCollapsed: false)
        XCTAssertEqual(medMap, .compact)

        // Narrow viewport (like compact split window): icon minimap + compact key + compact dock controls, zero overflow!
        let narrowW: CGFloat = 780
        let narrowMap = BoardChromeLayout.minimapMode(boardWidth: narrowW, islandCount: 12, userCollapsed: false)
        XCTAssertEqual(narrowMap, .iconButton)
        XCTAssertTrue(BoardChromeLayout.useCompactKey(boardWidth: narrowW))
        XCTAssertTrue(BoardChromeLayout.useCompactDockControls(boardWidth: narrowW))
        let dockMax = BoardChromeLayout.maxDockWidth(boardWidth: narrowW, minimap: narrowMap, hasFitButton: true)
        XCTAssertLessThanOrEqual(narrowMap.bottomLeftReserve + dockMax + 14 + CenterFitButton.reserve, narrowW + 0.5,
                                 "minimap + dock + fit button must never exceed board width on compact viewports")
        let ribbonW = BoardChromeLayout.shapeRibbonBudget(maxDockWidth: dockMax, hasContainers: true, compactControls: true)
        XCTAssertGreaterThan(ribbonW, 180, "scrollable shape ribbon retains generous visible tiles on 780pt viewports")

        // User-folded minimap on wide viewport folds to iconButton cleanly.
        XCTAssertEqual(BoardChromeLayout.minimapMode(boardWidth: 1440, islandCount: 12, userCollapsed: true), .iconButton)
        // < 2 islands hides minimap completely.
        XCTAssertEqual(BoardChromeLayout.minimapMode(boardWidth: 1440, islandCount: 1, userCollapsed: false), .hidden)
    }

    func testContainerPlatformsHaveZeroPhantomOctagonsFullPickCountsAndNodeOverFloorPicking() throws {
        let dir = root + "/ortho-picks"
        let m = model("bph-ortho", at: dir)
        _ = call(m, "register_shape_pack", ["pack": "web_fullstack"])
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "ortho"),
            containers: [
                BlueprintContainer(id: "control", name: "Session Control", subtitle: "Spring Boot", color: "#3B82F6", elevation: 8, order: 0),
                BlueprintContainer(id: "records", name: "Records", subtitle: "PostgreSQL", color: "#10B981", elevation: 0, order: 1, collapsed: true),
            ],
            nodes: [
                BlueprintNode(id: "api", shapeID: "endpoint", name: "Session API", intent: "REST API", container: "control"),
                BlueprintNode(id: "store", shapeID: "store", name: "Session Store", intent: "DB", container: "records"),
            ],
            edges: [
                BlueprintEdge(id: "e1", from: "api", to: "store", label: "Save"),
            ]
        ))

        var req = try XCTUnwrap(m.geometryBuildRequest())
        req.blueprintShells = m.blueprintShellsForBuild
        req.blueprintPlatforms = m.blueprintPlatformsForBuild
        req.hiddenIslands = m.hiddenIslandsForBuild
        let board = BoardScene.build(req)

        // 1. ZERO phantom octagon stone slabs under planned Blueprint Containers (expanded OR collapsed)!
        XCTAssertTrue(board.instancesByClass[.octagon]?.isEmpty ?? true,
                      "planned blueprint containers must NEVER spawn phantom code-island octagon slabs")

        // 2. Every container pick owns count == 1 GPU instance so live dragging NEVER leaves any slab behind!
        let controlKey = BlueprintProjection.containerKey("control")
        let recordsKey = BlueprintProjection.containerKey("records")
        let controlPicks = board.picks.filter { if case .base(let id) = $0.target { return id == controlKey }; return false }
        let recordsPicks = board.picks.filter { if case .base(let id) = $0.target { return id == recordsKey }; return false }
        XCTAssertEqual(controlPicks.count, 1, "expanded container emits 1 matte floor plinth pick")
        XCTAssertEqual(controlPicks.first?.count, 1, "expanded container floor pick MUST own 1 GPU instance (never 0)")
        XCTAssertEqual(controlPicks.first?.backdrop, true, "expanded container floor MUST be backdrop so nodes on top always win")
        XCTAssertEqual(recordsPicks.count, 2, "collapsed monolith emits pad + block picks")
        XCTAssertTrue(recordsPicks.allSatisfy { $0.count == 1 }, "both collapsed monolith picks MUST own 1 GPU instance so pad never stays behind")

        // 3. RTS picking: ray through an individual node hits THAT NODE; ray on empty container floor hits THE CONTAINER!
        let picker = ScenePicker(picks: board.picks)
        let apiSlab = BlueprintProjection.slabID("api")
        let apiBox = try XCTUnwrap(picker.focusBox(forID: apiSlab))
        let apiCenter = (apiBox.mn + apiBox.mx) * 0.5
        let hitNode = picker.pickInteractive(origin: SIMD3<Float>(apiCenter.x, apiCenter.y + 40, apiCenter.z),
                                             dir: SIMD3<Float>(0, -1, 0))
        XCTAssertEqual(hitNode.map(NodeID.of), NodeID.of(.base(apiSlab)),
                       "pointing at a blueprint node inside a container must grab JUST that node")

        let plat = try XCTUnwrap(req.blueprintPlatforms.first { $0.id == "control" })
        // Empty corner of the expanded container floor (well clear of the single centered node):
        let cornerX = plat.minX + 4
        let cornerZ = plat.minZ + 4
        let hitFloor = picker.pickInteractive(origin: SIMD3<Float>(cornerX, plat.y + 40, cornerZ),
                                              dir: SIMD3<Float>(0, -1, 0))
        XCTAssertEqual(hitFloor.map(NodeID.of), NodeID.of(.base(controlKey)),
                       "pointing at empty container floor must grab the whole container district")
    }

    func testCollapsedOverviewProducesZeroUserHiddenPillZeroCollisionsAndAllContainerHeadersVisible() throws {
        let dir = root + "/overview-polish"
        let m = model("bph-ov-polish", at: dir)
        _ = call(m, "register_shape_pack", ["pack": "web_fullstack"])
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "ov-polish"),
            containers: [
                BlueprintContainer(id: "portal", name: "Science Portal", subtitle: "React + TypeScript SPA", color: "#A855F7", elevation: 18, order: 0),
                BlueprintContainer(id: "control", name: "Session Control API", subtitle: "Java 21 · Spring Boot 3", color: "#3B82F6", elevation: 10, order: 1),
                BlueprintContainer(id: "data", name: "Session Records", subtitle: "PostgreSQL", color: "#10B981", elevation: 2, order: 2),
                BlueprintContainer(id: "infra", name: "Cluster & Platform", subtitle: "Keycloak · Harbor · Kubernetes · Vault", color: "#EC4899", elevation: 14, order: 3),
            ],
            nodes: [
                BlueprintNode(id: "n1", shapeID: "route", name: "Login", intent: "Login", container: "portal"),
                BlueprintNode(id: "n2", shapeID: "route", name: "Launch", intent: "Launch", container: "portal"),
                BlueprintNode(id: "n3", shapeID: "endpoint", name: "API", intent: "API", container: "control"),
                BlueprintNode(id: "n4", shapeID: "process", name: "Dispatcher", intent: "Dispatch", container: "control"),
                BlueprintNode(id: "n5", shapeID: "store", name: "Ledger", intent: "Store", container: "data"),
                BlueprintNode(id: "n6", shapeID: "external", name: "K8s", intent: "Cluster", container: "infra"),
            ],
            edges: [
                BlueprintEdge(id: "e1", from: "n1", to: "n3", label: "Req"),
                BlueprintEdge(id: "e2", from: "n2", to: "n3", label: "Launch"),
                BlueprintEdge(id: "e3", from: "n3", to: "n4", label: "Run"),
                BlueprintEdge(id: "e4", from: "n4", to: "n5", label: "Save"),
                BlueprintEdge(id: "e5", from: "n4", to: "n6", label: "Pod"),
            ]
        ))

        // Detailed mode: stacked same-column nodes have generous vertical breathing room (>= 60 units).
        let n1 = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("n1") })
        let n2 = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("n2") })
        XCTAssertGreaterThanOrEqual(abs((n1.centerZ ?? 0) - (n2.centerZ ?? 0)), 60,
                                    "same-column nodes inside a container need >=60 world units vertical separation")

        // Switch to C4 Level 1 Overview:
        m.setBlueprintContainersCollapsed(true)
        XCTAssertTrue(m.userHiddenIslands.isEmpty,
                      "collapsed C4 container children must NEVER trigger the user 'islands hidden' pill")
        XCTAssertEqual(m.hiddenIslandsForBuild.count, 6,
                       "all 6 child slabs are still hidden from the 3D scene while collapsed")
        XCTAssertTrue(m.placedCollisions().isEmpty,
                      "hidden slabs inside collapsed monoliths must NEVER emit amber collision rings")
        XCTAssertFalse(m.boardKeyEntries().contains { $0.id == "collision" },
                       "KEY must not show 'amber ring' collision entry in C4 Overview")

        // All 4 container headers place cleanly in Overview mode with zero culling!
        let headers = m.blueprintContainerLabelAnchors
        XCTAssertEqual(headers.count, 4)
        let cam = Camera()
        cam.azimuth = BlueprintLayout.heroDirection.azimuth
        cam.elevation = BlueprintLayout.heroDirection.elevation
        let plats = m.blueprintPlatformsForBuild
        let lo = SIMD3<Float>(plats.map(\.minX).min()! - 10, 0, plats.map(\.minZ).min()! - 10)
        let hi = SIMD3<Float>(plats.map(\.maxX).max()! + 10, 30, plats.map(\.maxZ).max()! + 10)
        cam.sceneRadius = simd_length(hi - lo) + 20
        let vp = CGSize(width: 1400, height: 900)
        let safe = CGRect(x: 24, y: 80, width: 1352, height: 680)
        let pose = cam.fitPose(boxMin: lo, boxMax: hi, inside: safe, viewport: vp,
                               azimuth: cam.azimuth, elevation: cam.elevation)
        cam.target = pose.target; cam.distance = pose.distance
        let placed = BoardLabelsOverlay.placed(headers, plates: [], camera: cam, viewport: vp)
        XCTAssertEqual(placed.count, 4, "all 4 C4 Level 1 container headers must be visible without culling")
    }

    func testZeroContaminationBetweenBlueprintAndCodeModesAndThreeLabelSwitches() throws {
        let dir = root + "/isolation"
        let m = model("bph-iso", at: dir)
        _ = call(m, "register_shape_pack", ["pack": "web_fullstack"])
        // Seed a real codebase with source files AND noise folders (coverage-report) before adding a blueprint.
        m.repo = RepoModel(root: dir, files: [
            FileEntry(path: "src/middleware/auth.ts", loc: 90, bytes: 2400),
            FileEntry(path: "src/routes/users.ts", loc: 140, bytes: 3800),
            FileEntry(path: "coverage-report/index.html", loc: 500, bytes: 18000),
        ])
        m.requestBoardRebuild()
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "iso"),
            containers: [
                BlueprintContainer(id: "api", name: "HTTP API", subtitle: "Express", color: "#A855F7", elevation: 18, order: 0),
                BlueprintContainer(id: "infra", name: "Infra", subtitle: "MongoDB", color: "#EC4899", elevation: 10, order: 1),
            ],
            nodes: [
                BlueprintNode(id: "mw", shapeID: "middleware", name: "Auth Guard", intent: "JWT guard",
                              boundPaths: ["src/middleware"], container: "api"),
                BlueprintNode(id: "ep", shapeID: "endpoint", name: "Users API", intent: "Users endpoints",
                              boundPaths: ["src/routes"], container: "api"),
                BlueprintNode(id: "db", shapeID: "external", name: "MongoDB", intent: "External DB", container: "infra"),
            ],
            edges: [
                BlueprintEdge(id: "e1", from: "mw", to: "ep", label: "AuthCtx"),
                BlueprintEdge(id: "e2", from: "ep", to: "db", label: "Query"),
            ]
        ))

        // 1. Entering architecture mode defaults to pure .blueprint (NEVER .both).
        XCTAssertEqual(m.blueprintLayer, .blueprint)
        XCTAssertTrue(m.isPureBlueprintMode)
        XCTAssertFalse(m.islandKeys.contains("base:coverage-report"),
                       "pure Blueprint mode must NOT expose code noise bases like coverage-report")
        XCTAssertEqual(Set(m.slabZonesForBuild.keys),
                       Set(["mw", "ep", "db"].map(BlueprintProjection.slabID)),
                       "pure Blueprint mode renders ONLY blueprint slabs")
        // Built parts get solid archetypes (implemented=true), planned parts get ghosts (implemented=false).
        let shells = m.blueprintShellsForBuild
        XCTAssertEqual(shells[BlueprintProjection.slabID("mw")]?.implemented, true)
        XCTAssertEqual(shells[BlueprintProjection.slabID("ep")]?.implemented, true)
        XCTAssertEqual(shells[BlueprintProjection.slabID("db")]?.implemented, false)

        // 2. Switching to pure .code strips ALL blueprint contamination (no planned discs, no blueprint slabs).
        m.blueprintLayer = .code
        XCTAssertTrue(m.isPureCodeMode)
        XCTAssertTrue(m.blueprintShellsForBuild.isEmpty)
        XCTAssertTrue(m.blueprintPlatformsForBuild.isEmpty)
        XCTAssertTrue(m.blueprintWires.isEmpty)
        XCTAssertTrue(m.slabZonesForBuild.isEmpty, "pure Code mode must NOT draw blueprint slabs or pink Planned discs")
        XCTAssertFalse(m.islandKeys.contains(BlueprintProjection.slabID("db")))
        XCTAssertFalse(m.islandKeys.contains(BlueprintProjection.slabID("mw")))
        XCTAssertFalse(m.islandKeys.isEmpty, "real code bases remain visible in Code mode")
        XCTAssertTrue(m.islandKeys.allSatisfy { !$0.isSlabKey }, "Code mode contains zero blueprint slab keys")
        let authIsland = m.effectivePartition.keyByFile["src/middleware/auth.ts"]
        XCTAssertNotNil(authIsland)
        XCTAssertFalse(authIsland?.isSlabKey == true, "real src/ files return to their natural code island in Code mode")
        // Verification counts remain intact via blueprintFilePartition even while viewing Code mode.
        XCTAssertEqual(m.blueprintStates["mw"]?.files, 1)
        XCTAssertEqual(m.blueprintStates["ep"]?.files, 1)

        // 3. Express middleware/endpoint idiom: RuleDeriver allows ep -> mw when wired mw -> ep.
        let rules = RuleDeriver.rules(BlueprintCompileContext(m.blueprint!, catalog: m.shapeCatalog))
        XCTAssertTrue(rules.contains { $0.from == "tag:ep" && $0.to == "tag:mw" && $0.allow },
                      "wired middleware -> endpoint must allow Express route import endpoint -> middleware")

        // 4. Three independent Blueprint label switches: High ON by default, Parts & Wires OFF.
        m.blueprintLayer = .blueprint
        XCTAssertTrue(m.showBlueprintContainerLabels)
        XCTAssertFalse(m.showBlueprintComponentLabels)
        XCTAssertFalse(m.showBlueprintWireLabels)

        let nameAnchors = [
            BoardLabelAnchor(id: BlueprintProjection.containerKey("api"), text: "HTTP API", kind: .container, point: .zero, size: 40, weight: 100),
            BoardLabelAnchor(id: "island:" + BlueprintProjection.slabID("mw"), text: "Auth Guard", kind: .island, point: .zero, size: 10, weight: 1),
            BoardLabelAnchor(id: "island:" + BlueprintProjection.slabID("ep"), text: "Users API", kind: .island, point: .zero, size: 10, weight: 1),
        ]
        // Default (High=true, Parts=false, no hover): ONLY High-level container header shows.
        let highOnly = BoardLabelsOverlay.visibleNameAnchors(nameAnchors, isBlueprintActive: true, isCodeFlow: false,
                                                             showContainers: true, showComponents: false, focusedSlab: nil)
        XCTAssertEqual(highOnly.map(\.kind), [.container])
        // Selecting/hovering `mw` while Parts=false keeps component pills strictly OFF (no leaked pills).
        let hoveredMw = BoardLabelsOverlay.visibleNameAnchors(nameAnchors, isBlueprintActive: true, isCodeFlow: false,
                                                              showContainers: true, showComponents: false,
                                                              focusedSlab: BlueprintProjection.slabID("mw"))
        XCTAssertEqual(hoveredMw.map(\.text), ["HTTP API"])
        // Parts-only (High=false, Parts=true): ONLY component pills show.
        let partsOnly = BoardLabelsOverlay.visibleNameAnchors(nameAnchors, isBlueprintActive: true, isCodeFlow: false,
                                                              showContainers: false, showComponents: true, focusedSlab: nil)
        XCTAssertEqual(partsOnly.map(\.text), ["Auth Guard", "Users API"])
        // All-off (High=false, Parts=false), even with a selected piece: clean label-free canvas.
        let none = BoardLabelsOverlay.visibleNameAnchors(nameAnchors, isBlueprintActive: true, isCodeFlow: false,
                                                         showContainers: false, showComponents: false,
                                                         focusedSlab: BlueprintProjection.slabID("mw"))
        XCTAssertTrue(none.isEmpty)
    }

    func testContainerAndPieceCustomizationShapesSizesColorsAndPersistence() throws {
        let dir = root + "/customize"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = model("bph-cust", at: dir)
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "cust"),
            containers: [
                BlueprintContainer(id: "api", name: "HTTP API", subtitle: "Express", color: "#A855F7", elevation: 12, order: 0),
                BlueprintContainer(id: "data", name: "Data", subtitle: "MongoDB", color: "#10B981", elevation: 2, order: 1),
            ],
            nodes: [
                BlueprintNode(id: "ep", shapeID: "process", name: "Users API", intent: "Users endpoints", container: "api"),
                BlueprintNode(id: "db", shapeID: "store", name: "Users DB", intent: "Users store", container: "data"),
            ],
            edges: [BlueprintEdge(id: "e1", from: "ep", to: "db", label: "Query")]
        ))

        // 1. Customize foundation shapes (octagon & circle), sizes, and colors via model API + MCP parity.
        m.updateBlueprintContainerStyle("api", shape: .octagon, color: "#06B6D4", scale: 1.35)
        let mcpC = call(m, "update_blueprint_container", ["id": "data", "shape": "circle", "scale": 0.85, "color": "#F59E0B"])
        XCTAssertFalse(ToolOutcome.isFailure(mcpC), mcpC)
        XCTAssertEqual(m.blueprint?.container("api")?.shape, .octagon)
        XCTAssertEqual(m.blueprint?.container("api")?.scale ?? 0, 1.35, accuracy: 0.01)
        XCTAssertEqual(m.blueprint?.container("data")?.shape, .circle)
        XCTAssertEqual(m.blueprint?.container("data")?.color, "#F59E0B")

        // 2. Customize individual architecture pieces (3D shape, color, size scale) via model API + MCP parity.
        m.updateBlueprintNodeStyle("ep", customShape: .some(.torus), customColor: .some("#EC4899"), customScale: .some(1.5))
        let mcpN = call(m, "update_blueprint_node", ["id": "db", "customShape": "octahedron", "customColor": "#6366F1", "customScale": 1.25])
        XCTAssertFalse(ToolOutcome.isFailure(mcpN), mcpN)
        XCTAssertEqual(m.blueprint?.node("ep")?.customShape, .torus)
        XCTAssertEqual(m.blueprint?.node("ep")?.customColor, "#EC4899")
        XCTAssertEqual(m.blueprint?.node("ep")?.customScale ?? 0, 1.5, accuracy: 0.01)
        XCTAssertEqual(m.blueprint?.node("db")?.customShape, .octahedron)

        // 3. Round-trip persistence through JSON preserves all custom foundation & piece styling.
        let reloaded = BlueprintStore.load(root: dir).graph
        XCTAssertEqual(reloaded?.container("api")?.shape, .octagon)
        XCTAssertEqual(reloaded?.container("data")?.shape, .circle)
        XCTAssertEqual(reloaded?.node("ep")?.customShape, .torus)
        XCTAssertEqual(reloaded?.node("ep")?.customColor, "#EC4899")
        XCTAssertEqual(reloaded?.node("db")?.customScale ?? 0, 1.25, accuracy: 0.01)

        // 4. BoardScene emits matching foundation meshes (.octagon, .cylinder) and scaled ghostBit piece silhouettes.
        var req = try XCTUnwrap(m.geometryBuildRequest())
        req.blueprintPlatforms = m.blueprintPlatformsForBuild
        req.blueprintShells = m.blueprintShellsForBuild
        let board = BoardScene.build(req)
        XCTAssertFalse((board.instancesByClass[.octagon] ?? []).isEmpty, "octagon foundation must emit .octagon mesh")
        XCTAssertFalse((board.instancesByClass[.cylinder] ?? []).isEmpty, "circle foundation must emit .cylinder mesh")
        let epGhost = try XCTUnwrap(board.instancesByClass[.torus]?.first { $0.flags & BoardScene.ghostBit != 0 })
        XCTAssertGreaterThan(epGhost.model.columns.0.x, 10, "1.5× customScale must visibly enlarge the wireframe piece")
        XCTAssertTrue(board.instancesByClass[.octahedron]?.contains { $0.flags & BoardScene.ghostBit != 0 } == true)

        // 5. Apply shape to all foundations & reset piece style cleanly.
        m.updateBlueprintContainerStyle("api", shape: .octagon, applyShapeToAll: true)
        XCTAssertEqual(m.blueprint?.container("data")?.shape, .octagon)
        m.updateBlueprintNodeStyle("ep", customShape: .some(nil), customColor: .some(nil), customScale: .some(nil))
        XCTAssertNil(m.blueprint?.node("ep")?.customShape)
        XCTAssertNil(m.blueprint?.node("ep")?.customColor)
        XCTAssertNil(m.blueprint?.node("ep")?.customScale)
    }

    func testOverviewDetailedTogglePreservesUserSpatialRearrangementsAndCustomShapes() throws {
        let dir = root + "/preserve-spatial"
        let m = model("bph-spatial", at: dir)
        m.applyBlueprint(BlueprintGraph(
            project: BlueprintProjectMeta(name: "spatial"),
            containers: [
                BlueprintContainer(id: "api", name: "HTTP API", subtitle: "Express", color: "#A855F7", elevation: 12, order: 0, shape: .octagon, scale: 1.15),
                BlueprintContainer(id: "data", name: "Data", subtitle: "MongoDB", color: "#10B981", elevation: 2, order: 1, shape: .circle, scale: 1.1),
            ],
            nodes: [
                BlueprintNode(id: "ep1", shapeID: "process", name: "Auth API", intent: "Auth", container: "api", customShape: .icosahedron, customColor: "#06B6D4", customScale: 1.3),
                BlueprintNode(id: "ep2", shapeID: "process", name: "Users API", intent: "Users", container: "api"),
                BlueprintNode(id: "db", shapeID: "store", name: "Users DB", intent: "Store", container: "data"),
            ],
            edges: [BlueprintEdge(id: "e1", from: "ep1", to: "db", label: "Query")]
        ))

        let ep1Slab = BlueprintProjection.slabID("ep1")
        let ep2Slab = BlueprintProjection.slabID("ep2")
        let dbSlab = BlueprintProjection.slabID("db")
        let apiKey = BlueprintProjection.containerKey("api")

        // 1. Rearrange an individual piece AND a whole container in Detailed mode.
        let ep1Start = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep1Slab })
        let dbStart = try XCTUnwrap(m.overlay.slabs.first { $0.id == dbSlab })

        m.movePlate(ep1Slab, dx: 22, dy: 0, dz: -35)       // single piece custom rearrangement inside `api`
        m.movePlate(apiKey, dx: -40, dy: 0, dz: 60)        // whole `api` container drag in Detailed mode

        let ep1Detailed = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep1Slab })
        let ep2Detailed = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep2Slab })
        let apiDetailedPlat = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "api" })
        XCTAssertEqual(ep1Detailed.centerX ?? 0, (ep1Start.centerX ?? 0) + 22 - 40, accuracy: 0.01)
        XCTAssertEqual(ep1Detailed.centerZ ?? 0, (ep1Start.centerZ ?? 0) - 35 + 60, accuracy: 0.01)

        // 2. Switch Detailed → Overview: collapsed monolith stays anchored right at the user's moved centroid!
        m.setBlueprintContainersCollapsed(true)
        let apiOverviewPlat = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "api" })
        XCTAssertTrue(apiOverviewPlat.collapsed)
        XCTAssertEqual(apiOverviewPlat.centerX, apiDetailedPlat.centerX, accuracy: 0.5, "Overview monolith stays where user placed container")
        XCTAssertEqual(apiOverviewPlat.centerZ, apiDetailedPlat.centerZ, accuracy: 0.5)
        XCTAssertEqual(apiOverviewPlat.shape, .octagon)

        // 3. Drag the collapsed monolith further in Overview mode (+15, -10).
        m.movePlate(apiKey, dx: 15, dy: 0, dz: -10)

        // 4. Switch Overview → Detailed (and toggle single container): ALL spatial moves + shapes survive 100%!
        m.setBlueprintContainersCollapsed(false)
        m.toggleBlueprintContainer("api")
        m.toggleBlueprintContainer("api")

        let ep1After = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep1Slab })
        let ep2After = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep2Slab })
        let dbAfter = try XCTUnwrap(m.overlay.slabs.first { $0.id == dbSlab })
        XCTAssertEqual(ep1After.centerX ?? 0, (ep1Detailed.centerX ?? 0) + 15, accuracy: 0.01, "individual piece move + overview drag preserved")
        XCTAssertEqual(ep1After.centerZ ?? 0, (ep1Detailed.centerZ ?? 0) - 10, accuracy: 0.01)
        XCTAssertEqual(ep2After.centerX ?? 0, (ep2Detailed.centerX ?? 0) + 15, accuracy: 0.01)
        XCTAssertEqual(ep2After.centerZ ?? 0, (ep2Detailed.centerZ ?? 0) - 10, accuracy: 0.01)
        XCTAssertEqual(dbAfter.centerX ?? 0, dbStart.centerX ?? 0, accuracy: 0.01, "untouched sibling container stays put")
        XCTAssertEqual(m.blueprint?.container("api")?.shape, .octagon)
        XCTAssertEqual(m.blueprint?.node("ep1")?.customShape, .icosahedron)
        XCTAssertEqual(m.blueprint?.node("ep1")?.customColor, "#06B6D4")
        XCTAssertEqual(m.blueprint?.node("ep1")?.customScale ?? 0, 1.3, accuracy: 0.01)

        // 5. Adding a brand-new piece to `api` must NOT wipe `ep1`/`ep2`'s user-placed positions!
        _ = call(m, "add_blueprint_node", ["id": "ep3", "shapeID": "process", "name": "Billing API", "intent": "Billing", "container": "api"])
        let ep1AfterAdd = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep1Slab })
        XCTAssertEqual(ep1AfterAdd.centerX ?? 0, ep1After.centerX ?? 0, accuracy: 0.01, "adding a new node never resets existing placements")
        XCTAssertEqual(ep1AfterAdd.centerZ ?? 0, ep1After.centerZ ?? 0, accuracy: 0.01)

        // 6. Wiring two pieces must NEVER reset existing user placements!
        _ = m.connectBlueprintPart(from: "ep2", to: "db")
        let ep1AfterWire = try XCTUnwrap(m.overlay.slabs.first { $0.id == ep1Slab })
        XCTAssertEqual(ep1AfterWire.centerX ?? 0, ep1After.centerX ?? 0, accuracy: 0.01, "connecting a wire never resets placements")
        XCTAssertEqual(ep1AfterWire.centerZ ?? 0, ep1After.centerZ ?? 0, accuracy: 0.01)

        // 7. Chaining via `+` (`addAndConnectBlueprintPart`) inherits parent container & preserves all existing positions.
        _ = m.addAndConnectBlueprintPart(from: "ep1", shapeID: "process")
        let chained = try XCTUnwrap(m.blueprint?.nodes.first { !["ep1", "ep2", "ep3", "db"].contains($0.id) })
        XCTAssertEqual(chained.container, "api", "chained part inherits parent foundation")
        XCTAssertEqual(m.overlay.slabs.first { $0.id == ep1Slab }?.centerX ?? 0, ep1After.centerX ?? 0, accuracy: 0.01)

        // 8. Adding from dock with an active container attaches directly to it; free-floating piece dropped onto a foundation auto-attaches!
        m.activePlateModule = nil
        _ = m.addBlueprintPart("entry", inheritActiveContainer: false)
        let freeNode = try XCTUnwrap(m.blueprint?.nodes.first { $0.shapeID == "entry" })
        XCTAssertNil(freeNode.container)
        let dataPlat = try XCTUnwrap(m.blueprintPlatformsForBuild.first { $0.id == "data" })
        let freeSlabID = BlueprintProjection.slabID(freeNode.id)
        let freeStart = try XCTUnwrap(m.overlay.slabs.first { $0.id == freeSlabID })
        m.movePlate(freeSlabID, dx: dataPlat.centerX - (freeStart.centerX ?? 0), dy: 0, dz: dataPlat.centerZ - (freeStart.centerZ ?? 0))
        XCTAssertEqual(m.blueprint?.node(freeNode.id)?.container, "data", "dragging a free piece onto a foundation auto-attaches it")

        // 9. Transferring via menu (`assignBlueprintNode`), detaching, creating & removing a foundation never resets other pieces!
        m.assignBlueprintNode(freeNode.id, toContainer: "api")
        XCTAssertEqual(m.blueprint?.node(freeNode.id)?.container, "api")
        XCTAssertEqual((m.overlay.islandTags[freeSlabID] ?? []).filter { $0.hasPrefix("container-") }, ["container-api"],
                       "transferring between foundations strips stale container-* tags")
        m.assignBlueprintNode(freeNode.id, toContainer: nil)
        XCTAssertNil(m.blueprint?.node(freeNode.id)?.container)
        XCTAssertTrue((m.overlay.islandTags[freeSlabID] ?? []).filter { $0.hasPrefix("container-") }.isEmpty,
                      "detaching to free-floating removes container-* tag")
        let newCID = try XCTUnwrap(m.createBlueprintContainer(name: "Custom Group", aroundNode: freeNode.id))
        XCTAssertEqual(m.blueprint?.node(freeNode.id)?.container, newCID)
        m.removeBlueprintContainer(newCID)
        XCTAssertNil(m.blueprint?.node(freeNode.id)?.container)
        XCTAssertEqual(m.overlay.slabs.first { $0.id == ep1Slab }?.centerX ?? 0, ep1After.centerX ?? 0, accuracy: 0.01,
                       "creating/removing foundations never resets existing pieces")
    }

    /// Chromium-scale (6,000 files, 15 folder-bound parts, 4 foundations): spatial moves, Overview ↔ Detailed toggles,
    /// style changes, and wiring must hit the PartitionKey / RuleBreaksKey / BlueprintStatesKey caches in milliseconds
    /// rather than rescanning the repository on every `sceneVersion` bump.
    func testLargeRepoBlueprintEditsStayFastWithSmartPartitionAndStateCaching() throws {
        let dir = root + "/chromium_perf"
        let m = model("bph-perf", at: dir)
        let prefixes = [
            "agents/prompts", "agents/skills", "agents/extensions",
            "android_webview/glue", "android_webview/java", "android_webview/browser", "android_webview/renderer",
            "ash/accelerators", "ash/app_list", "ash/capture_mode", "ash/display",
            "ash/constants", "ash/dbus", "android_webview/javatests",
        ]
        var files: [FileEntry] = []
        files.reserveCapacity(6000)
        for i in 0..<6000 {
            let p = prefixes[i % prefixes.count]
            files.append(FileEntry(path: "\(p)/file_\(i).cc", loc: 120 + (i % 80), bytes: 4096))
        }
        m.repo = RepoModel(root: dir, files: files)

        // Build 4 foundations + 14 folder-bound parts + 1 planned external.
        for (i, cid) in ["f0", "f1", "f2", "f3"].enumerated() {
            XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_container", [
                "id": cid, "name": "Foundation \(i)", "order": i, "elevation": Float(18 - i * 5),
            ])))
        }
        for (idx, pref) in prefixes.enumerated() {
            let cid = "f\(min(idx / 4, 3))"
            XCTAssertFalse(ToolOutcome.isFailure(call(m, "add_blueprint_node", [
                "id": "p\(idx)", "shapeID": "process", "name": "Part \(idx)", "container": cid,
                "intent": "Owns \(pref)", "boundPaths": [pref],
            ])))
        }
        _ = call(m, "arrange_blueprint")
        // Prime initial partition + blueprintStates once.
        let initialStates = m.blueprintStates
        XCTAssertEqual(initialStates.count, prefixes.count)
        XCTAssertGreaterThan(m.blueprintFilePartition.slabFileCount.values.reduce(0, +), 5000)

        // Now measure 12 interactive blueprint operations (moves, Overview ↔ Detailed, styling, wiring, pure-BP BoardScene builds).
        let t0 = CFAbsoluteTimeGetCurrent()
        let p0Slab = BlueprintProjection.slabID("p0")
        for step in 0..<4 {
            _ = m.movePlate(p0Slab, dx: 8, dy: 0, dz: Float(step % 2 == 0 ? 6 : -6))
            m.setBlueprintContainersCollapsed(true)
            _ = m.blueprintStates
            if let req = m.geometryBuildRequest() {
                var r = req
                r.blueprintShells = m.blueprintShellsForBuild
                r.blueprintPlatforms = m.blueprintPlatformsForBuild
                _ = BoardScene.build(r)
            }
            m.setBlueprintContainersCollapsed(false)
            m.updateBlueprintContainerStyle("f1", shape: step % 2 == 0 ? .circle : .rect, scale: 1.05)
            _ = m.blueprintStates
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        print(String(format: "[perf] 6000-file chromium blueprint 16 interactive ops: %.1f ms", elapsedMs))
        XCTAssertLessThan(elapsedMs, 1500, "interactive blueprint edits on a 6,000-file repo must stay snappy (got \(elapsedMs) ms)")
    }
}
