import XCTest
import simd
@testable import VerbinalCode

/// The shape-grammar lexicon meshes: each generator must produce valid, in-convention geometry — triangle
/// indices in range, unit normals (PBR shading depends on them), and within the unit slot (footprint
/// x,z ∈ ~[-0.5,0.5], height y ∈ ~[0,1]) so the per-instance scale places them correctly.
final class ShapeMeshTests: XCTestCase {
    private func validate(_ name: String, _ mesh: (vertices: [GPUVertex], indices: [UInt16])) {
        XCTAssertFalse(mesh.vertices.isEmpty, "\(name): has vertices")
        XCTAssertFalse(mesh.indices.isEmpty, "\(name): has indices")
        XCTAssertEqual(mesh.indices.count % 3, 0, "\(name): indices form whole triangles")
        let n = mesh.vertices.count
        for i in mesh.indices { XCTAssertLessThan(Int(i), n, "\(name): every index is in range") }
        for (k, v) in mesh.vertices.enumerated() {
            XCTAssertTrue(v.position.x.isFinite && v.position.y.isFinite && v.position.z.isFinite,
                          "\(name): finite position[\(k)]")
            XCTAssertLessThanOrEqual(abs(v.position.x), 0.6, "\(name): x within footprint")
            XCTAssertLessThanOrEqual(abs(v.position.z), 0.6, "\(name): z within footprint")
            XCTAssertGreaterThanOrEqual(v.position.y, -0.06, "\(name): y ≥ 0 (sits on ground)")
            XCTAssertLessThanOrEqual(v.position.y, 1.06, "\(name): y ≤ 1 (unit height)")
            XCTAssertEqual(simd_length(v.normal), 1.0, accuracy: 0.02, "\(name): unit normal[\(k)]")
        }
    }

    func testNewLexiconShapesGenerateValidGeometry() {
        validate("sphere", ShapeMesh.sphere())
        validate("octahedron", ShapeMesh.octahedron())
        validate("icosahedron", ShapeMesh.icosahedron())
        validate("cone", ShapeMesh.cone())
        validate("pyramid", ShapeMesh.pyramid())
        validate("torus", ShapeMesh.torus())
        validate("strata", ShapeMesh.strata())
        validate("spikedSphere", ShapeMesh.spikedSphere())
        validate("shard", ShapeMesh.shard())
    }

    /// The legend picker renders one row per case via `.label`, so every case must carry a non-empty one.
    func testEveryShapeClassHasALabel() {
        for s in ShapeClass.allCases { XCTAssertFalse(s.label.isEmpty, "\(s) needs a label") }
        XCTAssertEqual(Set(ShapeClass.allCases.map(\.label)).count, ShapeClass.allCases.count, "labels are distinct")
    }

    /// New cases are APPENDED, so the original six keep their persisted Int raw values (legend back-compat).
    func testOriginalRawValuesAreStable() {
        XCTAssertEqual(ShapeClass.prism.rawValue, 0)
        XCTAssertEqual(ShapeClass.capsule.rawValue, 5)
        XCTAssertEqual(ShapeClass.sphere.rawValue, 6, "the lexicon is appended after the original six")
        XCTAssertEqual(ShapeClass.octagon.rawValue, 15, "octagon (the persisted default base) stays last — new cases append after it, never before")
    }
}
