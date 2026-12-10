import Foundation
import Metal
import MetalKit
import QuartzCore
import simd

/// The render-side queries the MCP/UI control surface needs — board capture (`capture_scene` tool +
/// File ▸ Export Board Image…) and framing a picked element (`camera_frame`) — behind a protocol so
/// AppModel can hold the renderer weakly and tests can stub it. `Renderer` is the only real conformer.
@MainActor protocol BoardRenderProxy: AnyObject {
    func snapshotPNG(width: Int, height: Int) -> Data?
    func focusPoint(forID id: String) -> SIMD3<Float>?
    func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)?   // full AABB → camera_frame FITS, not just centers
    func districtExtent(_ path: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)?   // all of a folder as drawn — a dissected district's fit
    func walkerVisit(forID id: String)   // an MCP read sends a devnion to that box
    func viewportCenterOnBoard() -> SIMD2<Float>                                 // board-plane point at the viewport centre (new slab zones spawn here)
    func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)]         // current islands' footprints (so a new slab avoids overlap)
    @discardableResult func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool   // INCREMENTAL: recolour a slab plate in-buffer (no rebuild); false if not found → caller falls back
    @discardableResult func setPlateRadius(_ module: String, _ radius: Float) -> Bool            // INCREMENTAL: rescale a round slab plate in-buffer (live edge-drag); false if not found → caller falls back
    func flashIsland(_ key: String)   // a brief GREEN pulse on that island's plate — "order landed" on a move/group commit
    func flashNode(_ id: String)      // a brief GREEN pulse on ONE glyph (file box / function) — the "show me THIS" reveal
    func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)?   // union AABB — the F-frame fit
    func pickBoxes() -> [BoardPickBox]   // every pickable thing's box, target and island — what can stand in a camera's way
    func frameStats() -> FrameStats?     // what the GPU spent and drew on the last frames (get_current_view `frame`)
    func shownBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)?   // the box of what is drawn now (Center & Fit)
}

/// Lock-guarded frame history: Metal's completion thread records, the main actor reads.
final class FrameStatsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var gpuTimes: [Double] = []   // the last frames' GPU milliseconds
    private var drawn = 0, detailed = 0

    func record(gpuMs: Double, args: MTLBuffer) {
        let words = args.contents().bindMemory(to: UInt32.self, capacity: args.length / 4)
        let lists = Renderer.DrawList.allCases.count
        var all = 0, near = 0
        for ci in 0..<ShapeClass.allCases.count {
            let n = Int(words[(ci * lists + Renderer.DrawList.near.rawValue) * 5 + 1])
            near += n
            all += n + Int(words[(ci * lists + Renderer.DrawList.far.rawValue) * 5 + 1])
                     + Int(words[(ci * lists + Renderer.DrawList.speck.rawValue) * 5 + 1])
        }
        lock.lock()
        gpuTimes.append(gpuMs)
        if gpuTimes.count > 30 { gpuTimes.removeFirst(gpuTimes.count - 30) }
        drawn = all; detailed = near
        lock.unlock()
    }

    func snapshot(resident: Int, renderScale: Float, effects: Bool) -> FrameStats? {
        lock.lock(); defer { lock.unlock() }
        guard !gpuTimes.isEmpty else { return nil }
        return FrameStats(gpuMs: gpuTimes.reduce(0, +) / Double(gpuTimes.count), worstGpuMs: gpuTimes.max() ?? 0,
                          drawn: drawn, detailed: detailed, resident: resident, renderScale: renderScale, effects: effects)
    }
}

/// The renderer's own account of its recent frames — the numbers a game engine's stats overlay shows.
struct FrameStats: Sendable, Equatable {
    var gpuMs: Double = 0          // GPU time per frame, averaged over the last frames
    var worstGpuMs: Double = 0     // the slowest of them
    var drawn: Int = 0             // instances the camera drew on the last frame (after culling)
    var detailed: Int = 0          // …of which with the detailed mesh
    var resident: Int = 0          // instances on the board (all resident on the GPU)
    var renderScale: Float = 1     // scene resolution / display resolution
    var effects: Bool = true       // contact occlusion + floor reflection on
}

/// One pickable thing on the board as a box: what it is and which island it belongs to (StepView's occluders).
struct BoardPickBox {
    let mn: SIMD3<Float>
    let mx: SIMD3<Float>
    let target: HoverTarget
    let island: String?
}

extension BoardRenderProxy {
    func pickBoxes() -> [BoardPickBox] { [] }   // stubs and probes have no board
    func frameStats() -> FrameStats? { nil }
    func districtExtent(_ path: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {   // stubs: what their boxes give
        focusBox(forID: NodeID.dir(path)).map { ($0.mn, $0.mx) }
    }
    func shownBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let boxes = pickBoxes()
        guard !boxes.isEmpty else { return nil }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for b in boxes { lo = simd_min(lo, b.mn); hi = simd_max(hi, b.mx) }
        return lo.x <= hi.x ? (lo, hi) : nil
    }
}

/// The fixed "studio look" tuning that `buildUniforms()` bakes into the per-frame uniforms — the warm
/// key tint, the flat-mode hemisphere, the shadow bias, height-fog shape, and the cool fill + rim. These
/// were inline magic literals; naming them documents the look without changing a single value (the GPU
/// sees byte-identical numbers).
private enum RenderTuning {
    // Flat mode: no directional key → a BRIGHT even hemisphere IS the light (clean, shadowless).
    static let flatSky    = SIMD3<Float>(0.95, 0.96, 1.00)
    static let flatGround = SIMD3<Float>(0.74, 0.75, 0.80)
    // Warm directional key tint (the user's intensity rides in .w; rgb is fixed warm daylight).
    static let keyColor   = SIMD3<Float>(1.0, 0.95, 0.86)
    // Shadow depth-compare bias (params0.y) — pushes the shadow lookup off the surface to kill acne.
    static let shadowBias: Float = 0.0015
    // Height fog (fogParams): x = haze-top height, y = density per unit below it.
    static let fogHazeTop: Float = 2.5
    static let fogDensity: Float = 0.03
    // Cool shadowless fill (~15% of key in rgb terms) + its strength; off in flat mode.
    static let fillColor:     SIMD3<Float> = SIMD3<Float>(0.50, 0.58, 0.74)
    static let fillIntensity: Float = 0.55
    // Barely-there rim: rgb tint (x,y,z) + width/strength (w). Kept low — it once lit cylinder edges
    // into a false "glow".
    static let rimParams = SIMD4<Float>(0.45, 0.62, 0.95, 0.05)
}

// The MTKView delegate: one instanced draw call per shape class plus layered ScenePasses
// (baseplate, region outlines), triple-buffered uniforms via a semaphore. Owns the dynamic
// scene — per-class instance buffers, a global pick table, and click highlight.
final class Renderer: NSObject, MTKViewDelegate, BoardRenderProxy {
    private let context: MetalContext
    let camera: Camera

    private let maxInFlight = 3
    private let semaphore: DispatchSemaphore
    private var uniformBuffers: [MTLBuffer] = []
    private var mirrorUniformBuffers: [MTLBuffer] = []   // same uniforms but viewProj reflected about y=0
    private var frameIndex = 0
    private var aspect: Float = 1
    /// Per-frame upkeep that depends on the CAMERA but lives outside the renderer (the atlas-label flip
    /// in BoardViewport). Called once per draw AND per offscreen snapshot, after animations advance.
    var onFrameTick: (() -> Void)?
    /// Fired (throttled to ~30 Hz with a trailing edge) ONLY when the camera pose or viewport size changes,
    /// allowing SwiftUI overlays to drop to 0 Hz when idle instead of polling via `TimelineView`.
    var onCameraPoseChanged: (() -> Void)?

    // HDR pipeline: offscreen targets + the tonemap/composite pass (A2) + SSAO (A4).
    let targets: RenderTargets
    private let composite: CompositePass
    private let ssao: SSAOPass
    private let bloom: BloomPass
    private let dof: DoFPass                      // tilt-shift focal blur (miniature-diorama cue)
    var cinematicDoF = false                      // DoF is a beauty-shot effect; OFF in the live working view
    var backgroundStyle: BackgroundStyle = .studio   // user View ▸ Background — sky gradient + ambient + fog
    var materialFinish: MaterialFinish = .matte      // user View ▸ Material finish — clearcoat sheen
    private let sky: SkyPass                     // full-screen atmosphere gradient drawn behind the scene
    private let dust: DustPass                   // floating motes — atmosphere + scale in the void
    private let people: PeopleSystem            // "devnion" minifigs: pop-ins on change + idle/agent walkers
    /// Whether any devnion is on the board right now (walkers or pop-ins).
    var hasDevnions: Bool { people.hasPeople }
    /// The Blueprint layer is up: the walkers are architects with pointer sticks, standing on the plan's parts.
    func setArchitectMode(_ on: Bool) { people.setArchitectMode(on) }
    var architectCount: Int { people.architectCountForTest }
    var peopleEnabled = true {                  // mirrors AppModel.showPeople (set by BoardViewport)
        didSet { if !peopleEnabled, oldValue { people.removeAll() } }   // off means off: walkers and pop-ins go at once
    }
    private var lastActivity = CACurrentMediaTime()    // scene change / camera move → resets the idle clock
    private var keepWalkersUntil: CFTimeInterval = 0    // an MCP read keeps walkers around briefly
    private var lastCamPose = SIMD4<Float>(repeating: .greatestFiniteMagnitude)   // detect camera movement (az/el/dist/ortho)
    private var lastOverlayPoseNotify: Double = 0
    private var pendingOverlayPoseNotify = false
    private var totalSolidInstances = 0
    /// Set when SSAO + planar reflection were deferred during active orbit/zoom on a dense scene (>2k solids);
    /// cleared on the first resting frame so the settled image is always full quality.
    private var pendingRestAux = false
    private var lastCamTarget = SIMD3<Float>(repeating: .greatestFiniteMagnitude)  // target tracked componentwise — summing x+y+z let a compensating pan alias to "unchanged" (stale SSAO/reflection)
    private var lastDrawTime: Double?   // per-frame dt for framerate-independent eases (clamped in draw)
    private var auxDirty = true                  // shadow/SSAO/reflection need a re-render (scene/drag/resize changed geometry)
    private var lastDrawSize = CGSize.zero       // detect drawable resize (→ aux targets reallocated)

    // Dynamic scene: instances grouped by shape class.
    private var groups: [ShapeClass: (buffer: MTLBuffer?, count: Int)] = [:]

    // GPU-driven culling (game-engine drawing for 500k-building worlds): each frame `cull_instances` writes, per shape
    // class, five draw lists — camera near (detailed mesh), camera far (plain mesh), floor reflection, and the shadow
    // light's split the same way — and their indirect draw records. The passes draw ONLY those lists, so whatever is off screen or under a speck
    // costs nothing. Per frame slot, so the GPU reading slot N never races the cull writing slot N+1.
    enum DrawList: Int, CaseIterable {
        case near = 0, far = 1, speck = 2, mirror = 3, lightNear = 4, lightFar = 5
        /// The near lists draw the detailed mesh; the rest the plain one (specks: a screen-facing quad).
        var detailed: Bool { self == .near || self == .lightNear }
    }
    /// Bounding radius, in pixels, below which a glyph is not drawn by the camera at all — far under a pixel.
    var cullMinPx: Float = 0.02
    /// Bounding radius, in pixels, below which the camera draws a glyph as a speck (one screen-facing quad).
    var speckPx: Float = 1
    /// How big a speck is drawn relative to its box — >1 lets a far district's buildings cover their ground.
    var speckScale: Float = 1
    /// Bounding radius, in pixels, above which the camera draws the detailed (chamfered) mesh instead of the plain one.
    var detailPx: Float = 10
    private static let argsRecordBytes = 20   // MTLDrawIndexedPrimitivesIndirectArguments: 5 × UInt32
    private var cullArgs: [MTLBuffer] = []                       // per slot: classes × 4 records
    private var cullLists: [[ShapeClass: MTLBuffer]] = []        // per slot, per class: 4 lists × capacity
    private var cullCapacity: [[ShapeClass: Int]] = []
    /// Off for the differential test that proves culling changes nothing on screen.
    var gpuCulling = true
    /// Frame stats, written from Metal's completion thread and read on the main actor.
    private let stats = FrameStatsBox()
    /// Called (on the main actor, from the draw loop) when the GPU has stayed over `heavyFrameMs` a frame for the last
    /// frames at full render scale — the viewport turns it into a one-time "try Optimized" hint.
    var onSustainedHeavyFrames: ((Double) -> Void)?
    nonisolated static let heavyFrameMs: Double = 22
    private var framesSinceHeavyCheck = 0
    /// Off: every list draws the detailed mesh (the differential test isolates culling from the level of detail).
    var lodMeshes = true
    /// Off: the far boxes draw their back faces too (the test that proves skipping them changes no pixel).
    var cullFarBackFaces = true

    // Render detail (the bottom-right cathedral / house): what the person asked of the renderer.
    /// The scene's resolution as a fraction of the drawable's; the composite scales it up (Optimized draws fewer pixels).
    private(set) var renderScale: Float = 1
    /// Contact occlusion (SSAO) and the floor's planar reflection. Off: both stay cleared to neutral, never drawn.
    private(set) var screenSpaceEffects = true
    private var neutralEffectsSize: CGSize?   // the target size the neutral AO/reflection were cleared at (nil = redo)

    /// Apply a render-detail choice. A scale change reallocates the scene targets on the next frame.
    func apply(_ d: RenderDetail) {
        detailPx = d.detailPx
        if renderScale != d.renderScale { renderScale = d.renderScale; auxDirty = true }
        if screenSpaceEffects != d.screenSpaceEffects {
            screenSpaceEffects = d.screenSpaceEffects
            neutralEffectsSize = nil
            auxDirty = true
        }
    }

    /// The scene-target size for a drawable of `size` at the current render scale (never below 1 px).
    func sceneSize(forDrawable size: CGSize) -> CGSize {
        guard renderScale < 0.999 else { return size }
        return CGSize(width: max(1, (size.width * CGFloat(renderScale)).rounded()),
                      height: max(1, (size.height * CGFloat(renderScale)).rounded()))
    }
    private var baseColorsByClass: [ShapeClass: [SIMD4<Float>]] = [:]
    private var picks: [PickEntry] = []
    private var pickIsland: [String?] = []   // parallel to `picks`: each pick's island (slab/base) — the membership the plate drag traverses
    private var pickFolder: [Int: String] = [:]   // a loose-files / leftovers plate → its folder (BuiltBoard.pickFolder)
    private var islandIndex: [String: UInt32] = [:]   // each island's index (PreparedScene) — what instances carry
    private var pickIslandIndex: [UInt32] = []        // parallel to `picks`: its island's index (islandNone: on none)
    private var flashPicks: [Int] = []       // plate pick indices currently command-flashed (green); cleared after flashEnd
    private var flashEnd: CFTimeInterval = 0  // when the command-flash self-clears (0 = no flash active)
    private var flashStart: CFTimeInterval = 0   // when it began — the shader pulse's phase origin
    private var aabbs: [(SIMD3<Float>, SIMD3<Float>)] = []
    private var picker = ScenePicker.empty         // pure pick/marquee/hover/bbox queries (rebuilt in setScene)
    private var selectedGlobals: Set<Int> = []      // pick indices currently glowed (multi-selection)
    private let highlight = SIMD4<Float>(1.0, 0.92, 0.45, 1)

    // The KEY light direction (the direction photons travel). In `studio`/`flat` it's a fixed world key; in
    // `headlight` it's recomputed each frame from the camera so the lit side follows the viewer.
    private var keyDir = SIMD3<Float>(-0.72, -0.66, -0.5)         // the CURRENT frame's key direction (resolved per mode)
    private var fillDir = SIMD3<Float>(0.55, -0.35, 0.50)        // cool fill direction (camera-relative in headlight)
    private var lightViewProj = matrix_identity_float4x4
    private var shadowMN = SIMD3<Float>(-12, 0, -12), shadowMX = SIMD3<Float>(12, 8, 12)   // cached surface bounds
    var lightMode: LightMode = .headlight {   // user "Lighting" — a camera headlight is the default (always-lit face)
        // A mode switch re-aims the key (headlight↔studio) or re-enters shadow use (flat→any), so the
        // map must re-render even on a static camera — without this, studio→headlight kept the OLD
        // direction's shadows, and leaving flat showed whatever staleness accrued while flat skipped
        // every shadow pass.
        didSet { if oldValue != lightMode { auxDirty = true } }
    }
    // User light controls (Lighting panel). All live-adjustable + persisted.
    var keyIntensity: Float = 3.4      // key brightness
    var ambientLevel: Float = 1.0      // ambient/fill brightness (× the hemisphere)
    var glowLevel: Float = 0.5         // emissive glow (beacons + devnion screens) — 0 = no glow/bloom at all
    /// Git glow (GIT-02): the look (colours, intensity, breathing) as uniforms, and which glyphs carry which change.
    var gitGlow = GitGlowStyle.default
    var gitBreathes = true                  // false under Reduce Motion
    private var gitCodes: [String: Float] = [:]   // "file:<path>" / "fn:<id>" → GitChange.glowCode
    var keyAzimuthDeg: Float = 215     // STUDIO key position: compass azimuth (° around) ...
    var keyElevationDeg: Float = 42    // ... and elevation above the horizon

    /// Push the user look settings as ONE value (the viewport calls this each rebuild instead of mirroring
    /// every field by hand). Background/material/light all live in `Appearance` — the SSOT for the defaults.
    func apply(_ a: Appearance) {
        backgroundStyle = a.background; materialFinish = a.material; lightMode = a.lightMode
        keyIntensity = a.keyIntensity; ambientLevel = a.ambientLevel; glowLevel = a.glowLevel
        keyAzimuthDeg = a.keyAzimuthDeg; keyElevationDeg = a.keyElevationDeg
    }
    // 3/4 headlight offset from the view axis: enough tilt for FORM (bright tops, shaded undersides) while the
    // face you look at stays lit. Larger = more dramatic but the far side darkens.
    private let headlightUp: Float = 0.5, headlightSide: Float = 0.28

    // Assemble-in reveal: time since the scene was set; shapes rise + fade in, cascading by radius.
    private var sceneSetTime = CACurrentMediaTime()
    private var frameTime: Float = 0
    private let riseHeight: Float = 5.0
    private let riseDuration: Float = 1.1

    private var overlays: [ScenePass] = []

    init(context: MetalContext, camera: Camera) throws {
        self.context = context
        self.camera = camera
        self.semaphore = DispatchSemaphore(value: maxInFlight)
        self.targets = RenderTargets(device: context.device)
        self.composite = try CompositePass(context: context, drawableFormat: RenderConfig.drawableFormat)
        self.ssao = try SSAOPass(context: context)
        self.bloom = try BloomPass(context: context)
        self.dof = try DoFPass(context: context)
        self.sky = try SkyPass(device: context.device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        self.dust = try DustPass(device: context.device, colorFormat: RenderConfig.hdrFormat, depthFormat: RenderConfig.depthFormat)
        guard let ppl = PeopleSystem(device: context.device, ringSize: maxInFlight) else { throw MetalError.noBuffer }
        self.people = ppl
        super.init()
        for _ in 0..<maxInFlight {
            guard let b = context.device.makeBuffer(length: MemoryLayout<GPUUniforms>.stride,
                                                    options: .storageModeShared),
                  let m = context.device.makeBuffer(length: MemoryLayout<GPUUniforms>.stride,
                                                    options: .storageModeShared) else {
                throw MetalError.noBuffer   // a transient alloc failure should propagate, not crash the app
            }
            uniformBuffers.append(b)
            mirrorUniformBuffers.append(m)
            let argsLen = ShapeClass.allCases.count * DrawList.allCases.count * Self.argsRecordBytes
            guard let a = context.device.makeBuffer(length: argsLen, options: .storageModeShared) else { throw MetalError.noBuffer }
            cullArgs.append(a)
            cullLists.append([:])
            cullCapacity.append([:])
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        aspect = size.height > 0 ? Float(size.width / size.height) : 1
        targets.ensure(size: sceneSize(forDrawable: size))
    }

    func setOverlays(_ passes: [ScenePass]) { overlays = passes }

    /// Spawn the transient "little developer" minifigs at `files` using the freshly-built board's geometry
    /// (called right after `setScene` on a watcher rebuild). No-op when `files` is empty.
    func spawnPeople(forFiles files: [String], in board: BuiltBoard,
                     now: CFTimeInterval = CACurrentMediaTime()) {
        people.spawn(forFiles: files, in: board, now: now)
    }

    /// Send a devnion to walk to + inspect the box for `id` (an MCP read pointer — "agent is reading X").
    /// Keeps walkers around briefly even if the user is otherwise active.
    func walkerVisit(forID id: String) {
        guard peopleEnabled, let box = pickAABB(forID: id) else { return }
        let center = SIMD2<Float>((box.min.x + box.max.x) * 0.5, (box.min.z + box.max.z) * 0.5)
        let half = max(box.max.x - box.min.x, box.max.z - box.min.z) * 0.5
        let now = CACurrentMediaTime()
        keepWalkersUntil = now + 10
        people.walkerVisit(boxCenter: center, half: half, y: box.min.y, module: moduleForPick(id), now: now)
    }

    /// The module (plate) a pick id belongs to — so an MCP-summoned walker roams that plate, not the void.
    private func moduleForPick(_ id: String) -> String {
        guard let i = picker.index(forID: id) else { return "" }
        switch picker.entry(i).target {
        case .file(let p):      return ParadigmClassifier.module(of: p)
        case .function(let fn): return ParadigmClassifier.module(of: fn.filePath)
        default:                return ""
        }
    }

    /// Test seam for the offscreen art-review: one figure at a known open spot (gait>0 = walking pose).
    func spawnTestPerson(at pos: SIMD3<Float>, yaw: Float, now: CFTimeInterval, gait: Float = 0, walkPhase: Float = 0,
                         architect: Bool = false) {
        people.spawnOne(at: pos, yaw: yaw, now: now, gait: gait, walkPhase: walkPhase, architect: architect)
    }

    // MARK: scene

    func setScene(_ board: BuiltBoard, animate: Bool = true, morph: Bool = false) {
        setScene(PreparedScene.make(board, device: context.device), animate: animate, morph: morph)
    }

    /// Past this many picks a rebuild hard-cuts instead of morphing: matching every glyph by id is a main-actor pass over
    /// the whole world (618 ms on 504k Chromium buildings), for a glide no one can follow across half a million of them.
    nonisolated static let morphMaxPicks = 60_000

    /// Adopt a scene prepared OFF the main actor (`PreparedScene.make` on the build queue): the GPU buffers, pick index
    /// and BVH already exist, so handing a 500k-building world to the renderer is a swap.
    func setScene(_ prepared: PreparedScene, animate: Bool = true, morph: Bool = false) {
        let board = prepared.board
        // Rebuild MORPH: capture where every pick sits on screen RIGHT NOW — read from the LIVE buffers, not
        // the outgoing build, so a just-committed drag SETTLES from where the user dropped it instead of
        // replaying from its old home. Matched picks then glide to their new spot; a rebuild never hard-cuts.
        var oldPos: [String: SIMD3<Float>] = [:]
        if morph, picks.count <= Self.morphMaxPicks, board.picks.count <= Self.morphMaxPicks {
            for e in picks {
                guard let g = groups[e.shape], let buf = g.buffer, e.local < g.count else { continue }
                let t = buf.contents().advanced(by: MemoryLayout<GPUInstance>.stride * e.local)
                    .load(as: simd_float4x4.self).columns.3
                oldPos[NodeID.of(e.target)] = SIMD3<Float>(t.x, t.y, t.z)
            }
        }
        // The outgoing world's tables (half a million picks, their string index, the instance buffers) are released on a
        // background queue: freeing them here was a visible share of a big hand-over.
        let retired = (picks, pickIsland, picker, groups, baseColorsByClass, keepBits, pickIslandIndex)
        DispatchQueue.global(qos: .utility).async { withExtendedLifetime(retired) {} }
        morphList = []                  // stale indices — rebuilt below when morphing
        selectedGlobals = []
        flashPicks = []; flashEnd = 0   // a rebuild replaces `picks` → drop any in-flight command-flash (its indices are now stale)
        hoverGlobals = []               // …and the hover rim (same staleness; the next mouse move re-applies it)
        // (re)start the assemble-in reveal — unless this is a live watcher rebuild, where pushing the
        // start far into the past makes every shape's rise factor t=1 immediately (no replay on saves).
        sceneSetTime = animate ? CACurrentMediaTime() : CACurrentMediaTime() - 1000
        groups = prepared.groups
        baseColorsByClass = prepared.baseColors
        totalSolidInstances = prepared.solidCount
        picks = board.picks
        pickIsland = board.pickIsland
        pickFolder = board.pickFolder
        islandIndex = prepared.islandIndex
        pickIslandIndex = prepared.pickIslandIndex
        keepBits = prepared.keepBits
        plateCenters = board.plateCenters   // the live drag tumbles a plate about the SAME 3-D centre the build used
        plateBoundsByModule = board.plateBounds   // …and over the SAME footprint, so underground packages + sky beacons ride along
        picker = prepared.picker   // the pure pick table (aabbs + id index + BVH), built with the scene
        aabbs = picker.aabbs
        sceneBounds = prepared.bounds
        computeShadowMatrix()
        people.setBoardTargets(prepared.walkers)   // where the ambient walkers may roam (made with the scene, off-main)
        lastActivity = CACurrentMediaTime()  // a rebuild is activity → defer idle wandering
        auxDirty = true                      // new geometry → shadow/SSAO/reflection must re-render
        if !oldPos.isEmpty {
            for e in board.picks {
                guard let old = oldPos[NodeID.of(e.target)],
                      let insts = board.instancesByClass[e.shape], e.local < insts.count else { continue }
                let nt = insts[e.local].model.columns.3
                let delta = old - SIMD3<Float>(nt.x, nt.y, nt.z)
                guard simd_length(delta) > 0.01 else { continue }   // didn't move → nothing to glide
                let hi = min(e.local + e.count, insts.count)
                morphList.append(Morph(shape: e.shape, slice: e.local..<hi, delta: delta,
                                       finals: (e.local..<hi).map { insts[$0].model }))
            }
            morphStart = CACurrentMediaTime()
            advanceMorph(now: morphStart)   // seat matched picks at their OLD spot before the first frame shows
        }
        applyGitCodes()   // a fresh board carries no git state of its own: put the glow back on it
        if isolated == nil { stageIndex = 0 }   // a fade back across a rebuild: the old indices mean other islands now
        recomputeDistrictSets()   // a district stage: its surroundings again, by the new picks (a fold under way goes on)
        spotOut = []; folded = []; applySpotlight()   // …nor a spotlight: mark again what the step is not about (and fold)
        for i in districtGone.union(districtMoving) where i < picks.count { writeFlag(currentFlag(at: i), at: i) }
    }

    /// Which glyphs carry which working-tree change — poked in place (no rebuild), and re-applied to every new board.
    func setGitCodes(_ codes: [String: Float]) {
        guard codes != gitCodes else { return }
        let previous = gitCodes
        gitCodes = codes
        applyGitCodes(clearing: previous)
    }

    private static let gitOffset = MemoryLayout<GPUInstance>.offset(of: \GPUInstance.git)!

    // MARK: spotlight (B3) — what a walk-through step is not about fades out

    /// The files a walk-through step is about (nil: no spotlight). Their glyphs — files, or the functions in them — keep
    /// their look; every other glyph, package and channel fades toward a dim grey (bit 8 of its flags, eased by
    /// `spotAmount`). Island plates stay: they are where things are.
    private(set) var spotlight: Set<String>?
    private var spotOut: Set<Int> = []        // pick indices marked outside
    private var spotTarget: Float = 0, spotAmount: Float = 0
    /// Under Reduce Motion the spotlight cuts instead of easing.
    var spotlightCuts = false
    static let spotOutBit: UInt32 = 0x100
    static let spotFloor: Float = 0.22        // the brightness what is outside fades to

    func setSpotlight(_ files: Set<String>?) {
        guard files != spotlight else { return }
        spotlight = files
        spotTarget = (files != nil || isolated != nil) ? 1 : 0
        if spotlightCuts { spotAmount = spotTarget }
        applySpotlight()
    }

    /// Dissect: one island is the stage. Every other island folds away (plate, buildings, packages, channels — bit
    /// 0x1000) on the spotlight's ease and, once folded, is culled from every draw list: the GPU spends nothing on a
    /// world the person stepped out of (Chromium: half a million buildings off stage). What hangs off the stage island
    /// stays. A walk-through's spotlight wins while one runs. nil: the world, unfolding back on the same ease.
    private(set) var isolated: String?
    /// …and, focused inside it, a district: its siblings recede too.
    private(set) var isolatedDistrict: String?
    /// …or a district DISSECTED inside it — the stage is that district (the user, 2026-12-10: "why we cannot dissect and
    /// explode even deeper?"): everything else of the island folds away (bit 0x200) on the same ease and, once folded,
    /// leaves every list — the island's world, one level down. The focused district, inside it, greys its own siblings.
    private(set) var stageDistrict: String?
    func setIsolation(_ island: String?, district: String? = nil, stage: String? = nil) {
        let district = island == nil ? nil : district, stage = island == nil ? nil : stage
        guard island != isolated || district != isolatedDistrict || stage != stageDistrict else { return }
        let sameIsland = island != nil && island == isolated, fromDistrict = stageDistrict
        isolated = island; isolatedDistrict = district; stageDistrict = stage
        spotTarget = (spotlight != nil || island != nil) ? 1 : 0
        if spotlightCuts { spotAmount = spotTarget }
        var moved = Set<Int>()
        if sameIsland { if fromDistrict != stage { moved = restageDistrict(from: fromDistrict) } }
        else { moved = endDistrictStage() }
        applySpotlight()
        for i in moved where i < picks.count { writeFlag(currentFlag(at: i), at: i) }
    }

    /// The island stage itself changed (stepped out, or another island): a move under way lands, and what was off a
    /// district stage stays folded — 0x1000 folds on the spotlight's ease, so it comes back WITH the world as that
    /// unfolds, and its marks come off when the world is back (`applySpotlight`).
    private func endDistrictStage() -> Set<Int> {
        let moving = districtMoving
        if districtTarget >= 1 { districtGone.formUnion(districtMoving) }
        districtMoving = []; districtAmount = 0; districtTarget = 0; districtFrom = nil
        return moving
    }

    // A district stage's surroundings (on the stage island): folded all the way — `districtGone`, written 0x1000 so the
    // cull drops them with the world — or on their way, out or back, on their own ease (`districtMoving`, 0x2000 at
    // `districtAmount`, the shaders' `u.spotlight.w`). Both are derived from the stages, never from pick indices, so a
    // rebuild landing mid-ease recomputes them (`recomputeDistrictSets`) instead of cutting the fold.
    private var districtGone: Set<Int> = [], districtMoving: Set<Int> = []
    private var districtAmount: Float = 0, districtTarget: Float = 0
    private var districtFrom: String?        // the district stage the motion under way started from (nil: the island)
    static let districtMovingBit: UInt32 = 0x2000

    /// The picks of the stage island that aren't on district stage `d` (none when `d` is nil: the island is the stage).
    private func offDistrictStage(_ d: String?) -> Set<Int> {
        guard let d, let island = isolated, let idx = islandIndex[island] else { return [] }
        var out = Set<Int>()
        for i in pickIslandIndex.indices where pickIslandIndex[i] == idx && i < picks.count {
            // A loose-files or leftovers plate picks as its island but is part of its folder: it stays on that folder's
            // stage (and its parents'), and goes with the rest anywhere else.
            let on = pickFolder[i].map { $0 == d || $0.hasPrefix(d + "/") } ?? Self.onDistrictStage(picks[i].target, district: d)
            if !on { out.insert(i) }
        }
        return out
    }
    /// Whether pick `i` is off the district stage now, or folding away from it.
    private func offDistrict(_ i: Int) -> Bool { districtGone.contains(i) || (districtTarget >= 1 && districtMoving.contains(i)) }

    /// The district stage moved (from `from` to `stageDistrict`): what leaves it folds away on the ease, what comes back
    /// unfolds on it; a move under way lands first. Returns the picks whose flags changed.
    private func restageDistrict(from: String?) -> Set<Int> {
        let before = districtGone.union(districtMoving)
        districtAmount = districtTarget   // a move under way lands
        let off = offDistrictStage(stageDistrict), was = offDistrictStage(from)
        districtFrom = from
        if !off.subtracting(was).isEmpty { districtAmount = 0; districtTarget = 1 }        // going in: they fold away
        else if !was.subtracting(off).isEmpty { districtAmount = 1; districtTarget = 0 }   // coming out: they come back
        if spotlightCuts { districtAmount = districtTarget }
        recomputeDistrictSets()
        return before.union(districtGone).union(districtMoving)
    }
    /// The sets for the stages and the ease as they are now (after a stage move, a rebuild, or the ease landing).
    private func recomputeDistrictSets() {
        let off = offDistrictStage(stageDistrict)
        guard districtAmount != districtTarget else { districtGone = off; districtMoving = []; return }
        let was = offDistrictStage(districtFrom)
        if districtTarget >= 1 { districtGone = off.intersection(was); districtMoving = off.subtracting(was) }
        else { districtGone = off; districtMoving = was.subtracting(off) }
    }

    /// A district's pick (dissect): its box, and whether it is a piece's round plate (vs a neighbourhood's footprint).
    func districtOutline(_ path: String) -> (min: SIMD3<Float>, max: SIMD3<Float>, round: Bool)? {
        for e in picks { if case .district(_, let p, _) = e.target, p == path { return (e.mn, e.mx, e.count > 0) } }
        return nil
    }

    /// The picks of one island, as a box (its plate, its pieces, its buildings) — nil when it isn't on the board.
    /// All of folder `path` as drawn now — its plate, or (taken apart, when it has no plate of its own) its pieces, its
    /// neighbourhoods and its buildings: what a district's fit frames. It used to look for the district's own pick, so a
    /// district taken apart was never framed (the camera stayed low and close, its pieces running off the screen).
    func districtExtent(_ path: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude), mx = -mn, any = false
        let inner = path + "/"
        for (i, e) in picks.enumerated() where !folded.contains(i) {
            let inside: Bool
            switch e.target {
            case .district(_, let p, _): inside = p == path || p.hasPrefix(inner)
            case .cluster(_, let p, _, _, _, _): inside = p == path || p.hasPrefix(inner)
            case .file(let p): inside = p.hasPrefix(inner)
            case .function(let f): inside = f.filePath.hasPrefix(inner)
            case .base, .package, .channel: inside = false
            }
            if inside { mn = simd_min(mn, e.mn); mx = simd_max(mx, e.mx); any = true }
        }
        return any ? (mn, mx) : nil
    }

    func islandExtent(_ key: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude), mx = -mn, any = false
        for (i, e) in picks.enumerated() where i < pickIsland.count && pickIsland[i] == key {
            mn = simd_min(mn, e.mn); mx = simd_max(mx, e.mx); any = true
        }
        return any ? (mn, mx) : nil
    }

    /// Whether pick `e` is outside the spotlight `files`.
    nonisolated static func isOutside(_ target: HoverTarget, of files: Set<String>) -> Bool {
        switch target {
        case .file(let p): return !files.contains(p)
        case .function(let f): return !files.contains(f.filePath)
        case .package, .channel: return true
        case .base: return false
        case .cluster(_, let p, _, _, _, _): return !files.contains { $0 == p || $0.hasPrefix(p + "/") }
        case .district(_, let p, _): return !files.contains { $0.hasPrefix(p + "/") }
        }
    }

    /// Whether pick `target` is on the stage: `district` nil — anything of the island; else what lies in that folder
    /// (the island's own plate, packages and channels stay: they are the island's, not a neighbour's).
    nonisolated static func onStage(_ target: HoverTarget, district: String?) -> Bool {
        guard let d = district else { return true }
        func under(_ p: String) -> Bool { p.hasPrefix(d + "/") }
        switch target {
        case .file(let p): return under(p)
        case .function(let f): return under(f.filePath)
        case .district(_, let p, _): return p == d || under(p)
        case .cluster(_, let p, _, _, _, _): return p == d || under(p) || d.hasPrefix(p + "/")
        case .base, .package, .channel: return true
        }
    }

    /// Whether pick `target` stays when district `d` is the stage: only what lies in that folder — its files, functions,
    /// pieces and neighbourhoods. The island's plate, packages and channels are the whole island's (its outside calls,
    /// its sky): on one district's stage they would speak for files that aren't there, so they fold with the siblings.
    nonisolated static func onDistrictStage(_ target: HoverTarget, district d: String) -> Bool {
        func under(_ p: String) -> Bool { p.hasPrefix(d + "/") }
        switch target {
        case .file(let p): return under(p)
        case .function(let f): return under(f.filePath)
        case .district(_, let p, _): return p == d || under(p)
        case .cluster(_, let p, _, _, _, _): return p == d || under(p)
        case .base, .package, .channel: return false
        }
    }

    /// Whether, under a step's spotlight, pick `target` (on `island`) folds away (C3): the packages and channels of an
    /// island the step isn't about — those of the step's own islands stay. One rule for the renderer and for what the
    /// step's camera counts as in the way (StepView).
    nonisolated static func folds(_ target: HoverTarget, island: String?, stepIslands: Set<String>) -> Bool {
        switch target {
        case .package, .channel: return !(island.map(stepIslands.contains) ?? false)
        default: return false
        }
    }
    static let foldBit: UInt32 = 0x200
    /// Off the stage (dissect): another island's plate, buildings, packages and channels. The shaders set it, with the
    /// grey bit, on every instance whose island isn't the stage (`stageFlags`); it folds like `foldBit`, and once the
    /// spotlight is all the way up the cull leaves it out of every list (`GPUCullParams.offStage`). Nothing writes it
    /// per instance: the stage is ONE number (it was ~250k flag pokes on the main actor on Chromium).
    static let offStageBit: UInt32 = 0x1000
    /// The stage island's index as the shaders and the cull see it (`u.spotlight.z`): set while an island is dissected,
    /// kept while the world unfolds back after it (so the fade is seen), 0 once it has.
    private(set) var stageIndex: UInt32 = 0
    /// A stage that isn't on the board: no island has this index, so everything is off it.
    private static let absentStage: UInt32 = 1 << 23
    /// The dissected island's picks, as a ground rect — where devnions walk and what overlays clip to while it is the stage.
    private(set) var stageBox: GroundRect?
    /// Whether the world off the stage is folded all the way, so the cull drops it (its instances cost nothing).
    var offStageCulled: Bool { stageIndex != 0 && spotAmount >= 1 }
    /// Whether pick `i` is off the stage now (folding away, folded, or unfolding back).
    func isOffStage(_ i: Int) -> Bool {
        (stageIndex != 0 && i < pickIslandIndex.count && pickIslandIndex[i] != stageIndex) || offDistrict(i)
    }
    /// How many picks are off the stage now (tests, the MCP scene report). O(picks): not for a frame.
    var offStageCount: Int { stageIndex == 0 ? 0 : pickIslandIndex.reduce(0) { $0 + ($1 != stageIndex ? 1 : 0) } }
    /// The island index pick `i` carries (tests: what the shaders compare against the stage).
    func islandIndexForTest(pick i: Int) -> UInt32? { pickIslandIndex.indices.contains(i) ? pickIslandIndex[i] : nil }
    /// Bits a pick's instances carry from the build and keep through every state write (a blueprint ghost: 0x400,
    /// building: 0x800) — `writeFlag` rewrites the whole word, so without this a hover would turn a ghost solid.
    private var keepBits: [Int: UInt32] = [:]
    private var folded: Set<Int> = []   // pick indices folded away under the spotlight (C3)

    private func applySpotlight() {
        // While fading out, keep the marks so the fade is visible; they clear when the amount reaches 0 (advance).
        var next = Set<Int>(), fold = Set<Int>()
        var box: GroundRect?
        if let files = spotlight {
            stageIndex = 0   // a walk-through's spotlight wins over the stage
            for (i, e) in picks.enumerated() where Self.isOutside(e.target, of: files) { next.insert(i) }
            var lit = Set<String>()   // the step's islands: those holding its files
            for (i, e) in picks.enumerated() where i < pickIsland.count {
                switch e.target {
                case .file, .function: if !Self.isOutside(e.target, of: files), let k = pickIsland[i] { lit.insert(k) }
                default: break
                }
            }
            for (i, e) in picks.enumerated() where Self.folds(e.target, island: i < pickIsland.count ? pickIsland[i] : nil, stepIslands: lit) {
                fold.insert(i)
            }
        } else if let stage = isolated {
            // The rest of the world is ONE comparison in the shaders (`stageFlags`); only the stage's own picks are
            // visited here — for its footprint, and, inside a focused district, the siblings that recede.
            let idx = islandIndex[stage] ?? Self.absentStage
            stageIndex = idx
            var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            let district = isolatedDistrict
            for i in pickIslandIndex.indices where pickIslandIndex[i] == idx && i < picks.count {
                let e = picks[i]
                // A district stage: what isn't in it greys as it folds away, and leaves the stage's footprint (overlays
                // clip to it, devnions walk in it, the fit frames it).
                if offDistrict(i) { next.insert(i); continue }
                lo = simd_min(lo, SIMD2(e.mn.x, e.mn.z)); hi = simd_max(hi, SIMD2(e.mx.x, e.mx.z))
                if district != nil, !Self.onStage(e.target, district: district) { next.insert(i) }   // a sibling district recedes
            }
            if lo.x <= hi.x { box = GroundRect(min: lo, max: hi) }
        } else if spotAmount > 0.001 {
            next = spotOut; fold = folded   // fading back: keep the marks (and the stage) so the unfold shows
        } else {
            stageIndex = 0
        }
        // The world is back: what was off a district stage, unfolded with it, is plain again.
        var cleared = Set<Int>()
        if isolated == nil, stageIndex == 0, !districtGone.isEmpty { cleared = districtGone; districtGone = [] }
        let changed = next.symmetricDifference(spotOut).union(fold.symmetricDifference(folded)).union(cleared)
        spotOut = next; folded = fold
        stageBox = box
        people.setStage(isolated, box: stageBox)   // devnions walk only where something is drawn
        picker.hidden = districtGone.isEmpty && districtMoving.isEmpty ? fold   // a folded thing can't be hovered or clicked…
            : fold.union(districtGone).union(districtMoving)
        picker.stage = stageIndex != 0 ? (pickIslandIndex, stageIndex) : nil   // …nor anything off the stage
        for i in changed where i < picks.count { writeFlag(currentFlag(at: i), at: i) }
    }

    /// The interaction state an instance shows now (hover over the base state).
    private func currentFlag(at i: Int) -> UInt32 { hoverGlobals.contains(i) ? 5 : baseFlag(at: i) }

    /// Write each changed glyph's git code into its instances — through the pick index, so the cost is the number of
    /// glyphs that changed (now or before: `previous` are zeroed when they no longer carry a change), not the board's
    /// size. A fresh board's instances carry none.
    private func applyGitCodes(clearing previous: [String: Float] = [:]) {
        var keys = Set(gitCodes.keys)
        keys.formUnion(previous.keys)
        for key in keys {
            var value = gitCodes[key] ?? 0
            for gi in picker.indices(forID: key) where gi < picks.count {
                let e = picks[gi]
                switch e.target { case .file, .function: break; default: continue }
                guard let buf = groups[e.shape]?.buffer else { continue }
                let bound = groups[e.shape]?.count ?? 0
                for k in e.local..<(e.local + e.count) where k < bound {
                    buf.contents().advanced(by: MemoryLayout<GPUInstance>.stride * k + Self.gitOffset)
                        .copyMemory(from: &value, byteCount: 4)
                }
            }
        }
    }

    // MARK: rebuild morph — a rebuild GLIDES matched picks from where they were (no pops)

    private struct Morph { let shape: ShapeClass; let slice: Range<Int>; let delta: SIMD3<Float>; let finals: [simd_float4x4] }
    private var morphList: [Morph] = []
    private var morphStart: CFTimeInterval = 0
    static let morphDuration: CFTimeInterval = 0.35
    var morphActive: Bool { !morphList.isEmpty }

    /// Ease every morphing pick toward its final transform; writes model matrices in-buffer (the same
    /// in-flight-tolerant poke the live plate drag uses). Called once per frame from `draw`.
    private func advanceMorph(now: CFTimeInterval) {
        guard !morphList.isEmpty else { return }
        let t = Float(min(1, max(0, (now - morphStart) / Self.morphDuration)))
        let e = t * t * (3 - 2 * t)   // smoothstep
        for m in morphList {
            guard let g = groups[m.shape], let buf = g.buffer else { continue }
            let off = SIMD4<Float>(m.delta * (1 - e), 0)
            for (j, k) in m.slice.enumerated() where k < g.count {
                var model = m.finals[j]
                model.columns.3 += off
                withUnsafeBytes(of: &model) {
                    buf.contents().advanced(by: MemoryLayout<GPUInstance>.stride * k)
                        .copyMemory(from: $0.baseAddress!, byteCount: 64)
                }
            }
        }
        auxDirty = true   // geometry moved → shadow/SSAO/reflection follow the glide
        if t >= 1 { morphList = [] }
    }

    /// Land an in-flight rebuild morph on its finals NOW. The drag paths call this before capturing buffer
    /// models, so a grab never bakes a mid-morph pose in as its base transform.
    func finishMorph() {
        guard !morphList.isEmpty else { return }
        advanceMorph(now: morphStart + Self.morphDuration)
    }

    /// Cache the SURFACE-stratum bounds (boxes above the ground) once per scene — the shadow frustum is then
    /// re-fit to them every frame in `updateLighting` (cheap), so a camera-following headlight stays correct.
    private func computeShadowMatrix() {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var any = false
        for (a, b) in aabbs where b.y > 0.05 {   // surface stratum only
            mn = simd_min(mn, a); mx = simd_max(mx, b); any = true
        }
        if !any { mn = SIMD3<Float>(-12, 0, -12); mx = SIMD3<Float>(12, 8, 12) }
        mn.y = min(mn.y, 0)   // include the ground plane (it receives shadows)
        shadowMN = mn; shadowMX = mx
        shadowFitsView = max(mx.x - mn.x, mx.z - mn.z) > Self.wholeSceneShadowExtent
        // Size the camera's clip range to the scene so off-centre plates don't cross a clip plane while
        // orbiting (the "edge plates vanish on rotation" bug). Full diagonal + margin covers a re-centred orbit.
        camera.sceneRadius = simd_length(mx - mn) + 20
        updateLighting()
    }

    /// Past this extent one shadow map over the whole scene is too coarse (2,048 texels over Chromium's 259 units: ~8 per
    /// unit, close-up shadows were smudges), so the shadow frustum covers what the camera sees instead.
    nonisolated static let wholeSceneShadowExtent: Float = 128
    /// The shadow frustum follows the view (a big world) rather than covering the whole scene once.
    private(set) var shadowFitsView = false

    /// The part of the scene the camera sees — where its view's corner rays meet the ground — grown by what can cast
    /// into it (the tallest building's reach), clamped to the scene. The whole scene when the view takes it all in.
    private func viewFittedShadowBounds() -> (SIMD3<Float>, SIMD3<Float>) {
        let mn = shadowMN, mx = shadowMX
        let inv = camera.viewProjection(aspect: aspect).inverse
        var lo = SIMD2<Float>(camera.target.x, camera.target.z), hi = lo
        for (x, y) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
            let a4 = inv * SIMD4<Float>(x, y, 0, 1), b4 = inv * SIMD4<Float>(x, y, 1, 1)
            let a = SIMD3(a4.x, a4.y, a4.z) / a4.w, b = SIMD3(b4.x, b4.y, b4.z) / b4.w
            let d = b - a
            // Where the corner ray reaches the ground (within the view's depth), else as far as the view goes.
            let t = abs(d.y) > 1e-5 ? (0 - a.y) / d.y : 2
            let p = (t >= 0 && t <= 1) ? a + d * t : b
            lo = simd_min(lo, SIMD2(p.x, p.z)); hi = simd_max(hi, SIMD2(p.x, p.z))
        }
        let reach = (mx.y - mn.y) * 1.5 + 2
        lo = simd_max(lo - reach, SIMD2(mn.x, mn.z)); hi = simd_min(hi + reach, SIMD2(mx.x, mx.z))
        guard lo.x < hi.x, lo.y < hi.y else { return (mn, mx) }
        return (SIMD3(lo.x, mn.y, lo.y), SIMD3(hi.x, mx.y, hi.y))
    }

    /// Per-frame: resolve the key direction for the current `lightMode` (a headlight rides the camera), then
    /// re-fit the directional-shadow ortho frustum to the cached surface bounds along that direction.
    func updateLighting() {
        switch lightMode {
        case .studio, .flat:
            let az = keyAzimuthDeg * .pi / 180, el = keyElevationDeg * .pi / 180   // USER light position
            // light comes FROM (az,el) above the horizon → travels toward the scene = the opposite direction.
            keyDir = -simd_normalize(SIMD3<Float>(cos(el) * cos(az), sin(el), cos(el) * sin(az)))
            fillDir = SIMD3<Float>(0.55, -0.35, 0.50)
        case .headlight:
            let fwd = simd_normalize(camera.target - camera.eye)        // view direction (into the scene)
            var right = simd_cross(fwd, SIMD3<Float>(0, 1, 0))
            right = simd_length(right) < 1e-3 ? SIMD3<Float>(1, 0, 0) : simd_normalize(right)
            let camUp = simd_cross(right, fwd)
            // light over the viewer's shoulder: travels forward (into screen) + down (from above) + sideways.
            keyDir = simd_normalize(fwd - camUp * headlightUp - right * headlightSide)
            fillDir = simd_normalize(fwd + camUp * 0.5)                 // gentle cool fill from below the viewer (lifts undersides)
        }
        let (mn, mx) = shadowFitsView ? viewFittedShadowBounds() : (shadowMN, shadowMX)
        let center = (mn + mx) * 0.5
        let radius = simd_length(mx - mn) * 0.5 + 0.5
        let L = simd_normalize(keyDir)
        let eye = center - L * (radius * 2.0)
        let up = abs(L.y) > 0.95 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(0, 1, 0)   // robust for any key dir
        let lightView = lookAtRH(eye: eye, center: center, up: up)

        var lmn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var lmx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for cx in [mn.x, mx.x] { for cy in [mn.y, mx.y] { for cz in [mn.z, mx.z] {
            let p = lightView * SIMD4<Float>(cx, cy, cz, 1)
            lmn = simd_min(lmn, SIMD3<Float>(p.x, p.y, p.z))
            lmx = simd_max(lmx, SIMD3<Float>(p.x, p.y, p.z))
        }}}
        let pad = (lmx.x - lmn.x) * 0.04 + 0.3
        var lo = SIMD2<Float>(lmn.x - pad, lmn.y - pad), hi = SIMD2<Float>(lmx.x + pad, lmx.y + pad)
        if shadowFitsView {
            // Fitted to the view, the frustum moves with the camera: its size steps (~19%) instead of following every
            // zoom, and its centre snaps to whole texels — so shadow edges hold still while you pan, as in a game.
            let ext = max(hi.x - lo.x, hi.y - lo.y, 1)
            let q = exp2((log2(ext) * 4).rounded(.up) / 4)
            let texel = q / Float(RenderConfig.shadowSize)
            let c = (((lo + hi) * 0.5) / texel).rounded(.down) * texel
            lo = c - q / 2; hi = c + q / 2
        }
        // RH view space looks down -z; distance-along-forward = -z (nearest = largest z).
        let ortho = orthographicRH(left: lo.x, right: hi.x, bottom: lo.y, top: hi.y,
                                   near: -lmx.z - pad, far: -lmn.z + pad)
        lightViewProj = ortho * lightView
    }

    // MARK: picking
    // The pure ray-OBB / marquee / hover / bbox math lives in `ScenePicker` (GPU-free, unit-tested);
    // these are thin forwarders preserving the EXACT external API that BoardViewport/AppActions call.
    // `setSelection`/`writeFlag` stay here because they poke the GPU instance buffers.

    /// Pick the function/file/package/channel under a ray (no side effects). The glow is driven
    /// separately by `setSelection`, off the selection set — so click, marquee, and MCP all share it.
    func pick(origin: SIMD3<Float>, dir: SIMD3<Float>) -> HoverTarget? {
        picker.pick(origin: origin, dir: dir)
    }
    /// Unified RTS interactive pick (exact surface → forgiving blueprint node → backdrop container/plate).
    func pickInteractive(origin: SIMD3<Float>, dir: SIMD3<Float>) -> HoverTarget? {
        picker.pickInteractive(origin: origin, dir: dir)
    }
    /// Front-to-back target stack under a ray (backdrop plate last) — the click-through cycle source.
    func pickAll(origin: SIMD3<Float>, dir: SIMD3<Float>) -> [HoverTarget] {
        picker.pickAll(origin: origin, dir: dir)
    }
    /// Near-miss pick assist — the closest small glyph within `inflate` world units of the ray.
    func pickNear(origin: SIMD3<Float>, dir: SIMD3<Float>, inflate: Float) -> HoverTarget? {
        picker.pickNear(origin: origin, dir: dir, inflate: inflate)
    }

    /// Forgiving grab: does the ray pass within `inflate` world units of any pick in `ids`? (The file-drag
    /// arm test for tiny selected glyphs — see ScenePicker.rayHitsAny.)
    func rayHitsAny(ids: Set<String>, origin: SIMD3<Float>, dir: SIMD3<Float>, inflate: Float) -> Bool {
        picker.rayHitsAny(ids: ids, origin: origin, dir: dir, inflate: inflate)
    }

    /// Glow exactly the instances named by `ids` (canonical NodeIDs), clearing any others — the single
    /// source of selection highlight. Each flag write is one atomic 4-byte store (see `writeFlag`);
    /// diffing against the current set keeps it to only what changed.
    /// Past this many selected glyphs the selection is drawn as a haze over the region (state 7), not a rim per glyph.
    var bulkSelectionGlyphs = 2_000
    /// The flag a selected glyph carries now: the rim (1), or the haze of a big selection (7).
    private var selectedFlag: UInt32 = 1

    func setSelection(_ ids: Set<String>) {
        var indices = Set<Int>()
        for id in ids { indices.formUnion(picker.indices(forID: id)) }   // ALL copies of a shared node glow
        for i in selectedGlobals.subtracting(indices) { writeFlag(hoverGlobals.contains(i) ? 5 : 0, at: i) }   // a deselect under the cursor falls back to the hover rim
        let flag: UInt32 = indices.count > bulkSelectionGlyphs ? 7 : 1
        // Crossing the bulk line restyles what stays selected; otherwise only the newly selected are written.
        let toWrite = flag == selectedFlag ? indices.subtracting(selectedGlobals) : indices
        selectedFlag = flag
        // A glyph mid command-flash keeps its green pulse — clearIslandFlash restores its selection flag
        // when the pulse ends (writing here would stomp a reveal's flash the same frame it started).
        for i in toWrite where !flashPicks.contains(i) { writeFlag(flag, at: i) }
        selectedGlobals = indices
    }

    /// Canonical NodeIDs whose pick centre projects inside a screen rectangle (top-left origin, y down) —
    /// the marquee / area-select hit test. Uses the camera's current view-projection.
    func idsInScreenRect(_ rect: CGRect, viewSize: CGSize) -> Set<String> {
        guard viewSize.width > 0, viewSize.height > 0 else { return [] }
        let vp = camera.viewProjection(aspect: Float(viewSize.width / viewSize.height))
        return picker.idsInScreenRect(rect, viewProjection: vp, viewSize: viewSize)
    }

    /// World AABB of a single pick (canonical NodeID) — for an RTS-style per-shape selection marker.
    func pickAABB(forID id: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        picker.pickAABB(forID: id)
    }

    /// Union world AABB of the picks named by `ids` (canonical NodeIDs) — used to draw a group's bounding
    /// region outline. nil if none of the ids resolve to a current pick (e.g. functions in file view).
    func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        picker.boundingBox(ofIDs: ids)
    }

    /// The box of everything drawn now — made with the scene (off-main); only a spotlight's folds need a pass, and that
    /// one reads the boxes in place instead of copying half a million picks (`pickBoxes`) to union them.
    func shownBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard !folded.isEmpty || stageIndex != 0 else { return sceneBounds }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for i in aabbs.indices where !folded.contains(i) && !isOffStage(i) {
            lo = simd_min(lo, aabbs[i].0); hi = simd_max(hi, aabbs[i].1)
        }
        return lo.x <= hi.x ? (lo, hi) : nil
    }
    private var sceneBounds: (min: SIMD3<Float>, max: SIMD3<Float>)?

    func pickBoxes() -> [BoardPickBox] {
        picks.indices.filter { !folded.contains($0) && !isOffStage($0) }.map { i in   // folded away / off the stage: not on the board now
            BoardPickBox(mn: picks[i].mn, mx: picks[i].mx, target: picks[i].target,
                         island: i < pickIsland.count ? pickIsland[i] : nil)
        }
    }

    /// Hover: pick + project the target's top-center to a view-space point for a card.
    func hoverInfo(origin: SIMD3<Float>, dir: SIMD3<Float>, viewSize: CGSize) -> (target: HoverTarget, point: CGPoint)? {
        let asp = viewSize.height > 0 ? Float(viewSize.width / viewSize.height) : 1
        return picker.hoverInfo(origin: origin, dir: dir,
                                viewProjection: camera.viewProjection(aspect: asp), viewSize: viewSize)
    }

    // Writes the glow flag into the shared instance buffer. This buffer is single-buffered and may
    // be read by an in-flight frame, but each write is a single 4-byte store to a 4-byte-aligned
    // offset (stride 112 and the flags offset are both multiples of 4), which is atomic on Apple
    // Silicon — so the GPU reads either the old or new flag, never a torn value. Worst case is one
    // frame of stale glow on a click, which is imperceptible; no other instance field is touched.
    private static let flagsOffset = MemoryLayout<GPUInstance>.offset(of: \.flags)!   // SSOT, not a magic 84
    private func writeFlag(_ state: UInt32, at gi: Int) {
        var value = spotOut.contains(gi) ? state | Self.spotOutBit : state   // the spotlight bit rides every state
        if folded.contains(gi) { value |= Self.foldBit }                         // …and so does the fold (C3)
        if districtGone.contains(gi) { value |= Self.offStageBit }               // off a district stage: folded, culled
        else if districtMoving.contains(gi) { value |= Self.districtMovingBit }  // …or on its way, on its own ease
        value |= keepBits[gi] ?? 0
        let e = picks[gi]
        guard let buf = groups[e.shape]?.buffer else { return }
        let bound = groups[e.shape]?.count ?? 0
        for k in e.local..<(e.local + e.count) where k < bound {   // whole file / resistor, not one slice
            let byteOffset = MemoryLayout<GPUInstance>.stride * k + Self.flagsOffset
            withUnsafeBytes(of: value) { raw in
                buf.contents().advanced(by: byteOffset).copyMemory(from: raw.baseAddress!, byteCount: 4)
            }
        }
    }

    // MARK: hover highlight

    /// The pick currently wearing the hover rim (flag 5), or nil. Index into `picks`.
    private var hoverGlobals: Set<Int> = []   // hover rim on every copy of the pointed-at node

    /// A faint rim on whatever is under the cursor (flag 5) — the instant "you're pointing at THIS"
    /// affordance, quieter than selection. Never covers a meaningful state (selected / flashing / mid-drag);
    /// on hover-off it restores exactly the flag the covered state would have (selection may have landed
    /// while hovered).
    func setHover(id: String?) {
        let next = Set((id.map { picker.indices(forID: $0) } ?? []).filter { $0 < picks.count })
        guard next != hoverGlobals else { return }
        for old in hoverGlobals where old < picks.count { writeFlag(baseFlag(at: old), at: old) }
        hoverGlobals = []
        guard !glyphDragActive else { return }
        for i in next where baseFlag(at: i) == 0 {
            writeFlag(5, at: i)
            hoverGlobals.insert(i)
        }
    }
    /// What an instance's flag should be with no hover on it — the restore value for `setHover`.
    private func baseFlag(at i: Int) -> UInt32 {
        if selectedGlobals.contains(i) { return selectedFlag }
        if flashPicks.contains(i) { return 6 }
        return 0
    }

    /// A brief GREEN pulse on `key`'s plate — "order landed" after a move/group commit. Flags the island's
    /// plate pick(s) 6 — a real shader-side PULSE (bright pop, two throbs, ease-out; phase = scene time −
    /// `appearance.w`), distinct from the drop-target's steady green — and self-clears in the draw loop;
    /// a rebuild that lands first drops it in setScene. The plate isn't selected, so clearing to 0 is safe.
    static let flashDuration: CFTimeInterval = 0.6
    func flashIsland(_ key: String) {
        clearIslandFlash()
        flashPicks = picks.indices.filter { i in
            if case .base(let id) = picks[i].target { return id == key }   // the island's plate slab
            return false
        }
        guard !flashPicks.isEmpty else { flashEnd = 0; return }
        for i in flashPicks { writeFlag(6, at: i) }
        flashStart = CACurrentMediaTime()
        flashEnd = flashStart + Self.flashDuration
        auxDirty = true
    }
    /// A brief green pulse on ONE node's glyphs (canonical NodeID) — the agent's "show me THIS" reveal.
    /// A file in FUNCTION view pulses all of its function glyphs (it has no pick of its own there). Runs
    /// a beat longer than the island flash (small glyphs need the extra dwell to catch the eye).
    func flashNode(_ id: String) {
        clearIslandFlash()
        let idxs = picker.flashIndices(forID: id)
        guard !idxs.isEmpty else { return }
        flashPicks = idxs
        for i in idxs { writeFlag(6, at: i) }
        flashStart = CACurrentMediaTime()
        flashEnd = flashStart + Self.flashDuration * 2
        auxDirty = true
    }

    private func clearIslandFlash() {
        // Restore what the flash covered: the SELECTION rim first (a revealed node is always selected —
        // clearing to 0 left it rimless forever, since setSelection's diff never re-visits it), then the
        // hover rim, then plain.
        for i in flashPicks where i < picks.count {
            writeFlag(selectedGlobals.contains(i) ? selectedFlag : (hoverGlobals.contains(i) ? 5 : 0), at: i)
        }
        if !flashPicks.isEmpty { auxDirty = true }
        flashPicks = []; flashEnd = 0
    }

    // MARK: live plate move (drag without a rebuild)

    // While dragging a plate, transform ITS instances (full model matrix) directly in the shared buffer
    // each frame — so the plate glides AND spins under the cursor with no per-frame board rebuild (the
    // buttery RTS feel). The plate's instances are found by `PlateFootprint` — the SAME padded-footprint
    // SSOT (Scene/PlateTransformer.swift) the build's rotation pass uses, so this path and the build agree
    // by construction. `previewBounds`/`previewCenter` are exposed so the viewport rubber-bands its
    // overlays (links/decals/glows) through the same footprint + transform (a new overlay = one PlateRide
    // call, not a fourth hand-copied membership test).
    private var platePreview: [(shape: ShapeClass, index: Int, base: simd_float4x4)] = []
    private var previewFoot: PlateFootprint?   // the dragged plate's padded footprint (SSOT membership)
    /// The dragged plate's footprint as the 4-field tuple the viewport rubber-bands against (and
    /// RenderSnapshotTests.testPlateDragFootprintMatchesBuild locks). Backed by `previewFoot`.
    var previewBounds: (minX: Float, maxX: Float, minZ: Float, maxZ: Float)? { previewFoot?.bounds }
    private(set) var previewCenter = SIMD3<Float>(repeating: 0)
    private var plateCenters: [String: SIMD3<Float>] = [:]   // module → build's 3-D plate centre (incl. elevation)
    private var plateBoundsByModule: [String: Rect] = [:]    // module → build's plate footprint (live-drag selection territory)

    /// The build's 3-D centre of an island plate (base / slab / module key) — the ⌃-drag inspect-orbit pivot.
    func plateCenter(of key: String) -> SIMD3<Float>? { plateCenters[key] }

    func beginPlatePreview(module: String) { beginPlatePreview(modules: [module]) }

    /// Starts a live move of one island — or several, as one structure (C6): their instances ride the drag in the buffer,
    /// turning about the structure's centre. `previewCenter` is that centre (one island: its own 3-D plate centre).
    func beginPlatePreview(modules: [String]) {
        finishMorph()   // the capture below reads live buffer models — never bake a mid-morph pose in
        platePreview = []; previewFoot = nil
        var feet: [PlateFootprint] = []
        var centers: [SIMD3<Float>] = []
        for module in modules {
            let foot: PlateFootprint
            if let b = plateBoundsByModule[module] {
                // The plate's FULL territory — the same footprint the build rotates/moves (PlateFootprint is the
                // SSOT for the pad), so underground packages + sky beacons (which sit in the disc's outer region,
                // beyond the packed file boxes) ride the drag live instead of freezing and snapping on release.
                foot = PlateFootprint(rect: b)
            } else {   // fallback: bound the module's file picks (only if the build supplied no plate bounds)
                var aX = Float.greatestFiniteMagnitude, bX = -Float.greatestFiniteMagnitude
                var aZ = Float.greatestFiniteMagnitude, bZ = -Float.greatestFiniteMagnitude
                var any = false
                for p in picks {
                    if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                        aX = min(aX, p.mn.x); bX = max(bX, p.mx.x); aZ = min(aZ, p.mn.z); bZ = max(bZ, p.mx.z); any = true
                    }
                }
                guard any else { continue }
                let m = PlateFootprint.margin
                foot = PlateFootprint(minX: aX - m, maxX: bX + m, minZ: aZ - m, maxZ: bZ + m)
            }
            feet.append(foot)
            // Tumble about the build's true 3-D plate centre (incl. elevation), NOT y=0 — for a pitch/roll a
            // y=0 pivot would swing the plate through an arc and pop on commit; the build uses plateCenters too.
            centers.append(plateCenters[module] ?? SIMD3<Float>((foot.minX + foot.maxX) * 0.5, 0, (foot.minZ + foot.maxZ) * 0.5))
        }
        guard !feet.isEmpty else { return }
        focusRectBase = focusRect   // the lit (un-dimmed) zone follows the drag, so the plate keeps its light
        previewCenter = centers.reduce(.zero, +) / Float(centers.count)
        // The overlay rubber-band (links/decals/glows) rides the union of their footprints.
        previewFoot = feet.dropFirst().reduce(feet[0]) {
            PlateFootprint(minX: min($0.minX, $1.minX), maxX: max($0.maxX, $1.maxX), minZ: min($0.minZ, $1.minZ), maxZ: max($0.maxZ, $1.maxZ))
        }
        // Gather each island's CHILDREN by the explicit membership index — every pick whose island is one of these
        // contributes its instance range (surface boxes, the plate, underground libraries, sky beams): a move carries
        // exactly its own columns, never a neighbour caught in a bounding box. Falls back to the footprints only when
        // the build supplied no index.
        let set = Set(modules)
        if pickIsland.count == picks.count, pickIsland.contains(where: { $0.map(set.contains) ?? false }) {
            for (i, p) in picks.enumerated() where pickIsland[i].map(set.contains) ?? false {
                guard let buf = groups[p.shape]?.buffer, let bound = groups[p.shape]?.count else { continue }
                let base = buf.contents()
                for k in p.local..<(p.local + p.count) where k < bound {
                    let model = base.advanced(by: MemoryLayout<GPUInstance>.stride * k).load(as: simd_float4x4.self)
                    platePreview.append((p.shape, k, model))
                }
            }
        } else {
            for (shape, g) in groups {
                guard let buf = g.buffer, g.count > 0 else { continue }
                let base = buf.contents()
                for i in 0..<g.count {
                    let model = base.advanced(by: MemoryLayout<GPUInstance>.stride * i).load(as: simd_float4x4.self)
                    let t = model.columns.3
                    if feet.contains(where: { $0.contains(t.x, t.z) }) { platePreview.append((shape, i, model)) }
                }
            }
        }
    }

    /// Transform the previewed plate's instances by a total move (dx,dz) + tumble quaternion from drag-start.
    func updatePlatePreview(dx: Float, dz: Float, rotation q: simd_quatf) {
        updatePlatePreview(delta: SIMD3<Float>(dx, 0, dz), rotation: q)
    }
    /// …and in 3-D: `delta.y` raises or lowers (C6).
    func updatePlatePreview(delta: SIMD3<Float>, rotation q: simd_quatf) {
        let dx = delta.x, dz = delta.z
        let xform = plateTransform(delta: delta, rotation: q, center: previewCenter)
        for e in platePreview {
            guard let buf = groups[e.shape]?.buffer else { continue }
            var model = xform * e.base
            let off = MemoryLayout<GPUInstance>.stride * e.index
            withUnsafeBytes(of: &model) { buf.contents().advanced(by: off).copyMemory(from: $0.baseAddress!, byteCount: 64) }
        }
        // Slide the lit zone with the plate (translation only — the AABB dim is soft, in-place spin barely
        // shifts its centre), so the dragged plate stays bright instead of gliding into the dimmed region.
        if focusTarget > 0 { focusRect = focusRectBase + SIMD4<Float>(dx, dz, dx, dz) }
        auxDirty = true   // the in-buffer poke moved geometry → shadow/SSAO must follow
    }
    func endPlatePreview() { platePreview = []; previewFoot = nil; auxDirty = true }   // commit rebuild replaces geometry

    // MARK: live glyph move (drag SELECTED file glyphs without a rebuild)

    // The RTS "pick up and move" for files: lift the selected file glyphs and glide them under the cursor by
    // mutating their model matrices in the shared buffer each frame (no rebuild) — mirroring the plate preview
    // but selecting instances BY ID via the picker (the same map `setSelection` glows). The drop commits a
    // re-home (AppModel.moveFilesToIsland → sceneVersion bump → rebuild) that snaps them onto the target island;
    // a cancelled drag restores them, since without a commit no rebuild would.
    private var glyphPreview: [(shape: ShapeClass, index: Int, base: simd_float4x4)] = []
    var glyphDragActive: Bool { !glyphPreview.isEmpty }
    /// The island the dragged selection currently sits ≥`captureFraction` over (RTS "host slab captures when
    /// the files mostly overlap it"). Drives the drop target + the live glow; nil while straddling/off-island.
    private(set) var captureTargetKey: String?
    private var captureGlow: Int?                  // pick index of the plate currently glowing as the capture target
    private var dragSourceIslands: Set<String> = []   // islands the dragged glyphs STARTED on — never a capture target
    static let captureFraction: Float = 0.8        // ≥80% of the dragged glyphs inside a zone → it captures them
    /// Every island footprint as a bounding disc (key, centre, radius) — the SSOT both the capture test and the
    /// drag-source detection score against. Keyed by base + slab (the build fills `plateBounds` for both).
    private func islandZones() -> [(key: String, center: SIMD2<Float>, radius: Float)] {
        plateBoundsByModule.map { (key: $0.key, center: SIMD2<Float>($0.value.centerX, $0.value.centerZ),
                                   radius: max($0.value.w, $0.value.d) * 0.5) }
    }
    func beginGlyphDrag(ids: Set<String>) {
        setHover(id: nil)   // the drag flags (3/4) own the lifted glyphs now — never a stale hover rim under them
        finishMorph()       // the capture below reads live buffer models — never bake a mid-morph pose in
        glyphPreview = []
        for id in ids {
            guard let gi = picker.index(forID: id) else { continue }
            let e = picks[gi]
            guard let buf = groups[e.shape]?.buffer else { continue }
            let bound = groups[e.shape]?.count ?? 0
            let base = buf.contents()
            for k in e.local..<(e.local + e.count) where k < bound {   // whole file (all its slices), like writeFlag
                let model = base.advanced(by: MemoryLayout<GPUInstance>.stride * k).load(as: simd_float4x4.self)
                glyphPreview.append((e.shape, k, model))
            }
        }
        // Record the island(s) the selection currently sits on — proximity capture must NEVER target the source
        // (else a short drag inside a large slab keeps ≥80% over it, the drop resolves to home, and it snaps back).
        dragSourceIslands = []
        let zones = islandZones()
        for g in glyphPreview {
            let p = SIMD2<Float>(g.base.columns.3.x, g.base.columns.3.z)
            for z in zones where simd_distance_squared(p, z.center) <= z.radius * z.radius { dragSourceIslands.insert(z.key) }
        }
    }
    /// Translate the lifted glyphs by a total (dx,dz) ground move + a constant `lift` on Y, from drag-start,
    /// and re-evaluate which island they've drifted ≥`captureFraction` over (glowing that target).
    func updateGlyphDrag(dx: Float, dz: Float, lift: Float) {
        let target = captureTarget(dx: dx, dz: dz)
        let dragFlag: UInt32 = target != nil ? 3 : 4   // 3 = valid drop here (green), 4 = will snap back (red)
        for g in glyphPreview { writeGlyphModel(g, offset: SIMD4<Float>(dx, lift, dz, 0)); writeGlyphFlag(g, dragFlag) }
        setCaptureTarget(target)
        auxDirty = true
    }
    /// End the drag. `restore: true` puts the glyphs back (cancelled drop — no rebuild will); `false` leaves
    /// them at the drop point until the commit's rebuild replaces the geometry. Always clears the capture glow.
    func endGlyphDrag(restore: Bool) {
        for g in glyphPreview {
            if restore { writeGlyphModel(g, offset: .zero) }
            writeGlyphFlag(g, 1)   // back to "selected" cyan — the green/red drag tint was transient; a commit's rebuild re-applies selection anyway
        }
        setCaptureTarget(nil)
        glyphPreview = []; dragSourceIslands = []; auxDirty = true
    }
    /// The island whose zone holds ≥`captureFraction` of the dragged glyphs (highest fraction wins), else nil.
    /// Tests each glyph's CURRENT ground position (its captured origin + the live drag offset) against every
    /// island footprint (`plateBoundsByModule`, the same zones the plate-drag uses) as a bounding disc.
    private func captureTarget(dx: Float, dz: Float) -> String? {
        guard !glyphPreview.isEmpty else { return nil }
        let points = glyphPreview.map { SIMD2<Float>($0.base.columns.3.x + dx, $0.base.columns.3.z + dz) }
        return Self.captureZone(points: points, zones: islandZones(),
                                threshold: Self.captureFraction, excluding: dragSourceIslands)
    }
    /// Pure: the DESTINATION zone holding ≥`threshold` of `points` (highest fraction wins), as a bounding disc
    /// per zone, skipping `excluding` (the islands the drag came from). The testable core of the RTS "host slab
    /// captures when the files mostly overlap it" rule — and of why it can't capture the slab they're leaving.
    static func captureZone(points: [SIMD2<Float>],
                            zones: [(key: String, center: SIMD2<Float>, radius: Float)],
                            threshold: Float, excluding: Set<String> = []) -> String? {
        guard !points.isEmpty else { return nil }
        let n = Float(points.count)
        var best: (key: String, frac: Float)?
        for z in zones where !excluding.contains(z.key) {
            let r2 = z.radius * z.radius
            let inside = points.reduce(0) { let d = $1 - z.center; return $0 + (d.x * d.x + d.y * d.y <= r2 ? 1 : 0) }
            let frac = Float(inside) / n
            if frac >= threshold, best == nil || frac > best!.frac { best = (z.key, frac) }
        }
        return best?.key
    }
    /// Move the capture glow to `key`'s plate (clearing the previous), and record it as the drop target.
    private func setCaptureTarget(_ key: String?) {
        let idx = key.flatMap { picker.index(forID: $0) }
        if idx != captureGlow {
            if let old = captureGlow { writeFlag(0, at: old) }
            if let new = idx { writeFlag(2, at: new) }   // 2 = green drop-target (distinct from cyan selection)
            captureGlow = idx
        }
        captureTargetKey = key
    }
    private func writeGlyphModel(_ g: (shape: ShapeClass, index: Int, base: simd_float4x4), offset: SIMD4<Float>) {
        guard let buf = groups[g.shape]?.buffer else { return }
        var model = g.base; model.columns.3 += offset
        let off = MemoryLayout<GPUInstance>.stride * g.index
        withUnsafeBytes(of: &model) { buf.contents().advanced(by: off).copyMemory(from: $0.baseAddress!, byteCount: 64) }
    }
    /// Write the interaction flag of ONE lifted glyph instance (the drag valid/invalid tint). Same single-store
    /// atomic write as writeFlag, but addressed by instance index (glyphPreview is per-instance, not per-pick).
    private func writeGlyphFlag(_ g: (shape: ShapeClass, index: Int, base: simd_float4x4), _ value: UInt32) {
        guard let buf = groups[g.shape]?.buffer else { return }
        var v = value
        let off = MemoryLayout<GPUInstance>.stride * g.index + Self.flagsOffset
        withUnsafeBytes(of: &v) { buf.contents().advanced(by: off).copyMemory(from: $0.baseAddress!, byteCount: 4) }
    }
    var focusRectForTest: SIMD4<Float> { focusRect }                    // test seam: the lit-zone AABB (minX,minZ,maxX,maxZ)

    // Plate focus dim — fragments outside the selected plate's footprint dim by `focusDim`, eased toward
    // `focusTarget` each frame (a smooth fade). The footprint comes from the focused module's file picks;
    // on deselect we keep the last rect and just fade `focusDim` back to 0.
    private var focusRect = SIMD4<Float>(0, 0, 0, 0)
    private var focusRectBase = SIMD4<Float>(0, 0, 0, 0)   // focusRect at drag-start, so the lit zone rides the plate
    private var focusDim: Float = 0
    private var focusTarget: Float = 0

    func setFocus(module: String?) {
        guard let module else { focusTarget = 0; return }
        let margin: Float = 1.5
        // The focused island's footprint is the build's plate bounds for that key — base / slab / paradigm
        // module, whatever the active layout keys plates by. (The old paradigm-module file scan below never
        // matched in BASES mode, where an island key isn't a ParadigmClassifier module, so the active-island
        // "pop, dim the rest" was DEAD in the archipelago — the default view.)
        if let b = plateBoundsByModule[module] {
            focusRect = SIMD4<Float>(b.centerX - b.w * 0.5 - margin, b.centerZ - b.d * 0.5 - margin,
                                     b.centerX + b.w * 0.5 + margin, b.centerZ + b.d * 0.5 + margin)
            focusTarget = 1
            return
        }
        // Fallback (no plate bounds for this key): the paradigm-module file footprint.
        var mnX = Float.greatestFiniteMagnitude, mxX = -Float.greatestFiniteMagnitude
        var mnZ = Float.greatestFiniteMagnitude, mxZ = -Float.greatestFiniteMagnitude
        var any = false
        for p in picks {
            if case .file(let path) = p.target, ParadigmClassifier.module(of: path) == module {
                mnX = min(mnX, p.mn.x); mxX = max(mxX, p.mx.x); mnZ = min(mnZ, p.mn.z); mxZ = max(mxZ, p.mx.z); any = true
            }
        }
        guard any else { focusTarget = 0; return }
        focusRect = SIMD4<Float>(mnX - margin, mnZ - margin, mxX + margin, mxZ + margin)
        focusTarget = 1
    }

    // MARK: draw

    func draw(in view: MTKView) {
        _ = semaphore.wait(timeout: .distantFuture)
        let sem = semaphore
        frameIndex = (frameIndex + 1) % maxInFlight
        let ubuf = uniformBuffers[frameIndex]

        guard let drawable = view.currentDrawable,
              let cmd = context.queue.makeCommandBuffer() else {
            sem.signal(); return
        }
        // Read this frame's GPU time and draw counts the moment it completes — before the slot is released, so the
        // indirect records cannot have been reset for the next frame yet.
        let box = stats
        nonisolated(unsafe) let args = cullArgs[frameIndex]   // read only after the GPU finished with it, before release
        cmd.addCompletedHandler { cb in
            box.record(gpuMs: (cb.gpuEndTime - cb.gpuStartTime) * 1000, args: args)
            sem.signal()
        }

        let size = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        targets.ensure(size: sceneSize(forDrawable: size))
        // Recompute aspect from THIS drawable every frame (not just on drawableSizeWillChange): a headless
        // snapshot / Export (renderFrameForTest) overwrites the shared `aspect` and never restores it, which
        // otherwise stretches the live board until the next manual window resize.
        aspect = size.height > 0 ? Float(size.width / size.height) : 1
        let now = CACurrentMediaTime()
        frameTime = Float(now - sceneSetTime)
        camera.advanceAnimations(now: now)   // camera flight / eased zoom / flick coast
        advanceMorph(now: now)               // rebuild morph — matched picks glide to their new spots
        onFrameTick?()                       // camera-dependent scene upkeep (the atlas-label flip) — cheap no-op most frames
        // Framerate-independent per-frame dt (clamped: a hitch or a backgrounded window must not teleport eases).
        let dt = Float(min(max(now - (lastDrawTime ?? now - 1.0 / 60.0), 0), 0.1))
        lastDrawTime = now
        if flashEnd > 0, now >= flashEnd { clearIslandFlash() }   // the command-flash self-clears after its pulse
        focusDim += (focusTarget - focusDim) * (1 - exp(-12 * dt))   // ease the dim of the unselected plates (~0.3s at any fps)
        if districtAmount != districtTarget {   // a district stage's surroundings fold out (or back) on their own ease
            districtAmount = spotlightCuts ? districtTarget : districtAmount + (districtTarget - districtAmount) * Float(1 - exp(-8 * dt))
            if abs(districtAmount - districtTarget) < 0.002 {
                districtAmount = districtTarget
                let moving = districtMoving
                recomputeDistrictSets()   // landed: what folded is gone (0x1000, culled), what came back is plain again
                for i in moving where i < picks.count { writeFlag(currentFlag(at: i), at: i) }
                applySpotlight()
            }
            auxDirty = true
        }
        if spotAmount != spotTarget {   // the spotlight eases the same way; once fully off, its marks come off too
            spotAmount = spotlightCuts ? spotTarget : spotAmount + (spotTarget - spotAmount) * Float(1 - exp(-8 * dt))
            if abs(spotAmount - spotTarget) < 0.002 { spotAmount = spotTarget }
            if spotAmount == 0, spotlight == nil, isolated == nil,
               !spotOut.isEmpty || !folded.isEmpty || stageIndex != 0 || !districtGone.isEmpty { applySpotlight() }
            if !folded.isEmpty || stageIndex != 0 { auxDirty = true }   // folding geometry: its shadow and depth follow
        }
        updateLighting()   // headlight rides the camera → recompute the key dir + shadow frustum each frame
        writeUniforms(into: ubuf)
        writeMirrorUniforms(into: mirrorUniformBuffers[frameIndex])
        // Idle wandering: when the camera + scene have been still ~4s, a handful of chunky minifigs
        // stroll the board; camera movement resets the clock. An MCP read keeps walkers around (keepWalkersUntil).
        let pose = SIMD4<Float>(camera.azimuth, camera.elevation, camera.distance, camera.isOrthographic ? 1 : 0)
        let poseChanged = pose != lastCamPose || camera.target != lastCamTarget
        let sizeChanged = size != lastDrawSize
        if poseChanged { lastCamPose = pose; lastCamTarget = camera.target; lastActivity = now }
        if sizeChanged { lastDrawSize = size; auxDirty = true }   // resize reallocated the aux targets
        if poseChanged || sizeChanged {
            if now - lastOverlayPoseNotify >= (1.0 / 60.0) {
                lastOverlayPoseNotify = now; pendingOverlayPoseNotify = false
                onCameraPoseChanged?()
            } else {
                pendingOverlayPoseNotify = true
            }
        } else if pendingOverlayPoseNotify, now - lastOverlayPoseNotify >= (1.0 / 60.0) {
            lastOverlayPoseNotify = now; pendingOverlayPoseNotify = false
            onCameraPoseChanged?()
        }
        let idle = now - lastActivity > 4.0
        people.setWanderers((peopleEnabled && (idle || now < keepWalkersUntil)) ? PeopleSystem.idleWandererCount : 0, now: now)
        people.update(now: now)
        people.writeInstances(slot: frameIndex, now: now)
        // Skip the auxiliary passes when nothing affecting them moved — the idle-state GPU saving.
        // Correct-by-construction: when a gate is false the inputs that pass reads are unchanged since last
        // frame, so its persistent texture still matches. Two separate gates because the shadow map and the
        // view-space passes depend on DIFFERENT things:
        //   • SSAO + planar reflection are ALWAYS view-dependent (camera-space depth / a mirrored camera VP),
        //     so a camera move alone must re-render them.
        //   • The shadow map is view-INDEPENDENT in .studio/.flat (the key is fixed from keyAzimuth/Elevation
        //     and computeShadowMatrix re-fits the frustum to the fixed surface bounds), so a pure orbit must
        //     NOT re-render it. It IS view-dependent in .headlight (updateLighting recomputes keyDir from the
        //     camera each frame), so there a camera move MUST re-render it. Geometry/scene/light/people/reveal/
        //     drag/resize all fold into auxDirty (set in setScene / updatePlatePreview / resize) — those
        //     re-render the shadow in every mode.
        let revealing = frameTime < riseDuration + 0.6
        // Interactive GPU orbit LOD: on non-trivial scenes (>100 solids, e.g. large repos / Super-Shapes), defer
        // expensive SSAO + planar reflection passes while the camera is actively moving so orbit/pan/zoom stay
        // locked at 60–120 FPS, then flush crisp full quality the moment motion settles.
        let deferAuxWhileMoving = totalSolidInstances > 100 && poseChanged && !auxDirty && !revealing
        if deferAuxWhileMoving { pendingRestAux = true }
        let restFlush = pendingRestAux && !poseChanged
        let viewMoved = auxDirty || revealing || people.hasPeople || (poseChanged && !deferAuxWhileMoving) || restFlush
        if viewMoved && !deferAuxWhileMoving { pendingRestAux = false }
        let shadowDirty = Self.shouldRenderShadow(lightMode: lightMode, auxDirty: auxDirty, revealing: revealing,
                                                  hasPeople: people.hasPeople, poseChanged: poseChanged,
                                                  viewFitted: shadowFitsView)
        renderFrame(into: RenderDestination(colorTexture: drawable.texture),
                    commandBuffer: cmd, uniformBuffer: ubuf, mirrorUniformBuffer: mirrorUniformBuffers[frameIndex],
                    slot: frameIndex, renderAux: viewMoved && screenSpaceEffects, renderShadow: shadowDirty)
        auxDirty = false
        cmd.present(drawable)
        cmd.commit()
        framesSinceHeavyCheck += 1
        if framesSinceHeavyCheck >= 120, let heavy = onSustainedHeavyFrames {   // ~2 s at 60 fps
            framesSinceHeavyCheck = 0
            if renderScale >= 0.999, let f = stats.snapshot(resident: totalSolidInstances, renderScale: renderScale, effects: screenSpaceEffects),
               f.gpuMs > Self.heavyFrameMs { heavy(f.gpuMs) }
        }
    }

    /// The shadow-map gate decision, factored out of `draw` so it can be unit-tested without a GPU.
    /// The shadow map is view-INDEPENDENT in `.studio`/`.flat` (the key is fixed from keyAzimuth/Elevation
    /// and computeShadowMatrix re-fits the frustum to the fixed surface bounds), so a pure orbit must NOT
    /// re-render it there. It IS view-dependent in `.headlight` (updateLighting recomputes keyDir from the
    /// camera each frame), so there a camera move MUST re-render it. Geometry/scene/light/people/reveal/
    /// drag/resize all fold into `auxDirty` — those re-render the shadow in every mode.
    nonisolated static func shouldRenderShadow(lightMode: LightMode, auxDirty: Bool, revealing: Bool,
                                               hasPeople: Bool, poseChanged: Bool, viewFitted: Bool = false) -> Bool {
        // FLAT mode: the solids scale the key (and its shadow) to zero and the baseplate scales the
        // ground shadow by lightColor.w == 0 — nothing meaningfully samples the map, so never spend
        // a shadow pass on it.
        if lightMode == .flat { return false }
        // A view-fitted frustum (a big world) moves with the camera in every lit mode.
        return auxDirty || revealing || hasPeople || ((lightMode == .headlight || viewFitted) && poseChanged)
    }

    /// Render one frame to an arbitrary color target. Shared by the live path (`draw`) and the
    /// offscreen snapshot harness. Builds the per-pass encoders into `cmd`; does not commit/present.
    /// `renderAux` gates the view-dependent SSAO + planar-reflection passes; `renderShadow` gates the
    /// shadow-map pass separately (it's view-INDEPENDENT in fixed-light modes, so a pure orbit skips it
    /// there — see `draw`). When a gate is false that pass is SKIPPED and last frame's persistent texture
    /// is reused — the Metal best-practice idle-state saving. The snapshot harness passes neither (both
    /// default true) so snapshots always render every pass.
    private var loggedBlackFrame = false   // one log per missing-targets transition, not 60/s
    func renderFrame(into dest: RenderDestination, commandBuffer cmd: MTLCommandBuffer, uniformBuffer ubuf: MTLBuffer,
                     mirrorUniformBuffer mbuf: MTLBuffer, slot: Int, renderAux: Bool = true, renderShadow: Bool = true) {
        guard let hdrColorMS = targets.hdrColorMS, let hdrColor = targets.hdrColor,
              let depthMS = targets.depthMS else {
            // A permanently BLACK board with zero diagnostics is the worst failure shape — say it once.
            if !loggedBlackFrame {
                loggedBlackFrame = true
                FileHandle.standardError.write(Data("[verbinal] renderFrame: HDR targets missing at \(Int(targets.size.width))x\(Int(targets.size.height)) — frame dropped (GPU memory pressure?)\n".utf8))
            }
            return
        }
        loggedBlackFrame = false

        // Effects off (Optimized): the occlusion the main pass reads and the reflection the floor reads hold neutral
        // values — cleared once per target size, never left holding a stale frame.
        let renderAux = renderAux && screenSpaceEffects
        if !screenSpaceEffects, neutralEffectsSize != targets.size {
            clearScreenSpaceEffects(commandBuffer: cmd)
            neutralEffectsSize = targets.size
        }

        // C — GPU culling: this frame's draw lists for every view the passes below will draw.
        encodeCull(commandBuffer: cmd, slot: slot, mirror: renderAux, light: renderShadow)

        // P0 — shadow map: solids only, depth-only, from the light's POV. (Skipped when static — reused.)
        if renderShadow { encodeShadowPass(commandBuffer: cmd, uniformBuffer: ubuf, slot: slot) }

        // P1 — depth prepass (single-sample) → P2/P3 SSAO → aoBlur (modulates ambient in the main pass).
        if renderAux { encodePrepassAndSSAO(commandBuffer: cmd, uniformBuffer: ubuf, slot: slot) }

        // P3.5 — planar reflection: solids mirrored about y=0 into a low-res target the glassy baseplate
        // samples in the main pass.
        if renderAux { encodeReflectionPass(commandBuffer: cmd, mirrorUniformBuffer: mbuf, slot: slot) }

        // P4 — main pass: solids (+ overlays) into the 4× HDR target, resolved to 1× hdrColor.
        encodeMainPass(commandBuffer: cmd, uniformBuffer: ubuf, slot: slot,
                       hdrColorMS: hdrColorMS, hdrColor: hdrColor, depthMS: depthMS)

        // P4.5 — tilt-shift DoF: a CINEMATIC effect (beauty shots), OFF by default in the live app — when
        // you're inspecting code the whole view must be sharp, not blurred through a film lens.
        var scene = hdrColor
        if cinematicDoF { targets.ensureDoF() }   // lazy: the RGBA16F target exists only while the toggle is on
        if cinematicDoF, let dofTex = targets.hdrDof, let sceneDepth = targets.sceneDepth {
            // Focus slightly IN FRONT of the orbit target (on the near face of what you're looking at, not
            // its centre) and keep a wide sharp band, so the hero subject is tack-sharp and only the far/
            // extreme-near falls off — tilt-shift, not a soft-on-the-hero over-blur.
            let f = camera.distance
            dof.encode(commandBuffer: cmd, hdr: hdrColor, depth: sceneDepth, out: dofTex,
                       invProj: camera.projection(aspect: aspect).inverse,
                       focusDist: f * 0.82, focusRange: max(11, f * 0.52), maxCoC: 10, size: targets.size)
            scene = dofTex
        }

        // P5 — dual-filter mip bloom from the DoF'd HDR (a wide, smooth, ring-free glow).
        var bloomTex = scene
        if !targets.bloomMips.isEmpty {
            bloomTex = bloom.encode(commandBuffer: cmd, hdr: scene, mips: targets.bloomMips)
        }

        // P6 — composite/tonemap (+ bloom) into the sRGB destination.
        encodeCompositePass(commandBuffer: cmd, into: dest, scene: scene, bloom: bloomTex)
    }

    // MARK: - Per-pass encoders (split out of renderFrame; the emitted command stream is unchanged)

    /// Clear the contact-occlusion texture to "unoccluded" (1) and the floor reflection to black: what the main pass and
    /// the baseplate read while those passes are off.
    private func clearScreenSpaceEffects(commandBuffer cmd: MTLCommandBuffer) {
        for (tex, value) in [(targets.aoBlur, 1.0), (targets.reflection, 0.0)] {
            guard let tex else { continue }
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = tex
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].clearColor = MTLClearColor(red: value, green: value, blue: value, alpha: 1)
            rp.colorAttachments[0].storeAction = .store
            cmd.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
        }
    }

    /// P0 — shadow map: solids + people, depth-only, from the light's POV. No-op when the shadow map
    /// target isn't allocated. The caller gates this on `renderShadow` (skipped → last frame reused).
    private func encodeShadowPass(commandBuffer cmd: MTLCommandBuffer, uniformBuffer ubuf: MTLBuffer, slot: Int) {
        guard let shadowMap = targets.shadowMap else { return }
        let sp = MTLRenderPassDescriptor()
        sp.depthAttachment.texture = shadowMap
        sp.depthAttachment.loadAction = .clear
        sp.depthAttachment.clearDepth = 1.0
        sp.depthAttachment.storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
            encodeShadow(into: enc, uniformBuffer: ubuf, slot: slot)
            people.encodeShadow(into: enc, uniformBuffer: ubuf,
                                pipeline: context.personShadowPipeline, depth: context.depthState)
            enc.endEncoding()
        }
    }

    /// P1–P3 — depth prepass (single-sample) into sceneDepth, then SSAO → aoBlur (modulates ambient in
    /// the main pass). No-op when any of the aux targets isn't allocated. Caller gates on `renderAux`.
    private func encodePrepassAndSSAO(commandBuffer cmd: MTLCommandBuffer, uniformBuffer ubuf: MTLBuffer, slot: Int) {
        guard let sceneDepth = targets.sceneDepth, let aoRaw = targets.aoRaw, let aoBlur = targets.aoBlur else { return }
        let pp = MTLRenderPassDescriptor()
        pp.depthAttachment.texture = sceneDepth
        pp.depthAttachment.loadAction = .clear
        pp.depthAttachment.clearDepth = 1.0
        pp.depthAttachment.storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: pp) {
            encodePrepass(into: enc, uniformBuffer: ubuf, slot: slot)
            enc.endEncoding()
        }
        // `size` = the AO TARGET's size (half-res), not the drawable's: the shader derives its texel
        // steps and blur radius from it, so they must match the grid actually being rendered.
        ssao.encode(commandBuffer: cmd, depth: sceneDepth, aoRaw: aoRaw, aoBlur: aoBlur,
                    proj: camera.projection(aspect: aspect),
                    size: CGSize(width: aoRaw.width, height: aoRaw.height))
    }

    /// P3.5 — planar reflection: solids mirrored about y=0 into a low-res target the glassy baseplate
    /// samples in the main pass. The low resolution heavily blurs it on upscale (the art-review demand
    /// that the reflection stay soft/dim so it reads premium, not like a cheap mirror). No-op when the
    /// reflection targets aren't allocated. Caller gates on `renderAux`.
    private func encodeReflectionPass(commandBuffer cmd: MTLCommandBuffer, mirrorUniformBuffer mbuf: MTLBuffer, slot: Int) {
        guard let rMS = targets.reflectionMS, let rTex = targets.reflection, let rDepth = targets.reflectionDepthMS else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = rMS
        rp.colorAttachments[0].resolveTexture = rTex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .multisampleResolve
        rp.depthAttachment.texture = rDepth
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.clearDepth = 1.0
        rp.depthAttachment.storeAction = .dontCare
        if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
            enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                        width: Double(RenderTargets.reflectionW), height: Double(RenderTargets.reflectionH),
                                        znear: 0, zfar: 1))
            encodeSolids(into: enc, uniformBuffer: mbuf, slot: slot, lists: [.mirror])   // mirrored VP → boxes/beacons flipped below y=0
            enc.endEncoding()
        }
    }

    /// P4 — main pass: sky, solids, people, dust, then layered overlays into the 4× HDR target, resolved
    /// to 1× hdrColor. Always runs (the targets are guaranteed by `renderFrame`).
    private func encodeMainPass(commandBuffer cmd: MTLCommandBuffer, uniformBuffer ubuf: MTLBuffer, slot: Int,
                                hdrColorMS: MTLTexture, hdrColor: MTLTexture, depthMS: MTLTexture) {
        let main = MTLRenderPassDescriptor()
        main.colorAttachments[0].texture = hdrColorMS
        main.colorAttachments[0].resolveTexture = hdrColor
        main.colorAttachments[0].loadAction = .clear
        main.colorAttachments[0].clearColor = MTLClearColor(red: 0.012, green: 0.015, blue: 0.025, alpha: 1)
        main.colorAttachments[0].storeAction = .multisampleResolve
        main.depthAttachment.texture = depthMS
        main.depthAttachment.loadAction = .clear
        main.depthAttachment.clearDepth = 1.0
        main.depthAttachment.storeAction = .dontCare
        if let enc = cmd.makeRenderCommandEncoder(descriptor: main) {
            encodeSolids(into: enc, uniformBuffer: ubuf, slot: slot, lists: [.near, .far, .speck])
            people.encodeMain(into: enc, uniformBuffer: ubuf, pipeline: context.personPipeline,
                              depth: context.depthState, shadowMap: targets.shadowMap)
            // Sky AFTER the opaques (z=1, lessEqual): occluded sky pixels early-z out instead of
            // being shaded then overdrawn — but BEFORE dust/overlays, which blend over it.
            sky.encode(into: enc, uniformBuffer: ubuf, slot: slot)
            dust.encode(into: enc, uniformBuffer: ubuf, slot: slot)   // floating motes (additive, depth-tested) — atmosphere
            for pass in overlays { pass.encode(into: enc, uniformBuffer: ubuf, slot: slot) }
            enc.endEncoding()
        }
    }

    /// P6 — composite/tonemap (+ bloom) into the sRGB destination. Fullscreen pass overwrites every pixel.
    private func encodeCompositePass(commandBuffer cmd: MTLCommandBuffer, into dest: RenderDestination,
                                     scene: MTLTexture, bloom bloomTex: MTLTexture) {
        let comp = MTLRenderPassDescriptor()
        comp.colorAttachments[0].texture = dest.colorTexture
        comp.colorAttachments[0].loadAction = .dontCare   // fullscreen pass overwrites every pixel
        comp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: comp) {
            composite.encode(into: enc, hdr: scene, bloom: bloomTex)
            enc.endEncoding()
        }
    }

    /// Headless render to `colorTexture` (the snapshot harness). Synchronous: commits + waits.
    /// `time` defaults past the reveal duration so snapshots capture the settled board.
    /// The flags word of a pick's first instance, as the GPU reads it (tests: a state write keeps a ghost a ghost).
    func flagsForTest(pick gi: Int) -> UInt32? {
        guard picks.indices.contains(gi), let g = groups[picks[gi].shape], let buf = g.buffer, picks[gi].local < g.count else { return nil }
        return buf.contents().advanced(by: MemoryLayout<GPUInstance>.stride * picks[gi].local + Self.flagsOffset).load(as: UInt32.self)
    }

    @discardableResult
    func renderFrameForTest(into colorTexture: MTLTexture, size: CGSize, time: Float = 10, peopleNow: CFTimeInterval = 0,
                            renderAux: Bool = true, renderShadow: Bool = true) -> Double {
        frameTime = time
        aspect = size.height > 0 ? Float(size.width / size.height) : 1
        targets.ensure(size: size)
        focusDim = focusTarget   // settle the focus dim instantly for snapshots (no live easing here)
        spotAmount = spotTarget
        if districtAmount != districtTarget {   // a district stage's fold, settled too
            districtAmount = districtTarget
            let moving = districtMoving
            recomputeDistrictSets()
            for i in moving where i < picks.count { writeFlag(currentFlag(at: i), at: i) }
            applySpotlight()
        }
        updateLighting()         // resolve the key dir (headlight follows the camera) + shadow frustum
        let ubuf = uniformBuffers[0]
        writeUniforms(into: ubuf)
        writeMirrorUniforms(into: mirrorUniformBuffers[0])
        people.update(now: peopleNow)
        people.writeInstances(slot: 0, now: peopleNow)
        guard let cmd = context.queue.makeCommandBuffer() else { return 0 }
        renderFrame(into: RenderDestination(colorTexture: colorTexture),
                    commandBuffer: cmd, uniformBuffer: ubuf, mirrorUniformBuffer: mirrorUniformBuffers[0], slot: 0,
                    renderAux: renderAux, renderShadow: renderShadow)
        cmd.commit()
        cmd.waitUntilCompleted()
        return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000   // GPU milliseconds — the frame-budget probes read this
    }

    /// Capture the CURRENT scene + camera + overlays to PNG at `width`×`height`. Renders into a fresh
    /// CPU-readable (`.shared`) offscreen texture — the live drawable is `framebufferOnly` and can't be
    /// read back — then encodes via `ImageExport`. Time is past the reveal, so the board is settled.
    /// Main-actor: serialized with the live `draw` (both on the main thread), so they don't race the
    /// shared targets. Returns nil if Metal can't allocate the target.
    @MainActor
    func snapshotPNG(width: Int, height: Int) -> Data? {
        let w = max(16, min(width, 4096)), h = max(16, min(height, 4096))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderConfig.drawableFormat,
                                                            width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        // `.shared` TEXTURES exist only on Apple GPUs — on Intel/AMD Macs makeTexture returns nil and
        // every capture/export silently failed. `.managed` there, with an explicit blit-synchronize
        // below before the CPU read.
        let appleGPU = context.device.supportsFamily(.apple2)
        desc.storageMode = appleGPU ? .shared : .managed
        guard let tex = context.device.makeTexture(descriptor: desc) else { return nil }
        // DRAIN the in-flight frames before renderFrameForTest overwrites slot-0 buffers: up to
        // maxInFlight live frames can still be EXECUTING on the GPU (the CPU-side @MainActor
        // serialization does not drain the queue), and one of any 3 consecutive frames reads slot 0 —
        // a capture used to hand that frame torn snapshot uniforms (wrong aspect, jumped pose).
        for _ in 0..<maxInFlight { _ = semaphore.wait(timeout: .distantFuture) }
        defer { for _ in 0..<maxInFlight { semaphore.signal() } }
        // Advance the time-based animations (camera flight / eased zoom / rebuild morph) before rendering:
        // when the window isn't drawing (hidden, occluded, App Nap — the headless MCP case), `draw` never
        // runs, so without this a camera_frame would hang mid-flight and a rebuild morph would show STALE
        // positions forever. Both are keyed to wall-clock time, so a capture a moment after the command
        // sees the landed state — exactly what the live view would show.
        let now = CACurrentMediaTime()
        camera.advanceAnimations(now: now)
        advanceMorph(now: now)
        onFrameTick?()   // same upkeep the live draw does (atlas-label flip) — a capture is a frame too
        renderFrameForTest(into: tex, size: CGSize(width: w, height: h), peopleNow: now)
        // A capture at a size ≠ the window reallocated the aux targets (AO/depth); the next live draw
        // re-ensures the VIEW size — fresh, UNRENDERED textures — and a static camera would then show
        // broken ambient occlusion until something else dirtied the aux passes. One re-render is cheap.
        auxDirty = true
        if !appleGPU {   // managed texture: pull the GPU's bytes into CPU-visible storage before reading
            if let cmd = context.queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
                blit.synchronize(resource: tex)
                blit.endEncoding()
                cmd.commit()
                cmd.waitUntilCompleted()
            }
        }
        return ImageExport.pngData(from: tex)
    }

    /// World-space center of the pick whose target matches `id` (function id / file path / "pkg:…" /
    /// "ch:…"), so the camera can frame it. nil when no current pick matches.
    func focusPoint(forID id: String) -> SIMD3<Float>? {
        picker.focusPoint(forID: id)
    }

    /// Full AABB of that pick (same resolution rules) — camera_frame fits the element with it.
    func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? {
        picker.focusBox(forID: id)
    }

    /// The board-plane (y=0) point at the centre of the viewport — the camera's orbit target projected down.
    /// A new slab zone spawns here (RTS placement), then nudges off any island it would overlap.
    func viewportCenterOnBoard() -> SIMD2<Float> { SIMD2<Float>(camera.target.x, camera.target.z) }

    /// Every current island's footprint (centre + radius) so `createSlab` can place a new zone without overlap.
    func occupiedFootprints() -> [(center: SIMD2<Float>, radius: Float)] {
        plateBoundsByModule.values.map { (center: SIMD2<Float>($0.centerX, $0.centerZ), radius: max($0.w, $0.d) * 0.5) }
    }

    /// INCREMENTAL recolour: rewrite a slab plate instance's colour in its class buffer (+ the base-colour
    /// cache) directly — no `BoardScene.build`. Uses the SHARED tint fn so it matches a full rebuild. Returns
    /// false if the plate isn't found (caller falls back to a rebuild). Non-focused tint only; a focused slab
    /// recolour rebuilds (it also carries emissive). The MTKView redraws every frame, so the change shows next frame.
    @discardableResult
    func setPlateColor(_ module: String, _ baseColor: SIMD3<Float>) -> Bool {
        let tint = BoardScene.slabPlateTint(baseColor, focused: false, userColored: true)
        let c = SIMD4<Float>(tint.x, tint.y, tint.z, 1)
        let stride = MemoryLayout<GPUInstance>.stride
        var found = false
        for p in picks {
            guard p.backdrop, case .base(let bid) = p.target, bid == module,
                  let buf = groups[p.shape]?.buffer, p.local < (groups[p.shape]?.count ?? 0) else { continue }
            var inst = buf.contents().advanced(by: stride * p.local).load(as: GPUInstance.self)
            inst.color = c
            withUnsafeBytes(of: &inst) { buf.contents().advanced(by: stride * p.local).copyMemory(from: $0.baseAddress!, byteCount: stride) }
            if baseColorsByClass[p.shape]?.indices.contains(p.local) == true { baseColorsByClass[p.shape]![p.local] = c }
            found = true
        }
        if found { auxDirty = true }   // the plate colour shows in the planar reflection → re-render aux
        return found
    }

    /// INCREMENTAL resize: rescale a round slab plate to `radius` in-buffer (keeps its translation; drops any
    /// tumble — flat slabs only), using the SHARED `roundPlateScale` so a live edge-drag matches a rebuild. The
    /// files don't re-pack live (only the octagon grows/shrinks); the commit rebuild re-packs them. False if not found.
    @discardableResult
    func setPlateRadius(_ module: String, _ radius: Float) -> Bool {
        let scale = BoardScene.roundPlateScale(radius: radius)
        let stride = MemoryLayout<GPUInstance>.stride
        var found = false
        for p in picks {
            guard p.backdrop, case .base(let bid) = p.target, bid == module,
                  let buf = groups[p.shape]?.buffer, p.local < (groups[p.shape]?.count ?? 0) else { continue }
            var inst = buf.contents().advanced(by: stride * p.local).load(as: GPUInstance.self)
            let t = inst.model.columns.3
            inst.model = translationMatrix(SIMD3<Float>(t.x, t.y, t.z)) * scaleMatrix(scale)
            withUnsafeBytes(of: &inst) { buf.contents().advanced(by: stride * p.local).copyMemory(from: $0.baseAddress!, byteCount: stride) }
            found = true
        }
        if found { auxDirty = true }
        return found
    }

    /// Screen point (SwiftUI, points) of a board element's anchor — its world focus point projected through
    /// the current camera. Glues a pinned plate info card over its island as the camera orbits. nil if the
    /// id is unknown or the point is behind the camera.
    func projectPlateToScreen(forID id: String, screenSize: CGSize) -> CGPoint? {
        guard screenSize.width > 0, screenSize.height > 0, let world = focusPoint(forID: id) else { return nil }
        let asp = Float(screenSize.width / screenSize.height)
        return projectWorldToScreen(world, viewProjection: camera.viewProjection(aspect: asp), screenSize: screenSize)
    }

    private func encodeSolids(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer, slot: Int, lists: [DrawList]) {
        enc.setRenderPipelineState(context.pipeline)
        enc.setDepthStencilState(context.depthState)
        enc.setCullMode(.none)
        enc.setVertexBuffer(ubuf, offset: 0, index: 2)
        enc.setFragmentBuffer(ubuf, offset: 0, index: 2)
        enc.setFragmentTexture(targets.shadowMap, index: 0)
        enc.setFragmentTexture(targets.aoBlur, index: 1)
        drawInstancedMeshes(into: enc, slot: slot, lists: lists, shading: (context.pipeline, context.farPipeline))
    }

    /// Depth-only solids into the shadow map. Slope-scaled bias handles grazing faces under a low light.
    private func encodeShadow(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer, slot: Int) {
        enc.setRenderPipelineState(context.shadowPipeline)
        enc.setDepthStencilState(context.depthState)
        enc.setCullMode(.none)
        enc.setDepthBias(0.0, slopeScale: 2.5, clamp: 0.01)
        enc.setVertexBuffer(ubuf, offset: 0, index: 2)
        drawInstancedMeshes(into: enc, slot: slot, lists: [.lightNear, .lightFar])
    }

    /// Depth-only solids from the camera into sceneDepth (feeds SSAO) — the same lists and meshes as the main pass, so
    /// the occlusion it darkens matches what is drawn.
    private func encodePrepass(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer, slot: Int) {
        enc.setRenderPipelineState(context.prepassPipeline)
        enc.setDepthStencilState(context.depthState)
        enc.setCullMode(.none)
        enc.setVertexBuffer(ubuf, offset: 0, index: 2)
        drawInstancedMeshes(into: enc, slot: slot, lists: [.near, .far])
    }

    /// Draw each class's culled `lists` indirectly: the near lists with the detailed mesh, every other list with the far
    /// one — and, when the pass shades (`shading`), with the matching fragment level of detail. With culling off (the
    /// differential test) every instance is drawn with the detailed mesh and shading, as before.
    private func drawInstancedMeshes(into enc: MTLRenderCommandEncoder, slot: Int, lists: [DrawList],
                                     shading: (near: MTLRenderPipelineState, far: MTLRenderPipelineState)? = nil) {
        let args = cullArgs[slot]
        guard gpuCulling else {
            if let shading { enc.setRenderPipelineState(shading.near) }
            for cls in ShapeClass.allCases {
                guard let g = groups[cls], g.count > 0, let buf = g.buffer, let mesh = context.meshes[cls] else { continue }
                enc.setVertexBuffer(buf, offset: 0, index: 1)
                enc.setVertexBuffer(mesh.vertex, offset: 0, index: 0)
                enc.setVertexBuffer(identityList(count: g.count), offset: 0, index: 3)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint16,
                                          indexBuffer: mesh.index, indexBufferOffset: 0, instanceCount: g.count)
            }
            return
        }
        for list in lists {
            let detailed = list.detailed || !lodMeshes
            if list == .speck {   // one screen-facing quad per building — its own vertex stage, the far shading
                enc.setRenderPipelineState(context.speckPipeline)
                enc.setCullMode(.none)
                for (ci, cls) in ShapeClass.allCases.enumerated() {
                    guard let g = groups[cls], g.count > 0, let buf = g.buffer, let listBuf = cullLists[slot][cls] else { continue }
                    enc.setVertexBuffer(buf, offset: 0, index: 1)
                    enc.setVertexBuffer(listBuf, offset: list.rawValue * g.count * 4, index: 3)
                    enc.drawIndexedPrimitives(type: .triangle, indexType: .uint16, indexBuffer: context.speckIndex, indexBufferOffset: 0,
                                              indirectBuffer: args,
                                              indirectBufferOffset: (ci * DrawList.allCases.count + list.rawValue) * Self.argsRecordBytes)
                }
                if let shading { enc.setRenderPipelineState(shading.far) }
                continue
            }
            if let shading { enc.setRenderPipelineState(detailed ? shading.near : shading.far) }
            for (ci, cls) in ShapeClass.allCases.enumerated() {
                guard let g = groups[cls], g.count > 0, let buf = g.buffer, let listBuf = cullLists[slot][cls],
                      let mesh = detailed ? context.meshes[cls] : context.farMeshes[cls] else { continue }
                // The far box is a closed, consistently wound mesh: from the camera its back faces are never seen.
                // (Not the mirrored reflection — its y-flip reverses the winding — nor the depth-only light.)
                let closedFar = cullFarBackFaces && !detailed && (list == .far) && (cls == .prism || cls == .panel)
                enc.setCullMode(closedFar ? .back : .none)
                enc.setFrontFacing(.counterClockwise)   // BoxMesh.makePlain winds every face CCW seen from outside
                enc.setVertexBuffer(buf, offset: 0, index: 1)
                enc.setVertexBuffer(mesh.vertex, offset: 0, index: 0)
                enc.setVertexBuffer(listBuf, offset: list.rawValue * g.count * 4, index: 3)
                enc.drawIndexedPrimitives(type: .triangle, indexType: .uint16, indexBuffer: mesh.index, indexBufferOffset: 0,
                                          indirectBuffer: args,
                                          indirectBufferOffset: (ci * DrawList.allCases.count + list.rawValue) * Self.argsRecordBytes)
            }
        }
    }

    /// 0, 1, 2 … — the "draw everything" list the un-culled path reads through (grow-only, shared by every class).
    private var identity: MTLBuffer?
    private var identityCount = 0
    private func identityList(count: Int) -> MTLBuffer? {
        if count > identityCount {
            let n = max(count, 1024)
            identity = context.device.makeBuffer(bytes: Array(0..<UInt32(n)), length: n * 4, options: .storageModeShared)
            identityCount = n
        }
        return identity
    }

    /// The camera's (and, when those passes run this frame, the reflection's and the light's) draw lists for `slot`.
    /// Resets the indirect records (the slot's previous frame has finished — `draw` waited on the semaphore, the
    /// snapshot paths wait for completion), then one compute dispatch per class fills them.
    private func encodeCull(commandBuffer cmd: MTLCommandBuffer, slot: Int, mirror: Bool, light: Bool) {
        guard gpuCulling else { return }
        let args = cullArgs[slot]
        let words = args.contents().bindMemory(to: UInt32.self, capacity: args.length / 4)
        for (ci, cls) in ShapeClass.allCases.enumerated() {
            let nearCount = UInt32(context.meshes[cls]?.indexCount ?? 0), farCount = UInt32(context.farMeshes[cls]?.indexCount ?? 0)
            for list in DrawList.allCases {
                let w = (ci * DrawList.allCases.count + list.rawValue) * 5
                words[w] = list == .speck ? 6 : (list.detailed || !lodMeshes ? nearCount : farCount)   // indexCount
                words[w + 1] = 0                                  // instanceCount — the cull adds to it
                words[w + 2] = 0; words[w + 3] = 0; words[w + 4] = 0
            }
        }
        let vp = camera.viewProjection(aspect: aspect)
        var p = GPUCullParams()
        p.views.0 = GPUCullView(viewProj: vp, heightPx: Float(max(targets.size.height, 1)),
                                minPx: cullMinPx, lodPx: detailPx)
        if mirror {
            p.views.1 = GPUCullView(viewProj: vp * simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1)),
                                    heightPx: Float(RenderTargets.reflectionH), minPx: 0.75)
        }
        if light { p.views.2 = GPUCullView(viewProj: lightViewProj, heightPx: Float(RenderConfig.shadowSize), minPx: 0.5) }
        p.yInflate = frameTime < riseDuration + 0.6 ? riseHeight : 0
        p.speckPx = lodMeshes ? speckPx : 0   // the differential test draws every glyph as a mesh
        p.offStage = offStageCulled ? stageIndex : 0   // dissect: the folded world leaves every list
        p.dropFolded = (!folded.isEmpty && spotAmount >= 1) ? 1 : 0   // …and so does what folded on the stage
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        enc.label = "cull"
        enc.setComputePipelineState(context.cullPipeline)
        let tg = MTLSize(width: min(256, context.cullPipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1)
        for (ci, cls) in ShapeClass.allCases.enumerated() {
            guard let g = groups[cls], g.count > 0, let buf = g.buffer, let lists = cullListBuffer(slot: slot, cls: cls, count: g.count) else { continue }
            p.count = UInt32(g.count)
            enc.setBuffer(buf, offset: 0, index: 0)
            enc.setBytes(&p, length: MemoryLayout<GPUCullParams>.stride, index: 1)
            enc.setBuffer(args, offset: ci * DrawList.allCases.count * Self.argsRecordBytes, index: 2)
            enc.setBuffer(lists, offset: 0, index: 3)
            enc.dispatchThreads(MTLSize(width: g.count, height: 1, depth: 1), threadsPerThreadgroup: tg)
        }
        enc.endEncoding()
    }

    /// The slot's list buffer for `cls`, grown (never shrunk) to hold all five lists of `count`. GPU-only memory.
    private func cullListBuffer(slot: Int, cls: ShapeClass, count: Int) -> MTLBuffer? {
        if let b = cullLists[slot][cls], (cullCapacity[slot][cls] ?? 0) >= count { return b }
        let cap = max(count, 256)
        let b = context.device.makeBuffer(length: cap * DrawList.allCases.count * 4, options: .storageModePrivate)
        cullLists[slot][cls] = b
        cullCapacity[slot][cls] = cap
        return b
    }

    func frameStats() -> FrameStats? {
        stats.snapshot(resident: totalSolidInstances, renderScale: renderScale, effects: screenSpaceEffects)
    }

    /// How many instances each list drew in the last frame rendered into `slot` (tests; valid once that frame completed).
    func cullCounts(slot: Int = 0) -> [DrawList: Int] {
        let words = cullArgs[slot].contents().bindMemory(to: UInt32.self, capacity: cullArgs[slot].length / 4)
        var out: [DrawList: Int] = [:]
        for ci in ShapeClass.allCases.indices {
            for list in DrawList.allCases { out[list, default: 0] += Int(words[(ci * DrawList.allCases.count + list.rawValue) * 5 + 1]) }
        }
        return out
    }

    private func writeUniforms(into ubuf: MTLBuffer) {
        let u = buildUniforms()
        withUnsafeBytes(of: u) { ubuf.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }

    /// Same uniforms but with the view-projection reflected about the ground plane (y=0) — drives the
    /// planar-reflection pass (the glassy floor samples its result).
    private func writeMirrorUniforms(into buf: MTLBuffer) {
        var u = buildUniforms()
        let mirror = simd_float4x4(diagonal: SIMD4<Float>(1, -1, 1, 1))
        u.viewProj = u.viewProj * mirror     // reflect world about y=0, then project with the real camera
        u.params0.z = 1                       // reflection-pass flag: drop sub-floor geometry + skip (mis-sized) AO
        withUnsafeBytes(of: u) { buf.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }

    private func buildUniforms() -> GPUUniforms {
        var u = GPUUniforms(viewProj: camera.viewProjection(aspect: aspect),
                            lightDir: SIMD4<Float>(keyDir.x, keyDir.y, keyDir.z, 0),
                            cameraPos: SIMD4<Float>(camera.eye, 1))
        u.lightViewProj = lightViewProj
        u.lod = SIMD4<Float>(speckScale, 0, 0, 0)
        // CLEAN STUDIO lighting (per user: "everything should be visible, ambient clean and clear, less
        // shadows"): a soft warm key over a strong, bright hemispheric ambient + lifted ground bounce, so no
        // face crushes to black. The ambient + sky/fog come from the user's chosen BACKGROUND environment.
        let env = backgroundStyle.environment
        // sRGB-authored → LINEAR once, here. CONTRACT: every COLOR in GPUUniforms is linear-light —
        // the shaders used to pow(x, 2.2) these per fragment (~21 scalar pows in the dominant
        // full-screen shader, plus sky/baseplate/fog/fill/rim). Intensities/flags in .w untouched.
        func lin(_ c: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(pow(max(c.x, 0), 2.2), pow(max(c.y, 0), 2.2), pow(max(c.z, 0), 2.2))
        }
        if lightMode == .flat {   // no key → the ambient IS the light; use BRIGHT even hemisphere colours
            u.skyColor = SIMD4<Float>(lin(RenderTuning.flatSky), 1)
            u.groundColor = SIMD4<Float>(lin(RenderTuning.flatGround), 1)
        } else {
            u.skyColor = SIMD4<Float>(lin(env.ambientSky), 1)
            u.groundColor = SIMD4<Float>(lin(env.ambientGround), 1)
        }
        // Flat mode = directional key OFF (no shadows), everything carried by the bright even ambient above.
        let key: Float = (lightMode == .flat) ? 0.0 : keyIntensity
        u.lightColor = SIMD4<Float>(lin(RenderTuning.keyColor), key)   // warm key (rgb, linear) + USER intensity(w); 0 in flat
        u.params0 = SIMD4<Float>(frameTime, RenderTuning.shadowBias, 0, focusDim)   // time, shadowBias, reflFlag(set per-pass), focusDim
        u.focusRect = focusRect
        u.params1 = SIMD4<Float>(Float(targets.size.width), Float(targets.size.height), riseHeight, riseDuration)
        // Atmosphere from the chosen BACKGROUND: gradient backdrop + light fog tinted to the horizon band so
        // the far edge softens into the environment (not a black void). User-settable (View ▸ Background).
        u.skyZenith  = SIMD4<Float>(lin(env.zenith), 1)
        u.skyHorizon = SIMD4<Float>(lin(env.horizon), 1)
        u.skyGround  = SIMD4<Float>(lin(env.ground), 1)
        u.fogColor   = SIMD4<Float>(lin(env.horizon), env.fogMax)   // rgb ≈ horizon (linear), w = MAX fog
        u.fogParams  = SIMD4<Float>(RenderTuning.fogHazeTop, RenderTuning.fogDensity, 0, 0)    // x = haze-top height, y = density/unit below
        // 3-point: a cool shadowless fill at ~15% of the key (lifts the dark side without flattening) + rim.
        u.fillLightDir   = SIMD4<Float>(fillDir.x, fillDir.y, fillDir.z, 0)   // camera-relative in headlight
        u.fillLightColor = SIMD4<Float>(lin(RenderTuning.fillColor), (lightMode == .flat) ? 0.0 : RenderTuning.fillIntensity)   // off in flat
        u.rimParams      = SIMD4<Float>(lin(SIMD3(RenderTuning.rimParams.x, RenderTuning.rimParams.y, RenderTuning.rimParams.z)),
                                        RenderTuning.rimParams.w)     // barely-there rim — it lit up cylinder edges into a "glow"
        // x = sheen; y = USER ambient level; z = USER glow level (emissive multiplier — 0 kills all bloom);
        // w = command-flash start in SCENE time (params0.x's clock) — far negative when no flash is live.
        let flashAt: Float = flashEnd > 0 ? Float(flashStart - sceneSetTime) : -1e6
        u.appearance     = SIMD4<Float>(materialFinish.sheen, ambientLevel, glowLevel, flashAt)
        let g = gitGlow
        u.gitUnstaged  = SIMD4<Float>(lin(g.unstaged), g.showUnstaged ? 1 : 0)
        u.gitStaged    = SIMD4<Float>(lin(g.staged), g.showStaged ? 1 : 0)
        u.gitUntracked = SIMD4<Float>(lin(g.untracked), g.showUntracked ? 1 : 0)
        u.gitSkipped   = SIMD4<Float>(lin(g.skipped), g.showSkipped ? 1 : 0)
        u.gitParams    = SIMD4<Float>(g.enabled ? g.intensity : 0, g.breathe && gitBreathes ? 1 : 0, 0, 0)
        u.spotlight    = SIMD4<Float>(spotAmount, Self.spotFloor, Float(stageIndex), districtAmount)   // z: the dissect stage (exact below 2^24); w: a district stage's fold
        return u
    }
}


/// Everything `Renderer.setScene` derives from a board without touching live renderer state: the per-class GPU instance
/// buffers (with the assemble-in cascade baked in), the base colours the highlight restores, the flag bits a state poke
/// keeps, and the pick table with its BVH. Pure — built on the board build queue, so a 500k-building hand-over is a swap.
struct PreparedScene: @unchecked Sendable {   // the MTLBuffers are written once here and only read after
    let board: BuiltBoard
    let groups: [ShapeClass: (buffer: MTLBuffer?, count: Int)]
    let baseColors: [ShapeClass: [SIMD4<Float>]]
    let keepBits: [Int: UInt32]
    let picker: ScenePicker
    let solidCount: Int
    let walkers: PeopleSystem.BoardTargets
    let bounds: (min: SIMD3<Float>, max: SIMD3<Float>)?   // the union of every pick's box
    /// Each island's index (1…n) — what an instance's `island` and the dissect stage (`u.spotlight.z`) hold.
    let islandIndex: [String: UInt32]
    /// Each pick's island index, parallel to `board.picks`: `islandNone` for a pick on no island (off any stage).
    let pickIslandIndex: [UInt32]
    nonisolated static let islandNone: UInt32 = .max

    /// Each island's index and each pick's, and per class each instance's (0: one no pick owns — never off a stage).
    nonisolated static func islandIndices(_ board: BuiltBoard) -> (byName: [String: UInt32], perPick: [UInt32],
                                                                    perInstance: [ShapeClass: [UInt32]]) {
        let names = Set(board.pickIsland.compactMap { $0 }).sorted()
        let byName = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, UInt32($0.offset + 1)) })
        var perPick = [UInt32](repeating: islandNone, count: board.picks.count)
        var perInstance = board.instancesByClass.mapValues { [UInt32](repeating: 0, count: $0.count) }
        for (i, e) in board.picks.enumerated() {
            let k = i < board.pickIsland.count ? board.pickIsland[i].flatMap { byName[$0] } ?? islandNone : islandNone
            perPick[i] = k
            guard let n = perInstance[e.shape]?.count else { continue }
            for j in e.local..<min(e.local + e.count, n) { perInstance[e.shape]![j] = k }
        }
        return (byName, perPick, perInstance)
    }

    nonisolated static func make(_ board: BuiltBoard, device: MTLDevice) -> PreparedScene {
        var groups: [ShapeClass: (buffer: MTLBuffer?, count: Int)] = [:]
        var colors: [ShapeClass: [SIMD4<Float>]] = [:]
        var solid = 0
        let islands = islandIndices(board)
        for (cls, insts) in board.instancesByClass {
            colors[cls] = insts.map { $0.color }
            solid += insts.count
            guard !insts.isEmpty else { groups[cls] = (nil, 0); continue }
            var arr = insts
            let island = islands.perInstance[cls] ?? []
            for i in arr.indices {   // radial cascade: inner shapes rise first (clamped so huge worlds never wait 8+ seconds)
                let p = arr[i].model.columns.3
                arr[i].appearDelay = min((p.x * p.x + p.z * p.z).squareRoot() * 0.02, 0.45)
                arr[i].island = i < island.count ? island[i] : 0
            }
            groups[cls] = (device.makeBuffer(bytes: arr, length: MemoryLayout<GPUInstance>.stride * arr.count,
                                             options: .storageModeShared), arr.count)
        }
        var keep: [Int: UInt32] = [:]
        for (gi, e) in board.picks.enumerated() {
            if let insts = board.instancesByClass[e.shape], e.local < insts.count, insts[e.local].flags & ~UInt32(0x3FF) != 0 {
                keep[gi] = insts[e.local].flags & ~UInt32(0x3FF)
            }
        }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in board.picks { lo = simd_min(lo, p.mn); hi = simd_max(hi, p.mx) }
        return PreparedScene(board: board, groups: groups, baseColors: colors, keepBits: keep,
                             picker: ScenePicker(picks: board.picks), solidCount: solid,
                             walkers: PeopleSystem.targets(of: board), bounds: lo.x <= hi.x ? (lo, hi) : nil,
                             islandIndex: islands.byName, pickIslandIndex: islands.perPick)
    }
}
