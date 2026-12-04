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
}
