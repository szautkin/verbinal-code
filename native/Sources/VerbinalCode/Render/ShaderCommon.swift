import Metal

/// The ONE definition of the scene uniform-buffer layout in MSL, concatenated into every pass that reads it
/// (was hand-mirrored as a `struct U {…}` prefix in ~10 places — a silent-drift landmine). Each pass binds
/// `constant Uniforms&` and reads only the fields it needs; the buffer is the full `GPUUniforms` regardless,
/// so reading the whole struct is free. The trailing `static_assert` (size interpolated from the Swift type)
/// makes any layout drift a hard shader-COMPILE failure in every pass, not a silent wrong render.
let sharedUniformsMSL = """
struct Uniforms {
    float4x4 viewProj;
    float4 lightDir;       // xyz = direction the key light travels
    float4 cameraPos;
    float4x4 lightViewProj;
    // NOTE: every COLOR below arrives LINEAR-light (the CPU linearizes the authored sRGB once
    // in buildUniforms) — shaders must NOT pow(…, 2.2) them again.
    float4 skyColor;       // hemispheric ambient — up
    float4 groundColor;    // hemispheric ambient — down
    float4 lightColor;     // rgb + intensity(w)
    float4 params0;        // x=time, y=shadowBias, z=reflPass flag, w=focusDim
    float4 params1;        // x=hdrW, y=hdrH, z=riseHeight, w=riseDuration
    float4 skyZenith;      // sky gradient top
    float4 skyHorizon;     // sky gradient horizon band
    float4 skyGround;      // sky gradient bottom
    float4 fogColor;       // rgb + w = fog density
    float4 fogParams;      // x = haze-top height, y = density/unit below
    float4 fillLightDir;   // 3-point: direction the cool fill travels
    float4 fillLightColor; // rgb + intensity(w) — shadowless diffuse fill
    float4 rimParams;      // rgb + w = rim (fresnel back-glow) intensity
    float4 focusRect;      // selected plate footprint (minX,minZ,maxX,maxZ)
    float4 appearance;     // x = clearcoat sheen, y = ambient scale, z = glow level, w = command-flash start (scene time)
    float4 gitUnstaged;    // git glow (GIT-02): rgb + w = shown
    float4 gitStaged;
    float4 gitUntracked;
    float4 gitParams;      // x = intensity (0 = off), y = breathe
    float4 spotlight;      // x = fade of the glyphs outside a walk-through step (0…1), y = the brightness they fade to,
                           // z = the dissected island's index (0: none) — every other island folds, greys and is culled
    float4 gitSkipped;     // git glow: skipped (skip-worktree / assume-unchanged) — rgb + w = shown
    float4 lod;            // x = speck scale (a sub-pixel building's quad, × its box); yzw reserved
};
static_assert(sizeof(Uniforms) == \(MemoryLayout<GPUUniforms>.stride), "Uniforms vs GPUUniforms layout drift");
"""
