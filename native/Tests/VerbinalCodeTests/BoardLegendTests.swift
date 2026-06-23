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

    // Functions layer four tiers: instance override > construct role > kind > .function category > built-in.
    func testResolveFunctionLayering() {
        var l = BoardLegend()
        l.categories[.function] = PrimitiveStyle(shape: .cylinder)
        l.functionKindStyles[.event] = PrimitiveStyle(shape: .sphere, color: SIMD3(1, 0, 0))
        l.constructStyles[.handler] = PrimitiveStyle(shape: .cone)              // shape only, no color
        l.instanceOverrides["f#h#0"] = PrimitiveStyle(shape: .torus)

        func shape(_ id: String?, _ k: FunctionKind, _ c: Construct?) -> ShapeClass {
            l.resolveFunction(id: id, kind: k, construct: c, builtinShape: .prism, builtinColor: .zero).shape
        }
        XCTAssertEqual(shape("f#h#0", .event, .handler), .torus, "instance override wins")
        XCTAssertEqual(shape("x", .event, .handler), .cone, "construct role beats kind + category")
        XCTAssertEqual(shape("x", .event, .plain), .sphere, "no construct tier when unclassified → kind wins")
        XCTAssertEqual(shape("x", .pure, .plain), .cylinder, "no kind style → .function category")
        XCTAssertEqual(shape("x", .pure, nil), .cylinder, "nil construct also falls to category")
        XCTAssertEqual(BoardLegend().resolveFunction(id: nil, kind: .pure, construct: nil,
                                                     builtinShape: .icosahedron, builtinColor: .zero).shape, .icosahedron,
                       "empty legend → built-in")
        // A construct with no color falls through to the kind's color.
        XCTAssertEqual(l.resolveFunction(id: "x", kind: .event, construct: .handler,
                                         builtinShape: .prism, builtinColor: .zero).color, SIMD3(1, 0, 0),
                       "construct has no color → kind color")
    }

    // The per-type maps persist, and a legacy legend (without them) still decodes — keeping its other fields.
    func testFunctionTypeStylesPersistAndMigrate() throws {
        var l = BoardLegend()
        l.functionKindStyles[.event] = PrimitiveStyle(shape: .sphere, color: SIMD3(1, 0.2, 0.1))
        l.constructStyles[.reducer] = PrimitiveStyle(shape: .octahedron)
        let back = try JSONDecoder().decode(BoardLegend.self, from: JSONEncoder().encode(l))
        XCTAssertEqual(back.functionKindStyles[.event]?.shape, .sphere)
        XCTAssertEqual(back.constructStyles[.reducer]?.shape, .octahedron)

        let legacy = #"{"promotedDirs":["src"]}"#   // a pre-feature legend: no per-type maps
        let migrated = try JSONDecoder().decode(BoardLegend.self, from: Data(legacy.utf8))
        XCTAssertEqual(migrated.promotedDirs, ["src"], "old fields survive the tolerant decode")
        XCTAssertTrue(migrated.functionKindStyles.isEmpty)
        XCTAssertTrue(migrated.constructStyles.isEmpty)
    }

    // The kind style actually reaches the rendered board: an event normally draws as its kind glyph; assign
    // the event KIND a sphere and it renders as a sphere.
    func testFunctionKindStyleAppliesOnBoard() {
        let repo = RepoModel(root: "/r", files: [FileEntry(path: "ui/a.ts", loc: 20, bytes: 200)])
        let fn = FunctionSymbol(name: "onClick", filePath: "ui/a.ts", startLine: 1, endLine: 6,
                                kind: .event, isAsync: false, isExported: true)
        func liveShapes(_ legend: BoardLegend) -> Set<ShapeClass> {
            let board = BoardScene.build(repo: repo, functionsByFile: ["ui/a.ts": [fn]], importsByFile: [:],
                                         callEdges: [], externalRefs: [], legend: legend, mode: .function)
            return Set(board.instancesByClass.filter { !$0.value.isEmpty }.keys)
        }
        XCTAssertFalse(liveShapes(.default).contains(.sphere), "an event defaults to its kind glyph, not a sphere")
        var styled = BoardLegend(); styled.functionKindStyles[.event] = PrimitiveStyle(shape: .sphere)
        XCTAssertTrue(liveShapes(styled).contains(.sphere), "assigning the event KIND a sphere reaches the board")
    }
}
