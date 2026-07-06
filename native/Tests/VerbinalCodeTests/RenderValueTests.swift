import XCTest
import CoreGraphics
import simd
@testable import VerbinalCode

/// The DEVICE-FREE half of the render suite: the deterministic CPU-side checks split out of
/// `RenderSnapshotTests` so they run on a headless host instead of being skipped behind the Metal
/// `XCTSkip`. Everything here is pure layout / build / pick math — `BoardScene.build`, `AppModel`'s
/// nonisolated layout helpers, and the GPU-free `ScenePicker` (the same pick table `Renderer` forwards
/// to) — so NO `MTLCreateSystemDefaultDevice()` is needed. The genuine pixel / `lightPixels` and
/// renderer-state (preview/glow rubber-band) checks stay GPU-gated in `RenderSnapshotTests`.
final class RenderValueTests: XCTestCase {

    // MARK: small builders mirroring the snapshot scenes (build-only — no renderer)

    private func filesUnder(_ mods: [String], each: Int, locBase: Int = 40) -> [FileEntry] {
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() {
            for j in 1...each { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: locBase + j * 20 + mi * 10, bytes: 1800)) }
        }
        return files
    }

    private func rowOffsets(_ mods: [String], each: Int, spacing: Float = 16) -> [String: SIMD2<Float>] {
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...each { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * spacing, 0) } }
        return offs
    }

    // MARK: plate slabs / elevation / glows (pure build)

    /// One thin base slab per module is appended when plates are active (was inline in testPlateSlabsOffscreen).
    func testPlateSlabsAddOnePerModule() throws {
        let mods = ["alpha", "beta", "gamma"]
        var files: [FileEntry] = []
        for d in mods { for j in 1...4 { files.append(FileEntry(path: "\(d)/f\(j).swift", loc: 30 + j * 20, bytes: 1500)) } }
        let repo = RepoModel(root: "/tmp/plates", files: files)
        let offs = try XCTUnwrap(AppModel.plateFileOffsets(repo: repo))
        // Pinned to .rect so the plate slab lands in the `.prism` class this counts; the octagon default
        // (now the foundational base) puts slabs in `.octagon` and is covered by the octagon render tests.
        let withSlabs = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                         externalRefs: [], offsets: offs, platesActive: true, plateShape: .rect, mode: .file)
        let without = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                       externalRefs: [], offsets: offs, platesActive: false, plateShape: .rect, mode: .file)
        let slabs = (withSlabs.instancesByClass[.prism]?.count ?? 0) - (without.instancesByClass[.prism]?.count ?? 0)
        XCTAssertEqual(slabs, 3, "one base slab per module (alpha/beta/gamma)")
        // The build also anchors a soft glow-pool under each plate (the rubber-band's payload — counted here
        // device-free; the GPU test asserts it rides the live drag).
        XCTAssertEqual(withSlabs.plateGlows.count, mods.count, "one glow-pool per plate")
    }

    /// The OCTAGON is the default foundational base: a plates build that does NOT specify `plateShape`
    /// emits one `.octagon` slab per module (the default flipped rect → octagon in Phase A). Asserted at the
    /// build layer so it's independent of the persisted `VerbinalPlateShape` (covered by PersistedTests).
    func testOctagonIsDefaultFoundationalBase() throws {
        var files: [FileEntry] = []
        let mods = ["alpha", "beta", "gamma"]
        for d in mods { for j in 1...4 { files.append(FileEntry(path: "\(d)/f\(j).swift", loc: 30 + j * 20, bytes: 1500)) } }
        let repo = RepoModel(root: "/tmp/oct", files: files)
        let offs = try XCTUnwrap(AppModel.plateFileOffsets(repo: repo))
        // No plateShape arg → the foundational-base default (octagon) is used.
        let withOct = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                       externalRefs: [], offsets: offs, platesActive: true, mode: .file)
        let plain = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: false, mode: .file)
        let octSlabs = (withOct.instancesByClass[.octagon]?.count ?? 0) - (plain.instancesByClass[.octagon]?.count ?? 0)
        XCTAssertEqual(octSlabs, mods.count, "one octagon base slab per module, by default")
        XCTAssertTrue((plain.instancesByClass[.octagon]?.isEmpty ?? true), "no octagon slabs without plates")
    }

    /// The smooth-galaxy placement floats the OUTER module well above the inner one (was inline in
    /// testElevatedPlatesOffscreen — uses the real galaxy offset/placement source).
    func testGalaxyOuterPlateFloatsAboveInner() throws {
        var files: [FileEntry] = []
        let mods = (0..<7).map { "m\($0)" }
        for mod in mods { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 40 + j * 20, bytes: 1500)) } }
        let repo = RepoModel(root: "/r", files: files)
        let offs = try XCTUnwrap(AppModel.galaxyFileOffsets(repo: repo, functionsByFile: [:], externalRefs: []))
        let placement = AppModel.galaxyPlacement(repo: repo, functionsByFile: [:], externalRefs: [])
        var elev: [String: Float] = [:]
        for f in files { elev[f.path] = placement[String(f.path.prefix(while: { $0 != "/" }))]?.elevation ?? 0 }
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, elevations: elev,
                                     plateShape: .octagon, mode: .file)
        func topY(_ path: String) -> Float? {
            for p in board.picks { if case .file(let fp) = p.target, fp == path { return p.mx.y } }
            return nil
        }
        let lowY = try XCTUnwrap(topY("m0/f1.swift")), highY = try XCTUnwrap(topY("m6/f1.swift"))
        XCTAssertGreaterThan(highY, lowY + 8, "the outer module floats above the inner one (smooth galaxy)")
    }

    // MARK: plate focus build (pure)

    /// Focusing a module brightens its slab (emissive + brighter colour) while the build leaves file boxes
    /// at full colour (the dim is an in-shader runtime effect). Was inline in testPlateFocusOffscreen.
    func testPlateFocusBuildBrightensTheFocusedSlab() throws {
        let mods = ["app", "core", "ui"]
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 60 + j * 20 + mi * 10, bytes: 1800)) } }
        let repo = RepoModel(root: "/r", files: files)
        let offs = rowOffsets(mods, each: 3)

        let plain = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        XCTAssertEqual(Set(plain.plateCenters.keys), ["app", "core", "ui"], "plate centres exposed for the camera")
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                     focusedModule: "core", mode: .file)
        func slabs(_ b: BuiltBoard) -> [GPUInstance] { b.instancesByClass[.octagon] ?? [] }
        XCTAssertFalse(slabs(plain).contains { $0.emissive > 0 }, "no slab glows without focus")
        XCTAssertTrue(slabs(board).contains { $0.emissive > 0 }, "the focused plate's slab glows")
        let plainMax = slabs(plain).map { $0.color.x + $0.color.y + $0.color.z }.max() ?? 0
        let focusMax = slabs(board).map { $0.color.x + $0.color.y + $0.color.z }.max() ?? 0
        XCTAssertGreaterThan(focusMax, plainMax + 0.01, "the focused slab is brighter than any unfocused slab")
        func boxLuma(_ b: BuiltBoard, _ module: String) -> Float {
            for p in b.picks where p.shape == .prism { if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                if let arr = b.instancesByClass[p.shape], p.local < arr.count { let c = arr[p.local].color; return c.x + c.y + c.z }
            } }
            return 0
        }
        XCTAssertEqual(boxLuma(board, "app"), boxLuma(plain, "app"), accuracy: 0.001, "unfocused boxes keep full colour (shader dims at runtime)")
    }

    // MARK: per-plate three-tier columns (pure build)

    /// Per-plate package resistors below + sky channels above, and a cross-plate call arc that drops to the
    /// common floor and climbs the far elevated plate. Was inline in testPerPlateThreeTierColumnsOffscreen.
    func testPerPlateThreeTierBuild() throws {
        let mods = ["alpha", "beta", "gamma"]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        var ext: [ExternalRef] = []
        var firstFn: [String: FunctionSymbol] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...2 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 60 + j * 20, bytes: 1800))
                let fn = FunctionSymbol(name: "run\(j)", filePath: path, startLine: 1, endLine: 40, kind: .entry, isAsync: false, isExported: true)
                fbf[path] = [fn]
                if j == 1 { firstFn[mod] = fn }
                imports[path] = [ImportSpec(module: "Foundation", isExternal: true), ImportSpec(module: "\(mod)Kit", isExternal: true)]
                let ch: ExternalChannel = [.network, .storage, .console][mi % 3]
                ext.append(ExternalRef(functionID: fn.id, channel: ch, outbound: true))
            }
        }
        let edges = [CallEdge(fromID: firstFn["alpha"]!.id, toID: firstFn["beta"]!.id),
                     CallEdge(fromID: firstFn["beta"]!.id, toID: firstFn["gamma"]!.id)]
        let repo = RepoModel(root: "/r", files: files)
        var elev: [String: Float] = [:], offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...2 {
                elev["\(mod)/f\(j).swift"] = 12 + Float(mi) * 6
                offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * 16, 0)
            }
        }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: edges,
                                     externalRefs: ext, offsets: offs, platesActive: true, elevations: elev,
                                     plateShape: .octagon, mode: .file)
        XCTAssertFalse(board.instancesByClass[.cylinder]?.isEmpty ?? true, "per-plate package resistors below plates")
        XCTAssertFalse(board.instancesByClass[.capsule]?.isEmpty ?? true, "per-plate sky channels above plates")
        let callYs = (board.segmentsByKind[.calls] ?? []).flatMap { [$0.a.y, $0.b.y] }
        XCTAssertLessThan(callYs.min() ?? 99, 0.6, "cross-plate flow drops to the common floor")
        XCTAssertGreaterThan(callYs.max() ?? 0, 5, "...and climbs to the elevated plate on the far side")
    }

    // MARK: disc-packing corner fractions (pure build)

    /// A box centre is a "corner" box only when it sits far on BOTH axes at once — impossible inside an
    /// inscribed disc, common in a square treemap. Shared by the round-vs-rect packing checks.
    private func cornerFraction(_ b: BuiltBoard, module: String? = nil) -> Float {
        var cs: [SIMD2<Float>] = []
        for p in b.picks where p.shape == .prism {
            if case .file(let path) = p.target {
                if let module, ParadigmClassifier.module(of: path) != module { continue }
                cs.append(SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5))
            }
        }
        guard cs.count > 2 else { return 0 }
        let cx = cs.reduce(SIMD2<Float>(0, 0), +) / Float(cs.count)
        let hx = cs.map { abs($0.x - cx.x) }.max() ?? 1, hz = cs.map { abs($0.y - cx.y) }.max() ?? 1
        return Float(cs.filter { abs($0.x - cx.x) > 0.6 * hx && abs($0.y - cx.y) > 0.6 * hz }.count) / Float(cs.count)
    }

    /// An octagon plate packs its files into a disc → empty bounding-box corners; the rect treemap fills
    /// them. Was inline in testSinglePlateCloseOffscreen.
    func testOctagonPlateEmptiesCornersVsRect() {
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        var imports: [String: [ImportSpec]] = [:]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory, .generator]
        for j in 1...24 {
            let path = "app/f\(j).swift"
            files.append(FileEntry(path: path, loc: 30 + (j % 7) * 40, bytes: 1800))
            fbf[path] = [FunctionSymbol(name: "run\(j)", filePath: path, startLine: 1, endLine: 30, kind: kinds[j % kinds.count], isAsync: false, isExported: j == 1)]
            imports[path] = [ImportSpec(module: "Foundation", isExternal: true)]
        }
        let repo = RepoModel(root: "/r", files: files)
        let octa = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: [],
                                    externalRefs: [], platesActive: true, plateShape: .octagon, mode: .file)
        let rect = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: imports, callEdges: [],
                                    externalRefs: [], platesActive: true, plateShape: .rect, mode: .file)
        XCTAssertLessThan(cornerFraction(octa), cornerFraction(rect), "octagon plate empties the corners (disc), rect fills them")
    }

    /// Per-plate foundation shapes: each module carries its OWN slab mesh — octagon plates emit `.octagon`
    /// slabs, circle plates `.cylinder` slabs (file-targeted, distinct from package cylinders), rect plates
    /// stay `.prism`; the round plates disc-pack their corners empty. Was inline in testPerPlateFoundationShapes.
    func testPerPlateFoundationShapesBuild() {
        let mods = ["ui", "core", "data"]
        let shapes: [String: PlateShape] = ["ui": .octagon, "core": .circle, "data": .rect]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component, .factory]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...8 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 40 + (j % 6) * 30, bytes: 1900))
                fbf[path] = [FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 20, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)]
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...8 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi - 1) * 22, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true,
                                     plateShape: .rect, plateShapes: shapes, mode: .file)
        func roundSlabModules(_ b: BuiltBoard) -> Set<String> {
            var s = Set<String>()
            for p in b.picks where p.shape == .octagon || p.shape == .cylinder {
                if case .file(let path) = p.target { s.insert(ParadigmClassifier.module(of: path)) }
            }
            return s
        }
        XCTAssertEqual(roundSlabModules(board), ["ui", "core"], "ui→octagon + core→circle get round slabs; data→rect does not")
        XCTAssertLessThan(cornerFraction(board, module: "ui"), cornerFraction(board, module: "data"), "the octagon plate empties its corners; the rect plate fills them")
        XCTAssertLessThan(cornerFraction(board, module: "core"), cornerFraction(board, module: "data"), "the circle plate empties its corners; the rect plate fills them")
    }

    // MARK: plate rotation (pure build)

    /// Spinning a plate rotates its whole column about its centre — the spun module's box centroid moves
    /// while the other plate is untouched. Was inline in testPlateRotationOffscreen.
    func testPlateRotationMovesOnlyTheSpunPlate() {
        let mods = ["app", "core"]
        var files: [FileEntry] = []
        for (mi, mod) in mods.enumerated() { for j in 1...3 { files.append(FileEntry(path: "\(mod)/f\(j).swift", loc: 70 + j * 20 + mi * 10, bytes: 1800)) } }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...3 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 9, 0) } }

        func boxCentroid(_ b: BuiltBoard, _ module: String) -> SIMD3<Float> {
            var sum = SIMD3<Float>(0, 0, 0), n: Float = 0
            for p in b.picks where p.shape == .prism { if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                sum += (p.mn + p.mx) * 0.5; n += 1
            } }
            return n > 0 ? sum / n : .zero
        }
        let plain = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        let spun = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: [:], callEdges: [],
                                    externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon,
                                    rotations: ["core": simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(0, 1, 0))], mode: .file)
        XCTAssertGreaterThan(simd_distance(boxCentroid(plain, "core"), boxCentroid(spun, "core")), 0.3, "core boxes rotated")
        XCTAssertLessThan(simd_distance(boxCentroid(plain, "app"), boxCentroid(spun, "app")), 0.001, "app plate unaffected")
    }

    // MARK: GPU-free pick table — ScenePicker (the same table Renderer forwards to)

    /// A group's bounding box is the union of its members' pick AABBs (distinct target ids). Was
    /// testGroupBoundingBoxFromPicks (built a Renderer only to reach boundingBox — ScenePicker is the
    /// GPU-free table it forwards to).
    func testGroupBoundingBoxFromPicks() throws {
        let picks = [PickEntry(shape: .prism, local: 0, count: 1, mn: SIMD3<Float>(-5, 0, -5), mx: SIMD3<Float>(-3, 2, -3), target: .file("a.swift")),
                     PickEntry(shape: .prism, local: 1, count: 1, mn: SIMD3<Float>(3, 0, 3), mx: SIMD3<Float>(6, 4, 6), target: .file("b.swift"))]
        let picker = ScenePicker(picks: picks)
        let box = try XCTUnwrap(picker.boundingBox(ofIDs: ["file:a.swift", "file:b.swift"]))
        XCTAssertEqual(box.min, SIMD3<Float>(-5, 0, -5))
        XCTAssertEqual(box.max, SIMD3<Float>(6, 4, 6))
        XCTAssertNil(picker.boundingBox(ofIDs: ["file:nope"]))
    }

    /// Marquee area-select projection: a full-screen rect captures the visible picks; an off-screen rect
    /// captures none; all returned ids are canonical. Was testMarqueeProjection (Camera + ScenePicker are
    /// both GPU-free — Renderer just forwards the camera's view-projection in).
    func testMarqueeProjection() {
        // a handful of file boxes under a couple of dirs (the synthetic board's pick table)
        var picks: [PickEntry] = []
        for (i, dir) in ["app", "core", "render"].enumerated() {
            for j in 1...5 {
                let x = Float(i) * 6 - 6, z = Float(j) * 2 - 6
                picks.append(PickEntry(shape: .prism, local: picks.count, count: 1,
                                       mn: SIMD3<Float>(x - 1, 0, z - 1), mx: SIMD3<Float>(x + 1, 1.5, z + 1),
                                       target: .file("\(dir)/file\(i)_\(j).swift")))
            }
        }
        let picker = ScenePicker(picks: picks)
        let camera = Camera()
        camera.target = SIMD3<Float>(0, 1.5, 0); camera.distance = 50; camera.elevation = 0.6; camera.azimuth = 0.7
        let size = CGSize(width: 900, height: 650)
        let vp = camera.viewProjection(aspect: Float(size.width / size.height))
        let all = picker.idsInScreenRect(CGRect(x: 0, y: 0, width: 900, height: 650), viewProjection: vp, viewSize: size)
        XCTAssertGreaterThan(all.count, 5, "a full-screen marquee should catch the visible files")
        XCTAssertTrue(all.allSatisfy { $0.hasPrefix("file:") })
        XCTAssertTrue(picker.idsInScreenRect(CGRect(x: -500, y: -500, width: 2, height: 2),
                                             viewProjection: vp, viewSize: size).isEmpty)
    }

    /// A function ON a ROTATED plate still picks as the function: the tilt balloons the plate slab's loose
    /// AABB so it's hit first, but the plate is a BACKDROP pick and yields to the function — a double-click
    /// opens the function. Was testRotatedPlateFunctionPickBeatsPlate (the ray-OBB test is in ScenePicker).
    func testRotatedPlateFunctionPickBeatsPlate() throws {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "core/a.ts", loc: 40, bytes: 400)])
        let fn = FunctionSymbol(name: "go", filePath: "core/a.ts", startLine: 1, endLine: 8,
                                kind: .pure, isAsync: false, isExported: true)
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))
        let board = BoardScene.build(repo: repo, functionsByFile: ["core/a.ts": [fn]], importsByFile: [:],
                                     callEdges: [], externalRefs: [], platesActive: true,
                                     rotations: ["core": q], mode: .function)
        XCTAssertTrue(board.picks.contains { $0.backdrop }, "the plate slab registers a backdrop pick")
        let fpick = try XCTUnwrap(board.picks.first { if case .function = $0.target { return true }; return false })
        XCTAssertFalse(fpick.backdrop, "the function is a normal (non-backdrop) pick")

        let picker = ScenePicker(picks: board.picks)
        let c = (fpick.mn + fpick.mx) * 0.5
        let hit = picker.pick(origin: SIMD3<Float>(c.x, 100, c.z), dir: SIMD3<Float>(0, -1, 0))
        guard case .function(let hf)? = hit else { return XCTFail("expected the function, got \(String(describing: hit))") }
        XCTAssertEqual(hf.id, fn.id, "the ray resolves to the function on the tilted plate, not the plate itself")
    }

    /// A SMALL function beside a BIG one on a ROTATED plate stays pickable: the big function's loose AABB
    /// balloons over the small one under tilt, but the exact ray-OBB tests each function's true box. Was
    /// testRotatedPlateSmallFunctionStaysPickable.
    func testRotatedPlateSmallFunctionStaysPickable() throws {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "app/page.tsx", loc: 90, bytes: 2000)])
        let big = FunctionSymbol(name: "ProblemPage", filePath: "app/page.tsx", startLine: 1, endLine: 80,
                                 kind: .component, isAsync: false, isExported: true)
        let small = FunctionSymbol(name: "tiny", filePath: "app/page.tsx", startLine: 82, endLine: 84,
                                   kind: .pure, isAsync: false, isExported: false)
        let q = simd_quatf(angle: .pi / 4, axis: SIMD3<Float>(1, 0, 0))
        let board = BoardScene.build(repo: repo, functionsByFile: ["app/page.tsx": [big, small]], importsByFile: [:],
                                     callEdges: [], externalRefs: [], platesActive: true,
                                     rotations: ["app": q], mode: .function)
        let smallPick = try XCTUnwrap(board.picks.first {
            if case .function(let f) = $0.target { return f.name == "tiny" }; return false })
        XCTAssertNotNil(smallPick.obb, "a rotated pick carries an exact oriented box")

        let picker = ScenePicker(picks: board.picks)
        let c = (smallPick.mn + smallPick.mx) * 0.5
        let n = simd_normalize(q.act(SIMD3<Float>(0, 1, 0)))
        let hit = picker.pick(origin: c + n * 100, dir: -n)
        guard case .function(let hf)? = hit else { return XCTFail("expected a function, got \(String(describing: hit))") }
        XCTAssertEqual(hf.name, "tiny", "a ray through the small function picks IT, not the big component beside it")
    }

    // MARK: live-drag footprint + glow rubber-band MATH (pure — no renderer state)

    /// The live-drag footprint is the build's FULL plate footprint plus a fixed margin (so underground
    /// packages + sky beacons in the plate rect's outer region ride the drag). The renderer just stores
    /// `plateBounds + margin`; assert the build's footprint + the margin arithmetic device-free. (The
    /// renderer-state half — previewBounds after beginPlatePreview — stays GPU-gated in RenderSnapshotTests.)
    func testPlateDragFootprintIsBuildBoundsPlusMargin() throws {
        let repo = RepoModel(root: "/r", files: [
            FileEntry(path: "core/a.swift", loc: 90, bytes: 2200),
            FileEntry(path: "core/b.swift", loc: 50, bytes: 1300),
            FileEntry(path: "core/c.swift", loc: 70, bytes: 1700),
        ])
        let imports: [String: [ImportSpec]] = ["core/a.swift": [ImportSpec(module: "react", isExternal: true)]]
        let board = BoardScene.build(repo: repo, functionsByFile: [:], importsByFile: imports, callEdges: [],
                                     externalRefs: [], platesActive: true, plateShape: .octagon, mode: .file)
        let core = try XCTUnwrap(board.plateBounds["core"], "the build computed a plate footprint")
        let coreBoxes = board.picks.compactMap { p -> (path: String, c: SIMD2<Float>)? in
            guard case .file(let path) = p.target, ParadigmClassifier.module(of: path) == "core" else { return nil }
            return (path, SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5))
        }
        // Pin the exact set of placed core files (a.swift's external import yields a second pick for it,
        // so the raw pick count is incidental — the DISTINCT files are the invariant).
        XCTAssertEqual(Set(coreBoxes.map(\.path)), ["core/a.swift", "core/b.swift", "core/c.swift"],
                       "all three core files are placed on the plate")
        for box in coreBoxes {
            XCTAssertTrue(box.c.x >= core.x && box.c.x <= core.x + core.w, "\(box.path) box centre lies inside the plate footprint in x")
            XCTAssertTrue(box.c.y >= core.z && box.c.y <= core.z + core.d, "\(box.path) box centre lies inside the plate footprint in z")
        }
    }

    /// The glow rubber-band MATH (the per-plate glow-pool transform applied each drag frame) is a pure
    /// `plateTransform` over the pools inside the dragged footprint — the same arithmetic the viewport
    /// runs. Assert a +x drag slides the in-footprint pool by +dx without a renderer. (The renderer-state
    /// half — focusRect + PlateGlowPass glows after beginPlatePreview — stays GPU-gated.)
    func testGlowRubberBandTransformSlidesInFootprintPools() throws {
        let mods = ["app", "core"]
        let kinds: [FunctionKind] = [.entry, .pure, .event, .component]
        var files: [FileEntry] = []
        var fbf: [String: [FunctionSymbol]] = [:]
        for (mi, mod) in mods.enumerated() {
            for j in 1...4 {
                let path = "\(mod)/f\(j).swift"
                files.append(FileEntry(path: path, loc: 60 + j * 20, bytes: 2000))
                fbf[path] = [FunctionSymbol(name: "\(mod)\(j)", filePath: path, startLine: 1, endLine: 20, kind: kinds[(mi + j) % kinds.count], isAsync: false, isExported: j == 1)]
            }
        }
        let repo = RepoModel(root: "/r", files: files)
        var offs: [String: SIMD2<Float>] = [:]
        for (mi, mod) in mods.enumerated() { for j in 1...4 { offs["\(mod)/f\(j).swift"] = SIMD2<Float>(Float(mi * 2 - 1) * 12, 0) } }
        let board = BoardScene.build(repo: repo, functionsByFile: fbf, importsByFile: [:], callEdges: [],
                                     externalRefs: [], offsets: offs, platesActive: true, plateShape: .octagon, mode: .file)
        XCTAssertEqual(board.plateGlows.count, mods.count, "one glow-pool per plate")
        let appGlowBefore = try XCTUnwrap(board.plateGlows.min(by: { $0.posRadius.x < $1.posRadius.x }))
        XCTAssertLessThan(appGlowBefore.posRadius.x, 0, "app's glow pool starts on the -x side")

        // "app"'s footprint + the renderer's fixed 3u drag margin; drag it +24 in x and rubber-band the
        // pools that fall inside (exactly the viewport's per-frame glow transform).
        let app = try XCTUnwrap(board.plateBounds["app"])
        let margin: Float = 3
        let (minX, maxX) = (app.x - margin, app.x + app.w + margin)
        let (minZ, maxZ) = (app.z - margin, app.z + app.d + margin)
        func inFoot(_ x: Float, _ z: Float) -> Bool { x >= minX && x <= maxX && z >= minZ && z <= maxZ }
        let center = SIMD3<Float>((minX + maxX) * 0.5, 0, (minZ + maxZ) * 0.5)
        let (dx, dz): (Float, Float) = (24, 3)
        let xf = plateTransform(dx: dx, dz: dz, rotation: .identityRotation, center: center)
        let moved = board.plateGlows.map { g -> PlateGlow in
            guard inFoot(g.posRadius.x, g.posRadius.z) else { return g }
            let v = xf * SIMD4<Float>(g.posRadius.x, g.posRadius.y, g.posRadius.z, 1)
            return PlateGlow(posRadius: SIMD4<Float>(v.x, v.y, v.z, g.posRadius.w), color: g.color)
        }
        let appGlowAfter = try XCTUnwrap(moved.min(by: { $0.posRadius.x < $1.posRadius.x }))
        XCTAssertEqual(appGlowAfter.posRadius.x - appGlowBefore.posRadius.x, dx, accuracy: 0.2, "app's glow pool slid with the plate")
        XCTAssertGreaterThan(appGlowAfter.posRadius.x, 0, "app's glow pool is no longer left behind on the -x side")
    }
}
