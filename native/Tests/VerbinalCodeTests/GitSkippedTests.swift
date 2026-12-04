import XCTest
import Metal
import simd
import TestSupport
@testable import VerbinalCode

/// QA2-06b: the "skipped" git state — files git was told to ignore changes to — in cold blue, like the other states.
@MainActor
final class GitSkippedTests: XCTestCase {
    func testParserReadsSkipWorktreeAndAssumeUnchanged() {
        let raw = "S skip.swift\0H tracked.swift\0h assumed.swift\0? weird\0S with space.swift\0"
        XCTAssertEqual(GitWorkingReader.parseSkipped(raw), ["skip.swift", "assumed.swift", "with space.swift"])
        let state = GitWorkingReader.combine(status: ["edited.swift": .init(staged: false, unstaged: true)], unstagedHunks: [:],
                                             stagedHunks: [:], functionsByFile: [:], skipped: ["skip.swift", "edited.swift"])
        XCTAssertEqual(state.files["skip.swift"], .skipped)
        XCTAssertEqual(state.files["edited.swift"], .unstaged, "what status reports keeps its own state")
    }

    func testARealSkipWorktreeFileIsSkipped() throws {
        guard SystemGitRunner.isAvailable else { throw XCTSkip("git is not installed") }
        let dir = try TempDir.make("verbinal-gitskip")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        TestGit.git(["init", "-q"], in: dir)
        TestGit.git(["config", "user.email", "qa@example.invalid"], in: dir); TestGit.git(["config", "user.name", "QA"], in: dir)
        try "let local = 1\n".write(toFile: dir + "/config.swift", atomically: true, encoding: .utf8)
        try "let a = 1\n".write(toFile: dir + "/a.swift", atomically: true, encoding: .utf8)
        TestGit.git(["add", "."], in: dir); TestGit.git(["commit", "-qm", "base"], in: dir)
        TestGit.git(["update-index", "--skip-worktree", "config.swift"], in: dir)
        try "let local = 2\n".write(toFile: dir + "/config.swift", atomically: true, encoding: .utf8)   // git won't report it
        let s = try XCTUnwrap(GitWorkingReader.read(root: dir, functionsByFile: [:]))
        XCTAssertEqual(s.files, ["config.swift": .skipped])
    }

    func testSkippedGlowsColdBlueAndHidesAlone() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let ctx = try MetalContext(device: device, colorPixelFormat: RenderConfig.hdrFormat, depthPixelFormat: RenderConfig.depthFormat)
        let camera = Camera()
        let renderer = try Renderer(context: ctx, camera: camera)
        renderer.gitBreathes = false
        let grey = SIMD4<Float>(0.45, 0.47, 0.52, 1)
        let insts = [SIMD3<Float>(-3, 0, 0), SIMD3<Float>(3, 0, 0)].map {
            GPUInstance(model: translationMatrix($0) * scaleMatrix(SIMD3<Float>(4, 2, 4)), color: grey, roughness: 0.4)
        }
        let picks = insts.indices.map { i in
            PickEntry(shape: .prism, local: i, count: 1, mn: SIMD3(Float(i) * 6 - 5, 0, -2), mx: SIMD3(Float(i) * 6 - 1, 2, 2),
                      target: .file(i == 0 ? "skip.swift" : "new.swift"))
        }
        renderer.setScene(BuiltBoard(instancesByClass: [.prism: insts], picks: picks, fileRegions: [], dirRegions: []), animate: false)
        func render() throws -> [SIMD3<Float>] {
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
                    let i = (y * w + x) * 4; sum += SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255; n += 1
                } }
                return sum / n
            }
        }
        let plain = try render()
        renderer.setGitCodes(["file:skip.swift": GitChange.skipped.glowCode, "file:new.swift": GitChange.untracked.glowCode])
        let lit = try render()
        XCTAssertGreaterThan(lit[0].z - lit[0].x, plain[0].z - plain[0].x + 0.05, "skipped is cold blue")
        renderer.gitGlow.showSkipped = false
        let hidden = try render()
        XCTAssertEqual(hidden[0].z, plain[0].z, accuracy: 0.01, "hidden on its own…")
        XCTAssertEqual(hidden[1], lit[1], "…the new file still glows")
    }

    func testAStyleSavedBeforeKeepsItsColours() throws {
        let old = ##"{"enabled":true,"unstagedHex":"#00FF00","stagedHex":"#FACC15","untrackedHex":"#FF6B1A","intensity":1.5,"breathe":false,"showUnstaged":true,"showStaged":true,"showUntracked":false}"##
        let s = try JSONDecoder().decode(GitGlowStyle.self, from: Data(old.utf8))
        XCTAssertEqual(s.unstagedHex, "#00FF00"); XCTAssertEqual(s.intensity, 1.5); XCTAssertFalse(s.showUntracked)
        XCTAssertEqual(s.skippedHex, "#38BDF8"); XCTAssertTrue(s.showSkipped, "the new state at its default")
    }

    func testTheToolsKnowSkipped() {
        let m = AppModel(defaults: ephemeralDefaults("gitskip"), autoLoadOnInit: false, liveWatcher: false)
        m.repo = RepoModel(root: NSTemporaryDirectory(), files: [FileEntry(path: "skip.swift", loc: 5, bytes: 50)])
        m.gitWorking = { var w = GitWorkingState(); w.files = ["skip.swift": .skipped]; return w }()
        let a = AppActions(model: m)
        XCTAssertTrue(a.getGitStatus().contains("\"skipped\":1"))
        XCTAssertFalse(a.setGitGlow(["colors": ["skipped": "#0EA5E9"], "skipped": false]).hasPrefix(ToolOutcome.fail("")))
        XCTAssertEqual(m.gitGlow.skippedHex, "#0EA5E9"); XCTAssertFalse(m.gitGlow.showSkipped)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitSkipped), 480)
    }
}
