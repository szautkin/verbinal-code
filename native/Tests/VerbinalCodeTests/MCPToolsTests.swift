import XCTest
import Foundation
import simd
import TestSupport
@testable import VerbinalCode

/// Guards the MCP tool surface: coverage of the app's features, a description on every tool AND every
/// parameter (the "good descriptions" requirement, enforced), the general `initialize` description, and
/// the rich (image) result plumbing that `capture_scene` rides on.
final class MCPToolsTests: XCTestCase {
    private let emptyObject: [String: Any] = ["type": "object", "properties": [String: Any]()]

    // MARK: coverage

    /// Every feature we decided to expose has a tool. A regression that drops one fails here.
    @MainActor
    func testToolCoverageIncludesEveryExposedFeature() {
        let names = Set(VerbinalTools.all(model: .shared).map { $0.name })
        let expected: Set<String> = [
            // query
            "describe_app", "get_current_view", "get_repo_summary", "list_files", "list_functions", "read_file",
            // structure (read-only CodeGraph)
            "get_structure", "get_node", "find_nodes", "get_dependencies", "select_node",
            // camera
            "camera_orbit", "camera_pan", "camera_zoom", "camera_reset", "camera_set_projection", "camera_frame",
            // navigation
            "select_function", "select_file", "select_nodes", "clear_selection", "open_file", "set_view_mode", "set_panel_tab",
            "show_info", "hide_info", "load_repo", "set_link_visibility", "set_tier_visibility", "set_view_3d", "set_watch", "set_people",
            // capture
            "capture_scene",
            // legend / shape
            "promote_directory", "set_category_style", "set_instance_override", "clear_override", "reset_legend",
            // groups (scene overlay)
            "create_group", "create_group_from_selection", "list_groups", "select_group", "move_group",
            "apply_onion_layout", "reset_layout", "scatter_group",
            "add_to_group", "remove_from_group", "rename_group", "delete_group",
            // history
            "list_commits", "get_commit", "highlight_commit", "clear_commit_highlight", "view_repo_at_commit", "return_to_live",
            // spray
            "set_spray", "clear_spray",
            // notes (metarepo)
            "add_note", "list_notes", "update_note", "delete_note",
            // analysis (cycles / classification / paradigm)
            "find_cycles", "highlight_cycles", "classify_node", "set_construct", "list_paradigms",
            // spatial layout (plates / galaxy / paradigm hue / noise / plate shape + move)
            "set_plates", "set_galaxy", "set_paradigm_hue", "set_noise_display",
            "set_plate_shape", "move_plate", "reset_plates", "focus_plate", "rotate_plate",
            // projects (metarepo)
            "list_projects", "get_current_project", "open_project",
            // UI↔MCP parity additions (2026-07-06 audit)
            "frame_selection", "list_diagnostics", "reveal_diagnostic",
            "set_inspector_visible", "close_repository", "set_bundles_only",
        ]
        XCTAssertTrue(expected.isSubset(of: names), "missing tools: \(expected.subtracting(names).sorted())")
    }

    /// Code-editing tools are always listed — guarded by the person's permission for "Edit code" (asks by default), not
    /// by an environment variable an App Store user could never set.
    @MainActor
    func testEditToolsAreListedAndGuardedByPermission() {
        let names = Set(VerbinalTools.all(model: .shared).map { $0.name })
        for tool in ["apply_edit", "save_file", "edit_lines", "rename_symbol", "move_function", "extract_function"] {
            XCTAssertTrue(names.contains(tool), tool)
            XCTAssertTrue([ChangeKind.editCode, .overwriteCode].contains(ToolClass.of(tool)?.kind), tool)   // apply_edit resolves per call
        }
        XCTAssertFalse(ChangeKind.editCode.allowedByDefault, "editing code asks the person unless they allow it")
    }

    // MARK: description quality

    /// Every tool has a non-trivial description, and EVERY parameter has a non-empty description — the
    /// user's "every tool has a good description" bar, enforced so it can't silently regress.
    @MainActor
    func testEveryToolAndParameterIsDescribed() {
        for t in VerbinalTools.all(model: .shared) {
            XCTAssertGreaterThan(t.description.count, 12, "tool \(t.name) needs a fuller description")
            let props = (t.inputSchema["properties"] as? [String: Any]) ?? [:]
            for (param, schema) in props {
                let desc = (schema as? [String: Any])?["description"] as? String ?? ""
                XCTAssertFalse(desc.trimmingCharacters(in: .whitespaces).isEmpty,
                               "tool \(t.name) parameter '\(param)' has no description")
            }
            XCTAssertEqual(t.inputSchema["type"] as? String, "object", "tool \(t.name) schema must be an object")
        }
    }

    // MARK: general description + JSON-RPC plumbing

    @MainActor
    func testInitializeCarriesGeneralInstructions() throws {
        let server = MCPServer(tools: [])
        let params: [String: Any] = ["protocolVersion": "2024-11-05"]
        let frame = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": params])
        let result = try resultOf(server.handle(frame))
        let instructions = try XCTUnwrap(result["instructions"] as? String)
        XCTAssertGreaterThan(instructions.count, 80, "initialize should carry a real general description")
        XCTAssertTrue(instructions.contains("Verbinal Code"))
    }

    @MainActor
    func testTextToolWrapsAsTextContent() throws {
        let tool = VerbinalTool(name: "echo", description: "echoes", inputSchema: emptyObject, invoke: { _ in "hello" })
        let server = MCPServer(tools: [tool])
        let content = try callContent(server, tool: "echo")
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, "hello")
    }

    /// The rich path `capture_scene` uses: an image content block round-trips through tools/call.
    @MainActor
    func testRichToolReturnsImageContent() throws {
        let image: [String: Any] = ["type": "image", "data": "AAAA", "mimeType": "image/png"]
        let tool = VerbinalTool(name: "shot", description: "captures", inputSchema: emptyObject,
                                invoke: { _ in "" }, rich: { _ in ([image], false) })
        let server = MCPServer(tools: [tool])
        let content = try callContent(server, tool: "shot")
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertEqual(content.first?["mimeType"] as? String, "image/png")
    }

    /// capture_scene with no live board (headless tests) is a clean, flagged error — not a crash.
    @MainActor
    func testCaptureSceneWithoutBoardIsError() {
        AppModel.shared.boardRenderProxy = nil
        let r = AppActions(model: .shared).captureScene(64, 64, nil)
        XCTAssertTrue(r.isError)
        XCTAssertEqual(r.content.first?["type"] as? String, "text")
        XCTAssertEqual(r.content.first?["text"] as? String, "No board to capture — open a repository first.")
    }

    /// A stub board proxy that records the dimensions it's asked to render and returns a PNG of a chosen
    /// size — lets us assert capture_scene's bounds WITHOUT a Metal device.
    @MainActor private final class CaptureProbeProxy: BoardRenderProxy {
        var lastWidth = 0, lastHeight = 0
        let pngBytes: Int
        init(pngBytes: Int = 8) { self.pngBytes = pngBytes }
        func snapshotPNG(width: Int, height: Int) -> Data? { lastWidth = width; lastHeight = height; return Data(count: pngBytes) }
        func focusPoint(forID id: String) -> SIMD3<Float>? { nil }
        func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? { nil }
        func walkerVisit(forID id: String) {}
        func viewportCenterOnBoard() -> SIMD2<Float> { .zero }
        func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)] { [] }
        func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool { false }
        func setPlateRadius(_ module: String, _ radius: Float) -> Bool { false }
        func flashIsland(_ key: String) {}
        func flashNode(_ id: String) {}
        func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? { nil }
    }

    /// A stub proxy whose picker only knows RAW keys (file paths / function ids) — the real picker's
    /// indexing — so the canonical-id fallback in camera_frame is observable.
    @MainActor private final class FocusProbeProxy: BoardRenderProxy {
        func snapshotPNG(width: Int, height: Int) -> Data? { nil }
        func focusPoint(forID id: String) -> SIMD3<Float>? { id == "a/b.swift" ? SIMD3<Float>(1, 0, 2) : nil }
        func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? {
            id == "a/b.swift" ? (SIMD3<Float>(0.5, -0.5, 1.5), SIMD3<Float>(1.5, 0.5, 2.5)) : nil
        }
        func walkerVisit(forID id: String) {}
        func viewportCenterOnBoard() -> SIMD2<Float> { .zero }
        func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)] { [] }
        func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool { false }
        func setPlateRadius(_ module: String, _ radius: Float) -> Bool { false }
        func flashIsland(_ key: String) {}
        func flashNode(_ id: String) {}
        func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? { nil }
    }

    /// camera_frame accepts the CANONICAL node ids every read tool returns (file:… / fn:…) as well as the
    /// raw picker keys — find_nodes → camera_frame must chain. (Regression: it only tried the id verbatim,
    /// so the canonical form came back "no board element" and the agent's frame silently did nothing.)
    @MainActor
    func testCameraFrameAcceptsCanonicalAndRawIDs() {
        let m = AppModel.shared
        let probe = FocusProbeProxy()   // strong local — the model's proxy reference is weak
        let saved = m.boardRenderProxy; defer { m.boardRenderProxy = saved }
        m.boardRenderProxy = probe
        let actions = AppActions(model: m)
        XCTAssertTrue(actions.cameraFrame("a/b.swift").hasPrefix("framed a/b.swift"), "raw file path still works")
        XCTAssertTrue(actions.cameraFrame("file:a/b.swift").hasPrefix("framed file:a/b.swift"), "canonical file: id resolves via the raw-key fallback")
        XCTAssertEqual(actions.cameraFrame("file:missing.swift"), ToolOutcome.fail("no board element with id file:missing.swift"), "unknown ids still report cleanly")
    }

    /// camera_frame FITS the element (flies the distance in), not just centers it — at the whole-repo
    /// distance a "framed" file was a handful of pixels in the agent's next capture.
    @MainActor
    func testCameraFrameFliesToFitNotJustCenter() {
        let m = AppModel.shared
        let probe = FocusProbeProxy()
        let savedProxy = m.boardRenderProxy; defer { m.boardRenderProxy = savedProxy }
        let savedCam = m.boardCamera; defer { m.boardCamera = savedCam }
        m.boardRenderProxy = probe
        let cam = Camera(); cam.isOrthographic = false
        cam.distance = 200; cam.targetDistance = 200   // parked at a whole-repo view
        m.boardCamera = cam
        _ = AppActions(model: m).cameraFrame("a/b.swift")
        let start = CACurrentMediaTime()   // the flight starts on the real clock inside cameraFrame
        for i in 1...200 { cam.advanceAnimations(now: start + Double(i) / 60.0) }
        XCTAssertLessThan(cam.distance, 30, "the flight brings the camera IN to the element, not center-at-200")
        // fitPose balances verticals by shifting the target along CAMERA-UP — so the landed target is the
        // element's centre plus a small up-shift, not the exact centre point.
        let offset = cam.target - SIMD3<Float>(1, 0, 2)
        XCTAssertLessThan(simd_length(offset), 1.5, "…and lands on the element (centre + a small balance shift)")
        let ce = cos(cam.elevation), se = sin(cam.elevation), ca = cos(cam.azimuth), sa = sin(cam.azimuth)
        let back = SIMD3<Float>(ce * sa, se, ce * ca)
        let up = simd_cross(back, simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back)))
        if simd_length(offset) > 0.001 {
            XCTAssertGreaterThan(abs(simd_dot(simd_normalize(offset), up)), 0.99,
                                 "the shift is purely along camera-up (the vertical balance), nothing else")
        }
    }

    /// capture_scene must clamp width/height to the documented 16–4096 bound BEFORE rendering — not just in
    /// the note. (Regression: it used to pass the raw values to the renderer, so a negative dim reached Metal
    /// and a 9000×9000 request produced an over-frame-limit PNG that severed the MCP connection.)
    @MainActor
    func testCaptureSceneClampsDimensionsBeforeRendering() {
        let m = AppModel.shared
        let probe = CaptureProbeProxy()
        let saved = m.boardRenderProxy; defer { m.boardRenderProxy = saved }
        m.boardRenderProxy = probe
        let actions = AppActions(model: m)
        _ = actions.captureScene(9000, 9000, nil)               // oversize → clamped down
        XCTAssertEqual(probe.lastWidth, 4096); XCTAssertEqual(probe.lastHeight, 4096)
        _ = actions.captureScene(-5, 8, nil)                    // negative/tiny → clamped up (never negative to Metal)
        XCTAssertEqual(probe.lastWidth, 16); XCTAssertEqual(probe.lastHeight, 16)
        _ = actions.captureScene(800, 600, nil)                 // in range → passes through
        XCTAssertEqual(probe.lastWidth, 800); XCTAssertEqual(probe.lastHeight, 600)
    }

    /// A PNG too large to fit one transport frame must come back as a flagged text error (not an inline image
    /// block that would overflow the frame and drop the connection).
    @MainActor
    func testCaptureSceneRefusesOversizedFrameGracefully() {
        let m = AppModel.shared
        let probe = CaptureProbeProxy(pngBytes: 20 * 1024 * 1024)   // 20 MB → base64 > the 16 MB frame limit
        let saved = m.boardRenderProxy; defer { m.boardRenderProxy = saved }
        m.boardRenderProxy = probe
        let r = AppActions(model: m).captureScene(2000, 2000, nil)  // no path → can't be delivered any way
        XCTAssertTrue(r.isError)
        XCTAssertFalse(r.content.contains { $0["type"] as? String == "image" }, "must not emit an unsendable image frame")
        XCTAssertTrue((r.content.first?["text"] as? String ?? "").lowercased().contains("too large"))
    }

    /// read_file / apply_edit must stay inside the repo — an MCP agent can't `../` out or pass an absolute
    /// path to read secrets on an unsandboxed build.
    @MainActor
    func testReadFileIsConfinedToTheRepo() throws {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = m.repo; defer { m.repo = saved }
        let dir = NSTemporaryDirectory() + "verbinal-confine-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "in-repo".write(toFile: dir + "/ok.txt", atomically: true, encoding: .utf8)
        m.repo = RepoModel(root: dir, files: [FileEntry(path: "ok.txt", loc: 1, bytes: 7)])

        XCTAssertEqual(actions.readFile("ok.txt", nil, nil), "in-repo")
        XCTAssertTrue(actions.readFile("../../../../etc/passwd", nil, nil).hasPrefix(ToolOutcome.fail("path escapes")))
        XCTAssertTrue(actions.readFile("/etc/passwd", nil, nil).hasPrefix(ToolOutcome.fail("path escapes")))
        XCTAssertTrue(actions.applyEdit("../escape.txt", "x").hasPrefix(ToolOutcome.fail("path escapes")))
    }

    /// QA-13: an assistant writing a new file under a folder that doesn't exist yet gets the folder made — one
    /// change, never "The folder … doesn't exist". Still confined: nothing is created outside the repository.
    @MainActor
    func testApplyEditCreatesMissingFoldersInsideTheRepoOnly() throws {
        let m = AppModel.shared
        let actions = AppActions(model: m)
        let saved = m.repo; defer { m.repo = saved }
        let dir = NSTemporaryDirectory() + "verbinal-newdir-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        m.repo = RepoModel(root: dir, files: [])

        let r = actions.applyEdit("dev_info/qa_reports/report.md", "# QA")
        XCTAssertFalse(r.hasPrefix(ToolOutcome.fail("")), r)
        XCTAssertEqual(try String(contentsOfFile: dir + "/dev_info/qa_reports/report.md", encoding: .utf8), "# QA")
        XCTAssertTrue(actions.applyEdit("../made-outside/x.md", "x").hasPrefix(ToolOutcome.fail("path escapes")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: (dir as NSString).deletingLastPathComponent + "/made-outside"))
        XCTAssertEqual(ToolClass.resolve("apply_edit", ["path": "dev_info/new/x.md"],
                                         fileExists: { _ in false }, madeByAssistant: { _ in false }), .change(.newFiles),
                       "a new file under a new folder is still the one change of kind New files")
    }

    /// The security boundary itself, tested directly: `confinedURL` is the single gate every file tool
    /// goes through, so each escape vector gets an explicit case. nil == rejected (escape); non-nil ==
    /// allowed and resolved inside the repo.
    @MainActor
    func testConfinedURLRejectsEveryEscapeVector() throws {
        let fm = FileManager.default
        // base/ contains: repo/ (the confined root), repo/ok.txt, repo/up -> base (a symlink-to-parent),
        // outside/secret.txt (the escape target), and repoLink -> repo (root reached via a symlink).
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("verbinal-confined-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()                       // /tmp is itself a symlink on macOS
        let repo = base.appendingPathComponent("repo", isDirectory: true)
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try "in-repo".write(to: repo.appendingPathComponent("ok.txt"), atomically: true, encoding: .utf8)
        try "secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: repo.appendingPathComponent("up"), withDestinationURL: base)
        let repoLink = base.appendingPathComponent("repoLink")
        try fm.createSymbolicLink(at: repoLink, withDestinationURL: repo)

        let root = repo.path
        // A plain in-repo file is allowed and resolves to the real file on disk.
        XCTAssertEqual(AppActions.confinedURL(root: root, path: "ok.txt")?.path,
                       repo.appendingPathComponent("ok.txt").path)
        // Absolute path → rejected.
        XCTAssertNil(AppActions.confinedURL(root: root, path: "/etc/passwd"))
        // `..` traversal → rejected (even when it would resolve back inside, the component is banned).
        XCTAssertNil(AppActions.confinedURL(root: root, path: "../outside/secret.txt"))
        XCTAssertNil(AppActions.confinedURL(root: root, path: "a/../../outside/secret.txt"))
        // Symlink-to-parent INSIDE the repo: `up` resolves to base, so `up/...` escapes → rejected.
        XCTAssertNil(AppActions.confinedURL(root: root, path: "up"))
        XCTAssertNil(AppActions.confinedURL(root: root, path: "up/outside/secret.txt"))
        // Repo ROOT reached through a symlink: a legitimate in-repo path must still be ALLOWED (both sides
        // resolve symlinks consistently), and must NOT be tricked into escaping.
        XCTAssertEqual(AppActions.confinedURL(root: repoLink.path, path: "ok.txt")?.path,
                       repo.appendingPathComponent("ok.txt").path)
        XCTAssertNil(AppActions.confinedURL(root: repoLink.path, path: "up/outside/secret.txt"))
    }

    // MARK: helpers
    @MainActor private func callContent(_ server: MCPServer, tool name: String) throws -> [[String: Any]] {
        let params: [String: Any] = ["name": name, "arguments": [String: Any]()]
        let frame = try JSONRPC.request(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": params])
        let result = try JSONRPC.result(server.handle(frame))
        return try XCTUnwrap(result["content"] as? [[String: Any]])
    }
    private func resultOf(_ data: Data?) throws -> [String: Any] { try JSONRPC.result(data) }
}
