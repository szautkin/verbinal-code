import XCTest
import simd
@testable import VerbinalCode

/// Sanity checks for the hand-written procedural meshes. The design mandates
/// winding/normal correctness and the unit convention (footprint in xz, height
/// y ∈ [0, 1]). These checks catch index-out-of-range, degenerate normals, and
/// vertices escaping the unit height band.
final class GeometryTests: XCTestCase {

    /// Runs the full battery of mesh invariants for one named shape.
    private func assertMeshValid(_ name: String,
                                 vertices: [GPUVertex],
                                 indices: [UInt16],
                                 file: StaticString = #filePath,
                                 line: UInt = #line) {
        XCTAssertFalse(vertices.isEmpty, "\(name): vertices must be non-empty", file: file, line: line)
        XCTAssertFalse(indices.isEmpty, "\(name): indices must be non-empty", file: file, line: line)

        // Indices form whole triangles.
        XCTAssertEqual(indices.count % 3, 0,
                       "\(name): index count must be a multiple of 3", file: file, line: line)

        // Every index references a real vertex.
        let count = vertices.count
        for index in indices {
            XCTAssertLessThan(Int(index), count,
                              "\(name): index \(index) out of range (\(count) vertices)",
                              file: file, line: line)
        }

        for (i, vertex) in vertices.enumerated() {
            // Unit height convention: y within [0, 1] (small epsilon for float error).
            XCTAssertGreaterThanOrEqual(vertex.position.y, -0.001,
                                        "\(name): vertex \(i) y below 0", file: file, line: line)
            XCTAssertLessThanOrEqual(vertex.position.y, 1.001,
                                     "\(name): vertex \(i) y above 1", file: file, line: line)

            // Normals must be finite.
            let n = vertex.normal
            XCTAssertTrue(n.x.isFinite && n.y.isFinite && n.z.isFinite,
                          "\(name): vertex \(i) has non-finite normal \(n)", file: file, line: line)

            let length = simd_length(n)
            if length == 0 {
                // An exactly-zero normal is a bug, not something to skip silently.
                XCTFail("\(name): vertex \(i) has a zero-length normal", file: file, line: line)
            } else {
                XCTAssertEqual(length, 1.0, accuracy: 0.05,
                               "\(name): vertex \(i) normal not unit length (\(length))",
                               file: file, line: line)
            }
        }
    }

    func testCylinder() {
        let mesh = ShapeMesh.cylinder(segments: 24)
        assertMeshValid("cylinder", vertices: mesh.vertices, indices: mesh.indices)
        // 2 side rings (segments+1=25 each) + 2 caps (center + 25-vert ring) = 102 verts.
        XCTAssertEqual(mesh.vertices.count, 2 * 25 + 2 * 26, "cylinder verts (102)")
        // side stitch 24*6 + 2 caps of 24 tris*3 = 288.
        XCTAssertEqual(mesh.indices.count, 24 * 6 + 2 * (24 * 3), "cylinder indices (288)")
    }

    func testFrustum() {
        let mesh = ShapeMesh.frustum(segments: 24)
        assertMeshValid("frustum", vertices: mesh.vertices, indices: mesh.indices)
        // Same topology as the cylinder: 2 side rings + 2 caps.
        XCTAssertEqual(mesh.vertices.count, 2 * 25 + 2 * 26, "frustum verts (102)")
        XCTAssertEqual(mesh.indices.count, 24 * 6 + 2 * (24 * 3), "frustum indices (288)")
    }

    func testCapsule() {
        let mesh = ShapeMesh.capsule(segments: 16)
        assertMeshValid("capsule", vertices: mesh.vertices, indices: mesh.indices)
        // 2 hemispheres (7 rings*17) + cylindrical middle (2*17); no caps (closed by the hemispheres).
        XCTAssertEqual(mesh.vertices.count, 2 * (7 * 17) + 2 * 17, "capsule verts (272)")
        // hemi stitches 2*(6*16*6) + middle 1*(16*6) = 1248.
        XCTAssertEqual(mesh.indices.count, 2 * (6 * 16 * 6) + (16 * 6), "capsule indices (1248)")
    }

    func testCappedPrism() {
        let mesh = ShapeMesh.cappedPrism()
        assertMeshValid("cappedPrism", vertices: mesh.vertices, indices: mesh.indices)
        // 5 body faces (top omitted, hidden under the cap) *4 verts + 4 pyramidal cap faces *3 verts.
        XCTAssertEqual(mesh.vertices.count, 5 * 4 + 4 * 3, "cappedPrism verts (32)")
        XCTAssertEqual(mesh.indices.count, 5 * 6 + 4 * 3, "cappedPrism indices (42)")
    }

    // The box is the highest-traffic mesh (both .prism and .panel map to it: every function glyph,
    // file slab, and file stripe), yet was the only one untested.
    func testBox() {
        let mesh = BoxMesh.make()
        assertMeshValid("box", vertices: mesh.vertices, indices: mesh.indices)
        // Chamfered: 6 inset face quads + 12 edge bevels + 8 corner facets, flat-shaded.
        XCTAssertEqual(mesh.vertices.count, 6 * 4 + 12 * 4 + 8 * 3, "chamfered box verts (96)")
        XCTAssertEqual(mesh.indices.count, 6 * 6 + 12 * 6 + 8 * 3, "chamfered box indices (132)")
    }
}
