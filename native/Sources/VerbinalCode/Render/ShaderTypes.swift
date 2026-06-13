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
}

struct GPUUniforms {
    var viewProj: simd_float4x4
    var lightDir: SIMD4<Float>    // xyz used; w padding
    var cameraPos: SIMD4<Float>   // xyz = camera world pos (for the EdgePass ribbon billboard)
}
