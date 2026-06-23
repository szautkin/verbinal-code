// N0: the MSL source is compiled at runtime (MetalContext) to keep the build
// free of metallib resource-bundling concerns. Migrate to a .metal file + precompiled
// default.metallib once the shader set grows (see native/02-metal-renderer.md).
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

constant float SHADOW_SIZE = \(Float(RenderConfig.shadowSize));   // SSOT: RenderConfig.shadowSize (no magic 2048)
constant float PI = 3.14159265358979;

// 12-tap Poisson disk — rotated per fragment for soft, dither-free shadow penumbrae.
constant float2 POISSON12[12] = {
    float2(-0.326, -0.406), float2(-0.840, -0.074), float2(-0.696,  0.457),
    float2(-0.203,  0.621), float2( 0.962, -0.195), float2( 0.473, -0.480),
    float2( 0.519,  0.767), float2( 0.185, -0.893), float2( 0.507,  0.064),
    float2( 0.896,  0.412), float2(-0.322, -0.933), float2(-0.792, -0.598)
};

struct VertexIn { float3 position; float3 normal; };
struct Instance { float4x4 model; float4 color; uint id; uint flags; float fade;
                  float roughness; float metalness; float appearDelay; float emissive; float pad1; };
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
    float4 skyZenith;      // atmosphere (appended) — sky gradient top
    float4 skyHorizon;     // sky gradient horizon band
    float4 skyGround;      // sky gradient bottom
    float4 fogColor;       // rgb + w = fog density
    float4 fogParams;      // x = start dist, y = max fog
    float4 fillLightDir;   // 3-point lighting (appended): direction the cool fill travels
    float4 fillLightColor; // rgb + intensity(w) — shadowless diffuse fill
    float4 rimParams;      // rgb + w = rim (fresnel back-glow) intensity
    float4 focusRect;      // selected plate footprint (minX,minZ,maxX,maxZ); params0.w = focusDim
    float4 appearance;     // user appearance: x = clearcoat sheen, y = ambient scale, z/w spare
};
// SSOT enforcement: these MSL structs are hand-mirrors of the Swift types; if either drifts, the shader
// fails to COMPILE (a hard build error) instead of silently rendering wrong. Sizes interpolated from Swift.
static_assert(sizeof(Instance) == \(MemoryLayout<GPUInstance>.stride), "Instance vs GPUInstance layout drift");
static_assert(sizeof(Uniforms) == \(MemoryLayout<GPUUniforms>.stride), "Uniforms vs GPUUniforms layout drift");

// Plate focus: fragments OUTSIDE the selected plate's footprint desaturate + darken by focusDim (animated
// 0→1 on select, →0 on deselect) — a smooth dim-fade of the unselected plates. No-op when focusDim≈0.
static inline float3 applyFocusDim(float3 rgb, float3 worldPos, constant Uniforms& u) {
    float dim = u.params0.w;
    if (dim <= 0.001) return rgb;
    float4 r = u.focusRect;
    bool inFocus = worldPos.x >= r.x && worldPos.x <= r.z && worldPos.z >= r.y && worldPos.z <= r.w;
    if (inFocus) return rgb;
    float g = (rgb.x + rgb.y + rgb.z) / 3.0;
    float3 muted = (float3(g) + (rgb - float3(g)) * 0.7) * 0.82;   // gentle: unselected plates stay clearly visible
    return mix(rgb, muted, dim);
}

// Fill + rim: a cool shadowless diffuse fill so key-shadow sides aren't crushed, plus a fresnel
// back-glow that lifts silhouette edges off the dark sky — the studio 3-point look.
static inline float3 fillAndRim(float3 albedo, float3 N, float ndv, float metalness, constant Uniforms& u) {
    float3 Lf = normalize(-u.fillLightDir.xyz);
    float3 fillRad = pow(max(u.fillLightColor.rgb, 0.0), 2.2) * u.fillLightColor.w;
    float3 fill = albedo * (1.0 / PI) * max(dot(N, Lf), 0.0) * fillRad * (1.0 - metalness);
    float3 rim = pow(max(u.rimParams.rgb, 0.0), 2.2) * (pow(1.0 - ndv, 3.5) * u.rimParams.w * (1.0 - metalness));
    return fill + rim;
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
    return mix(rgb, pow(max(u.fogColor.rgb, 0.0), 2.2), fog);
}

struct VOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normalWS;
    float4 color;
    float roughness [[flat]];
    float metalness [[flat]];
    float reveal [[flat]];
    float emissive [[flat]];
    float boxTint [[flat]];   // per-instance value variation (hash of the box centre) — breaks the flat-Lego look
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
    // Rotated 12-tap Poisson disk → soft penumbra; per-fragment rotation turns banding into fine noise.
    float ang = fract(sin(dot(worldPos.xz, float2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    float2 rc = float2(cos(ang), sin(ang));
    float sum = 0.0;
    for (int i = 0; i < 12; i++) {
        float2 p = POISSON12[i];
        float2 o = float2(p.x * rc.x - p.y * rc.y, p.x * rc.y + p.y * rc.x) * (texel * 1.8);
        sum += shadowMap.sample_compare(ss, uv + o, ndc.z - bias);
    }
    return sum / 12.0;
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
    o.emissive = inst.emissive;
    o.boxTint = hash13(inst.model.columns[3].xyz);   // stable per-instance value (box world centre)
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
    // Reflection pass (params0.z=1): drop geometry below the mirror plane — underground packages/basements
    // sit at y<0 and must NOT appear flipped-up in the floor reflection. in.worldPos is the un-mirrored
    // world position (the mirror lives only in viewProj), so this is the true-world test.
    bool reflPass = u.params0.z > 0.5;
    if (reflPass && in.worldPos.y < -0.01) discard_fragment();

    // Authored colors are sRGB-display values; work in linear light, the composite re-encodes sRGB.
    float3 albedo = pow(max(in.color.rgb, 0.0), 2.2);
    float roughness = clamp(in.roughness, 0.045, 1.0);
    float metalness = clamp(in.metalness, 0.0, 1.0);

    float3 N = normalize(in.normalWS);
    // Procedural micro-detail (no UVs): worldPos value-noise grain in roughness + a large-scale tone
    // mottle break the flat-plastic look; up-facing faces catch a touch more sky (a subtle form cue).
    // Sample at the SETTLED position (add back the reveal rise) so the grain doesn't crawl while rising in.
    float3 detailPos = float3(in.worldPos.x, in.worldPos.y + (1.0 - in.reveal) * u.params1.z, in.worldPos.z);
    float grain = vnoise(detailPos * 3.5);
    float mottle = vnoise(detailPos * 0.7);
    roughness = clamp(roughness + (grain - 0.5) * 0.18, 0.045, 1.0);
    albedo *= 1.0 + (mottle - 0.5) * 0.16;
    albedo *= mix(0.93, 1.06, N.y * 0.5 + 0.5);
    // Kill the flat-Lego / untextured-primitive tell: pull ~16% saturation out (AAA reserves full
    // saturation for emissives, so the boxes read as painted resin, not raw primaries), vary each box's
    // value by a per-instance hash, and darken the chamfer bevels so edges read as defined seams.
    float aLuma = dot(albedo, float3(0.2126, 0.7152, 0.0722));
    albedo = mix(float3(aLuma), albedo, 0.84);
    albedo *= mix(0.82, 1.14, in.boxTint);
    float edge = 1.0 - max(max(abs(N.x), abs(N.y)), abs(N.z));   // 0 on faces → ~0.3 on bevels/corners
    albedo *= 1.0 - edge * 0.32;

    // Geometric specular AA (Kaplanyan): widen roughness by the screen-space normal variance so the tight
    // clearcoat / GGX lobes don't shimmer or crawl on the hard cube edges — the aliasing 4× MSAA can't fix.
    float3 dNx = dfdx(N), dNy = dfdy(N);
    float specAA = min(0.20, max(dot(dNx, dNx), dot(dNy, dNy)) * 0.5);
    roughness = clamp(sqrt(roughness * roughness + specAA), 0.045, 1.0);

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
    // Multiscatter energy compensation (Fdez-Agüera): single-scatter GGX loses energy to masking at high
    // roughness, so rough metals/dielectrics render too dark. Add back the multi-bounce lobe.
    float Ess = 1.0 - 0.33 * roughness;
    spec *= 1.0 + F0 * (1.0 / max(Ess, 0.25) - 1.0);
    // Clearcoat: a thin smooth dielectric layer over the base → a wet specular hotspot (the "premium
    // product" cue). Kelemen-Szirmay-Kalos visibility BOUNDS the lobe — a raw NDF spikes to thousands of
    // radiance (firefly + MSAA aliasing + bloom blowout); a ~0.13 roughness widens it so the hotspot is a
    // visible streak across a face, not a sub-pixel glint. specAA widens it further so it never aliases.
    float ccA = 0.13 * 0.13 + specAA;
    float ccA2 = ccA * ccA;
    float ccDen = ndh * ndh * (ccA2 - 1.0) + 1.0;
    float ccD = ccA2 / (PI * ccDen * ccDen);
    float ccVis = 0.25 / max(vdh * vdh, 1e-3);                  // Kelemen visibility (replaces G/(4·ndv·ndl))
    float ccF = 0.04 + 0.96 * pow(1.0 - vdh, 5.0);
    spec += min(ccD * ccVis * ccF, 10.0) * u.appearance.x;     // clearcoat sheen — user "Material finish" (matte→glossy)
    float3 kd = (1.0 - F) * (1.0 - metalness);
    float3 diffuse = kd * albedo / PI;

    float shadow = shadowFactor(in.worldPos, N, u, shadowMap);
    shadow = mix(0.25, 1.0, shadow);   // a REAL low shadow gives form (a cool fill, not black, keeps it readable)
    float3 lightRad = pow(u.lightColor.rgb, 2.2) * u.lightColor.w;
    float3 direct = (diffuse + spec) * ndl * shadow * lightRad;

    // Ambient: hemispheric sky/ground + a cheap fresnel sky-reflection ("satin IBL"). AO darkens it.
    // The screen-space AO buffer is main-target-sized; in the low-res reflection pass that UV is wrong, so
    // skip AO there (the reflection is heavily blurred/dimmed anyway — neutral ambient is correct).
    constexpr sampler aoSamp(filter::linear, address::clamp_to_edge);
    float ao = reflPass ? 1.0 : aoTex.sample(aoSamp, in.position.xy / max(u.params1.xy, float2(1.0))).r;
    ao = mix(1.0, ao, 0.9);   // AO at near-full strength → real contact darkening seats the boxes (the "form" win)
    float3 sky = pow(u.skyColor.rgb, 2.2);
    float3 ground = pow(u.groundColor.rgb, 2.2);
    float3 ambColor = mix(ground, sky, N.y * 0.5 + 0.5);
    float3 ambDiffuse = albedo * ambColor * (1.0 - metalness) * ao;
    float3 R = reflect(-V, N);
    // Horizon occlusion (Frostbite): a grazing reflection that points into the surface shouldn't pick up
    // sky — kills the fake skylight on under-edges / cavity faces that flattens the key's shaping.
    float horizon = saturate(1.0 + dot(R, N)); horizon *= horizon;
    float3 skyRefl = mix(ground, sky, R.y * 0.5 + 0.5) * (1.3 - 0.8 * roughness) * horizon;
    float3 Fr = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - ndv, 5.0);
    float3 ambient = (ambDiffuse + skyRefl * Fr * ao) * u.appearance.y;   // user ambient trim

    float3 rgb = ambient + direct + fillAndRim(albedo, N, ndv, metalness, u);
    float e = in.emissive / (1.0 + in.emissive * 0.45) * u.appearance.z;   // soft knee × user glow level (0 = no glow)
    rgb += mix(albedo, float3(1.0), 0.28) * e;             // beacon: hot core + colored halo (bounded)
    rgb = applyFocusDim(rgb, in.worldPos, u);              // smooth dim of the unselected plates
    if ((in.flags & 1u) != 0u) {
        rgb += albedo * 0.6 + 0.12;   // double-click glow: brighten, keep the hue
    }
    rgb = applyFog(rgb, in.worldPos, u);                      // atmospheric perspective
    rgb = mix(pow(max(u.skyGround.rgb, 0.0), 2.2), rgb, in.reveal);   // fade in toward the sky bottom (linearized)
    return float4(rgb, in.color.a);
}

// ===== "Little developer" minifigs — animated, emissive-screen, alpha-faded =====

struct PersonVertexIn { float3 position; float3 normal; float part; };
struct PersonInstance {
    float4x4 model;          // ground placement, faces the file, base scale (~0.4u)
    float4 skin; float4 cloth; float4 glow;
    float age; float phase; float lifetime; float seed;
    float gait; float walkPhase; float pad0; float pad1;
};
static_assert(sizeof(PersonInstance) == \(MemoryLayout<PersonInstance>.stride), "PersonInstance layout drift");
static_assert(sizeof(PersonVertexIn) == \(MemoryLayout<PersonVertex>.stride), "PersonVertex layout drift");
struct PVOut {
    float4 position [[position]];
    float3 worldPos;
    float3 normalWS;
    float3 albedo;
    float roughness [[flat]];
    float metalness [[flat]];
    float3 emissive   [[flat]];
    float3 screenGlow [[flat]];   // the laptop colour — also a soft fill on the dev's front (face/hands)
    float alpha       [[flat]];
};

static inline float3 rotY(float3 p, float a) { float c = cos(a), s = sin(a); return float3(c * p.x + s * p.z, p.y, -s * p.x + c * p.z); }
static inline float easeOutBack(float x) { const float c1 = 1.70158, c3 = c1 + 1.0; float m = x - 1.0; return 1.0 + c3 * m * m * m + c1 * m * m; }

// Shared animation so the main pass and the shadow pass pose the figure identically (matching shadows).
// Returns animated world position + world normal + the entrance/exit alpha.
static inline void personAnim(PersonVertexIn v, PersonInstance inst,
                              thread float4& worldPos, thread float3& worldN, thread float& alpha) {
    int pid = int(round(v.part));
    float age = inst.age;
    float t = age + inst.phase;
    float g = clamp(inst.gait, 0.0, 1.0);   // 0 idle/typing → 1 walking
    float idle = 1.0 - g;
    float3 p = v.position;
    float3 n = v.normal;

    if (pid == 2 || pid == 3) p.y += idle * 0.012 * sin(t * 9.0 + (pid == 2 ? 0.0 : PI));  // hands tap (typing, damped when walking)
    if (pid == 0 || pid == 7) p.y += 0.010 * sin(t * 2.0);                                 // head/glasses bob

    // Walk cycle: the two legs swing fore-aft about the hip, out of phase (told apart by x-sign).
    if (pid == 4 && g > 0.001) {
        float side = (v.position.x < 0.0) ? 0.0 : PI;
        float swing = g * 0.5 * sin(inst.walkPhase + side);
        float hipY = 0.34, dy = p.y - hipY, c = cos(swing), s2 = sin(swing);
        p.y = hipY + dy * c - p.z * s2;
        p.z = dy * s2 + p.z * c;
    }

    float sway = (idle * 0.045 + g * 0.018) * sin(t * 1.5);   // gentle sway (damped while walking)
    p = rotY(p, sway);
    n = rotY(n, sway);

    float appear = clamp(age / 0.4, 0.0, 1.0);
    float s = (age < 0.4) ? easeOutBack(appear) : 1.0;     // elastic pop-in
    float exitT = clamp((age - inst.lifetime) / 0.8, 0.0, 1.0);
    s *= (1.0 - 0.12 * exitT);                              // slight shrink while leaving
    p *= s;

    worldPos = inst.model * float4(p, 1.0);
    worldPos.y += exitT * 0.28;                            // drift up while dissolving
    worldPos.y += g * 0.012 * abs(sin(inst.walkPhase));   // step-bob while walking
    worldN = normalize((inst.model * float4(n, 0.0)).xyz);
    alpha = clamp(age / 0.15, 0.0, 1.0) * (1.0 - exitT);    // quick fade-in, fade-out on exit
}

vertex PVOut person_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           device const PersonVertexIn* verts [[buffer(0)]],
                           device const PersonInstance* insts [[buffer(1)]],
                           constant Uniforms& u               [[buffer(2)]])
{
    PersonVertexIn v = verts[vid];
    PersonInstance inst = insts[iid];
    float4 worldPos; float3 worldN; float alpha;
    personAnim(v, inst, worldPos, worldN, alpha);

    int pid = int(round(v.part));
    float3 albedo; float rough; float metal; float3 emissive = float3(0.0);
    if (pid == 0 || pid == 2 || pid == 3)      { albedo = inst.skin.rgb;          rough = 0.70; metal = 0.0; }   // head + hands
    else if (pid == 1 || pid == 4)             { albedo = inst.cloth.rgb;         rough = 0.85; metal = 0.0; }   // hoodie + legs
    else if (pid == 7)                         { albedo = float3(0.04,0.04,0.06); rough = 0.25; metal = 0.2; }   // glasses
    else if (pid == 5)                         { albedo = float3(0.62,0.64,0.68); rough = 0.32; metal = 0.75; }  // laptop lid
    else                                       { albedo = float3(0.02,0.03,0.04); rough = 0.20; metal = 0.0; emissive = inst.glow.rgb; } // screen

    PVOut o;
    o.position = u.viewProj * worldPos;
    o.worldPos = worldPos.xyz;
    o.normalWS = worldN;
    o.albedo = albedo;
    o.roughness = rough;
    o.metalness = metal;
    o.emissive = emissive;
    o.screenGlow = inst.glow.rgb;
    o.alpha = alpha;
    return o;
}

vertex float4 person_shadow_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   device const PersonVertexIn* verts [[buffer(0)]],
                                   device const PersonInstance* insts [[buffer(1)]],
                                   constant Uniforms& u               [[buffer(2)]])
{
    float4 worldPos; float3 worldN; float alpha;
    personAnim(verts[vid], insts[iid], worldPos, worldN, alpha);
    return u.lightViewProj * worldPos;
}

fragment float4 person_fragment(PVOut in [[stage_in]],
                                constant Uniforms& u [[buffer(2)]],
                                depth2d<float> shadowMap [[texture(0)]])
{
    float3 albedo = pow(max(in.albedo, 0.0), 2.2);
    float roughness = clamp(in.roughness, 0.045, 1.0);
    float metalness = clamp(in.metalness, 0.0, 1.0);

    float3 N = normalize(in.normalWS);
    float3 V = normalize(u.cameraPos.xyz - in.worldPos);
    float3 L = normalize(-u.lightDir.xyz);
    float3 H = normalize(L + V);
    float ndl = max(dot(N, L), 0.0), ndv = max(dot(N, V), 1e-4), ndh = max(dot(N, H), 0.0), vdh = max(dot(V, H), 0.0);

    float3 F0 = mix(float3(0.04), albedo, metalness);
    float a = roughness * roughness, a2 = a * a;
    float dn = ndh * ndh * (a2 - 1.0) + 1.0;
    float D = a2 / (PI * dn * dn);
    float kg = (roughness + 1.0); kg = kg * kg / 8.0;
    float G = (ndv / (ndv * (1.0 - kg) + kg)) * (ndl / (ndl * (1.0 - kg) + kg));
    float3 F = F0 + (1.0 - F0) * pow(1.0 - vdh, 5.0);
    float3 spec = (D * G * F) / max(4.0 * ndv * ndl, 1e-4);
    float3 diffuse = (1.0 - F) * (1.0 - metalness) * albedo / PI;

    float shadow = shadowFactor(in.worldPos, N, u, shadowMap);
    shadow = mix(0.25, 1.0, shadow);   // a REAL low shadow gives form (a cool fill, not black, keeps it readable)
    float3 lightRad = pow(u.lightColor.rgb, 2.2) * u.lightColor.w;
    float3 direct = (diffuse + spec) * ndl * shadow * lightRad;

    float3 sky = pow(u.skyColor.rgb, 2.2), ground = pow(u.groundColor.rgb, 2.2);
    float3 ambDiffuse = albedo * mix(ground, sky, N.y * 0.5 + 0.5) * (1.0 - metalness);
    float3 R = reflect(-V, N);
    float3 skyRefl = mix(ground, sky, R.y * 0.5 + 0.5) * (1.3 - 0.8 * roughness);
    float3 Fr = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - ndv, 5.0);
    float3 ambient = ambDiffuse + skyRefl * Fr;

    // The laptop throws a soft tinted glow onto whatever faces it — the dev's front (face, chest, hands)
    // catches a little screen-light, the "coder lit by their monitor" detail.
    float3 fill = in.screenGlow * 0.085 * saturate(N.z);
    float3 pe = in.emissive / (1.0 + in.emissive * 0.6) * u.appearance.z;   // soft-knee + user glow level → no sun-blob
    float3 rgb = ambient + direct + pe + fill + fillAndRim(albedo, N, ndv, metalness, u);
    rgb = applyFog(rgb, in.worldPos, u);                  // atmospheric perspective
    return float4(rgb, in.alpha);
}
"""
