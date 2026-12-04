import XCTest
import Metal
import CoreGraphics
import simd
@testable import VerbinalCode

// Exercises the GPU spray path that the default (sprayless) app run never touches: the decal
// pipeline must compile, the generator must produce a correctly-sized cached texture, and — the
// documented contract — the paint must be pixel-deterministic for a given (text, color).
final class SprayDecalTests: XCTestCase {

    func testSprayTextureGeneratesAndCaches() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)

        let tex = cache.texture(text: "sa", colorIndex: 4)
        XCTAssertNotNil(tex, "spray texture should generate")
        XCTAssertEqual(tex?.width, 512)
        XCTAssertEqual(tex?.height, 512)

        // Same tag hits the cache (identical instance) — live edits shouldn't re-render.
        XCTAssertTrue(cache.texture(text: "sa", colorIndex: 4) === tex)
        // Different tag is a different texture.
        XCTAssertFalse(cache.texture(text: "sa", colorIndex: 2) === tex)
    }

    func testSprayTextureHandlesEdgeInputs() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        XCTAssertNotNil(cache.texture(text: "A", colorIndex: 0))       // 1 char
        XCTAssertNotNil(cache.texture(text: "WX9", colorIndex: 6))     // 3 chars
        XCTAssertNotNil(cache.texture(text: "café", colorIndex: 3))    // truncates to 3, non-ascii
    }

    func testDecalPipelineCompiles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        XCTAssertNoThrow(try DecalPass(device: device, colorFormat: .bgra8Unorm, depthFormat: .depth32Float))
    }

    // The shared palette must clamp out-of-range indices (the texture generator indexes it raw), and
    // it is APPEND-ONLY: persisted colorIndex values point into it, so the original seven never move.
    func testPaletteClamps() {
        XCTAssertGreaterThanOrEqual(sprayRGB.count, 12)
        XCTAssertEqual(sprayRGB[0], SIMD3<Float>(0.95, 0.25, 0.25), "index 0 is forever red — persisted sprays depend on it")
        XCTAssertEqual(sprayRGB[6], SIMD3<Float>(0.96, 0.96, 0.96), "index 6 is forever white (package labels use it)")
        XCTAssertEqual(sprayRGBclamped(-5), sprayRGB.first)
        XCTAssertEqual(sprayRGBclamped(999), sprayRGB.last)
    }

    /// The palette NAMES (the SwiftUI-swatch + MCP-lookup SSOT) must stay index-aligned with the RGB
    /// SSOT — this parity assert is the guard that lets appending a colour touch only ONE place instead
    /// of three drift-prone arrays. Also pins the two indices persisted state + the MCP docs depend on.
    func testSprayNamesStayAlignedWithRGB() {
        XCTAssertEqual(sprayNames.count, sprayRGB.count, "every palette colour needs exactly one name (and vice-versa)")
        XCTAssertEqual(sprayNames[0], "red")
        XCTAssertEqual(sprayNames[6], "white")
        XCTAssertEqual(Set(sprayNames).count, sprayNames.count, "names are unique so the MCP name→index lookup is unambiguous")
    }

    func testLongLabelTextureGenerates() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        XCTAssertNotNil(cache.texture(text: "FOUND", colorIndex: 6))   // 5-char white package label
    }

    // The seeded paint must be byte-for-byte reproducible — otherwise the cache key would map to a
    // shifting image and live editing would flicker. Tested at the CGImage level (no GPU needed).
    func testSprayPaintIsPixelDeterministic() {
        guard let a = SprayTextureCache.renderImage(text: "RE", colorIndex: 0),
              let b = SprayTextureCache.renderImage(text: "RE", colorIndex: 0),
              let c = SprayTextureCache.renderImage(text: "RE", colorIndex: 1) else {
            return XCTFail("spray image should render")
        }
        XCTAssertEqual(pixels(a), pixels(b), "same text+color → identical pixels")
        XCTAssertNotEqual(pixels(a), pixels(c), "different color → different pixels")
    }

    // MARK: island-name captions (etched map lettering — a separate painter from the rattle-can spray)

    // Captions must fit real directory names (the spray's 5-char clip broke "patterns"/"deploying"),
    // stay deterministic (cache key → stable pixels), and render muted ≠ bright (the auto-vs-mine cue).
    func testCaptionPaintIsDeterministicAndStyled() {
        guard let a = SprayTextureCache.renderCaptionImage(text: "patterns", muted: true),
              let b = SprayTextureCache.renderCaptionImage(text: "patterns", muted: true),
              let bright = SprayTextureCache.renderCaptionImage(text: "patterns", muted: false) else {
            return XCTFail("caption image should render")
        }
        XCTAssertEqual(pixels(a), pixels(b), "same text+style → identical pixels")
        XCTAssertNotEqual(pixels(a), pixels(bright), "muted (auto-base) ink ≠ bright (user-named) ink")
    }

    func testCaptionHandlesLongAndEdgeNames() {
        XCTAssertNotNil(SprayTextureCache.renderCaptionImage(text: "message_operations", muted: true),
                        "a long directory name renders (clipped to 16, not the spray's 5)")
        XCTAssertNotNil(SprayTextureCache.renderCaptionImage(text: "·root", muted: true), "the cross-cutting ·root base renders")
        XCTAssertNil(SprayTextureCache.renderCaptionImage(text: "   ", muted: true), "whitespace-only → no decal")
    }

    func testCaptionTextureCachesPerStyle() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        let t = cache.captionTexture(text: "src", muted: true)
        XCTAssertNotNil(t)
        XCTAssertTrue(cache.captionTexture(text: "src", muted: true) === t, "same name+style hits the cache")
        XCTAssertFalse(cache.captionTexture(text: "src", muted: false) === t, "bright is its own cache entry")
    }

    // The atlas-label flip: with `flipped`, an ATLAS label (an island's name on the sea — muted or the person's
    // own) yaws exactly 180° in place to face the reader; a faceUp decal that isn't one is PAINT and must not move.
    func testAtlasLabelFlipYawsOnlyAtlasLabels() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        let atlas = PackageLabel(center: SIMD3<Float>(3, 0.04, 7), half: 2, text: "docs", faceUp: true, muted: false,
                                 owner: "base:docs", atlas: true)
        let user = PackageLabel(center: SIMD3<Float>(-4, 0.04, 1), half: 3, text: "mine", faceUp: true, muted: false)

        let plain = BoardViewport.packageDecals(from: [atlas, user], cache: cache, flipped: false)
        let turned = BoardViewport.packageDecals(from: [atlas, user], cache: cache, flipped: true)
        XCTAssertEqual(plain.count, 2); XCTAssertEqual(turned.count, 2)

        let expectedAtlas = translationMatrix(atlas.center)
                          * rotationMatrix(simd_quatf(angle: .pi, axis: SIMD3<Float>(0, 1, 0)))
                          * scaleMatrix(SIMD3<Float>(atlas.half, 1, atlas.half * SprayTextureCache.captionAspect))
        for c in 0..<4 {
            XCTAssertEqual(simd_distance(turned[0].model.columns.0, expectedAtlas.columns.0), 0, accuracy: 1e-5)
            XCTAssertEqual(simd_distance(turned[0].model[c], expectedAtlas[c]), 0, accuracy: 1e-5,
                           "the atlas label yaws exactly 180° in place (column \(c))")
            XCTAssertEqual(simd_distance(turned[1].model[c], plain[1].model[c]), 0, accuracy: 1e-5,
                           "paint that is not a map label never reorients (column \(c))")
        }
    }

    // QA3-06: a long name was fitted at a reference size and drawn smaller with the SAME letter spacing, so it grew
    // wider than its canvas and lost its first and last letters ("HUMAN UI SHELL" → "IUMAN UI SHELI").
    func testALongNameIsNeverClipped() {
        for name in ["HUMAN UI SHELL", "APP ORCHESTRATOR", "METAL RENDERER", "WWWWWWWWWWWWWWWW", "message_operations", "UI"] {
            guard let img = SprayTextureCache.renderCaptionImage(text: name, muted: false) else { return XCTFail(name) }
            let px = pixels(img), w = img.width, h = img.height
            func inkInColumns(_ cols: Range<Int>) -> Bool {
                for y in 0..<h { for x in cols where px[(y * w + x) * 4 + 3] > 0 { return true } }
                return false
            }
            XCTAssertFalse(inkInColumns(0..<8), "\(name): ink within 8 px of the left edge — clipped")
            XCTAssertFalse(inkInColumns((w - 8)..<w), "\(name): ink within 8 px of the right edge — clipped")
            XCTAssertTrue(inkInColumns(0..<w), "\(name): something is painted")
        }
    }

    func testTheCaptionCanvasIsShapedLikeALine() {
        guard let img = SprayTextureCache.renderCaptionImage(text: "domain", muted: true) else { return XCTFail() }
        XCTAssertEqual(img.width, SprayTextureCache.captionCanvas.width)
        XCTAssertEqual(img.height, SprayTextureCache.captionCanvas.height)
        XCTAssertEqual(SprayTextureCache.captionAspect, Float(img.height) / Float(img.width))
    }

    func testACaptionTextureCarriesMipmaps() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let t = try XCTUnwrap(SprayTextureCache(device: device).captionTexture(text: "Human UI Shell", muted: false))
        XCTAssertGreaterThan(t.mipmapLevelCount, 1, "seen small or at a grazing angle, a smaller copy is sampled — no jaggies")
    }

    private func pixels(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }
}
