// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (C) 2025-2026 Serhii Zautkin

import XCTest
import TestSupport
@testable import VerbinalCode

/// QA3-07: a slab (or group) claims several folders; one folder is still saved as the plain string it always was.
@MainActor
final class SlabFoldersTests: XCTestCase {
    private var root: String!
    override func setUp() async throws {
        root = try TempDir.make("verbinal-folders-")
        addTeardownBlock { [root] in try? FileManager.default.removeItem(atPath: root!) }
    }
    private func model() -> AppModel {
        let m = AppModel(defaults: ephemeralDefaults("folders"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "folders")
        let paths = ["src/scene/Board.swift", "src/scene/Layout.swift", "src/render/Renderer.swift", "src/ui/Panel.swift"]
        m.repo = RepoModel(root: root, files: paths.map { FileEntry(path: $0, loc: 40, bytes: 400) })
        m.functionsByFile = [:]; m.importsByFile = [:]; m.callEdges = []; m.externalRefs = []
        m.setBasesMode(true)
        return m
    }
    private func tool(_ m: AppModel, _ name: String) -> VerbinalTool { VerbinalTools.all(model: m).first { $0.name == name }! }

    func testASlabClaimsEveryFolderItIsGiven() {
        let m = model()
        let r = tool(m, "create_slab").invoke(["name": "Pipeline", "under": ["src/scene", "src/render"]])
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        let id = m.overlay.slabs[0].id
        XCTAssertEqual(m.overlay.slabs[0].rule?.folders, ["src/scene", "src/render"])
        XCTAssertEqual(m.effectivePartition.slabFileCount[id], 3, "both folders' files, not the UI's")
        XCTAssertNil(m.effectivePartition.keyByFile["src/ui/Panel.swift"].flatMap { $0 == id ? $0 : nil })
        // One string is one folder, as before.
        XCTAssertFalse(ToolOutcome.isFailure(tool(m, "create_slab").invoke(["name": "UI", "under": "src/ui"])))
        XCTAssertEqual(m.overlay.slabs[1].rule?.folders, ["src/ui"])
    }

    func testOneFolderIsWrittenAsTheStringItAlwaysWas() throws {
        // What the old, synthesized GroupRule wrote — a one-folder rule must not change a byte of a saved layout
        // (saved with sorted keys, so the order is the encoder's, not the declaration's).
        struct Legacy: Codable { var kind: NodeKind?; var query: String?; var under: String?; var importsModule: String? }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        let one = GroupRule(kind: .file, query: "q", under: "src/a", importsModule: "m")
        XCTAssertEqual(try enc.encode(one), try enc.encode(Legacy(kind: .file, query: "q", under: "src/a", importsModule: "m")))
        XCTAssertEqual(try enc.encode(GroupRule(query: "x")), try enc.encode(Legacy(query: "x")))
        let two = GroupRule(folders: ["src/a", "src/b"])
        XCTAssertEqual(String(data: try enc.encode(two), encoding: .utf8), #"{"under":["src\/a","src\/b"]}"#)
        // …and both read back.
        let legacy = try JSONDecoder().decode(GroupRule.self, from: Data(#"{"under":"src/a","query":"q"}"#.utf8))
        XCTAssertEqual(legacy.folders, ["src/a"]); XCTAssertEqual(legacy.under, "src/a")
        XCTAssertEqual(try JSONDecoder().decode(GroupRule.self, from: try JSONEncoder().encode(two)), two)
    }

    func testTheServerChecksAStringOrAnArrayOfStrings() throws {
        let m = model()
        let schema = try XCTUnwrap(tool(m, "create_slab").inputSchema)
        XCTAssertNil(MCPServer.invalidArgument(["name": "x", "under": "src/a"], schema: schema))
        XCTAssertNil(MCPServer.invalidArgument(["name": "x", "under": ["src/a", "src/b"]], schema: schema))
        XCTAssertEqual(MCPServer.invalidArgument(["name": "x", "under": 5], schema: schema), "`under` expects string or array")
        XCTAssertEqual(MCPServer.invalidArgument(["name": "x", "under": ["src/a", 5]], schema: schema), "`under[1]` expects string")
    }

    func testAFolderWithNoFilesIsRefusedWithTheNearestOne() {
        let m = model()
        let r = tool(m, "create_slab").invoke(["name": "X", "under": ["src/scene", "src/rendr"]])
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing made — no files under “src/rendr”")), r)
        XCTAssertTrue(r.contains("did you mean “src/render”"), r)
        XCTAssertTrue(m.overlay.slabs.isEmpty, "nothing made")
        _ = tool(m, "create_slab").invoke(["name": "S", "under": "src/scene"])
        let id = m.overlay.slabs[0].id
        XCTAssertTrue(tool(m, "update_slab").invoke(["id": id, "under": ["nowhere"]]).hasPrefix(ToolOutcome.fail("nothing changed")))
        XCTAssertEqual(m.overlay.slabs[0].rule?.folders, ["src/scene"], "unchanged")
    }

    func testGroupsTakeTheSame() {
        let m = model()
        let r = tool(m, "create_group").invoke(["name": "G", "under": ["src/scene", "src/ui"]])
        XCTAssertFalse(ToolOutcome.isFailure(r), r)
        XCTAssertEqual(m.overlay.groups.first?.rule?.folders, ["src/scene", "src/ui"])
    }

    func testAWalkThroughsSlabMayClaimSeveralAndAMissingOneRefusesTheFlow() {
        let m = model()
        let a = AppActions(model: m)
        var flow: [String: Any] = ["title": "t", "lens": ["slabs": [["name": "Draw", "under": ["src/scene", "src/render"]]]],
                                   "steps": [["title": "1", "focus": "slab:Draw"]]]
        XCTAssertFalse(ToolOutcome.isFailure(a.presentCodeFlow(flow)))
        XCTAssertEqual(a.files(of: "slab:Draw").count, 3)
        _ = a.endCodeFlow(keep: false)
        flow["lens"] = ["slabs": [["name": "Draw", "under": ["src/scene", "src/rendr"]]]]
        let r = a.presentCodeFlow(flow)
        XCTAssertTrue(r.hasPrefix(ToolOutcome.fail("nothing changed — lens.slabs[0] (“Draw”): no files under “src/rendr”")), r)
        XCTAssertNil(m.lens)
    }

    func testSuggestFindsTheFolderMeant() {
        let dirs = ["src", "src/render", "src/scene", "native/Sources/VerbinalCode/Scene"]
        XCTAssertEqual(Suggest.nearest("src/rendr", in: dirs), "src/render")
        XCTAssertEqual(Suggest.nearest("VerbinalCode/Scene", in: dirs), "native/Sources/VerbinalCode/Scene", "the end of a path")
        XCTAssertNil(Suggest.nearest("completely/else", in: dirs))
    }
}
