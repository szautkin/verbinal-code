import simd

// CPU-side mirrors of the MSL structs in Shaders.swift. Layouts must match exactly.
// SIMD3<Float> has stride 16 (matching MSL float3); float4x4 is 64B; float4 is 16B.
struct GPUVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
}

// The "little developer" minifig — its own vertex format (a per-vertex body-PART tag drives the
// in-shader animation) and per-instance data, kept separate from the board's GPUVertex/GPUInstance.
struct PersonVertex {           // stride 48 (16-aligned), matches MSL `PersonVertexIn`
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var part: Float             // 0 head · 1 torso · 2 leftHand · 3 rightHand · 4 legs · 5 laptopBase · 6 screen · 7 glasses
                                // · 8 pointer stick · 9 cap · 10 pointer tip (the architect)
}

struct PersonInstance {         // stride 144, matches MSL `PersonInstance` (see the trailing pad)
    var model: simd_float4x4    // places on the ground, faces the file, base-scales to ~1.7u
    var skin: SIMD4<Float>      // head/hands tone
    var cloth: SIMD4<Float>     // hoodie / legs tone
    var glow: SIMD4<Float>      // laptop-screen emissive (rgb may exceed 1 → blooms)
    var age: Float = 0          // seconds since spawn — drives entrance / type / exit
    var phase: Float = 0        // per-figure desync so a group isn't synchronised
    var lifetime: Float = 5     // linger before the fade-out (huge for persistent walkers)
    var seed: Float = 0         // small per-figure variation
    var gait: Float = 0         // 0 = idle/typing, 1 = walking (blends the leg-swing in)
    var walkPhase: Float = 0    // step-cycle phase, CPU-advanced by distance walked
    var kind: Float = 0         // 0 = the developer (laptop), 1 = the architect (pointer stick) — was pad0
    var pad1: Float = 0         // → stride 144 (9×16)
}

struct GPUInstance {
    var model: simd_float4x4
    var color: SIMD4<Float>
    var island: UInt32 = 0      // the island it stands on (PreparedScene: 1…n; 0 none — never off a stage; ~0 none — off any stage)
    var flags: UInt32 = 0       // low byte = interaction state (1 selected … 6 flash); bit 8 = outside the spotlight — Renderer.writeFlag pokes byte offset 84
    var git: Float = 0          // the working-tree change the glyph carries (GitChange.glowCode; 0 = none) — was the unused `fade`
    // Material + reveal (appended; flags MUST stay at offset 84 so the in-place glow poke is unmoved).
    var roughness: Float = 0.6  // PBR roughness (matte-resin default); was the old alignment `pad`
    var metalness: Float = 0.0  // PBR metalness (0 = dielectric)
    var appearDelay: Float = 0  // seconds before this instance rises in during the assemble-in reveal
    var emissive: Float = 0     // glow strength added post-lighting (channels/beacons bloom); was pad0
    var chroma: Float = 0       // 1 = a colour the person chose (legend/mark): it keeps its saturation; was pad1 → stride 112 (7×16)
}

struct GPUUniforms {
    var viewProj: simd_float4x4
    var lightDir: SIMD4<Float>    // xyz = direction the key light travels; w unused
    var cameraPos: SIMD4<Float>   // xyz = camera world pos (EdgePass billboard + PBR view vector)
    // Appended fields — overlays read only the leading prefix, so growing this is safe. Defaults keep
    // the existing Renderer call site compiling until each pass populates them.
    var lightViewProj: simd_float4x4 = matrix_identity_float4x4   // directional-light shadow matrix (PCF)
    var skyColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)         // hemispheric ambient — up
    var groundColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)      // hemispheric ambient — down
    var lightColor: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)       // rgb + intensity in w
    var params0: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)          // x=time, y=shadowBias, z=reflPass flag, w=focusDim
    var params1: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)          // x=hdrW, y=hdrH, z=riseHeight, w=riseDuration
    // Atmosphere (appended; overlays read only the leading prefix, so growing this stays safe).
    var skyZenith: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)        // sky gradient — top (deep)
    var skyHorizon: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)       // sky gradient — horizon band (glow)
    var skyGround: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)        // sky gradient — bottom (foreground)
    var fogColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)         // rgb + w = fog density
    var fogParams: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)        // x = haze-top height, y = density/unit below it (max fog rides in fogColor.w)
    // 3-point studio lighting (appended) — key is lightDir/lightColor above; these add fill + rim.
    var fillLightDir: SIMD4<Float> = SIMD4<Float>(0, -1, 0, 0)    // xyz = direction the cool fill travels
    var fillLightColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)   // rgb + intensity(w); shadowless diffuse
    var rimParams: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)        // rgb + w = rim (fresnel back-glow) intensity
    // Plate focus (appended): fragments OUTSIDE focusRect dim by focusDim (animated) — a smooth dim-fade
    // of the unselected plates. params0.w carries focusDim; focusRect is the selected plate's XZ footprint.
    var focusRect: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0)        // minX, minZ, maxX, maxZ (world XZ)
    // User appearance (appended): material finish + ambient trim the scene shader reads. Background style is
    // baked into the sky/fog/light values above, so it needs no field here.
    var appearance: SIMD4<Float> = SIMD4<Float>(0.10, 1.0, 0, -1e6) // x = clearcoat sheen, y = ambient scale, z = glow level, w = command-flash start (scene time; far negative = none)
    // Git glow (appended, GIT-02): per-state colour (linear rgb) + w = shown (0/1); params x = intensity (0 = off),
    // y = breathe (0 under Reduce Motion or when the person turned it off).
    var gitUnstaged: SIMD4<Float> = .zero
    var gitStaged: SIMD4<Float> = .zero
    var gitUntracked: SIMD4<Float> = .zero
    var gitParams: SIMD4<Float> = .zero
    // Spotlight (appended, B3): x = how far the glyphs outside a walk-through step have faded (0…1, eased), y = the
    // brightness they fade to. Which glyphs are outside is a per-instance bit: flags & 0x100.
    var spotlight: SIMD4<Float> = .zero
    // Skipped (appended, QA2-06): the colour of files git ignores changes to (linear rgb) + w = shown.
    var gitSkipped: SIMD4<Float> = .zero
    // Level of detail (appended): x = how big a speck is drawn relative to its box (coverage of a district from afar).
    var lod: SIMD4<Float> = SIMD4<Float>(1, 0, 0, 0)
}

/// One view the GPU culls against (MSL `CullView`): its six clip planes, the row that gives clip w, how many pixels a
/// unit of radius covers at w = 1, the size below which a glyph is skipped, the size above which the camera draws the
/// detailed mesh, and whether the view is culled this frame at all.
struct GPUCullView {
    var planes: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero)
    var wRow: SIMD4<Float> = .zero
    var focalPx: Float = 0
    var minPx: Float = 0
    var lodPx: Float = .greatestFiniteMagnitude
    var enabled: UInt32 = 0

    /// The view of `viewProj` on a `heightPx`-tall target (Metal clip space: x, y ∈ ±w, z ∈ [0, w]).
    init(viewProj vp: simd_float4x4, heightPx: Float, minPx: Float, lodPx: Float = .greatestFiniteMagnitude) {
        func row(_ i: Int) -> SIMD4<Float> { SIMD4(vp.columns.0[i], vp.columns.1[i], vp.columns.2[i], vp.columns.3[i]) }
        let r0 = row(0), r1 = row(1), r2 = row(2), r3 = row(3)
        planes = (r3 + r0, r3 - r0, r3 + r1, r3 - r1, r2, r3 - r2)
        wRow = r3
        // Pixels per world unit at w = 1: |row1.xyz| is the projection's y scale (P11 in perspective, 2/(t−b) in ortho).
        focalPx = heightPx * 0.5 * simd_length(SIMD3(r1.x, r1.y, r1.z))
        self.minPx = minPx
        self.lodPx = lodPx
        enabled = 1
    }
    init() {}
}

struct GPUCullParams {
    var views: (GPUCullView, GPUCullView, GPUCullView) = (GPUCullView(), GPUCullView(), GPUCullView())   // camera · mirror · light
    var count: UInt32 = 0
    var yInflate: Float = 0
    var speckPx: Float = 1     // camera: below this bounding radius (px) a building is drawn as a speck
    var offStage: UInt32 = 0   // the stage island's index once its world has folded (dissect): every other island is culled
    var dropFolded: UInt32 = 0 // 1 once a fold (bit 0x200) is all the way down: what folded leaves every list
}
