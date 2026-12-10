// N0: the MSL source is compiled at runtime (MetalContext) to keep the build
// free of metallib resource-bundling concerns. Migrate to a .metal file + precompiled
// default.metallib once the shader set grows (see native/02-metal-renderer.md).
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexIn { float3 position; float3 normal; };
static_assert(sizeof(VertexIn) == \(MemoryLayout<GPUVertex>.stride), "VertexIn vs GPUVertex layout drift");
struct Instance { float4x4 model; float4 color; uint island; uint flags; float git;
                  float roughness; float metalness; float appearDelay; float emissive; float chroma; };
\(sharedUniformsMSL)
\(sharedHelpersMSL)   // PI, POISSON12, pcfShadow, hash13/vnoise, applyFog, fillAndRim (shared SSOT)
// Instance is scene-only (overlays don't read it); the shared Uniforms def above carries its own assert.
static_assert(sizeof(Instance) == \(MemoryLayout<GPUInstance>.stride), "Instance vs GPUInstance layout drift");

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
    float chroma [[flat]];    // 1 = a colour the person chose: it keeps its saturation (QA-05)
    float git [[flat]];       // the working-tree change it carries (GIT-02): 1 unstaged · 2 staged · 3 partly · 4 new
    uint flags [[flat]];
};

// Solid PCF shadow: the shared rotated-Poisson core with the solids' normal-offset (N*0.03) and disk radius
// (1.8) — kept EXACTLY as before, now expressed as the per-surface args to pcfShadow (ShaderHelpers).
static inline float shadowFactor(float3 worldPos, float3 N, constant Uniforms& u, depth2d<float> shadowMap) {
    return pcfShadow(worldPos, N * 0.03, u, shadowMap, 1.8);
}

// Shading level of detail: the pipeline that draws the FAR lists (buildings a few pixels across, and the floor
// reflection) is this same shader specialised with kFarShading — what a pixel-sized face cannot show is skipped: the
// fine roughness grain, the clearcoat glint (on a speck it only sparkles), and the 12-tap soft shadow, which becomes
// one hardware-filtered tap (a 2×2 compare). Same colours, same light, a fraction of the ALU.
constant bool kFarShading [[function_constant(0)]];
static inline float shadowFactorFast(float3 worldPos, float3 N, constant Uniforms& u, depth2d<float> shadowMap) {
    float4 lp = u.lightViewProj * float4(worldPos + N * 0.03, 1.0);
    float3 ndc = lp.xyz / lp.w;
    float2 uv = float2(ndc.x * 0.5 + 0.5, ndc.y * -0.5 + 0.5);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || ndc.z > 1.0) return 1.0;
    constexpr sampler ss(filter::linear, address::clamp_to_edge, compare_func::less_equal);
    return shadowMap.sample_compare(ss, uv, ndc.z - u.params0.y);
}

// C3 (QA3-05): under a walk-through's spotlight, what hangs off an island the step isn't about — its packages below, its
// channels above — folds to its own middle as the spotlight comes up, instead of darkening into an opaque wall in front
// of the step (flags bit 0x200). Meshes are unit, bottom-origin: their middle is (0, 0.5, 0). The same fold in every
// pass, so a folded thing casts no shadow and leaves no depth. Dissect: every other island (bit 0x1000) folds the same
// way, and once folded the cull drops it (`cull_instances`): the world is off the stage, not drawn grey behind it.
static inline bool foldsAway(uint flags) { return (flags & 0x3200u) != 0u; }
// How far a folding thing has folded: a district stage's surroundings on their own ease (bit 0x2000, `u.spotlight.w` — a
// stage one level down folds while the island's world stays folded), everything else on the spotlight's.
static inline float foldAmount(uint flags, constant Uniforms& u) {
    return (flags & 0x2000u) != 0u ? u.spotlight.w : ((flags & 0x1200u) != 0u ? u.spotlight.x : 0.0);
}
// Dissect: an instance on another island than the stage (`u.spotlight.z`, its index) is off the stage — it greys (0x100)
// and folds (0x1000) on the spotlight's ease, and the cull drops it once folded. One uniform for the whole world: no
// per-instance write when the stage changes (it was ~250k flag pokes on the main actor on Chromium). Island 0 = none.
static inline uint stageFlags(Instance inst, constant Uniforms& u) {
    uint stage = uint(u.spotlight.z + 0.5);
    return (stage != 0u && inst.island != 0u && inst.island != stage) ? (inst.flags | 0x1100u) : inst.flags;
}
static inline float3 folded(float3 p, uint flags, constant Uniforms& u) {
    float a = foldAmount(flags, u);
    if (a <= 0.0) return p;
    float s = max(1.0 - a, 0.0);
    return float3(0.0, 0.5, 0.0) + (p - float3(0.0, 0.5, 0.0)) * s;
}

// Blueprint ghosts (flags bit 0x400): a planned part with no code yet, drawn as a hologram — a screen-door of its
// faces, solid at its silhouette, glowing in its role's colour. Bit 0x800: an assistant is building it (it breathes).
// A ghost is not there yet, so it casts no shadow and darkens nothing (no SSAO): its depth-only passes drop it.
static inline bool isGhost(uint flags) { return (flags & 0x400u) != 0u; }
static inline float4 offClip() { return float4(0.0, 0.0, -2.0, 1.0); }   // outside the clip volume: nothing drawn
// Ordered 4×4 Bayer threshold in [0, 1) for the pixel — the screen-door pattern, stable as the camera moves.
static inline float bayer4(float2 px) {
    const float m[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    uint2 p = uint2(px) % 4u;
    return (m[p.y * 4u + p.x] + 0.5) / 16.0;
}

vertex VOut vmain(uint vid [[vertex_id]],
                  uint iid [[instance_id]],
                  device const VertexIn* verts   [[buffer(0)]],
                  device const Instance* insts   [[buffer(1)]],
                  constant Uniforms& u           [[buffer(2)]],
                  device const uint* visible     [[buffer(3)]])   // this view's culled draw list (cull_instances)
{
    VertexIn v = verts[vid];
    Instance inst = insts[visible[iid]];
    inst.flags = stageFlags(inst, u);
    float4 worldPos = inst.model * float4(folded(v.position, inst.flags, u), 1.0);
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
    o.chroma = inst.chroma;
    o.git = inst.git;
    o.flags = inst.flags;
    return o;
}

// Depth-only pass from the light's POV (shadow map). No fragment, no color attachment.
vertex float4 shadow_vertex(uint vid [[vertex_id]],
                            uint iid [[instance_id]],
                            device const VertexIn* verts [[buffer(0)]],
                            device const Instance* insts [[buffer(1)]],
                            constant Uniforms& u         [[buffer(2)]],
                            device const uint* visible   [[buffer(3)]])
{
    uint ii = visible[iid];
    if (isGhost(insts[ii].flags)) return offClip();
    float4 worldPos = insts[ii].model * float4(folded(verts[vid].position, stageFlags(insts[ii], u), u), 1.0);
    return u.lightViewProj * worldPos;
}

// Depth prepass from the camera (single-sample) — feeds SSAO. No fragment, no color.
vertex float4 prepass_vertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             device const VertexIn* verts [[buffer(0)]],
                             device const Instance* insts [[buffer(1)]],
                             constant Uniforms& u         [[buffer(2)]],
                             device const uint* visible   [[buffer(3)]])
{
    uint ii = visible[iid];
    if (isGhost(insts[ii].flags)) return offClip();
    float4 worldPos = insts[ii].model * float4(folded(verts[vid].position, stageFlags(insts[ii], u), u), 1.0);
    return u.viewProj * worldPos;
}

// A speck: a building smaller than a pixel, drawn as a quad facing the camera at its box centre (vid 0…3 = the quad's
// corners), sized to cover about what its box would, lit as its roof. Shares VOut and the far fragment shading.
vertex VOut vspeck(uint vid [[vertex_id]],
                   uint iid [[instance_id]],
                   device const Instance* insts   [[buffer(1)]],
                   constant Uniforms& u           [[buffer(2)]],
                   device const uint* visible     [[buffer(3)]])
{
    Instance inst = insts[visible[iid]];
    inst.flags = stageFlags(inst, u);
    float4x4 m = inst.model;
    float3 c = (m * float4(0.0, 0.5, 0.0, 1.0)).xyz;
    float3 ex = abs(m[0].xyz), ey = abs(m[1].xyz), ez = abs(m[2].xyz);
    float3 e = 0.5 * (ex + ey + ez);
    float rad = 0.5 * (length(m[0].xyz) + max(length(m[1].xyz), length(m[2].xyz))) * 0.5 * u.lod.x;
    if (foldsAway(inst.flags)) rad *= max(1.0 - foldAmount(inst.flags, u), 0.0);   // folds like its mesh
    float3 right = normalize(float3(u.viewProj[0][0], u.viewProj[1][0], u.viewProj[2][0]));
    float3 up = normalize(float3(u.viewProj[0][1], u.viewProj[1][1], u.viewProj[2][1]));
    float2 k = float2((vid & 1u) != 0u ? 1.0 : -1.0, (vid & 2u) != 0u ? 1.0 : -1.0);
    float3 p = c + (right * k.x + up * k.y) * rad;
    float rt = clamp((u.params0.x - inst.appearDelay) / max(0.001, u.params1.w), 0.0, 1.0);
    float reveal = rt * rt * (3.0 - 2.0 * rt);
    p.y -= (1.0 - reveal) * u.params1.z;
    VOut o;
    o.position = u.viewProj * float4(p, 1.0);
    o.worldPos = float3(c.x, c.y + e.y, c.z);   // shaded as the roof: where the light and fog meet it
    o.normalWS = float3(0.0, 1.0, 0.0);
    o.color = inst.color;
    o.roughness = inst.roughness;
    o.metalness = inst.metalness;
    o.reveal = reveal;
    o.emissive = inst.emissive;
    o.boxTint = hash13(m.columns[3].xyz);
    o.chroma = inst.chroma;
    o.git = inst.git;
    o.flags = inst.flags;
    return o;
}

// ── GPU-driven culling (the open-world way to draw a 500k-building city) ─────────────────────────────────────────
// One thread per instance tests its world box against up to three views — the camera, the floor reflection's mirrored
// camera and the shadow light — and appends its index to that view's draw list, which the passes then draw indirectly.
// Nothing off screen costs a vertex. The camera's list splits by on-screen size: big enough to show the chamfer → the
// detailed mesh (record 0), smaller → the plain box (record 1). A SIMD group reserves its slots with ONE atomic and
// keeps its own order, so neighbouring glyphs (a file and its stripes) stay in emit order.
struct CullView { float4 planes[6]; float4 wRow; float focalPx; float minPx; float lodPx; uint enabled; };
struct CullParams { CullView views[3]; uint count; float yInflate; float speckPx; uint offStage; uint dropFolded; };
static_assert(sizeof(CullParams) == \(MemoryLayout<GPUCullParams>.stride), "CullParams vs GPUCullParams layout drift");

static inline bool inView(constant CullView& v, float3 c, float3 e, float r, thread float& px) {
    for (int k = 0; k < 6; k++) {
        float4 pl = v.planes[k];
        if (dot(pl.xyz, c) + pl.w + dot(abs(pl.xyz), e) < 0.0) return false;   // the whole box is behind this plane
    }
    float w = max(dot(v.wRow.xyz, c) + v.wRow.w, 1e-3);   // clip w: view depth in perspective, 1 in ortho
    px = r * v.focalPx / w;                                // bounding-sphere radius on screen, in pixels
    return px >= v.minPx;                                  // smaller than a speck: not worth a vertex
}

kernel void cull_instances(device const Instance* insts [[buffer(0)]],
                           constant CullParams& p        [[buffer(1)]],
                           device atomic_uint* args      [[buffer(2)]],   // 6 indirect records × 5 words (instanceCount at +1)
                           device uint* lists            [[buffer(3)]],   // 6 lists × count: near · far · speck · mirror · light near · light far
                           uint i [[thread_position_in_grid]])
{
    bool want[6] = { false, false, false, false, false, false };
    // Off the stage (dissect) and folded all the way: in no list — no vertex, no shadow, no reflection. `offStage` is
    // the stage island's index once the fold is complete (0: draw everything).
    // The same for what has folded all the way on the stage itself: off a district stage (bit 0x1000 written: settled,
    // folded with the world), and a step's far packages (0x200) once that fold is down (`dropFolded`).
    bool gone = p.offStage != 0u && ((insts[i].island != 0u && insts[i].island != p.offStage) || (insts[i].flags & 0x1000u) != 0u);
    if (i < p.count && !gone && !(p.dropFolded != 0u && (insts[i].flags & 0x200u) != 0u)) {
        float4x4 m = insts[i].model;
        float3 c = (m * float4(0.0, 0.5, 0.0, 1.0)).xyz;                      // unit mesh: x,z ∈ ±0.5, y ∈ [0, 1]
        float3 e = 0.5 * (abs(m[0].xyz) + abs(m[1].xyz) + abs(m[2].xyz));     // world half-extents of the rotated box
        c.y -= p.yInflate * 0.5; e.y += p.yInflate * 0.5;                    // the assemble-in rise starts below
        float r = length(e), px = 0.0;
        if (p.views[0].enabled != 0u && inView(p.views[0], c, e, r, px)) {
            // Near: the detailed mesh. Far: the plain box. Under a pixel: a speck — a 4-vertex screen-facing quad (point
            // splatting), so a district seen from afar keeps its grain of buildings instead of turning into a bare plate.
            // The detail is the chamfer, 6% of the FOOTPRINT: a tall thin tower's sphere is big on screen but its bevel
            // isn't — so the mesh is chosen by the footprint's size there (96k needless detailed towers on Chromium).
            float footPx = px * min(e.x, e.z) / max(r, 1e-4);
            if (footPx >= p.views[0].lodPx) want[0] = true; else if (px >= p.speckPx) want[1] = true; else want[2] = true;
        }
        if (p.views[1].enabled != 0u && inView(p.views[1], c, e, r, px)) want[3] = true;
        // A building the camera sees in detail casts its shadow with the detailed mesh too: the plain box encloses the
        // chamfer, so as its own caster it would shadow its bevels.
        if (p.views[2].enabled != 0u && !isGhost(insts[i].flags) && inView(p.views[2], c, e, r, px)) {
            // Off screen still casts (into the view). Only a speck — under a pixel from here — casts nothing worth a texel.
            if (want[0]) want[4] = true; else if (!want[2]) want[5] = true;
        }
    }
    for (uint k = 0; k < 6; k++) {
        uint w = want[k] ? 1u : 0u;
        uint before = simd_prefix_exclusive_sum(w);
        uint total = simd_sum(w);
        uint base = 0u;
        if (simd_is_first() && total > 0u) base = atomic_fetch_add_explicit(&args[k * 5u + 1u], total, memory_order_relaxed);
        base = simd_broadcast_first(base);
        if (w != 0u) lists[k * p.count + base + before] = i;
    }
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
    float grain = kFarShading ? 0.5 : vnoise(detailPos * 3.5);
    float mottle = vnoise(detailPos * 0.7);
    roughness = clamp(roughness + (grain - 0.5) * 0.18, 0.045, 1.0);
    albedo *= 1.0 + (mottle - 0.5) * 0.16;
    albedo *= mix(0.93, 1.06, N.y * 0.5 + 0.5);
    // Kill the flat-Lego / untextured-primitive tell: pull ~16% saturation out (AAA reserves full
    // saturation for emissives, so the boxes read as painted resin, not raw primaries), vary each box's
    // value by a per-instance hash, and darken the chamfer bevels so edges read as defined seams.
    float aLuma = dot(albedo, float3(0.2126, 0.7152, 0.0722));
    albedo = mix(float3(aLuma), albedo, mix(0.84, 1.0, in.chroma));   // a CHOSEN colour keeps its full saturation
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
    bool ghost = isGhost(in.flags);
    float ghostRim = pow(1.0 - abs(dot(N, V)), 1.5);
    if (ghost && bayer4(in.position.xy) >= 0.30 + ghostRim * 0.95) discard_fragment();   // faces a screen, edges solid

    float3 F0 = mix(float3(0.04), albedo, metalness);

    // Cook-Torrance GGX specular — the shared core (ggxSpec); F comes back for the diffuse weight.
    float3 F;
    float3 spec = ggxSpec(F0, roughness, ndl, ndv, ndh, vdh, F);
    // Multiscatter energy compensation (Fdez-Agüera): single-scatter GGX loses energy to masking at high
    // roughness, so rough metals/dielectrics render too dark. Add back the multi-bounce lobe.
    float Ess = 1.0 - 0.33 * roughness;
    spec *= 1.0 + F0 * (1.0 / max(Ess, 0.25) - 1.0);
    // Clearcoat: a thin smooth dielectric layer over the base → a wet specular hotspot (the "premium
    // product" cue). Kelemen-Szirmay-Kalos visibility BOUNDS the lobe — a raw NDF spikes to thousands of
    // radiance (firefly + MSAA aliasing + bloom blowout); a ~0.13 roughness widens it so the hotspot is a
    // visible streak across a face, not a sub-pixel glint. specAA widens it further so it never aliases.
    if (!kFarShading) {
        float ccA = 0.13 * 0.13 + specAA;
        float ccA2 = ccA * ccA;
        float ccDen = ndh * ndh * (ccA2 - 1.0) + 1.0;
        float ccD = ccA2 / (PI * ccDen * ccDen);
        float ccVis = 0.25 / max(vdh * vdh, 1e-3);                  // Kelemen visibility (replaces G/(4·ndv·ndl))
        float ccF = 0.04 + 0.96 * pow(1.0 - vdh, 5.0);
        spec += min(ccD * ccVis * ccF, 10.0) * u.appearance.x;     // clearcoat sheen — user "Material finish" (matte→glossy)
    }
    float3 kd = (1.0 - F) * (1.0 - metalness);
    float3 diffuse = kd * albedo / PI;

    float shadow = kFarShading ? shadowFactorFast(in.worldPos, N, u, shadowMap) : shadowFactor(in.worldPos, N, u, shadowMap);
    shadow = mix(0.25, 1.0, shadow);   // a REAL low shadow gives form (a cool fill, not black, keeps it readable)
    float3 lightRad = u.lightColor.rgb * u.lightColor.w;   // uniforms arrive LINEAR (CPU pows once)
    float3 direct = (diffuse + spec) * ndl * shadow * lightRad;

    // Ambient: hemispheric sky/ground + a cheap fresnel sky-reflection ("satin IBL"). AO darkens it.
    // The screen-space AO buffer is main-target-sized; in the low-res reflection pass that UV is wrong, so
    // skip AO there (the reflection is heavily blurred/dimmed anyway — neutral ambient is correct).
    constexpr sampler aoSamp(filter::linear, address::clamp_to_edge);
    float ao = reflPass ? 1.0 : aoTex.sample(aoSamp, in.position.xy / max(u.params1.xy, float2(1.0))).r;
    ao = mix(1.0, ao, 0.9);   // AO at near-full strength → real contact darkening seats the boxes (the "form" win)
    float3 sky = u.skyColor.rgb;
    float3 ground = u.groundColor.rgb;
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
    // A colour the person (or an assistant for them) chose must be the colour they see (QA-05): the grey sky
    // ambient, the specular sheen and the AO in a dense cluster had halved its saturation (#10B981 drew #469372).
    // Restore the chroma lighting washed out, and add a small floor of its own hue so a shaded face still says it.
    if (in.chroma > 0.0) {
        float l = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        rgb = max(mix(float3(l), rgb, 1.0 + 0.55 * in.chroma), 0.0) + albedo * (0.10 * in.chroma);
    }
    // GIT GLOW (GIT-02): what is in flight reads on the glyph itself — a rim of light in the state's colour over a
    // faint wash, never a colour that replaces the glyph's own, so its shape and hue still read. Colour is never the
    // only cue: staged holds STEADY, unstaged and new BREATHE (still under Reduce Motion), and a partly staged glyph
    // wears both — staged on its top, unstaged around it.
    // Code 5 is a commit picked in History (GIT-04): the same glow, in History's amber, steady — shown even when the
    // working-tree glow is off, because the person asked for it.
    int gitCode = int(in.git + 0.5);
    if (gitCode > 0 && (u.gitParams.x > 0.0 || gitCode == 5)) {
        float4 st = gitCode == 2 ? u.gitStaged : (gitCode == 4 ? u.gitUntracked : (gitCode == 6 ? u.gitSkipped : u.gitUnstaged));
        if (gitCode == 3) st = N.y > 0.55 ? u.gitStaged : u.gitUnstaged;
        if (gitCode == 5) st = float4(1.0, 0.36, 0.045, 1.0);   // History amber (#FFA229), linear
        float breathe = (gitCode == 2 || gitCode == 5 || gitCode == 6 || u.gitParams.y < 0.5) ? 1.0 : 0.7 + 0.3 * sin(u.params0.x * 2.6);   // skipped holds steady
        float rimG = pow(1.0 - ndv, 2.2);
        rgb += st.rgb * (0.16 + rimG * 0.9) * (gitCode == 5 ? 1.0 : u.gitParams.x) * breathe * st.w;
    }
    // SPOTLIGHT (B3): while a walk-through step is up, what it isn't about fades toward a dim grey — the eye follows
    // the contrast to the step's own files. Bit 8 marks those glyphs; the amount eases in and out.
    if ((in.flags & 0x100u) != 0u && u.spotlight.x > 0.0) {
        float l = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        rgb = mix(rgb, float3(l) * u.spotlight.y, u.spotlight.x);
    }
    rgb = applyFocusDim(rgb, in.worldPos, u);              // smooth dim of the unselected plates
    // Interaction highlight — a VALUE in the low byte, not a bitmask (states are mutually exclusive per instance):
    //   1 = selected · 2 = drop-target island · 3 = dragged glyph, valid drop · 4 = dragged glyph, will snap back
    //   · 5 = hovered (cursor is on it) · 6 = command flash · 7 = selected as part of a BIG selection (a whole island).
    uint state = in.flags & 0xFFu;
    if (state == 1u) {
        // SELECTION: a cyan Fresnel RIM (edge-light) so it reads on a bright/emissive box as well as a dark one —
        // a plain albedo brighten washed out on hot glyphs (you couldn't tell what was selected).
        float rim = pow(1.0 - ndv, 2.5);
        float3 c = float3(0.25, 1.0, 0.85);
        rgb = mix(rgb, c, rim * 0.6); rgb += c * 0.18;
    } else if (state == 2u) {
        // DROP-TARGET island (right-click / drag destination): green so it never reads like the cyan selection.
        float3 c = float3(0.2, 1.0, 0.45);
        rgb = mix(rgb, c, 0.32); rgb += c * 0.22;
    } else if (state == 3u) {
        // dragged glyph, VALID drop (over a capturable island): green — "this will land here".
        float rim = pow(1.0 - ndv, 2.0);
        float3 c = float3(0.2, 1.0, 0.45);
        rgb = mix(rgb, c, 0.3 + rim * 0.4); rgb += c * 0.25;
    } else if (state == 4u) {
        // dragged glyph, INVALID drop (no capturable island under it → would snap back): red.
        float rim = pow(1.0 - ndv, 2.0);
        float3 c = float3(1.0, 0.3, 0.3);
        rgb = mix(rgb, c, 0.3 + rim * 0.4); rgb += c * 0.25;
    } else if (state == 5u) {
        // HOVER: a faint white edge-light — instant "the cursor is on THIS". Deliberately quieter than the
        // cyan selection (additive rim only, no fill tint) so sweeping the board reads as a whisper, not a glow.
        float rim = pow(1.0 - ndv, 3.0);
        rgb += float3(0.9, 0.98, 1.0) * rim * 0.5;
    } else if (state == 7u) {
        // A BIG selection (a whole island's files — 254,893 on Chromium's third_party): every building with its own rim
        // painted the island solid cyan and hid what was selected. A cool haze instead: the selection reads as a region,
        // and each building keeps its own colour and form.
        float3 c = float3(0.25, 1.0, 0.85);
        rgb = mix(rgb, rgb * float3(0.86, 1.06, 1.04), 0.6) + c * 0.05;
    } else if (state == 6u) {
        // COMMAND-FLASH ("order landed"): a real PULSE — a bright pop decaying over ~0.6s with two quick
        // throbs riding the ease-out — not the drop-target's steady green. Phase = scene time − flash start.
        float t = saturate((u.params0.x - u.appearance.w) / 0.6);
        float k = (1.0 - t) * (1.0 - t) * (0.72 + 0.28 * cos(t * 12.566));
        float3 c = float3(0.2, 1.0, 0.45);
        rgb = mix(rgb, c, 0.4 * k); rgb += c * 0.35 * k;
    }
    if (ghost) {
        // The hologram: the role's colour, faint across the faces and bright at the silhouette (the rim blooms), over
        // a little of the lit surface so it still reads its form. Building: a slow breath, so "someone is on it" shows.
        float3 c = pow(max(in.color.rgb, 0.0), 2.2);
        float breath = (in.flags & 0x800u) != 0u ? 0.7 + 0.3 * sin(u.params0.x * 2.4) : 1.0;
        rgb = rgb * 0.25 + c * (0.35 + ghostRim * 2.2) * breath;
        if (state == 1u || state == 7u) rgb += float3(0.25, 1.0, 0.85) * (0.15 + ghostRim * 0.6);   // selected: the cyan rim still shows
    }
    rgb = applyFog(rgb, in.worldPos, u);                      // atmospheric perspective
    rgb = mix(u.skyGround.rgb, rgb, in.reveal);   // fade in toward the sky bottom (uniform is linear)
    return float4(rgb, in.color.a);
}

// ===== "Little developer" minifigs — animated, emissive-screen, alpha-faded =====

struct PersonVertexIn { float3 position; float3 normal; float part; };
struct PersonInstance {
    float4x4 model;          // ground placement, faces the file, base scale (~1.7u)
    float4 skin; float4 cloth; float4 glow;
    float age; float phase; float lifetime; float seed;
    float gait; float walkPhase; float kind; float pad1;   // kind: 0 developer · 1 architect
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

    bool architect = inst.kind > 0.5;
    if (!architect && (pid == 2 || pid == 3)) p.y += idle * 0.012 * sin(t * 9.0 + (pid == 2 ? 0.0 : PI));  // hands tap (typing, damped when walking)
    if (pid == 0 || pid == 7 || pid == 9) p.y += 0.010 * sin(t * 2.0);                     // head/glasses/cap bob
    // The architect's pointer: the raised arm, the stick and its tip turn about the shoulder — two quick taps every few
    // seconds while standing at a part, and the stick held low while walking.
    if (architect && (pid == 3 || pid == 8 || pid == 10)) {
        float tap = pow(max(0.0, sin(t * 3.1)), 8.0) * 0.16 * idle;
        float a = tap + g * 0.95;
        float3 q = p - float3(0.21, 0.64, 0.0);
        float c = cos(a), s2 = sin(a);
        p = float3(0.21, 0.64, 0.0) + float3(q.x, q.y * c - q.z * s2, q.y * s2 + q.z * c);
        n = float3(n.x, n.y * c - n.z * s2, n.y * s2 + n.z * c);
    }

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
    else if (pid == 8)                         { albedo = float3(0.36,0.25,0.15); rough = 0.55; metal = 0.0; }   // pointer stick (wood)
    else if (pid == 9)                         { albedo = float3(0.98,0.80,0.22); rough = 0.38; metal = 0.0; }   // hard-hat cap
    else if (pid == 10)                        { albedo = float3(0.05,0.05,0.06); rough = 0.25; metal = 0.0;
                                                 emissive = inst.glow.rgb * (1.2 + 0.4 * sin(inst.age * 3.0)); } // the stick's glowing tip
    else                                       { albedo = float3(0.02,0.03,0.04); rough = 0.20; metal = 0.0; emissive = inst.glow.rgb; } // screen

    PVOut o;
    o.position = u.viewProj * worldPos;
    o.worldPos = worldPos.xyz;
    o.normalWS = worldN;
    o.albedo = albedo;
    o.roughness = rough;
    o.metalness = metal;
    o.emissive = emissive;
    o.screenGlow = inst.glow.rgb * (inst.kind > 0.5 ? 0.35 : 1.0);   // no screen to light an architect's face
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
    float3 F;
    float3 spec = ggxSpec(F0, roughness, ndl, ndv, ndh, vdh, F);   // the shared GGX core
    float3 diffuse = (1.0 - F) * (1.0 - metalness) * albedo / PI;

    float shadow = kFarShading ? shadowFactorFast(in.worldPos, N, u, shadowMap) : shadowFactor(in.worldPos, N, u, shadowMap);
    shadow = mix(0.25, 1.0, shadow);   // a REAL low shadow gives form (a cool fill, not black, keeps it readable)
    float3 lightRad = u.lightColor.rgb * u.lightColor.w;   // uniforms arrive LINEAR (CPU pows once)
    float3 direct = (diffuse + spec) * ndl * shadow * lightRad;

    float3 sky = u.skyColor.rgb, ground = u.groundColor.rgb;
    float3 ambDiffuse = albedo * mix(ground, sky, N.y * 0.5 + 0.5) * (1.0 - metalness);
    float3 R = reflect(-V, N);
    float3 skyRefl = mix(ground, sky, R.y * 0.5 + 0.5) * (1.3 - 0.8 * roughness);
    float3 Fr = F0 + (max(float3(1.0 - roughness), F0) - F0) * pow(1.0 - ndv, 5.0);
    float3 ambient = ambDiffuse + skyRefl * Fr;

    // The laptop throws a soft tinted glow onto whatever faces it — the dev's front (face, chest, hands)
    // catches a little screen-light, the "coder lit by their monitor" detail.
    float3 fill = in.screenGlow * 0.18 * saturate(N.z);
    float3 pe = in.emissive / (1.0 + in.emissive * 0.6) * u.appearance.z;   // soft-knee + user glow level → no sun-blob
    // Extra coloured rim (laptop tint) so a minifig silhouette pops against grey file boxes from orbit.
    float3 popRim = in.screenGlow * (pow(1.0 - ndv, 2.2) * 0.55);
    float3 rgb = ambient + direct + pe + fill + fillAndRim(albedo, N, ndv, metalness, u) + popRim;
    rgb = applyFog(rgb, in.worldPos, u);                  // atmospheric perspective
    return float4(rgb, in.alpha);
}
"""
