// Inline MSL for the post-process chain (fullscreen-triangle passes). Compiled at runtime by each
// pass, matching the project's existing inline-MSL convention (Shaders.swift / the overlay passes).
// A2 ships the fullscreen-triangle vertex + the ACES tonemap composite. SSAO/blur/bloom land later.
let postFXShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct FSOut { float4 position [[position]]; float2 uv; };

// Single oversized triangle covering the viewport — no vertex buffer (3 verts by id).
vertex FSOut fullscreen_vtx(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));   // (0,0) (2,0) (0,2)
    FSOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);   // flip v: Metal NDC is y-up, texture v is y-down
    return o;
}

// ACES filmic tonemap (Narkowicz fit). Input: linear HDR. Output: linear display [0,1]; the sRGB
// drawable encodes gamma on store, so do NOT pow here.
inline float3 aces(float3 x) {
    const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

// params: x = exposure
fragment float4 composite_frag(FSOut in [[stage_in]],
                               texture2d<float> hdr [[texture(0)]],
                               constant float4& params [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = hdr.sample(s, in.uv).rgb * params.x;   // exposure
    return float4(aces(c), 1.0);
}
"""
