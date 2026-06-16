import XCTest
import simd
@testable import VerbinalCode

// Guards the CPU/GPU struct layouts: the MSL `Instance`/`Uniforms` structs in Shaders.swift
// are hand-mirrored, so a Swift-side field change must keep these offsets/strides exact or
// instances/uniforms misalign and the board renders garbage.
final class GPULayoutTests: XCTestCase {

    func testGPUInstanceLayout() {
        XCTAssertEqual(MemoryLayout<GPUInstance>.stride, 112, "Instance stride must match MSL (7×16)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.color) ?? -1, 64, "color must stay at 64 (writeColor patches there)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.id) ?? -1, 80)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.flags) ?? -1, 84, "flags must stay at 84 (writeFlag pokes there)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.fade) ?? -1, 88)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.roughness) ?? -1, 92)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.metalness) ?? -1, 96)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.appearDelay) ?? -1, 100)
    }

    func testGPUUniformsLayout() {
        // viewProj(64) + lightDir(16) + cameraPos(16) + lightViewProj(64) + 5×float4(80)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.stride, 240)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightDir) ?? -1, 64)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.cameraPos) ?? -1, 80)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightViewProj) ?? -1, 96)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.skyColor) ?? -1, 160)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.groundColor) ?? -1, 176)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightColor) ?? -1, 192)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.params0) ?? -1, 208)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.params1) ?? -1, 224)
    }

    // The mesh vertex buffer feeds MSL `VertexIn { float3 position; float3 normal; }` — float3 is
    // 16-byte aligned, so position@0, normal@16, stride 32.
    func testGPUVertexLayout() {
        XCTAssertEqual(MemoryLayout<GPUVertex>.stride, 32)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.position) ?? -1, 0)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.normal) ?? -1, 16)
    }
}
