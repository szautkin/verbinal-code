import simd

// CPU-side mirrors of the MSL structs in Shaders.swift. Layouts must match exactly.
// SIMD3<Float> has stride 16 (matching MSL float3); float4x4 is 64B; float4 is 16B.
struct GPUVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
}

struct GPUInstance {
    var model: simd_float4x4
    var color: SIMD4<Float>
    var id: UInt32 = 0          // pick id — reserved for GPU-ID picking (M2)
    var flags: UInt32 = 0       // selected / draft bits — Renderer.writeFlag pokes byte offset 84
    var fade: Float = 1         // reserved: ghost / fog opacity
    // Material + reveal (appended; flags MUST stay at offset 84 so the in-place glow poke is unmoved).
    var roughness: Float = 0.6  // PBR roughness (matte-resin default); was the old alignment `pad`
    var metalness: Float = 0.0  // PBR metalness (0 = dielectric)
    var appearDelay: Float = 0  // seconds before this instance rises in during the assemble-in reveal
    var pad0: Float = 0
    var pad1: Float = 0         // → stride 112 (7×16), matches MSL `Instance`
}

struct GPUUniforms {
    var viewProj: simd_float4x4
    var lightDir: SIMD4<Float>    // xyz = direction the key light travels; w unused
    var cameraPos: SIMD4<Float>   // xyz = camera world pos (EdgePass billboard + PBR view vector)
    // Appended fields — overlays read only the leading prefix, so growing this is safe. Defaults keep
    // the existing Renderer call site compiling until each pass populates them.
    var lightViewProj: simd_float4x4 = matrix_identity_float4x4   // directional-light shadow matrix (PCF)
    var skyColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)         // hemispheric ambient — up
    var groundColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)      // hemispheric ambient — down
    var lightColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)       // rgb + intensity in w
    var params0: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)          // x=time, y=shadowBias, z=shadowTexelWorld, w=exposure
    var params1: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)          // x=hdrW, y=hdrH, z=riseHeight, w=riseDuration
}
