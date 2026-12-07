// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import simd
import TestSupport
@testable import VerbinalCode

/// Spatial Composition, Auto-Framing, Label Hierarchy & Narrow Fan-Out Contract Tests
/// (`dev_info/qa_reports/blueprint-spatial-composition-plan.md`).
@MainActor
final class BlueprintSpatialTests: XCTestCase {
    private var root: String!

    override func setUp() async throws {
        root = try TempDir.make("verbinal-bpspatial-")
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

    private func blogpostGraph() -> BlueprintGraph {
        BlueprintGraph(
            project: BlueprintProjectMeta(name: "blogpost-site"),
            nodes: [
                BlueprintNode(id: "auth_ui", shapeID: "view", name: "Login & Register UI", intent: "Auth UI"),
                BlueprintNode(id: "blog_ui", shapeID: "view", name: "Blog Feed & Editor UI", intent: "Posts UI"),
                BlueprintNode(id: "api_client", shapeID: "entry", name: "Typed HTTP API Client", intent: "Client"),
                BlueprintNode(id: "auth_api", shapeID: "entry", name: "Auth API Controller", intent: "Auth API"),
                BlueprintNode(id: "posts_api", shapeID: "entry", name: "Posts CRUD API Controller", intent: "Posts API"),
                BlueprintNode(id: "access_guard", shapeID: "decision", name: "Auth & Ownership Guard", intent: "Guard"),
                BlueprintNode(id: "auth_service", shapeID: "process", name: "Auth & Session Service", intent: "Auth logic"),
                BlueprintNode(id: "post_service", shapeID: "process", name: "BlogPost CRUD Service", intent: "Post logic"),
                BlueprintNode(id: "user_store", shapeID: "store", name: "User Store", intent: "Users DB"),
                BlueprintNode(id: "post_store", shapeID: "store", name: "BlogPost Store", intent: "Posts DB"),
                BlueprintNode(id: "token_crypto", shapeID: "external", name: "JWT & Password Crypto", intent: "Crypto"),
            ],
            edges: [
                BlueprintEdge(from: "auth_ui", to: "api_client", label: "AuthForm"),
                BlueprintEdge(from: "blog_ui", to: "api_client", label: "PostReq"),
                BlueprintEdge(from: "api_client", to: "auth_api", fromPort: "auth", label: "HttpAuth"),
                BlueprintEdge(from: "api_client", to: "posts_api", fromPort: "posts", label: "HttpPost"),
                BlueprintEdge(from: "auth_api", to: "auth_service", label: "AuthCmd"),
                BlueprintEdge(from: "posts_api", to: "access_guard", label: "AccessReq"),
                BlueprintEdge(from: "access_guard", to: "auth_service", fromPort: "verify", label: "CheckToken"),
                BlueprintEdge(from: "access_guard", to: "post_service", fromPort: "ok", label: "PostCmd"),
                BlueprintEdge(from: "auth_service", to: "user_store", label: "UserOp"),
                BlueprintEdge(from: "auth_service", to: "token_crypto", label: "CryptoOp", kind: .call),
                BlueprintEdge(from: "post_service", to: "post_store", label: "PostOp"),
                BlueprintEdge(from: "access_guard", to: "auth_ui", fromPort: "denied", label: "RedirectLogin", kind: .feedback),
            ]
        ).canonical
    }

    func testBlogpostMultiLaneArchitectureComposesIntoCleanColumnsWithZeroCollisions() throws {
        let g = blogpostGraph()
        let catalog = ShapeCatalog.builtInOnly
        let layout = BlueprintLayout.compose(g, catalog: catalog)

        XCTAssertEqual(layout.count, 11)
        // Determinism: calling twice produces identical placements.
        XCTAssertEqual(layout, BlueprintLayout.compose(g, catalog: catalog))

        // Every forward (non-feedback) wire progresses strictly left → right.
        for e in g.edges where e.kind != .feedback {
            let a = try XCTUnwrap(layout[e.from]), b = try XCTUnwrap(layout[e.to])
            XCTAssertGreaterThan(b.column, a.column, "\(e.from) → \(e.to) must advance rightward")
            XCTAssertGreaterThan(b.x, a.x, "\(e.from) → \(e.to) x must increase")
        }

        // Exact 6 architectural columns discovered automatically.
        XCTAssertEqual(layout["auth_ui"]?.column, 0)
        XCTAssertEqual(layout["api_client"]?.column, 1)
        XCTAssertEqual(layout["auth_api"]?.column, 2)
        XCTAssertEqual(layout["access_guard"]?.column, 3)
        XCTAssertEqual(layout["auth_service"]?.column, 4)
        XCTAssertEqual(layout["post_service"]?.column, 4)
        XCTAssertEqual(layout["user_store"]?.column, 5)
        XCTAssertEqual(layout["post_store"]?.column, 5)
        XCTAssertEqual(layout["token_crypto"]?.column, 5)

        // Zero collisions: minimum XZ clearance respected across every pair.
        let ids = Array(layout.keys).sorted()
        for i in ids.indices {
            for j in (i + 1)..<ids.count {
                let a = layout[ids[i]]!, b = layout[ids[j]]!
                let d = hypot(a.x - b.x, a.z - b.z)
                XCTAssertGreaterThanOrEqual(d, BlueprintLayout.minClearance - 0.01,
                                            "\(ids[i]) and \(ids[j]) too close (\(d))")
            }
        }

        // Tier heights intact.
        XCTAssertEqual(layout["auth_ui"]?.y, 20)
        XCTAssertEqual(layout["post_service"]?.y, 10)
        XCTAssertEqual(layout["post_store"]?.y, 0)
    }

    func testAutoFitHeroAngleAndArrangeBlueprintTool() throws {
        let dir = root + "/arrange"
        let m = model("bpspatial-arrange", at: dir)
        let cam = Camera()
        m.boardCamera = cam

        // Without blueprint, fitDirection stays at the standard archipelago homeDirection.
        XCTAssertEqual(m.fitDirection.azimuth, cam.homeDirection.azimuth, accuracy: 1e-4)

        // Populating an empty blueprint arms pendingBlueprintAutoFit and switches to the calm Blueprint hero angle.
        m.applyBlueprint(blogpostGraph())
        XCTAssertTrue(m.pendingBlueprintAutoFit, "0 → N population arms automatic framing")
        XCTAssertEqual(m.fitDirection.azimuth, BlueprintLayout.heroDirection.azimuth, accuracy: 1e-4)
        XCTAssertEqual(m.fitDirection.elevation, BlueprintLayout.heroDirection.elevation, accuracy: 1e-4)

        // Code-only layer falls back to normal homeDirection.
        m.blueprintLayer = .code
        XCTAssertEqual(m.fitDirection.azimuth, cam.homeDirection.azimuth, accuracy: 1e-4)
        m.blueprintLayer = .blueprint

        // Manually scatter one part, then invoke `arrange_blueprint` MCP tool → restores composed slot & arms auto-fit.
        m.pendingBlueprintAutoFit = false
        let postSlab = BlueprintProjection.slabID("post_store")
        let idealX = try XCTUnwrap(m.overlay.slabs.first(where: { $0.id == postSlab })?.centerX)
        _ = AppActions(model: m).setIsland(["id": postSlab, "x": 500, "z": -500])
        m.flushHistory()
        XCTAssertEqual(m.overlay.slabs.first(where: { $0.id == postSlab })?.centerX, 500)

        let tool = try XCTUnwrap(VerbinalTools.all(model: m).first { $0.name == "arrange_blueprint" })
        let res = tool.invoke([:])
        XCTAssertFalse(ToolOutcome.isFailure(res), res)
        XCTAssertTrue(res.contains("arranged 11 blueprint parts") && res.contains("6 columns"), res)
        XCTAssertTrue(m.pendingBlueprintAutoFit)
        XCTAssertEqual(m.overlay.slabs.first(where: { $0.id == postSlab })?.centerX ?? -999, idealX, accuracy: 0.01)

        // One undo reverts the arrange.
        m.flushHistory()
        m.undoBoard()
        XCTAssertEqual(m.overlay.slabs.first(where: { $0.id == postSlab })?.centerX ?? -999, 500, accuracy: 0.01)
    }

    func testNounsBeatVerbsInBlueprintOverviewAndZeroNoiseUniformPlannedPills() throws {
        let wire = BoardLabelAnchor(id: "bpwire:e1", text: "→ AuthForm", kind: .flow, point: .zero, size: 1, weight: 1)
        let island = BoardLabelAnchor(id: "island:slab:bp-auth_ui", text: "▯ Login UI", kind: .island, point: .zero, size: 10, weight: 0)
        let file = BoardLabelAnchor(id: "file:a.swift", text: "a.swift", kind: .file, point: .zero, size: 2, weight: 1)

        let overview = BoardLabelsOverlay.orderedAnchors(flow: [wire], names: [island, file], isCodeFlow: false)
        XCTAssertEqual(overview.map(\.id), [island.id, wire.id, file.id], "component nouns outrank wire labels in Blueprint overview")

        let walkthrough = BoardLabelsOverlay.orderedAnchors(flow: [wire], names: [island, file], isCodeFlow: true)
        XCTAssertEqual(walkthrough.map(\.id), [wire.id, island.id, file.id], "walkthrough hops still lead during CodeFlow")

        // Uniform-planned 3+ part blueprint omits redundant "· Planned" suffix on pills.
        let dir = root + "/uniform"
        let m = model("bpspatial-uniform", at: dir)
        m.applyBlueprint(blogpostGraph())
        let info = m.islandPillInfo()
        let authSlab = BlueprintProjection.slabID("auth_ui")
        XCTAssertEqual(info[authSlab]?.statusDetail, "", "uniform planned drops redundant suffix")
        var req = try XCTUnwrap(m.geometryBuildRequest())
        req.blueprintShells = m.blueprintShellsForBuild
        let board = BoardScene.build(req)
        let anchors = BoardLabels.islandAnchors(from: board, info: info)
        XCTAssertNil(anchors.first(where: { $0.id == "island:" + authSlab })?.detail, "pill carries clean name with no repeated Planned noise")

        // Marking one part building brings back explicit Planned vs Building contrast.
        _ = m.blueprintActions.updateBlueprintNode(["id": "post_store", "building": true])
        let mixed = m.islandPillInfo()
        XCTAssertEqual(mixed[authSlab]?.statusDetail, "Planned")
        XCTAssertEqual(mixed[BlueprintProjection.slabID("post_store")]?.statusDetail, "Building…")
    }

    func testElevatedFeedbackArcSoarsAboveForwardArc() {
        let a = SIMD3<Float>(0, 10, 0), b = SIMD3<Float>(120, 20, -24)
        let forward = FlowPaths.arc(from: a, to: b, elevated: false)
        let feedback = FlowPaths.arc(from: a, to: b, elevated: true)
        XCTAssertGreaterThan(feedback.map(\.y).max()!, forward.map(\.y).max()! + 6,
                             "feedback return loops arch cleanly above forward wires")
    }

    func testPerWirePayloadFieldsEmitNarrowRecordsOnFanOut() throws {
        let dir = root + "/fanout"
        let m = model("bpspatial-fanout", at: dir)
        let call = { (name: String, args: [String: Any]) -> String in
            VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
        }
        _ = call("add_blueprint_node", ["id": "api_client", "shapeID": "entry", "name": "API Client", "intent": "Sends auth and post requests."])
        _ = call("add_blueprint_node", ["id": "auth_api", "shapeID": "entry", "name": "Auth API", "intent": "Handles login."])
        _ = call("add_blueprint_node", ["id": "posts_api", "shapeID": "entry", "name": "Posts API", "intent": "Handles post CRUD."])

        let r1 = call("connect_blueprint_nodes", [
            "from": "api_client", "to": "auth_api", "fromPort": "auth",
            "label": "HttpAuthRequest", "payloadType": "HttpAuthRequest",
            "payloadFields": [
                ["name": "email", "type": "Text", "constraints": ["non_empty", "email"]],
                ["name": "password", "type": "Text", "constraints": ["non_empty"]],
            ],
        ])
        XCTAssertFalse(ToolOutcome.isFailure(r1), r1)

        let r2 = call("connect_blueprint_nodes", [
            "from": "api_client", "to": "posts_api", "fromPort": "posts",
            "label": "HttpPostRequest", "payloadType": "HttpPostRequest",
            "payloadFields": [
                ["name": "title", "type": "Text", "constraints": ["non_empty"]],
                ["name": "bodyMarkdown", "type": "Text", "constraints": ["non_empty"]],
            ],
        ])
        XCTAssertFalse(ToolOutcome.isFailure(r2), r2)

        let g = try XCTUnwrap(m.blueprint)
        XCTAssertTrue(BlueprintLinter.lint(g, catalog: m.shapeCatalog).filter { $0.rule == "BP-W08" }.isEmpty,
                      "payloadFields satisfies BP-W08 without forcing union fields onto source outputs")

        let files = PSLCompiler.compile(BlueprintCompileContext(g, catalog: m.shapeCatalog))
        let contracts = try XCTUnwrap(files["spec/interfaces/contracts.psl"])
        let authSection = try XCTUnwrap(contracts.components(separatedBy: "RECORD HttpAuthRequest:").dropFirst().first?
            .components(separatedBy: "END RECORD").first)
        let postSection = try XCTUnwrap(contracts.components(separatedBy: "RECORD HttpPostRequest:").dropFirst().first?
            .components(separatedBy: "END RECORD").first)

        XCTAssertTrue(authSection.contains("email : Text") && authSection.contains("password : Text"))
        XCTAssertFalse(authSection.contains("title") || authSection.contains("bodyMarkdown"))
        XCTAssertTrue(postSection.contains("title : Text") && postSection.contains("bodyMarkdown : Text"))
        XCTAssertFalse(postSection.contains("email") || postSection.contains("password"))
    }

    // MARK: - Live drag wire rubber-banding, 5 architectural patterns, art rules & composition audit

    private func verticalSliceBlogGraph() -> BlueprintGraph {
        BlueprintGraph(
            project: BlueprintProjectMeta(name: "blogpost-v3", pattern: .verticalSlices),
            nodes: [
                BlueprintNode(id: "reader_view", shapeID: "view", name: "Public Reader UI (React TS)", intent: "Feed", lane: "read"),
                BlueprintNode(id: "posts_query_api", shapeID: "entry", name: "Posts Query API (.NET)", intent: "Query API", lane: "read"),
                BlueprintNode(id: "post_query_handler", shapeID: "process", name: "Post Read Query Handler (.NET)", intent: "Queries", lane: "read"),
                BlueprintNode(id: "studio_editor_view", shapeID: "view", name: "Author Studio UI (React TS)", intent: "Studio", lane: "write"),
                BlueprintNode(id: "posts_command_api", shapeID: "entry", name: "Posts Command API (.NET)", intent: "Command API", lane: "write"),
                BlueprintNode(id: "session_auth_gate", shapeID: "decision", name: "Session Auth Gate (.NET)", intent: "Gate", lane: "write"),
                BlueprintNode(id: "post_command_handler", shapeID: "process", name: "Post Write Command Handler (.NET)", intent: "Commands", lane: "write"),
                BlueprintNode(id: "post_store", shapeID: "store", name: "BlogPost Store (EF Core)", intent: "Posts DB", lane: "read"),
                BlueprintNode(id: "login_view", shapeID: "view", name: "Sign-In & Register UI (React TS)", intent: "Login", lane: "auth"),
                BlueprintNode(id: "auth_api", shapeID: "entry", name: "Auth API (.NET)", intent: "Auth API", lane: "auth"),
                BlueprintNode(id: "identity_service", shapeID: "process", name: "Identity & Session Service (.NET)", intent: "Identity", lane: "auth"),
                BlueprintNode(id: "user_store", shapeID: "store", name: "User Store (EF Core)", intent: "Users DB", lane: "auth"),
                BlueprintNode(id: "jwt_crypto_adapter", shapeID: "external", name: "JWT & Password Crypto (.NET)", intent: "Crypto", lane: "auth"),
            ],
            edges: [
                BlueprintEdge(from: "reader_view", to: "posts_query_api", label: "PostReadQuery"),
                BlueprintEdge(from: "posts_query_api", to: "post_query_handler", label: "PublishedPostQuery"),
                BlueprintEdge(from: "post_query_handler", to: "post_store", label: "ReadPostSnapshot"),
                BlueprintEdge(from: "studio_editor_view", to: "posts_command_api", label: "AuthorPostMutation"),
                BlueprintEdge(from: "posts_command_api", to: "session_auth_gate", label: "UnverifiedPostCommand"),
                BlueprintEdge(from: "session_auth_gate", to: "post_command_handler", fromPort: "allowed", label: "AuthenticatedPostCommand"),
                BlueprintEdge(from: "session_auth_gate", to: "jwt_crypto_adapter", fromPort: "verify_token", label: "VerifyJwtToken", kind: .call),
                BlueprintEdge(from: "session_auth_gate", to: "login_view", fromPort: "denied", label: "SessionExpiredRedirect", kind: .feedback),
                BlueprintEdge(from: "post_command_handler", to: "post_store", label: "WritePostAggregate"),
                BlueprintEdge(from: "login_view", to: "auth_api", label: "CredentialsSubmission"),
                BlueprintEdge(from: "auth_api", to: "identity_service", label: "IdentityCommand"),
                BlueprintEdge(from: "identity_service", to: "user_store", fromPort: "users", label: "UserPersistenceOp"),
                BlueprintEdge(from: "identity_service", to: "jwt_crypto_adapter", fromPort: "crypto", label: "PasswordAndJwtOp", kind: .call),
            ]
        ).canonical
    }

    func testDragWireRubberBandingMovesAttachedEndpointsAndReArcsSmoothly() throws {
        let specs = [
            FlowPaths.WireDragSpec(fromSlab: "slab:bp-a", toSlab: "slab:bp-b",
                                   baseFrom: SIMD3(0, 20, 0), baseTo: SIMD3(60, 10, 0),
                                   color: SIMD3(1, 0.6, 0), label: "→ Req", dashed: false, elevated: false, edgeID: "e1"),
            FlowPaths.WireDragSpec(fromSlab: "slab:bp-b", toSlab: "slab:bp-c",
                                   baseFrom: SIMD3(60, 10, 0), baseTo: SIMD3(120, 0, 0),
                                   color: SIMD3(0.2, 0.5, 1), label: "→ Save", dashed: false, elevated: false, edgeID: "e2"),
            FlowPaths.WireDragSpec(fromSlab: "slab:bp-c", toSlab: "slab:bp-a",
                                   baseFrom: SIMD3(120, 0, 0), baseTo: SIMD3(0, 20, 0),
                                   color: SIMD3(0, 0.8, 0.9), label: "→ Retry", dashed: true, elevated: true, edgeID: "e3"),
        ]
        var xf = matrix_identity_float4x4
        xf.columns.3 = SIMD4<Float>(15, 0, -25, 1)

        let moved = FlowPaths.rubberBanded(specs, moving: ["slab:bp-b"], by: xf)
        XCTAssertEqual(moved.count, 3)

        // e1's end (b) moved by (+15, 0, -25) while its start (a) stayed put.
        XCTAssertEqual(moved[0].points.first!.x, 0, accuracy: 0.01)
        XCTAssertEqual(moved[0].points.last!.x, 75, accuracy: 0.01)
        XCTAssertEqual(moved[0].points.last!.z, -25, accuracy: 0.01)

        // e2's start (b) moved while its end (c) stayed put.
        XCTAssertEqual(moved[1].points.first!.x, 75, accuracy: 0.01)
        XCTAssertEqual(moved[1].points.first!.z, -25, accuracy: 0.01)
        XCTAssertEqual(moved[1].points.last!.x, 120, accuracy: 0.01)

        // e3 (neither end dragged) stayed completely unchanged and kept its elevated dashed bridge.
        XCTAssertEqual(moved[2].points.first!.x, 120, accuracy: 0.01)
        XCTAssertEqual(moved[2].points.last!.x, 0, accuracy: 0.01)
        XCTAssertTrue(moved[2].dashed)
        XCTAssertGreaterThan(moved[2].points.map(\.y).max()!, 38, "elevated feedback bridge soars above tallest tier")
    }

    func testAllFiveArchitecturalPatternsRespectClearanceAndHeroSightlines() throws {
        let g = verticalSliceBlogGraph()
        let catalog = ShapeCatalog.builtInOnly
        let ids = g.nodes.map(\.id).sorted()

        for pattern in BlueprintPattern.allCases {
            let layout = BlueprintLayout.compose(g, catalog: catalog, pattern: pattern)
            XCTAssertEqual(layout.count, 13, pattern.rawValue)
            XCTAssertEqual(layout, BlueprintLayout.compose(g, catalog: catalog, pattern: pattern), "deterministic \(pattern.rawValue)")

            // Enforce BOTH world XZ clearance AND hero-camera sightline anti-eclipse across every pair.
            for i in 0..<ids.count {
                for j in (i + 1)..<ids.count {
                    let a = layout[ids[i]]!, b = layout[ids[j]]!
                    let dXZ = hypot(a.x - b.x, a.z - b.z)
                    XCTAssertGreaterThanOrEqual(dXZ, BlueprintLayout.minClearance - 0.5,
                                                "\(pattern.rawValue): \(ids[i]) & \(ids[j]) XZ too close (\(dXZ))")
                    let pa = BlueprintLayout.heroScreenProjection(SIMD3(a.x, a.y, a.z))
                    let pb = BlueprintLayout.heroScreenProjection(SIMD3(b.x, b.y, b.z))
                    let dScreen = simd_distance(pa, pb)
                    XCTAssertGreaterThanOrEqual(dScreen, BlueprintLayout.minSightlineSeparation - 1.0,
                                                "\(pattern.rawValue): \(ids[i]) & \(ids[j]) sightline eclipse (\(dScreen))")
                }
            }
        }

        // Hexagonal grammar: driving adapters (views/entries) sit west of core, driven adapters (stores/external) sit east,
        // and core permutation eliminates forward wire crossings.
        let hex = BlueprintLayout.compose(g, catalog: catalog, pattern: .hexagonal)
        XCTAssertLessThan(hex["reader_view"]!.x, hex["post_query_handler"]!.x)
        XCTAssertGreaterThan(hex["post_store"]!.x, hex["post_command_handler"]!.x)
        XCTAssertGreaterThan(hex["jwt_crypto_adapter"]!.x, hex["identity_service"]!.x)
        XCTAssertEqual(BlueprintLayout.forwardWireCrossings(edges: g.edges, positions: hex.mapValues { SIMD2($0.x, $0.z) }), 0,
                       "hexagonal core ordering eliminates crossings")

        // Layered grammar: strict View < Entry < Decision < Process < Store X progression.
        let layered = BlueprintLayout.compose(g, catalog: catalog, pattern: .layered)
        XCTAssertLessThan(layered["reader_view"]!.x, layered["posts_query_api"]!.x)
        XCTAssertLessThan(layered["posts_query_api"]!.x, layered["session_auth_gate"]!.x)
        XCTAssertLessThan(layered["session_auth_gate"]!.x, layered["post_command_handler"]!.x)
        XCTAssertLessThan(layered["post_command_handler"]!.x, layered["post_store"]!.x)
    }

    func testAuditBlueprintCompositionReportsAll13LabelsVisibleZeroOcclusionAndCleanHandles() throws {
        let dir = root + "/audit"
        let m = model("bpspatial-audit", at: dir)
        m.applyBlueprint(verticalSliceBlogGraph())

        let arrange = try XCTUnwrap(VerbinalTools.all(model: m).first { $0.name == "arrange_blueprint" })
        let arrangeRes = arrange.invoke(["pattern": "vertical_slices"])
        XCTAssertFalse(ToolOutcome.isFailure(arrangeRes), arrangeRes)
        XCTAssertEqual(m.blueprint?.project.pattern, .verticalSlices)

        let audit = try XCTUnwrap(VerbinalTools.all(model: m).first { $0.name == "audit_blueprint_composition" })
        let raw = audit.invoke([:])
        XCTAssertFalse(ToolOutcome.isFailure(raw), raw)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(obj["pattern"] as? String, "vertical_slices")
        XCTAssertEqual(obj["verdict"] as? String, "clean", raw)
        XCTAssertEqual(obj["visibleComponentLabels"] as? Int, 13, "all 13 component labels must be legible: \(raw)")
        XCTAssertEqual((obj["hiddenComponents"] as? [String]) ?? ["x"], [], raw)
        XCTAssertEqual((obj["occludedPairs"] as? [[String: Any]])?.count, 0, raw)
        XCTAssertEqual((obj["worldCollisions"] as? [[String: Any]])?.count, 0, raw)
        XCTAssertEqual(obj["forwardWireCrossings"] as? Int, 0, raw)

        // Connected terminal sink (incoming=1, outgoing=0) must NOT stamp a permanent unhovered `+` over its pill.
        XCTAssertFalse(BlueprintConnectionsOverlay.shouldShowHandle(
            for: "post_store", slabID: "slab:bp-post_store", hoveredBase: nil, pinnedPlate: nil,
            activePlate: nil, quickMenuSourceID: nil, outgoingCount: 0, incomingCount: 1, totalNodes: 13))
        // Truly unwired orphan part (incoming=0, outgoing=0) DOES show the `+` invitation.
        XCTAssertTrue(BlueprintConnectionsOverlay.shouldShowHandle(
            for: "orphan", slabID: "slab:bp-orphan", hoveredBase: nil, pinnedPlate: nil,
            activePlate: nil, quickMenuSourceID: nil, outgoingCount: 0, incomingCount: 0, totalNodes: 13))
    }

    func testStepByStepLanePlacementSeparatesSlicesAsPartsArrive() throws {
        let dir = root + "/stepbystep"
        let m = model("bpspatial-step", at: dir)
        let call = { (name: String, args: [String: Any]) -> String in
            VerbinalTools.all(model: m).first { $0.name == name }!.invoke(args)
        }
        _ = call("update_blueprint", ["name": "blogpost-v3", "pattern": "vertical_slices"])
        _ = call("add_blueprint_node", ["id": "reader_view", "shapeID": "view", "name": "Public Reader UI", "intent": "Feed", "lane": "read"])
        _ = call("add_blueprint_node", ["id": "posts_query_api", "shapeID": "entry", "name": "Posts Query API", "intent": "Read API", "lane": "read"])
        _ = call("add_blueprint_node", ["id": "login_view", "shapeID": "view", "name": "Sign-In UI", "intent": "Auth UI", "lane": "auth"])

        let sRead1 = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("reader_view") })
        let sRead2 = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("posts_query_api") })
        let sAuth1 = try XCTUnwrap(m.overlay.slabs.first { $0.id == BlueprintProjection.slabID("login_view") })

        XCTAssertGreaterThan(sRead2.centerX!, sRead1.centerX!, "second part in same lane progresses rightward")
        XCTAssertEqual(sRead2.centerZ!, sRead1.centerZ!, accuracy: 1.0, "same-lane parts stay aligned horizontally")
        XCTAssertGreaterThanOrEqual(abs(sAuth1.centerZ! - sRead1.centerZ!), BlueprintLayout.minClearance,
                                    "new lane lands in a distinct horizontal swimlane")
    }
}
