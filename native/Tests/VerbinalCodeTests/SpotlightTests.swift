import XCTest
import Metal
import simd
import TestSupport
@testable import VerbinalCode

/// B3: while a walk-through step is up, what it is not about fades — on the GPU, measured — and comes back after.
@MainActor
final class SpotlightTests: XCTestCase {
    private func board() -> BuiltBoard {
        let colour = SIMD4<Float>(0.15, 0.55, 0.85, 1)
        let insts = [SIMD3<Float>(-3, 0, 0), SIMD3<Float>(3, 0, 0)].map {
            GPUInstance(model: translationMatrix($0) * scaleMatrix(SIMD3<Float>(4, 2, 4)), color: colour, roughness: 0.4)
        }
        let picks = insts.indices.map { i in
            PickEntry(shape: .prism, local: i, count: 1, mn: SIMD3(Float(i) * 6 - 5, 0, -2), mx: SIMD3(Float(i) * 6 - 1, 2, 2),
                      target: .file(i == 0 ? "in/Step.swift" : "out/Other.swift"))
        }
        return BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: [])
    }

    private func render(_ renderer: Renderer, _ camera: Camera, _ device: MTLDevice) throws -> [SIMD3<Float>] {
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = 16; camera.elevation = 0.7; camera.azimuth = 0.3
        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let vp = camera.viewProjection(aspect: Float(w) / Float(h))
        return [SIMD3<Float>(-3, 2, 0), SIMD3<Float>(3, 2, 0)].map { c in
            let p = vp * SIMD4<Float>(c.x, c.y, c.z, 1)
            let px = Int((p.x / p.w * 0.5 + 0.5) * Float(w)), py = Int((0.5 - p.y / p.w * 0.5) * Float(h))
            var sum = SIMD3<Float>.zero, n: Float = 0
            for y in (py - 6)...(py + 6) { for x in (px - 6)...(px + 6) {
                let i = (y * w + x) * 4
                sum += SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255; n += 1
            } }
            return sum / n
        }
    }

    func testWhatAStepIsNotAboutFadesAndComesBack() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.spotlightCuts = true
        renderer.setScene(board(), animate: false)
        let plain = try render(renderer, camera, device)

        renderer.setSpotlight(["in/Step.swift"])
        let lit = try render(renderer, camera, device)
        XCTAssertEqual(lit[0], plain[0], "the step's own file keeps its look")
        let sum = { (c: SIMD3<Float>) in c.x + c.y + c.z }
        XCTAssertLessThan(sum(lit[1]), sum(plain[1]) * 0.7, "the other fades: darker…")
        XCTAssertLessThan(lit[1].z - lit[1].x, (plain[1].z - plain[1].x) * 0.5, "…and greyer")

        renderer.setScene(board(), animate: false)
        XCTAssertEqual(try render(renderer, camera, device)[1], lit[1], "a new board keeps the spotlight")

        renderer.setSpotlight(nil)
        let after = try render(renderer, camera, device)
        XCTAssertEqual(after[1].x, plain[1].x, accuracy: 0.01, "off is off")
        XCTAssertEqual(after[1].z, plain[1].z, accuracy: 0.01)
    }

    func testWhatIsOutside() {
        let files: Set<String> = ["a.swift"]
        XCTAssertFalse(Renderer.isOutside(.file("a.swift"), of: files))
        XCTAssertTrue(Renderer.isOutside(.file("b.swift"), of: files))
        XCTAssertTrue(Renderer.isOutside(.package(module: "Foundation", external: true, importers: 3), of: files))
        XCTAssertFalse(Renderer.isOutside(.base("base:x"), of: files), "island plates stay: they are where things are")
    }

    /// A step's spotlight is its focus, highlights and hop ends, as files; `spotlight: false` turns it off.
    func testAStepsSpotlightIsWhatItIsAbout() throws {
        let root = try TempDir.make("verbinal-spot-")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let m = AppModel(defaults: ephemeralDefaults("spot"),
                         projectStore: ProjectStore(store: FileMetaRepoStore(root: URL(fileURLWithPath: root + "/.store"))),
                         autoLoadOnInit: false, liveWatcher: false)
        m.projectStore.activate(repoRoot: root, name: "spot")
        m.repo = RepoModel(root: root, files: ["parse/Parser.swift", "parse/Lexer.swift", "scene/Board.swift", "ui/View.swift"]
            .map { FileEntry(path: $0, loc: 80, bytes: 900) })
        m.setBasesMode(true)
        var flow: [String: Any] = [
            "title": "t", "lens": ["slabs": [["name": "Parsing", "under": "parse"]]],
            "steps": [["title": "1", "focus": "slab:Parsing"],
                      ["title": "2", "focus": "file:scene/Board.swift", "flow": [["from": "dir:parse", "to": "file:scene/Board.swift"]]],
                      ["title": "3"]]]
        let a = AppActions(model: m)
        let r1 = a.presentCodeFlow(flow)
        XCTAssertFalse(r1.hasPrefix(ToolOutcome.fail("")), r1)
        XCTAssertEqual(m.codeFlow?.spotlight, ["parse/Parser.swift", "parse/Lexer.swift"], "an island step: its files")
        _ = a.codeFlowStep("next")
        XCTAssertEqual(m.codeFlow?.spotlight, ["parse/Parser.swift", "parse/Lexer.swift", "scene/Board.swift"], "focus + hop ends")
        _ = a.codeFlowStep("next")
        XCTAssertNil(m.codeFlow?.spotlight, "a step about nothing in particular fades nothing")
        _ = a.endCodeFlow(keep: false)
        XCTAssertNil(m.codeFlow)

        flow["lens"] = ["spotlight": false, "slabs": [["name": "Parsing", "under": "parse"]]]
        let r2 = a.presentCodeFlow(flow)
        XCTAssertFalse(r2.hasPrefix(ToolOutcome.fail("")), r2)
        XCTAssertNil(m.codeFlow?.spotlight, "spotlight: false")
    }

    // MARK: C3 — what hangs off the islands a step isn't about folds away (QA3-05: dimmed, it was a black wall)

    /// The step's file on island a, a package under a and one under b, side by side in front of the camera.
    private func packagesBoard(withoutB: Bool = false) -> BuiltBoard {
        let blue = SIMD4<Float>(0.15, 0.55, 0.85, 1), white = SIMD4<Float>(0.95, 0.95, 0.95, 1)
        let at: [SIMD3<Float>] = [SIMD3(-4, 0, 0), SIMD3(0, 0, 0), SIMD3(4, 0, 0)]
        let insts = at.enumerated().map { i, p in
            GPUInstance(model: translationMatrix(p) * scaleMatrix(SIMD3<Float>(3, 2, 3)), color: i == 0 ? blue : white, roughness: 0.4)
        }
        let targets: [HoverTarget] = [.file("in/Step.swift"), .package(module: "UIKit", external: true, importers: 1),
                                      .package(module: "Metal", external: true, importers: 1)]
        let picks = at.indices.map { i in
            PickEntry(shape: .prism, local: i, count: 1, mn: at[i] - SIMD3(1.5, 0, 1.5), mx: at[i] + SIMD3(1.5, 2, 1.5), target: targets[i])
        }
        let keep = withoutB ? 2 : 3
        var b = BuiltBoard(instancesByClass: [.prism: Array(insts.prefix(keep))], picks: Array(picks.prefix(keep)), fileRegions: [], dirRegions: [])
        b.pickIsland = Array(["base:a", "base:a", "base:b"].prefix(keep))
        return b
    }

    private func pixel(_ renderer: Renderer, _ camera: Camera, _ device: MTLDevice, at points: [SIMD3<Float>]) throws -> [SIMD3<Float>] {
        camera.target = SIMD3<Float>(0, 1, 0); camera.distance = 16; camera.elevation = 0.7; camera.azimuth = 0
        let w = 640, h = 480
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
        let tex = try XCTUnwrap(device.makeTexture(descriptor: desc))
        renderer.renderFrameForTest(into: tex, size: CGSize(width: w, height: h))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let vp = camera.viewProjection(aspect: Float(w) / Float(h))
        return points.map { c in
            let p = vp * SIMD4<Float>(c.x, c.y, c.z, 1)
            let px = min(max(Int((p.x / p.w * 0.5 + 0.5) * Float(w)), 0), w - 1)
            let py = min(max(Int((0.5 - p.y / p.w * 0.5) * Float(h)), 0), h - 1)
            let i = (py * w + px) * 4
            return SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
        }
    }

    func testOtherIslandsPackagesFoldAwayAndTheStepsOwnStay() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.spotlightCuts = true
        renderer.setScene(packagesBoard(), animate: false)
        // The middle of each package's top face.
        let spots: [SIMD3<Float>] = [SIMD3(0, 1.9, 0), SIMD3(4, 1.9, 0)]
        let plain = try pixel(renderer, camera, device, at: spots)
        // What is behind b's package: the same board without it.
        let bare = try Renderer(context: ctx, camera: camera)
        bare.setScene(packagesBoard(withoutB: true), animate: false)
        let behind = try pixel(bare, camera, device, at: spots)[1]
        XCTAssertGreaterThan(simd_distance(plain[1], behind), 0.1, "b's package is there to begin with")

        renderer.setSpotlight(["in/Step.swift"])
        let lit = try pixel(renderer, camera, device, at: spots)
        XCTAssertLessThan(simd_distance(lit[1], behind), 0.03, "b's package is folded away: its spot shows what is behind it")
        XCTAssertGreaterThan(simd_distance(lit[0], behind), 0.1, "a's own package stays (dimmed, as everything outside the step)")
        // A folded thing can't be hovered or clicked.
        let eye = camera.eye
        XCTAssertNil(renderer.pick(origin: eye, dir: simd_normalize(SIMD3<Float>(4, 1.9, 0) - eye)).flatMap { t -> HoverTarget? in
            if case .package(let m, _, _) = t, m == "Metal" { return t }; return nil })

        renderer.setSpotlight(nil)
        let after = try pixel(renderer, camera, device, at: spots)
        XCTAssertLessThan(simd_distance(after[1], plain[1]), 0.02, "off: it's back")
    }

    func testOnlyWhatHangsOffAnotherIslandFolds() {
        let pkg = HoverTarget.package(module: "Metal", external: true, importers: 1)
        XCTAssertTrue(Renderer.folds(pkg, island: "base:b", stepIslands: ["base:a"]))
        XCTAssertFalse(Renderer.folds(pkg, island: "base:a", stepIslands: ["base:a"]), "the step's own island keeps its packages")
        XCTAssertTrue(Renderer.folds(.channel(.network), island: nil, stepIslands: ["base:a"]))
        XCTAssertFalse(Renderer.folds(.file("x.swift"), island: "base:b", stepIslands: ["base:a"]), "files dim, they don't fold")
        XCTAssertFalse(Renderer.folds(.base("base:b"), island: "base:b", stepIslands: ["base:a"]), "nor do plates")
    }
}
