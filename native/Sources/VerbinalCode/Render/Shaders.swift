// N0: the MSL source is compiled at runtime (MetalContext) to keep the build
// free of metallib resource-bundling concerns. Migrate to a .metal file + precompiled
// default.metallib once the shader set grows (see native/02-metal-renderer.md).
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexIn { float3 position; float3 normal; };
struct Instance { float4x4 model; float4 color; uint id; uint flags; float fade;
                  float roughness; float metalness; float appearDelay; float pad0; float pad1; };
struct Uniforms { float4x4 viewProj; float4 lightDir; };

struct VOut {
    float4 position [[position]];
    float3 normalWS;
    float4 color;
    uint flags [[flat]];
};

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
    o.normalWS = nWS;
    o.color = inst.color;
    o.flags = inst.flags;
    return o;
}

fragment float4 fmain(VOut in [[stage_in]],
                      constant Uniforms& u [[buffer(2)]])
{
    float3 L = normalize(-u.lightDir.xyz);
    float3 N = normalize(in.normalWS);
    float ndl = max(dot(N, L), 0.0);
    float ambient = 0.28;
    float shade = ambient + (1.0 - ambient) * ndl;
    float3 rgb = in.color.rgb * shade;
    if ((in.flags & 1u) != 0u) {
        rgb += in.color.rgb * 0.5 + 0.12;   // double-click glow: brighten, keep the hue
    }
    return float4(rgb, in.color.a);
}
"""
