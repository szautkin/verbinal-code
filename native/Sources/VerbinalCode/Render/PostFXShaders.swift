// Inline MSL for the post-process chain (fullscreen-triangle passes). Compiled at runtime by each
// pass, matching the project's existing inline-MSL convention (Shaders.swift / the overlay passes).
// The fullscreen-triangle vertex + the AgX tonemap composite, SSAO + its blur, and the bloom chain.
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

// AgX tonemap (Troy Sobotka's AgX, minimal fit). Replaces Narkowicz ACES, which over-saturated the
// scene's primaries and skewed hue toward white on bright pixels. AgX desaturates gracefully INTO the
// highlights and preserves hue under exposure — the premium/filmic look. agx() log-encodes + applies the
// sigmoid; agxEotf() returns to LINEAR display (the matrix inverse + 2.2), so the sRGB drawable's store
// encodes correctly and we do NOT pow again — matching the project's "composite outputs linear" rule.
inline float3 agxDefaultContrastApprox(float3 x) {
    float3 x2 = x * x; float3 x4 = x2 * x2;
    return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}
inline float3 agx(float3 val) {
    const float3x3 m = float3x3(0.842479062253094, 0.0423282422610123, 0.0423756549057051,
                                0.0784335999999992, 0.878468636469772, 0.0784336,
                                0.0792237451477643, 0.0791661274605434, 0.879142973793104);
    const float minEv = -12.47393, maxEv = 4.026069;
    val = m * val;
    val = clamp(log2(max(val, 1e-10)), minEv, maxEv);
    val = (val - minEv) / (maxEv - minEv);
    return agxDefaultContrastApprox(val);
}
inline float3 agxEotf(float3 val) {
    const float3x3 mInv = float3x3(1.19687900512017, -0.0528968517574562, -0.0529716355144438,
                                   -0.0980208811401368, 1.15190312990417, -0.0980434501171241,
                                   -0.0990297440797205, -0.0989611768448433, 1.15107367264116);
    return pow(max(mInv * val, 0.0), float3(2.2));   // → linear display; sRGB store re-encodes
}
// A gentle "punchy" look: a touch of saturation + slope so AgX's neutral base doesn't read flat.
inline float3 agxLook(float3 val) {
    float luma = dot(val, float3(0.2126, 0.7152, 0.0722));
    return luma + (val - luma) * 1.12;   // +12% saturation in the log domain (premium, controlled)
}

// params: x = exposure, y = bloom intensity, z = aspect (w/h)
fragment float4 composite_frag(FSOut in [[stage_in]],
                               texture2d<float> hdr [[texture(0)]],
                               texture2d<float> bloom [[texture(1)]],
                               constant float4& params [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = hdr.sample(s, in.uv).rgb + bloom.sample(s, in.uv).rgb * params.y;
    c *= params.x;   // exposure

    // AgX tonemap: log-encode → look → sigmoid → linear display. AgX handles colour/hue/highlight-rolloff,
    // so the old ACES-compensation hacks (the +10% sat + split-tone hue protection) are GONE — cleaner,
    // more premium "painted resin" colour for free.
    float3 m = agxEotf(agxLook(agx(c)));
    float l = dot(m, float3(0.2126, 0.7152, 0.0722));
    float hot = smoothstep(0.75, 1.0, l);   // hottest pixels (beacon cores) shrug off the vignette

    // Vignette — aspect-corrected (circular, not stretched), framing the diorama. Lifted at high luma.
    float2 vd = in.uv - 0.5; vd.x *= max(params.z, 1.0);
    float vig = mix(0.76, 1.0, smoothstep(0.95, 0.30, length(vd)));
    m *= mix(vig, 1.0, hot);

    // Triangular-PDF hash dither (~1 code) → kills 8-bit banding in the dark sky gradient.
    float d1 = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453);
    float d2 = fract(sin(dot(in.position.xy, float2(39.346, 11.135))) * 24634.6345);
    m += (d1 + d2 - 1.0) * (1.0 / 255.0);
    return float4(clamp(m, 0.0, 1.0), 1.0);
}

// ---- Bloom: soft-threshold the bright HDR (the dual-filter pyramid below does the spread) ----

fragment float4 bloom_threshold_frag(FSOut in [[stage_in]],
                                     texture2d<float> hdr [[texture(0)]],
                                     constant float4& params [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float3 c = hdr.sample(s, in.uv).rgb;
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    // Firefly CLAMP: cap the bloom source so a single very-bright pixel can't balloon through the mip chain
    // into a "sun blob". Structural — bounds the bloom regardless of what emits (devnion / beacon / beam).
    c = min(c, float3(1.6));
    return float4(c * smoothstep(params.x, params.x + params.y, luma), 1.0);  // x=threshold, y=knee
}

// ---- Dual-filter bloom (Jimenez / COD "Next-gen post"): 13-tap downsample, 9-tap tent upsample ----
// `texel` is 1/sourceSize. The downsample reads the SOURCE mip; the upsample reads the LOWER mip and is
// additively combined with the higher mip in the BloomPass (one-blend pipeline).

fragment float4 bloom_down13_frag(FSOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  constant float2& texel [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 a = tex.sample(s, uv + texel * float2(-2,-2)).rgb;
    float3 b = tex.sample(s, uv + texel * float2( 0,-2)).rgb;
    float3 c = tex.sample(s, uv + texel * float2( 2,-2)).rgb;
    float3 d = tex.sample(s, uv + texel * float2(-2, 0)).rgb;
    float3 e = tex.sample(s, uv).rgb;
    float3 f = tex.sample(s, uv + texel * float2( 2, 0)).rgb;
    float3 g = tex.sample(s, uv + texel * float2(-2, 2)).rgb;
    float3 h = tex.sample(s, uv + texel * float2( 0, 2)).rgb;
    float3 i = tex.sample(s, uv + texel * float2( 2, 2)).rgb;
    float3 j = tex.sample(s, uv + texel * float2(-1,-1)).rgb;
    float3 k = tex.sample(s, uv + texel * float2( 1,-1)).rgb;
    float3 l = tex.sample(s, uv + texel * float2(-1, 1)).rgb;
    float3 m = tex.sample(s, uv + texel * float2( 1, 1)).rgb;
    // weighted to avoid fireflies: inner 4 = 0.5, plus the 5 overlapping 3x3 boxes at 0.125 each
    float3 sum = (j + k + l + m) * 0.5 * 0.25;
    sum += (a + b + d + e) * 0.125 * 0.25;
    sum += (b + c + e + f) * 0.125 * 0.25;
    sum += (d + e + g + h) * 0.125 * 0.25;
    sum += (e + f + h + i) * 0.125 * 0.25;
    return float4(sum, 1.0);
}

fragment float4 bloom_up_tent_frag(FSOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   constant float2& texel [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float3 sum = tex.sample(s, uv + texel * float2(-1,-1)).rgb * 1.0;
    sum += tex.sample(s, uv + texel * float2( 0,-1)).rgb * 2.0;
    sum += tex.sample(s, uv + texel * float2( 1,-1)).rgb * 1.0;
    sum += tex.sample(s, uv + texel * float2(-1, 0)).rgb * 2.0;
    sum += tex.sample(s, uv).rgb * 4.0;
    sum += tex.sample(s, uv + texel * float2( 1, 0)).rgb * 2.0;
    sum += tex.sample(s, uv + texel * float2(-1, 1)).rgb * 1.0;
    sum += tex.sample(s, uv + texel * float2( 0, 1)).rgb * 2.0;
    sum += tex.sample(s, uv + texel * float2( 1, 1)).rgb * 1.0;
    return float4(sum * (1.0 / 16.0), 1.0);
}

// ---- SSAO (depth-only; view P/N reconstructed from the prepass depth) ----

struct SSAOUniforms {
    float4x4 proj;
    float4x4 invProj;
    float4 params;    // x=radius, y=bias, z=intensity, w=power
    float4 params2;   // x=screenW, y=screenH
};
static_assert(sizeof(SSAOUniforms) == \(MemoryLayout<SSAOPass.Uniforms>.stride), "SSAOUniforms vs SSAOPass.Uniforms layout drift");

inline float3 ssao_viewPos(float2 uv, float depth, float4x4 invProj) {
    float4 clip = float4(uv.x * 2.0 - 1.0, (1.0 - uv.y) * 2.0 - 1.0, depth, 1.0);
    float4 v = invProj * clip;
    return v.xyz / v.w;
}
inline float ssao_hash(float2 p) {
    return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
}

fragment float ssao_frag(FSOut in [[stage_in]],
                         depth2d<float> depthTex [[texture(0)]],
                         constant SSAOUniforms& u [[buffer(0)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float d = depthTex.sample(s, in.uv);
    if (d >= 1.0) return 1.0;                        // background → unoccluded
    float3 P = ssao_viewPos(in.uv, d, u.invProj);
    float2 texel = 1.0 / u.params2.xy;
    // Min-neighbor position reconstruction → faceted-but-halo-free normal at silhouettes.
    float3 Pr = ssao_viewPos(in.uv + float2(texel.x, 0), depthTex.sample(s, in.uv + float2(texel.x, 0)), u.invProj);
    float3 Pl = ssao_viewPos(in.uv - float2(texel.x, 0), depthTex.sample(s, in.uv - float2(texel.x, 0)), u.invProj);
    float3 Pu = ssao_viewPos(in.uv + float2(0, texel.y), depthTex.sample(s, in.uv + float2(0, texel.y)), u.invProj);
    float3 Pd = ssao_viewPos(in.uv - float2(0, texel.y), depthTex.sample(s, in.uv - float2(0, texel.y)), u.invProj);
    float3 ddx = (abs(Pr.z - P.z) < abs(P.z - Pl.z)) ? (Pr - P) : (P - Pl);
    float3 ddy = (abs(Pu.z - P.z) < abs(P.z - Pd.z)) ? (Pu - P) : (P - Pd);
    float3 N = normalize(cross(ddx, ddy));
    float radius = u.params.x, bias = u.params.y;
    float rnd = ssao_hash(in.position.xy) * 6.2831853;
    float3 up = abs(N.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 T = normalize(cross(up, N));
    float3 B = cross(N, T);
    const int K = 16;
    float occ = 0.0;
    for (int i = 0; i < K; i++) {
        float t = (float(i) + 0.5) / float(K);
        float ang = float(i) * 2.3999632 + rnd;       // golden-angle spiral
        float rr = sqrt(t);
        float3 hs = float3(rr * cos(ang), rr * sin(ang), sqrt(max(0.0, 1.0 - t)));  // cosine hemisphere
        float3 dir = T * hs.x + B * hs.y + N * hs.z;
        float3 sp = P + dir * radius * mix(0.1, 1.0, t * t);
        float4 clip = u.proj * float4(sp, 1.0);
        float2 suv = float2(clip.x / clip.w * 0.5 + 0.5, clip.y / clip.w * -0.5 + 0.5);
        if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0) continue;
        float3 surf = ssao_viewPos(suv, depthTex.sample(s, suv), u.invProj);
        float range = smoothstep(0.0, 1.0, radius / max(1e-4, abs(P.z - surf.z)));
        occ += (surf.z >= sp.z + bias ? 1.0 : 0.0) * range;
    }
    float ao = 1.0 - (occ / float(K)) * u.params.z;
    return pow(clamp(ao, 0.0, 1.0), u.params.w);
}

fragment float ssao_blur_frag(FSOut in [[stage_in]],
                              texture2d<float> aoTex [[texture(0)]],
                              constant float2& texel [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float sum = 0.0;
    for (int dy = -2; dy <= 2; dy++)
        for (int dx = -2; dx <= 2; dx++)
            sum += aoTex.sample(s, in.uv + float2(dx, dy) * texel).r;
    return sum / 25.0;
}


// ---- Tilt-shift depth of field (rides the shared fullscreen vertex + ssao_viewPos) ----

struct DoFUniforms { float4x4 invProj; float4 params; float4 params2; };
static_assert(sizeof(DoFUniforms) == \(MemoryLayout<DoFPass.Uniforms>.stride), "DoFUniforms vs DoFPass.Uniforms layout drift");

fragment float4 dof_frag(FSOut in [[stage_in]],
                         texture2d<float> hdr [[texture(0)]],
                         depth2d<float> depthTex [[texture(1)]],
                         constant DoFUniforms& u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    constexpr sampler ds(filter::nearest, address::clamp_to_edge);
    float depth = depthTex.sample(ds, in.uv);
    // positive distance from the camera (RH looks down -z) — the SSAO reconstruction, negated z.
    float dist = (depth >= 1.0) ? 1e6 : -ssao_viewPos(in.uv, depth, u.invProj).z;
    float coc = saturate(abs(dist - u.params.x) / max(u.params.y, 1e-3));
    float radius = coc * u.params.z;
    if (radius < 0.6) return float4(hdr.sample(s, in.uv).rgb, 1.0);           // in focus → sharp
    float2 texel = 1.0 / max(u.params2.xy, float2(1.0));
    float rnd = fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    const int K = 24;
    float3 sum = hdr.sample(s, in.uv).rgb; float wsum = 1.0;
    for (int i = 0; i < K; i++) {
        float t = (float(i) + 0.5) / float(K);
        float ang = float(i) * 2.3999632 + rnd;                              // golden-angle disk
        float2 suv = in.uv + float2(cos(ang), sin(ang)) * sqrt(t) * radius * texel;
        float sd = depthTex.sample(ds, suv);
        float sdist = (sd >= 1.0) ? 1e6 : -ssao_viewPos(suv, sd, u.invProj).z;
        float scoc = saturate(abs(sdist - u.params.x) / max(u.params.y, 1e-3));
        float w = max(scoc, 0.04);             // a blurred tap contributes; a sharp foreground tap barely bleeds
        sum += hdr.sample(s, suv).rgb * w; wsum += w;
    }
    return float4(sum / wsum, 1.0);
}
"""
