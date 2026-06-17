import XCTest
import simd
@testable import VerbinalCode

final class BoardLegendTests: XCTestCase {

    func testCodableRoundTrip() throws {
        var l = BoardLegend.default
        l.categories[.function] = PrimitiveStyle(shape: .cylinder, color: SIMD3(0.2, 0.5, 0.9), roughness: 0.3, metalness: 0.8, heightScale: 1.5)
        l.categories[.package] = PrimitiveStyle(metalness: 0.6)
        l.promotedDirs = ["src", "app/core"]
        l.instanceOverrides["fn#1"] = PrimitiveStyle(color: SIMD3(1, 0, 0))
        let data = try JSONEncoder().encode(l)
        let back = try JSONDecoder().decode(BoardLegend.self, from: data)
        XCTAssertEqual(l, back, "legend must round-trip through JSON (per-repo persistence)")
    }

    func testResolverPrecedence() {
        var l = BoardLegend.default
        let builtinColor = SIMD3<Float>(0.4, 0.7, 0.5)

        // Empty legend → built-in everything.
        let bi = l.resolve(.function, id: "fn#1", builtinShape: .prism, builtinColor: builtinColor)
        XCTAssertEqual(bi.shape, .prism)
        XCTAssertEqual(bi.color, builtinColor)
        XCTAssertEqual(bi.roughness, BoardLegend.builtinMaterial(.function).roughness)

        // Category overrides built-in; unset fields still fall through.
        l.categories[.function] = PrimitiveStyle(shape: .cylinder, roughness: 0.2)
        let cat = l.resolve(.function, id: "fn#1", builtinShape: .prism, builtinColor: builtinColor)
        XCTAssertEqual(cat.shape, .cylinder)
        XCTAssertEqual(cat.roughness, 0.2)
        XCTAssertEqual(cat.color, builtinColor, "color not set → built-in")

        // Instance override beats category; its unset fields fall back to category.
        l.instanceOverrides["fn#1"] = PrimitiveStyle(shape: .capsule, color: SIMD3(1, 0, 0))
        let ov = l.resolve(.function, id: "fn#1", builtinShape: .prism, builtinColor: builtinColor)
        XCTAssertEqual(ov.shape, .capsule)
        XCTAssertEqual(ov.color, SIMD3(1, 0, 0))
        XCTAssertEqual(ov.roughness, 0.2, "roughness unset on the override → from category")

        // A different id is unaffected by the override.
        let other = l.resolve(.function, id: "fn#2", builtinShape: .prism, builtinColor: builtinColor)
        XCTAssertEqual(other.shape, .cylinder)
    }

    func testDefaultLegendReproducesBuiltins() {
        // The default legend must not change shape/color — only supply built-in materials.
        let r = BoardLegend.default.resolve(.file, id: "a/b.swift", builtinShape: .panel, builtinColor: SIMD3(0.1, 0.2, 0.3))
        XCTAssertEqual(r.shape, .panel)
        XCTAssertEqual(r.color, SIMD3(0.1, 0.2, 0.3))
        XCTAssertEqual(r.heightScale, 1.0)
    }
}
