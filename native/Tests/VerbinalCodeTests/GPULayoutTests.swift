import XCTest
import simd
@testable import VerbinalCode

// Guards the CPU/GPU struct layouts: the MSL `Instance`/`Uniforms` structs in Shaders.swift
// are hand-mirrored, so a Swift-side field change must keep these offsets/strides exact or
// instances/uniforms misalign and the board renders garbage.
final class GPULayoutTests: XCTestCase {

    func testGPUInstanceLayout() {
        XCTAssertEqual(MemoryLayout<GPUInstance>.stride, 96, "Instance stride must match MSL")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.color) ?? -1, 64, "color must stay at 64 (writeColor patches there)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.id) ?? -1, 80)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.flags) ?? -1, 84)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.fade) ?? -1, 88)
    }

    func testGPUUniformsLayout() {
        // viewProj(64) + lightDir(16) + cameraPos(16)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.stride, 96)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightDir) ?? -1, 64)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.cameraPos) ?? -1, 80)
    }

    // The mesh vertex buffer feeds MSL `VertexIn { float3 position; float3 normal; }` — float3 is
    // 16-byte aligned, so position@0, normal@16, stride 32.
    func testGPUVertexLayout() {
        XCTAssertEqual(MemoryLayout<GPUVertex>.stride, 32)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.position) ?? -1, 0)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.normal) ?? -1, 16)
    }
}
