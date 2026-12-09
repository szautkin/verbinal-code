import XCTest
import Foundation
@testable import VerbinalCode

/// EDGE/ERROR-path coverage for the newer `AppActions` MCP handlers that the other MCP test files don't
/// exercise: user-slab CRUD (`createSlab`/`assignToSlab`/`unassignFromSlab`/`setSlabGeometry`), the
/// "move files onto any island" drop (`moveToIsland` — base pin vs slab member vs empty selection), the
/// skip-directory layer (`setDirExcluded`/`listSkipped` over BOTH the user list and the built-in default
/// list), and the selection bridge's canonical NodeID forms + garbage-id robustness. Each test asserts the
/// SPECIFIC return string AND the resulting model state, against a fresh ephemeral model (never `.shared`).
@MainActor
final class MCPActionsCoverageTests: XCTestCase {

    /// A hermetic model on a private UserDefaults suite — `AppModel(defaults:)` defaults `autoLoadOnInit` /
    /// `liveWatcher` OFF under tests (see `AppModel.isRunningTests`), so there's no launch auto-load or live
    /// watcher. Mirrors `MCPParityTests.freshModel()`.
    private func freshModel() -> AppModel {
        return AppModel(defaults: ephemeralDefaults("mcpcov"))
    }

    /// Seed a small two-cluster repo (`src/alpha/*` depends on `src/beta/*`) so the deterministic clustering
    /// yields ≥1 base and the archipelago has something to move files between. Returns the paths seeded.
    @discardableResult
    private func seedRepo(_ m: AppModel) -> [String] {
        let paths = ["src/alpha/a", "src/alpha/b", "src/beta/c"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) })
        m.functionsByFile = Dictionary(grouping: paths.map {
            FunctionSymbol(name: "fn", filePath: $0 + ".ts", startLine: 1, endLine: 10,
                           kind: .impure, isAsync: false, isExported: true)
        }, by: { $0.filePath })
        m.callEdges = [CallEdge(fromID: "src/alpha/a.ts#fn#0", toID: "src/beta/c.ts#fn#0")]
        return paths.map { $0 + ".ts" }
    }

    // MARK: - createSlab

    /// createSlab returns a canonical `slab:` id, the slab exists in the overlay, and the archipelago layout
    /// is auto-enabled (asserted from OFF, since basesMode defaults ON). Gap: no test creates a slab via the
    /// MCP handler or checks the auto-enable side effect.
    func testCreateSlabReturnsIdEnablesBasesModeAndPersists() {
        let m = freshModel(); let a = AppActions(model: m)
        m.setBasesMode(false)                                  // start OFF to prove the handler turns it on
        XCTAssertFalse(m.basesMode)

        let reply = a.createSlab("UI", nil, nil, ["src/alpha"], nil, "#ff0000", "circle")

        let id = reply.replacingOccurrences(of: "created slab ", with: "")
            .components(separatedBy: " ").first ?? ""
        XCTAssertTrue(id.hasPrefix("slab:"), "returns a canonical slab id, got: \(reply)")
        XCTAssertTrue(reply.contains("archipelago layout on"), "the reply states the layout was enabled")
        XCTAssertTrue(m.basesMode, "createSlab auto-enabled the archipelago layout")
        XCTAssertTrue(m.overlay.slabs.contains { $0.id == id }, "the slab exists in the overlay")
        let slab = m.overlay.slabs.first { $0.id == id }
        XCTAssertEqual(slab?.name, "UI")
        XCTAssertEqual(slab?.colorHex, "#ff0000")
        XCTAssertEqual(m.overlay.plateShapes[id], .circle, "the requested plate shape was applied to the slab")
    }

    /// createSlab with an empty name falls back to "Slab" (the handler's `name.isEmpty ? "Slab"`). Edge: the
    /// empty-name default path is otherwise untested.
    func testCreateSlabEmptyNameDefaults() {
        let m = freshModel(); let a = AppActions(model: m)
        let reply = a.createSlab("", nil, nil, nil, nil, nil, nil)
        let id = reply.replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        XCTAssertEqual(m.overlay.slabs.first { $0.id == id }?.name, "Slab")
    }

    // MARK: - assignToSlab / unassignFromSlab

    /// assignToSlab: unknown id → the exact "unknown slab … see list_slabs" message and NO mutation; a valid
    /// id → moves the files (count in the message) and they become manual members with the `file:` prefix
    /// normalized on. Edge/error: the unknown-id guard is untested, and the bare-path → `file:`-id
    /// normalization is the behavior an agent relies on.
    func testAssignToSlabUnknownThenValid() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)

        XCTAssertEqual(a.assignToSlab("slab:does-not-exist", ["src/alpha/a.ts"]),
                       ToolOutcome.fail("unknown slab slab:does-not-exist — see list_slabs"))
        XCTAssertTrue(m.overlay.slabs.isEmpty, "the unknown-id guard made no slab and moved nothing")

        let id = a.createSlab("Hand", nil, nil, nil, nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        // Two files: one already `file:`-prefixed, one a bare path — both should normalize to `file:` members.
        let reply = a.assignToSlab(id, ["file:src/alpha/a.ts", "src/alpha/b.ts"])
        XCTAssertEqual(reply, "moved 2 file(s) onto \(id)")
        let members = m.overlay.slabs.first { $0.id == id }?.members ?? []
        XCTAssertEqual(members, ["file:src/alpha/a.ts", "file:src/alpha/b.ts"],
                       "both ids stored as canonical file: members regardless of input prefix")
    }

    /// unassignFromSlab removes hand-assigned files (its message names the count) and records them in the
    /// slab's `excluded` set so a rule can't re-claim them. Gap: the unassign handler + the excluded-set side
    /// effect is untested.
    func testUnassignFromSlabRemovesAndExcludes() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        let id = a.createSlab("Hand", nil, nil, nil, nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        _ = a.assignToSlab(id, ["src/alpha/a.ts"])
        XCTAssertEqual(m.overlay.slabs.first { $0.id == id }?.members, ["file:src/alpha/a.ts"])

        let reply = a.unassignFromSlab(id, ["src/alpha/a.ts"])
        XCTAssertTrue(reply.hasPrefix("removed 1 file(s) from \(id)"), "got: \(reply)")
        let slab = m.overlay.slabs.first { $0.id == id }
        XCTAssertEqual(slab?.members, [], "the file is no longer a manual member")
        XCTAssertEqual(slab?.excluded, ["file:src/alpha/a.ts"], "...and is recorded as explicitly excluded")
    }

    // MARK: - setSlabGeometry

    /// setSlabGeometry: unknown id → "no slab …" and no mutation; a valid id → sets centre + radius and the
    /// message echoes the rounded centre/radius. Edge/error: the geometry handler (both the guard and the
    /// rounded echo) is untested.
    func testSetSlabGeometryUnknownThenValid() {
        let m = freshModel(); let a = AppActions(model: m)
        XCTAssertTrue(a.setSlabGeometry("slab:nope", 1, 2, 3).hasPrefix(ToolOutcome.fail("nothing changed")), "an unknown slab is a failure, not an answer")

        let id = a.createSlab("Zone", nil, nil, nil, nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        let reply = a.setSlabGeometry(id, 12.4, -7.6, 5.0)
        XCTAssertEqual(reply, "slab \(id): centre=(12,-8) radius=5", "centre/radius echoed rounded")
        let slab = m.overlay.slabs.first { $0.id == id }
        XCTAssertEqual(slab?.centerX, 12.4); XCTAssertEqual(slab?.centerZ, -7.6); XCTAssertEqual(slab?.radius, 5.0)
    }

    // MARK: - moveToIsland

    /// moveToIsland with an empty island arg → "missing island" (before any file work). Error path.
    func testMoveToIslandMissingIsland() {
        let m = freshModel(); let a = AppActions(model: m)
        XCTAssertEqual(a.moveToIsland("", ["src/alpha/a.ts"]), ToolOutcome.fail("missing island"))
    }

    /// moveToIsland with no explicit files AND an empty selection → "no files …". Edge: the
    /// "fall back to selection, but there is none" path is untested.
    func testMoveToIslandNoFilesNoSelection() throws {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        m.selection = []
        // A LIVE island (the resolver now validates the target before the file check, so a made-up
        // key would error as "unknown island" instead of reaching the no-files path).
        let island = try XCTUnwrap(m.effectivePartition.keyByFile.values.first)
        let reply = a.moveToIsland(island, [])
        XCTAssertEqual(reply, ToolOutcome.fail("no files — pass `files`, or select some first"))
    }

    /// moveToIsland onto a BASE target records a per-file base PIN: the file's entry in
    /// `effectivePartition.keyByFile` flips to the target base, and a `basePins` entry is recorded. We move a
    /// file onto a DIFFERENT live base (this repo has two top-level dirs → two bases). Gap: the base-pin
    /// branch of moveToIsland (and that it actually re-homes the file across islands) is untested.
    func testMoveToIslandBaseTargetRecordsPin() throws {
        let m = freshModel(); let a = AppActions(model: m)
        // Two TOP-LEVEL dirs so the deterministic clustering yields two bases (base:alpha, base:beta) to move
        // a file BETWEEN — a single `src/` parent collapses into one base, which has no second island.
        let paths = ["alpha/a", "alpha/b", "beta/c", "beta/d"]
        m.repo = RepoModel(root: "/r", files: paths.map { FileEntry(path: $0 + ".ts", loc: 100, bytes: 1000) })
        m.functionsByFile = Dictionary(grouping: paths.map {
            FunctionSymbol(name: "fn", filePath: $0 + ".ts", startLine: 1, endLine: 10,
                           kind: .impure, isAsync: false, isExported: true)
        }, by: { $0.filePath })
        m.callEdges = [CallEdge(fromID: "alpha/a.ts#fn#0", toID: "beta/c.ts#fn#0")]
        m.setBasesMode(true)

        // Pick a real file and the OTHER live base from the partition so the pin targets a live island.
        let part = m.effectivePartition
        let file = "beta/c.ts"
        let homeBase = try XCTUnwrap(part.keyByFile[file], "the seeded file has an auto-base")
        XCTAssertEqual(homeBase, "base:beta")
        let target = try XCTUnwrap(part.keyByFile.values.first { $0 != homeBase },
                                   "there is a second base (base:alpha) to move it to")

        let reply = a.moveToIsland(target, ["file:" + file])
        XCTAssertTrue(reply.hasPrefix("moved 1 file(s) onto") && reply.contains(target),
                      "confirms the move and names the canonical key: \(reply)")
        XCTAssertEqual(m.overlay.basePins[file], target, "a per-file base pin was recorded")
        XCTAssertEqual(m.effectivePartition.keyByFile[file], target,
                       "the file's effective island flipped to the pinned base")
    }

    /// A PHANTOM island id must ERROR and change NOTHING. (Regression, user-reported class: move_to_island
    /// accepted any string — "slab:engine" with a UUID-keyed slab named engine reported "moved 26 file(s)"
    /// while assignToSlab matched no slab and instead STRIPPED those files from every real slab.)
    func testMoveToIslandPhantomIdErrorsAndDestroysNothing() {
        let m = freshModel(); let a = AppActions(model: m)
        let files = seedRepo(m)
        let id = m.createSlab(name: "engine", members: ["file:" + files[0]])
        XCTAssertEqual(m.overlay.slabs.first?.members, ["file:" + files[0]])

        let reply = a.moveToIsland("slab:phantom", ["file:" + files[1]])
        XCTAssertTrue(reply.hasPrefix(ToolOutcome.fail("unknown island")), "a phantom id fails loudly — marked as a failure: \(reply)")
        XCTAssertEqual(m.overlay.slabs.first(where: { $0.id == id })?.members, ["file:" + files[0]],
                       "the real slab's authored membership is untouched")
        XCTAssertNil(m.overlay.basePins[files[1]], "no pin was written for the failed move")
    }

    /// Friendly resolution: a slab can be addressed by its unique NAME — bare ("engine") or prefix-shaped
    /// ("slab:engine") — resolving to the canonical UUID id; ambiguity demands the id.
    func testMoveToIslandResolvesSlabByName() {
        let m = freshModel(); let a = AppActions(model: m)
        let files = seedRepo(m)
        let id = m.createSlab(name: "engine")

        XCTAssertTrue(a.moveToIsland("slab:engine", ["file:" + files[0]]).hasPrefix("moved 1 file(s) onto engine"))
        XCTAssertTrue(a.moveToIsland("engine", ["file:" + files[1]]).hasPrefix("moved 1 file(s) onto engine"))
        XCTAssertEqual(m.overlay.slabs.first(where: { $0.id == id })?.members,
                       ["file:" + files[0], "file:" + files[1]], "both name forms landed on the real slab")

        _ = m.createSlab(name: "engine")   // a second slab with the same name → the name is ambiguous
        XCTAssertTrue(a.moveToIsland("engine", ["file:" + files[2]]).contains("ambiguous"),
                      "an ambiguous name demands the id instead of guessing")
    }

    /// focus_base speaks the same dialect (shared resolver): an island by NAME focuses it.
    func testFocusBaseResolvesByName() {
        let m = freshModel(); let a = AppActions(model: m)
        let files = seedRepo(m)
        _ = m.createSlab(name: "engine", members: ["file:" + files[0]])
        XCTAssertTrue(a.focusBase("engine").hasPrefix("focused engine"), "slab by bare name")
        XCTAssertTrue(a.focusBase("base:nowhere").hasPrefix(ToolOutcome.fail("unknown island")), "unknown still fails loudly — marked as a failure")
    }

    /// moveToIsland onto a SLAB target makes the moved file a manual member of that slab (not a base pin).
    /// Gap: the slab branch of moveToIsland is distinct from assignToSlab's direct call and untested via this
    /// handler.
    func testMoveToIslandSlabTargetAddsMember() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        let id = a.createSlab("Drop", nil, nil, nil, nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""

        let reply = a.moveToIsland(id, ["src/alpha/a.ts"])
        XCTAssertTrue(reply.hasPrefix("moved 1 file(s) onto") && reply.contains(id),
                      "confirms with the display name + canonical id: \(reply)")
        XCTAssertEqual(m.overlay.slabs.first { $0.id == id }?.members, ["file:src/alpha/a.ts"],
                       "a slab target records a manual member, not a base pin")
        XCTAssertNil(m.overlay.basePins["src/alpha/a.ts"], "...and no base pin")
    }

    /// moveToIsland with EMPTY files falls back to the current selection (file ids derived from it). Gap: the
    /// "use the selection" branch (vs explicit files) is untested.
    func testMoveToIslandFallsBackToSelection() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        let id = a.createSlab("Sel", nil, nil, nil, nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        m.selection = ["file:src/alpha/a.ts", "file:src/alpha/b.ts"]

        let reply = a.moveToIsland(id, [])               // no explicit files → use the selection
        XCTAssertTrue(reply.hasPrefix("moved 2 file(s) onto") && reply.contains(id), reply)
        XCTAssertEqual(m.overlay.slabs.first { $0.id == id }?.members,
                       ["file:src/alpha/a.ts", "file:src/alpha/b.ts"])
    }

    // MARK: - focus_base accepts a SLAB island (the MCP parity gap that blocked slab→slab moves)

    /// focus_base must accept a SLAB id (not only a base id) and SELECT that slab's files — mirroring the GUI's
    /// island click. This is the seam an agent uses to "select a slab's files, then move_to_island them"; it
    /// used to reject slab ids ("unknown base"), so an agent couldn't drive a slab→slab move.
    func testFocusBaseAcceptsSlabAndSelectsItsFiles() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)   // src/alpha/{a,b}, src/beta/c
        let id = a.createSlab("Z", nil, nil, ["src/alpha"], nil, nil, nil)
            .replacingOccurrences(of: "created slab ", with: "").components(separatedBy: " ").first ?? ""
        XCTAssertTrue(id.hasPrefix("slab:"))
        let reply = a.focusBase(id, selectFiles: true)   // a SLAB id — previously rejected as "unknown base"; files on request (D4)
        XCTAssertTrue(reply.contains("file(s) selected"), "focus_base accepts a slab id: \(reply)")
        XCTAssertEqual(m.selection, ["file:src/alpha/a.ts", "file:src/alpha/b.ts"],
                       "the slab's files are selected as canonical file: ids (so move_to_island can re-home them)")
        XCTAssertEqual(a.focusBase("slab:nope"), ToolOutcome.fail("unknown island slab:nope — see list_islands"),
                       "an unknown island id degrades gracefully")
    }

    // MARK: - setDirExcluded / listSkipped

    /// setDirExcluded(true) skips a dir: it's recorded in the user list, its files drop out of the graph, and
    /// the message reports the running skipped count. Un-skipping a DEFAULT-skipped dot-dir (".github")
    /// records an `includedDirs` override and the message says "showing …". Gap: the skip/un-skip handler,
    /// the default-dir un-skip override, and the message wording are untested.
    func testSetDirExcludedSkipAndUnskipDefault() {
        let m = freshModel(); let a = AppActions(model: m)
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 10, bytes: 100),
            FileEntry(path: ".github/workflows/ci.yml", loc: 5, bytes: 50),   // a default-skipped dot-dir
        ])

        // ".github" is hidden by default, so it isn't in the graph to begin with.
        XCTAssertNil(m.codeGraph.node("dir:.github"), ".github starts hidden by the default policy")

        // Skip an ordinary dir explicitly.
        let skip = a.setDirExcluded("src", true)
        XCTAssertTrue(skip.hasPrefix("skipping src — hidden from board + bases"), "got: \(skip)")
        XCTAssertTrue(skip.contains("dir(s) skipped)"), "the message reports the running skip count")
        XCTAssertTrue(m.overlay.excludedDirs.contains("src"), "recorded as a user skip")
        XCTAssertNil(m.codeGraph.node("dir:src"), "its files dropped out of the analysis graph")

        // Un-skip the default-hidden dot-dir → it reappears and the override is recorded.
        let show = a.setDirExcluded(".github", false)
        XCTAssertTrue(show.hasPrefix("showing .github — restored to the board + bases"), "got: \(show)")
        XCTAssertTrue(m.overlay.includedDirs.contains(".github"), "un-hiding a default records an includedDirs override")
        XCTAssertNotNil(m.codeGraph.node("dir:.github"), "the un-hidden default dir reappears in the graph")
    }

    /// setDirExcluded with an empty dir → "missing dir" (error path), no mutation.
    func testSetDirExcludedMissingDir() {
        let m = freshModel(); let a = AppActions(model: m)
        XCTAssertEqual(a.setDirExcluded("", true), ToolOutcome.fail("missing dir"))
        XCTAssertTrue(m.overlay.excludedDirs.isEmpty)
    }

    /// listSkipped returns the three-layer JSON (`skipped` / `userSkipped` / `shownDefaults`): a default-
    /// skipped dir present in the repo shows up under `skipped`, an explicit user skip under both `skipped`
    /// and `userSkipped`, and an un-hidden default under `shownDefaults`. Gap: the shape + which layer a dir
    /// lands in is untested.
    func testListSkippedShapeAndLayers() throws {
        let m = freshModel(); let a = AppActions(model: m)
        m.repo = RepoModel(root: "/r", files: [
            FileEntry(path: "src/a.ts", loc: 10, bytes: 100),
            FileEntry(path: "node_modules/dep/index.js", loc: 5, bytes: 50),   // default-skipped (in defaultSkipDirs)
            FileEntry(path: "dist/out.js", loc: 5, bytes: 50),                 // default-skipped, we'll un-hide it
        ])
        _ = a.setDirExcluded("src", true)        // user skip
        _ = a.setDirExcluded("dist", false)      // un-hide a default

        let json = a.listSkipped()
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let skipped = try XCTUnwrap(obj["skipped"] as? [String])
        let userSkipped = try XCTUnwrap(obj["userSkipped"] as? [String])
        let shownDefaults = try XCTUnwrap(obj["shownDefaults"] as? [String])

        XCTAssertEqual(Set(obj.keys), ["skipped", "shownDefaults", "userSkipped"], "exactly the three layers")
        XCTAssertTrue(skipped.contains("node_modules"), "a default-skipped dir appears under `skipped`")
        XCTAssertTrue(skipped.contains("src"), "the user-skipped dir is also currently skipped")
        XCTAssertFalse(skipped.contains("dist"), "the un-hidden default is no longer skipped")
        XCTAssertEqual(userSkipped, ["src"], "only the explicit user skip is in `userSkipped`")
        XCTAssertEqual(shownDefaults, ["dist"], "the un-hidden default is recorded in `shownDefaults`")
    }

    // MARK: - selection bridge (canonical NodeID forms + garbage robustness)

    /// selectFile / selectFunction / selectNode / selectNodes / clearSelection set `m.selection` to the
    /// CANONICAL NodeID forms ("file:<p>" / "fn:<id>") and return the documented strings. selectNode routes
    /// `file:`→selectFile and `fn:`→selectFunction. Gap: the canonical-form invariant of the selection set is
    /// asserted across all five entry points in one place.
    func testSelectionEntryPointsSetCanonicalIDs() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)

        XCTAssertEqual(a.selectFile("src/alpha/a.ts"), "selected src/alpha/a.ts")
        XCTAssertEqual(m.selection, ["file:src/alpha/a.ts"], "selectFile → canonical file: id")
        XCTAssertEqual(m.selectedPath, "src/alpha/a.ts")
        XCTAssertNil(m.selectedFunction)

        XCTAssertEqual(a.selectFunction("src/alpha/a.ts#fn#0"), "selected fn")
        XCTAssertEqual(m.selection, ["fn:src/alpha/a.ts#fn#0"], "selectFunction → canonical fn: id")
        XCTAssertEqual(m.rightTab, .code, "selecting a function opens the Code tab")

        // selectNode routes by prefix to the same canonical forms.
        XCTAssertEqual(a.selectNode("file:src/beta/c.ts"), "selected src/beta/c.ts")
        XCTAssertEqual(m.selection, ["file:src/beta/c.ts"])
        XCTAssertEqual(a.selectNode("fn:src/beta/c.ts#fn#0"), "selected fn")
        XCTAssertEqual(m.selection, ["fn:src/beta/c.ts#fn#0"])

        // selectNodes is the marquee — the set is exactly the passed ids, count in the reply.
        XCTAssertEqual(a.selectNodes(["file:src/alpha/a.ts", "fn:src/beta/c.ts#fn#0"]), "selected 2 node(s)")
        XCTAssertEqual(m.selection, ["file:src/alpha/a.ts", "fn:src/beta/c.ts#fn#0"])

        XCTAssertEqual(a.clearSelection(), "cleared")
        XCTAssertTrue(m.selection.isEmpty)
        XCTAssertNil(m.selectedPath); XCTAssertNil(m.selectedFunction); XCTAssertNil(m.selectedFocusID)
    }

    /// The selection bridge degrades gracefully on unknown / garbage node ids — no crash, a descriptive
    /// message, and the selection is NOT mutated by the misses. Error path across selectNode's routing.
    func testSelectNodeGarbageIsGracefulAndDoesNotMutate() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        m.selection = ["file:src/alpha/a.ts"]                  // a known prior selection to prove it's untouched

        // Unrecognized scheme → "unknown node id …".
        XCTAssertEqual(a.selectNode("garbage-no-prefix"), ToolOutcome.fail("unknown node id garbage-no-prefix"))
        // dir: is recognized-but-not-selectable → its own message (not a crash, not "unknown").
        XCTAssertEqual(a.selectNode("dir:src/alpha"), "folders aren't directly selectable yet (dir:src/alpha)")
        // A well-formed-but-nonexistent function id → the no-match message.
        XCTAssertEqual(a.selectNode("fn:does/not/exist.ts#nope#0"), ToolOutcome.fail("no function with id does/not/exist.ts#nope#0"))

        XCTAssertEqual(m.selection, ["file:src/alpha/a.ts"], "none of the misses mutated the selection")
    }

    /// mark_files — the bulk Mark menu over MCP: spray by colour NAME, solid body colour by hex, shape by
    /// label; empty string clears each; explicit files or the current selection; bad input rejected whole.
    func testMarkFilesBulkVerbsAndValidation() {
        let m = freshModel(); let a = AppActions(model: m)
        seedRepo(m)
        let r = a.markFiles(["src/alpha/a.ts", "file:src/alpha/b.ts"], spray: "teal", color: "#FF0000", shape: "Cone")
        XCTAssertEqual(r, "2 file(s): sprayed teal, coloured #FF0000, shaped Cone", r)
        XCTAssertEqual(m.sprays["src/alpha/a.ts"]?.colorIndex, 9, "teal = palette index 9")
        XCTAssertEqual(m.legend.instanceOverrides["src/alpha/b.ts"]?.color, SIMD3<Float>(1, 0, 0))
        XCTAssertEqual(m.legend.instanceOverrides["src/alpha/a.ts"]?.shape, .cone)

        m.selection = ["file:src/alpha/a.ts"]
        XCTAssertEqual(a.markFiles([], spray: "", color: "", shape: ""), "1 file(s): sprays cleared, colours cleared, shapes reset to box", "selection form + clears")
        XCTAssertNil(m.sprays["src/alpha/a.ts"])
        XCTAssertNil(m.legend.instanceOverrides["src/alpha/a.ts"])
        XCTAssertNotNil(m.legend.instanceOverrides["src/alpha/b.ts"], "unselected file keeps its marks")

        XCTAssertTrue(a.markFiles(["src/alpha/a.ts"], spray: "chartreuse", color: nil, shape: nil).contains("unknown spray"))
        XCTAssertTrue(a.markFiles(["src/alpha/a.ts"], spray: nil, color: "red", shape: nil).contains("bad color"))
        XCTAssertTrue(a.markFiles(["src/alpha/a.ts"], spray: nil, color: nil, shape: "Blob").contains("unknown shape"))
        m.selection = []
        XCTAssertTrue(a.markFiles([], spray: nil, color: nil, shape: nil).contains("no files"), "empty selection is a clear error")
    }

    /// camera_back — the B key's MCP form: a camera flight records the departed pose; back returns to it.
    func testCameraBackFliesToThePreviousPose() {
        let m = freshModel(); let a = AppActions(model: m)
        let cam = Camera()
        m.boardCamera = cam
        XCTAssertEqual(a.cameraBack(), ToolOutcome.fail("no earlier camera spot recorded"), "empty history is reported, not a crash")
        cam.flyTo(target: SIMD3<Float>(30, 0, -10), distance: 8, now: 0)
        XCTAssertEqual(a.cameraBack(), "flying back to the previous camera spot")
    }
}
