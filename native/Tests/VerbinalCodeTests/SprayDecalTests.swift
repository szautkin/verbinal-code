import XCTest
import Metal
import simd
@testable import VerbinalCode

// Exercises the GPU spray path that the default (sprayless) app run never touches: the
// decal pipeline must compile, and the Core Graphics → MTLTexture generator must produce a
// correctly-sized, cached texture.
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

    // The shared palette must clamp out-of-range indices (the texture generator indexes it raw).
    func testPaletteClamps() {
        XCTAssertEqual(sprayRGB.count, 7)
        XCTAssertEqual(sprayRGBclamped(-5), sprayRGB.first)
        XCTAssertEqual(sprayRGBclamped(999), sprayRGB.last)
    }

    // Package name decals abbreviate long names: whole when ≤5, else initials from
    // camelCase/separator segments, else a clip — always ≤5 chars, uppercased.
    func testAbbreviatePackage() {
        XCTAssertEqual(Glossary.abbreviatePackage("UIKit"), "UIKIT")        // ≤5 whole
        XCTAssertEqual(Glossary.abbreviatePackage("Foundation"), "FOUND")  // single run → clip
        XCTAssertEqual(Glossary.abbreviatePackage("SwiftUI"), "SUI")       // camelCase initials
        XCTAssertEqual(Glossary.abbreviatePackage("react-dom"), "RD")      // separator initials
        XCTAssertTrue(Glossary.abbreviatePackage("a-very-long-package-name").count <= 5)
    }

    func testLongLabelTextureGenerates() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = SprayTextureCache(device: device)
        XCTAssertNotNil(cache.texture(text: "FOUND", colorIndex: 6))   // 5-char white package label
    }
}
