// N0: the MSL source is compiled at runtime (MetalContext) to keep the build
// free of metallib resource-bundling concerns. Migrate to a .metal file + precompiled
// default.metallib once the shader set grows (see native/02-metal-renderer.md).
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

constant float SHADOW_SIZE = 2048.0;

struct VertexIn { float3 position; float3 normal; };
struct Instance { float4x4 model; float4 color; uint id; uint flags; float fade;
                  float roughness; float metalness; float appearDelay; float pad0; float pad1; };
// Full mirror of GPUUniforms (overlays read a prefix of the same buffer).
struct Uniforms {
    float4x4 viewProj;
    float4 lightDir;       // xyz = direction the key light travels
    float4 cameraPos;
    float4x4 lightViewProj;
    float4 skyColor;       // hemispheric ambient — up
    float4 groundColor;    // hemispheric ambient — down
    float4 lightColor;     // rgb + intensity(w)
    float4 params0;        // x=time, y=shadowBias, z=shadowTexelWorld, w=exposure
    float4 params1;        // x=hdrW, y=hdrH, z=riseHeight, w=riseDuration
};

struct VOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normalWS;
    float4 color;
    uint flags [[flat]];
};

// PCF shadow: 1.0 lit → 0.0 fully shadowed. Normal-offset + a small compare bias kill acne; samples
// outside the light frustum are treated as lit (clamp_to_edge + the explicit range check).
static inline float shadowFactor(float3 worldPos, float3 N, constant Uniforms& u, depth2d<float> shadowMap) {
    float4 lp = u.lightViewProj * float4(worldPos + N * 0.03, 1.0);
    float3 ndc = lp.xyz / lp.w;
    float2 uv = float2(ndc.x * 0.5 + 0.5, ndc.y * -0.5 + 0.5);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || ndc.z > 1.0) return 1.0;
    constexpr sampler ss(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float bias = u.params0.y;
    float texel = 1.0 / SHADOW_SIZE;
    float sum = 0.0;
    for (int dy = -1; dy <= 1; dy++)
        for (int dx = -1; dx <= 1; dx++)
            sum += shadowMap.sample_compare(ss, uv + float2(dx, dy) * texel, ndc.z - bias);
    return sum / 9.0;
}

vertex VOut vmain(uint vid [[vertex_id]],
                  uint iid [[instance_id]],
                  device const VertexIn* verts   [[buffer(0)]],
                  device const Instance* insts   [[buffer(1)]],
                  constant Uniforms& u           [[buffer(2)]])
{
    VertexIn v = verts[vid];
    Instance inst = insts[iid];
    float4 worldPos = inst.model * float4(v.position, 1.0);
    float3 nWS = normalize((inst.model * float4(v.normal, 0.0)).xyz);

    VOut o;
    o.position = u.viewProj * worldPos;
    o.worldPos = worldPos.xyz;
    o.normalWS = nWS;
    o.color = inst.color;
    o.flags = inst.flags;
    return o;
}

// Depth-only pass from the light's POV (shadow map). No fragment, no color attachment.
vertex float4 shadow_vertex(uint vid [[vertex_id]],
                            uint iid [[instance_id]],
                            device const VertexIn* verts [[buffer(0)]],
                            device const Instance* insts [[buffer(1)]],
                            constant Uniforms& u         [[buffer(2)]])
{
    float4 worldPos = insts[iid].model * float4(verts[vid].position, 1.0);
    return u.lightViewProj * worldPos;
}

// Depth prepass from the camera (single-sample) — feeds SSAO. No fragment, no color.
vertex float4 prepass_vertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             device const VertexIn* verts [[buffer(0)]],
                             device const Instance* insts [[buffer(1)]],
                             constant Uniforms& u         [[buffer(2)]])
{
    float4 worldPos = insts[iid].model * float4(verts[vid].position, 1.0);
    return u.viewProj * worldPos;
}

fragment float4 fmain(VOut in [[stage_in]],
                      constant Uniforms& u [[buffer(2)]],
                      depth2d<float> shadowMap [[texture(0)]],
                      texture2d<float> aoTex [[texture(1)]])
{
    // Authored colors are sRGB-display values; work in linear light, the composite re-encodes sRGB.
    float3 albedo = pow(max(in.color.rgb, 0.0), 2.2);
    float3 L = normalize(-u.lightDir.xyz);
    float3 N = normalize(in.normalWS);
    float ndl = max(dot(N, L), 0.0);
    float shadow = shadowFactor(in.worldPos, N, u, shadowMap);
    // Screen-space AO modulates ONLY the ambient term (per-pixel; UV from the HDR target size).
    constexpr sampler aoSamp(filter::linear, address::clamp_to_edge);
    float ao = aoTex.sample(aoSamp, in.position.xy / max(u.params1.xy, float2(1.0))).r;
    float ambient = 0.28;
    float shade = ambient * ao + (1.0 - ambient) * ndl * shadow;
    float3 rgb = albedo * shade;
    if ((in.flags & 1u) != 0u) {
        rgb += albedo * 0.5 + 0.12;   // double-click glow: brighten, keep the hue
    }
    return float4(rgb, in.color.a);
}
"""
