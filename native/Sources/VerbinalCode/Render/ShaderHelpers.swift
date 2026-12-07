import Metal

/// Shared MSL fragment helpers, concatenated after `sharedUniformsMSL` into the passes that need them (was
/// duplicated verbatim across Shaders.swift + BaseplatePass.swift — a silent-drift landmine). Requires
/// `Uniforms` already in scope, i.e. concatenate `sharedUniformsMSL` BEFORE this. `RenderConfig.shadowSize`
/// is the SSOT for the shadow-map resolution. `PI` lives here as the single definition (Shaders' GGX/fill
/// rely on it). These are all `static inline`, so a pass that pulls the block in but doesn't call a given
/// helper dead-strips it at no cost.
let sharedHelpersMSL = """
constant float PI = 3.14159265358979;

// 12-tap Poisson disk — rotated per fragment for soft, dither-free shadow penumbrae.
constant float2 POISSON12[12] = {
    float2(-0.326, -0.406), float2(-0.840, -0.074), float2(-0.696,  0.457),
    float2(-0.203,  0.621), float2( 0.962, -0.195), float2( 0.473, -0.480),
    float2( 0.519,  0.767), float2( 0.185, -0.893), float2( 0.507,  0.064),
    float2( 0.896,  0.412), float2(-0.322, -0.933), float2(-0.792, -0.598)
};

// Rotated 12-tap Poisson PCF core. `surfaceOffset` is added to worldPos before projection (a normal-offset
// for solids, a fixed +y for the ground) to kill acne; `radius` scales the disk in texels (the genuine
// per-surface penumbra width — now a parameter, not a fork). The per-fragment rotation reads the UN-offset
// worldPos.xz so it matches both former call sites byte-for-byte. 1.0 lit → 0.0 shadowed; outside the light
// frustum is treated as lit (clamp_to_edge + the explicit range check).
static inline float pcfShadow(float3 worldPos, float3 surfaceOffset, constant Uniforms& u, depth2d<float> shadowMap, float radius) {
    float4 lp = u.lightViewProj * float4(worldPos + surfaceOffset, 1.0);
    float3 ndc = lp.xyz / lp.w;
    float2 uv = float2(ndc.x * 0.5 + 0.5, ndc.y * -0.5 + 0.5);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || ndc.z > 1.0) return 1.0;
    constexpr sampler ss(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float bias = u.params0.y;
    float texel = 1.0 / \(Float(RenderConfig.shadowSize));
    float ang = fract(sin(dot(worldPos.xz, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    float2 rc = float2(cos(ang), sin(ang));
    float sum = 0.0;
    for (int i = 0; i < 12; i++) {
        float2 p = POISSON12[i];
        float2 o = float2(p.x * rc.x - p.y * rc.y, p.x * rc.y + p.y * rc.x) * (texel * radius);
        sum += shadowMap.sample_compare(ss, uv + o, ndc.z - bias);
    }
    return sum / 12.0;
}

// Cheap 3D value noise (hash-based) for UV-free procedural surface micro-detail.
static inline float hash13(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}
static inline float vnoise(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash13(i), n100 = hash13(i + float3(1,0,0));
    float n010 = hash13(i + float3(0,1,0)), n110 = hash13(i + float3(1,1,0));
    float n001 = hash13(i + float3(0,0,1)), n101 = hash13(i + float3(1,0,1));
    float n011 = hash13(i + float3(0,1,1)), n111 = hash13(i + float3(1,1,1));
    float nx00 = mix(n000, n100, f.x), nx10 = mix(n010, n110, f.x);
    float nx01 = mix(n001, n101, f.x), nx11 = mix(n011, n111, f.x);
    return mix(mix(nx00, nx10, f.y), mix(nx01, nx11, f.y), f.z);
}

// Atmospheric perspective as HEIGHT haze: it settles low (ground / underground) and clears toward the
// surface + sky. Camera-independent, so it reads the same under ortho or perspective at any zoom — unlike
// camera-distance fog, which washes a far ortho framing uniformly.
//   fogParams.x = haze-top height (0 fog above it) · fogParams.y = density per unit below · fogColor.w = max fog
static inline float3 applyFog(float3 rgb, float3 worldPos, constant Uniforms& u) {
    float fog = clamp((u.fogParams.x - worldPos.y) * u.fogParams.y, 0.0, u.fogColor.w);
    return mix(rgb, u.fogColor.rgb, fog);   // fogColor arrives LINEAR (CPU pows once)
}

// Fill + rim: a cool shadowless diffuse fill so key-shadow sides aren't crushed, plus a fresnel
// back-glow that lifts silhouette edges off the dark sky — the studio 3-point look.
static inline float3 fillAndRim(float3 albedo, float3 N, float ndv, float metalness, constant Uniforms& u) {
    float3 Lf = normalize(-u.fillLightDir.xyz);
    float3 fillRad = u.fillLightColor.rgb * u.fillLightColor.w;   // linear
    float3 fill = albedo * (1.0 / PI) * max(dot(N, Lf), 0.0) * fillRad * (1.0 - metalness);
    float3 rim = u.rimParams.rgb * (pow(1.0 - ndv, 3.5) * u.rimParams.w * (1.0 - metalness));
    return fill + rim;
}

// Cook-Torrance GGX single-scatter specular lobe — THE shared BRDF core (solids' fmain + the
// devnions' person_fragment carried byte-identical copies). Expression order preserved exactly.
// `F` is returned via out-param — both callers reuse the Fresnel term for their diffuse weight.
static inline float3 ggxSpec(float3 F0, float roughness, float ndl, float ndv, float ndh, float vdh,
                             thread float3& F) {
    float a = roughness * roughness, a2 = a * a;
    float dn = ndh * ndh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI * dn * dn);
    float kg = (roughness + 1.0); kg = kg * kg / 8.0;
    float G = (ndv / (ndv * (1.0 - kg) + kg)) * (ndl / (ndl * (1.0 - kg) + kg));
    F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    return (D * G * F) / max(4.0 * ndv * ndl, 1e-4);
}

// Unit-quad corner decode for a 4-vertex `.triangleStrip` — Z-order (±1, ±1):
//   0:(-1,-1), 1:(+1,-1), 2:(-1,+1), 3:(+1,+1)
// Emits two disjoint triangles sharing the diagonal (v1, v2) and covering [-1, +1]² with zero overlap
// (perimeter order 0→1→2→3 would fold into a bowtie/double-pyramid in a triangle strip!).
static inline float2 quadCorner(uint vid) {
    return float2((vid & 1u) != 0u ? 1.0 : -1.0, (vid >= 2u) ? 1.0 : -1.0);
}

// Camera-facing billboard basis: the screen-aligned right/up for a quad anchored at `center`, returned via
// out-params. `camPos` = u.cameraPos.xyz. Includes the abs(fwd.y)<0.99 degenerate guard — an overhead
// camera makes cross((0,1,0), fwd) collapse to 0 → a normalize NaN → a screen-spanning shard; fall back to
// +Z there. Shared by DecalPass / PlateGlowPass / DustPass.
// NOTE: EdgePass is deliberately NOT routed through this — it builds a RIBBON basis from the segment
// direction (cross(dir, toCam), degenerate fallback (1,0,0) pivoting on `dir`), which is different math;
// unifying it here would change its output. Leave it be.
static inline void billboardCorner(float3 center, float3 camPos, thread float3& right, thread float3& up) {
    float3 fwd = normalize(camPos - center);
    float3 up0 = abs(fwd.y) < 0.99 ? float3(0,1,0) : float3(0,0,1);
    right = normalize(cross(up0, fwd));
    up = cross(fwd, right);
}
"""
