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
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.island) ?? -1, 80, "the island index the dissect stage is compared against")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.flags) ?? -1, 84, "flags must stay at 84 (writeFlag pokes there)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.git) ?? -1, 88, "git must stay at 88 (setGitCodes pokes there)")
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.roughness) ?? -1, 92)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.metalness) ?? -1, 96)
        XCTAssertEqual(MemoryLayout<GPUInstance>.offset(of: \.appearDelay) ?? -1, 100)
    }

    func testGPUUniformsLayout() {
        // base 240 + atmosphere 5×float4(80) + 3-point lighting 3×float4(48) + focusRect 1×float4(16) + appearance 1×float4(16)
        // + git glow 4×float4(64)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.stride, 512)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitUnstaged) ?? -1, 400)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitStaged) ?? -1, 416)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitUntracked) ?? -1, 432)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitParams) ?? -1, 448)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.spotlight) ?? -1, 464)   // B3, appended
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.gitSkipped) ?? -1, 480)  // QA2-06, appended
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lod) ?? -1, 496)         // speck scale, appended
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.focusRect) ?? -1, 368)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.appearance) ?? -1, 384)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightDir) ?? -1, 64)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.cameraPos) ?? -1, 80)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightViewProj) ?? -1, 96)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.skyColor) ?? -1, 160)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.groundColor) ?? -1, 176)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.lightColor) ?? -1, 192)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.params0) ?? -1, 208)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.params1) ?? -1, 224)
        // Appended atmosphere block (the MSL Uniforms / SkyPass U structs mirror these offsets).
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.skyZenith) ?? -1, 240)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.skyHorizon) ?? -1, 256)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.skyGround) ?? -1, 272)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.fogColor) ?? -1, 288)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.fogParams) ?? -1, 304)
        // 3-point lighting block — `fillAndRim` in Shaders.swift reads these; a reorder here corrupts fill/rim.
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.fillLightDir) ?? -1, 320)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.fillLightColor) ?? -1, 336)
        XCTAssertEqual(MemoryLayout<GPUUniforms>.offset(of: \.rimParams) ?? -1, 352)
    }

    // PersonInstance/PersonVertex mirror MSL structs in Shaders.swift; the pad fields exist only to hit
    // these strides, so they're the most fragile and were previously untested.
    func testPersonLayout() {
        XCTAssertEqual(MemoryLayout<PersonInstance>.stride, 144, "PersonInstance stride must match MSL (9×16)")
        XCTAssertEqual(MemoryLayout<PersonInstance>.offset(of: \.skin) ?? -1, 64)
        XCTAssertEqual(MemoryLayout<PersonInstance>.offset(of: \.cloth) ?? -1, 80)
        XCTAssertEqual(MemoryLayout<PersonInstance>.offset(of: \.glow) ?? -1, 96)
        XCTAssertEqual(MemoryLayout<PersonInstance>.offset(of: \.gait) ?? -1, 128)
        XCTAssertEqual(MemoryLayout<PersonInstance>.offset(of: \.walkPhase) ?? -1, 132)
        XCTAssertEqual(MemoryLayout<PersonVertex>.stride, 48, "PersonVertex stride must match MSL (3×16)")
        XCTAssertEqual(MemoryLayout<PersonVertex>.offset(of: \.part) ?? -1, 32)
    }

    // The mesh vertex buffer feeds MSL `VertexIn { float3 position; float3 normal; }` — float3 is
    // 16-byte aligned, so position@0, normal@16, stride 32.
    func testGPUVertexLayout() {
        XCTAssertEqual(MemoryLayout<GPUVertex>.stride, 32)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.position) ?? -1, 0)
        XCTAssertEqual(MemoryLayout<GPUVertex>.offset(of: \.normal) ?? -1, 16)
    }
}
