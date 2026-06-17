// N0: the MSL source is compiled at runtime (MetalContext) to keep the build
// free of metallib resource-bundling concerns. Migrate to a .metal file + precompiled
// default.metallib once the shader set grows (see native/02-metal-renderer.md).
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

constant float SHADOW_SIZE = 2048.0;
constant float PI = 3.14159265358979;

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
    float roughness [[flat]];
    float metalness [[flat]];
    float reveal [[flat]];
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

    // Assemble-in reveal: rise from below the table + fade in (params0.x=time, params1.z=riseHeight,
    // params1.w=duration), cascading by per-instance appearDelay.
    float rt = clamp((u.params0.x - inst.appearDelay) / max(0.001, u.params1.w), 0.0, 1.0);
    float reveal = rt * rt * (3.0 - 2.0 * rt);
    worldPos.y -= (1.0 - reveal) * u.params1.z;

    VOut o;
    o.position = u.viewProj * worldPos;
    o.worldPos = worldPos.xyz;
    o.normalWS = nWS;
    o.color = inst.color;
    o.roughness = inst.roughness;
    o.metalness = inst.metalness;
    o.reveal = reveal;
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
    float roughness = clamp(in.roughness, 0.045, 1.0);
    float metalness = clamp(in.metalness, 0.0, 1.0);

    float3 N = normalize(in.normalWS);
    float3 V = normalize(u.cameraPos.xyz - in.worldPos);
    float3 L = normalize(-u.lightDir.xyz);
    float3 H = normalize(L + V);
    float ndl = max(dot(N, L), 0.0);
    float ndv = max(dot(N, V), 1e-4);
    float ndh = max(dot(N, H), 0.0);
    float vdh = max(dot(V, H), 0.0);

    float3 F0 = mix(float3(0.04), albedo, metalness);

    // Cook-Torrance GGX specular.
    float a = roughness * roughness, a2 = a * a;
    float dn = ndh * ndh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI * dn * dn);
    float kg = (roughness + 1.0); kg = kg * kg / 8.0;
    float G = (ndv / (ndv * (1.0 - kg) + kg)) * (ndl / (ndl * (1.0 - kg) + kg));
    float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    float3 spec = (D * G * F) / max(4.0 * ndv * ndl, 1e-4);
    float3 kd = (1.0 - F) * (1.0 - metalness);
    float3 diffuse = kd * albedo / PI;

    float shadow = shadowFactor(in.worldPos, N, u, shadowMap);
    float3 lightRad = pow(u.lightColor.rgb, 2.2) * u.lightColor.w;
    float3 direct = (diffuse + spec) * ndl * shadow * lightRad;

    // Ambient: hemispheric sky/ground + a cheap fresnel sky-reflection ("satin IBL"). AO darkens it.
    constexpr sampler aoSamp(filter::linear, address::clamp_to_edge);
    float ao = aoTex.sample(aoSamp, in.position.xy / max(u.params1.xy, float2(1.0))).r;
    float3 sky = pow(u.skyColor.rgb, 2.2);
    float3 ground = pow(u.groundColor.rgb, 2.2);
    float3 ambColor = mix(ground, sky, N.y * 0.5 + 0.5);
    float3 ambDiffuse = albedo * ambColor * (1.0 - metalness) * ao;
    float3 R = reflect(-V, N);
    float3 skyRefl = mix(ground, sky, R.y * 0.5 + 0.5) * (1.3 - 0.8 * roughness);
    float3 Fr = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - ndv, 5.0);
    float3 ambient = ambDiffuse + skyRefl * Fr * ao;

    float3 rgb = ambient + direct;
    if ((in.flags & 1u) != 0u) {
        rgb += albedo * 0.6 + 0.12;   // double-click glow: brighten, keep the hue
    }
    rgb = mix(float3(0.012, 0.015, 0.025), rgb, in.reveal);   // fade in (toward the HDR clear color)
    return float4(rgb, in.color.a);
}
"""
