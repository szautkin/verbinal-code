import Metal
import simd
import QuartzCore   // CACurrentMediaTime

/// The "devnions" layer (little developer minifigs), owned by the Renderer — NOT part of the static
/// `BuiltBoard`. Two kinds share one mesh + shader:
///   • **pop-ins** — transient: spawned at the changed files on a watcher rebuild, type/sway, then dissolve.
///   • **walkers** — persistent: stroll the board between file boxes inspecting them while the scene is
///     idle, or walk straight to a file an MCP tool is reading.
/// Frame-ring safe (per-inflight-frame instance buffers, like the uniform ring).
final class PeopleSystem {
    private enum Kind { case popIn, walker }
    private enum WalkState { case walking, inspecting }

    private struct Person {
        var kind: Kind
        var pos: SIMD2<Float>          // ground XZ
        var groundY: Float = 0         // feet height = the plate/slab surface it stands ON (never the y=0 void)
        var yaw: Float
        var skin: SIMD4<Float>
        var cloth: SIMD4<Float>
        var glow: SIMD4<Float>
        var birth: CFTimeInterval
        var phase: Float
        var lifetime: Float
        var seed: Float
        // walker-only motion state:
        var target: SIMD2<Float> = .zero      // ground spot it's walking to
        var lookAt: SIMD2<Float> = .zero       // box centre it faces while inspecting
        var targetY: Float = 0                 // plate surface of the destination box (eased onto while walking)
        var module: String = ""                // the ISLAND it roams (its plate key) — walkers stay on land, never the water
        var state: WalkState = .inspecting
        var dwellUntil: CFTimeInterval = 0
        var walkPhase: Float = 0
        var gait: Float = 0
        var lastTick: CFTimeInterval = 0
        var architect = false                  // the Blueprint layer's devnion: pointer stick, stands on a part pointing
        var size: Float = PeopleSystem.developerHeight   // how tall it stands (world units): a developer's, or an architect's to its parts
    }

    private let vertexBuffer: MTLBuffer

    private let architectVertexBuffer: MTLBuffer

    private let architectIndexBuffer: MTLBuffer

    private let architectIndexCount: Int

    /// The Blueprint layer is up: every walker is an architect, roaming the plan's parts (D3 — that layer only).

    private(set) var architectMode = false

    private var currentArchitectStart = 0   // instances [0, start) are developers, [start, count) architects
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let maxPeople = 12
    /// Idle roam cap — the renderer asks for `idleWandererCount`; this is the hard ceiling so a busy
    /// MCP-read burst can't flood the board.
    static let maxWanderers = 8
    /// How many stroll the board once the camera has been still a few seconds.
    static let idleWandererCount = 6
    private var ring: [MTLBuffer] = []
    private var people: [Person] = []
    private var currentBuffer: MTLBuffer?
    private var currentCount = 0

    // Walker spawn/roam jitter draws from THIS generator, not the global RNG, so a test can seed it and get
    // deterministic walker behaviour. Defaults to the system RNG → live behaviour is unchanged (still random).
    private var rng: any RandomNumberGenerator

    private var boardTargets: [SIMD2<Float>] = []   // file/function box centres walkers roam between
    private var boardHalf: [Float] = []             // footprint half-extent per target (stand-off distance)
    private var boardY: [Float] = []                // plate-surface Y per target → devnions stand ON the plate
    private var boardModule: [String] = []          // island (plate key) per target → a walker roams WITHIN its island

    private let exitFade: Float = 0.8
    /// World height of a rest-pose minifig. File boxes start at `Glossary.minFileHeight` (1.4); at 0.45 they
    /// vanished from orbit. 1.7 reads as a chunky minifig among the smallest buildings, still dwarfed by
    /// the 8u max files.
    private let figureHeight: Float = PeopleSystem.developerHeight
    private let walkSpeed: Float = 2.4              // world units / sec — motion is what the eye catches
    private let arriveRadius: Float = 0.85

    var hasPeople: Bool { !people.isEmpty }
    private var walkerCount: Int { people.lazy.filter { $0.kind == .walker }.count }

    init?(device: MTLDevice, ringSize: Int, rng: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.rng = rng
        func upload(_ mesh: (vertices: [PersonVertex], indices: [UInt16])) -> (MTLBuffer, MTLBuffer, Int)? {
            guard let vb = device.makeBuffer(bytes: mesh.vertices,
                                             length: MemoryLayout<PersonVertex>.stride * mesh.vertices.count,
                                             options: .storageModeShared),
                  let ib = device.makeBuffer(bytes: mesh.indices,
                                             length: MemoryLayout<UInt16>.stride * mesh.indices.count,
                                             options: .storageModeShared) else { return nil }
            return (vb, ib, mesh.indices.count)
        }
        guard let dev = upload(PersonMesh.make()), let arch = upload(PersonMesh.makePresenter()) else { return nil }
        (vertexBuffer, indexBuffer, indexCount) = dev
        (architectVertexBuffer, architectIndexBuffer, architectIndexCount) = arch
        for _ in 0..<max(1, ringSize) {
            guard let b = device.makeBuffer(length: MemoryLayout<PersonInstance>.stride * maxPeople,
                                            options: .storageModeShared) else { return nil }
            ring.append(b)
        }
    }

    // MARK: board geometry (where walkers can go)

    /// Cache the file/function box footprints from the freshly-built board so walkers know where to roam.
    /// Where walkers may roam: file/function box centres, their half-extent, the slab top they stand on and their island.
    struct BoardTargets: Sendable {
        var centers: [SIMD2<Float>] = []
        var half: [Float] = []
        var y: [Float] = []
        var module: [String] = []
        /// The plan's parts (blueprint slabs) — where architects stand and point. `module` is the part's container
        /// (its foundation platform), so they walk across a platform and hop only between platforms.
        var parts = Table()
        /// How tall an architect stands: to the plan's parts as a developer stands to the code's buildings.
        var architectHeight: Float = PeopleSystem.developerHeight
        struct Table: Sendable {
            var centers: [SIMD2<Float>] = []
            var half: [Float] = []
            var y: [Float] = []
            var module: [String] = []
        }
    }
    /// A handful of devnions never need half a million destinations: past this many glyphs the table is an even sample
    /// (every k-th), so a walker's retarget — a scan of its island's entries — stays a fraction of a millisecond.
    nonisolated static let maxBoardTargets = 20_000

    /// The walk table for `board` — pure, so the board build queue makes it (`PreparedScene`), not the main actor.
    /// A box's island is the plate it stands on — by FOOTPRINT, not by top-level folder: in the islands layout one folder
    /// spans many islands, and a walker sent to "its module" walked across the water to another (QA-12). The build's own
    /// pick → island table says exactly that when the island has a plate; only otherwise is the footprint searched.
    nonisolated static func targets(of board: BuiltBoard) -> BoardTargets {
        let plates = board.plateBounds.sorted { $0.key < $1.key }.map { (key: $0.key, rect: $0.value) }
        func island(_ c: SIMD2<Float>) -> String {
            plates.first { c.x >= $0.rect.x && c.x <= $0.rect.x + $0.rect.w && c.y >= $0.rect.z && c.y <= $0.rect.z + $0.rect.d }?.key ?? ""
        }
        let glyphs = board.picks.indices.filter {
            switch board.picks[$0].target { case .file, .function: return true; default: return false }
        }
        var t = BoardTargets()
        let step = max(1, glyphs.count / maxBoardTargets)
        for j in stride(from: 0, to: glyphs.count, by: step) {
            let i = glyphs[j], p = board.picks[i]
            let c = SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5)
            let own = i < board.pickIsland.count ? board.pickIsland[i] : nil
            t.centers.append(c)
            t.half.append(max(p.mx.x - p.mn.x, p.mx.z - p.mn.z) * 0.5)
            t.y.append(p.mn.y)     // the box's base = the slab top it sits on → where a devnion's feet go
            t.module.append(own.flatMap { board.plateBounds[$0] != nil ? $0 : nil } ?? island(c))
        }
        let containers = plates.filter { $0.key.hasPrefix("container:") }
        var tall: [Float] = []
        for p in board.picks {
            guard case .base(let id) = p.target, BlueprintProjection.nodeID(ofSlab: id) != nil else { continue }
            let c = SIMD2<Float>((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5)
            let home = containers.first { c.x >= $0.rect.x && c.x <= $0.rect.x + $0.rect.w && c.y >= $0.rect.z && c.y <= $0.rect.z + $0.rect.d }
            let h = p.mx.y - p.mn.y
            t.parts.centers.append(c)
            t.parts.half.append(max(p.mx.x - p.mn.x, p.mx.z - p.mn.z) * 0.5)
            // Where its feet go: a part's ghost (the Blueprint layer) picks from its base up — stand at the base, not on
            // top of the hologram; a slab's pick spans −0.02…+0.12 about its top face.
            t.parts.y.append(h > 0.5 ? p.mn.y : p.mx.y - 0.12)
            t.parts.module.append(home?.key ?? id)
            if h > 0.5 { tall.append(h) }
        }
        t.architectHeight = architectHeight(partHeights: tall)
        return t
    }

    /// A developer is this tall (world units): a chunky minifig among the smallest buildings (`Glossary.minFileHeight`
    /// 1.4), dwarfed by the tallest (8).
    nonisolated static let developerHeight: Float = 1.7
    /// How much of a part's height an architect stands. Beside the code, a developer comes to about half of the
    /// buildings the eye reads (the skyline is 2–4 high; most files sit on the 1.4 floor), so an architect comes to about
    /// half of its part — a part's hologram is ~10 high, six developers tall, and a developer-sized architect beside it
    /// was a speck. Matched by eye, side by side (`ArchitectScaleTests` writes both renders).
    nonisolated static let partShare: Float = 0.6
    /// An architect stands to the plan's parts as a developer to the code's buildings: `partShare` of a typical part's
    /// height (the median ghost). Never smaller than a developer; never taller than a tall part's share.
    nonisolated static func architectHeight(partHeights: [Float]) -> Float {
        guard !partHeights.isEmpty else { return developerHeight }
        let median = partHeights.sorted()[partHeights.count / 2]
        return min(max(median * partShare, developerHeight), 16)
    }

    func setBoardTargets(_ board: BuiltBoard) { setBoardTargets(Self.targets(of: board)) }
    func setBoardTargets(_ t: BoardTargets) {
        boardTargets = t.centers; boardHalf = t.half; boardY = t.y; boardModule = t.module
        parts = t.parts
        architectHeight = t.architectHeight
        for i in people.indices where people[i].architect { people[i].size = architectHeight }   // the plan changed size
        restage()
    }
    private var parts = BoardTargets.Table()
    private(set) var architectHeight: Float = PeopleSystem.developerHeight

    /// Switch who walks: architects on the plan's parts (Blueprint layer) or developers on the code. The walkers on
    /// the board leave and the right kind comes on (the next `setWanderers`).
    func setArchitectMode(_ on: Bool) {
        guard on != architectMode else { return }
        architectMode = on
        people.removeAll { $0.kind == .walker }
        restage()
    }

    /// The walk table walkers use now: the plan's parts for architects, the code's boxes for developers — only those
    /// on the stage while an island is dissected.
    private var table: BoardTargets.Table { stagedTable ?? fullTable }
    private var fullTable: BoardTargets.Table {
        architectMode ? parts : BoardTargets.Table(centers: boardTargets, half: boardHalf, y: boardY, module: boardModule)
    }

    // MARK: the stage (dissect)

    /// Dissect: the rest of the world isn't drawn, so a devnion there would walk on air. While `key` is the stage,
    /// developers walk only on that island, architects only on the plan's parts inside `box` (theirs are keyed by
    /// platform, not island); those elsewhere leave. nil: the whole board again.
    func setStage(_ key: String?, box: GroundRect?) {
        let box = key == nil ? nil : box
        guard key != stageKey || box != stageBox else { return }
        stageKey = key; stageBox = box
        restage()
    }
    private var stageKey: String?
    private var stageBox: GroundRect?
    private var stagedTable: BoardTargets.Table?   // nil: no stage — the full table

    private func inStage(_ c: SIMD2<Float>) -> Bool { stageBox?.contains(c) ?? false }
    private func onStage(module: String, at c: SIMD2<Float>, architect: Bool) -> Bool {
        guard let key = stageKey else { return true }
        return architect ? inStage(c) : module == key
    }

    /// Re-derive the staged walk table (at most `maxBoardTargets` entries) and send off whoever stands off the stage.
    private func restage() {
        guard stageKey != nil else { stagedTable = nil; return }
        let all = fullTable
        var t = BoardTargets.Table()
        for i in all.centers.indices where onStage(module: all.module[i], at: all.centers[i], architect: architectMode) {
            t.centers.append(all.centers[i]); t.half.append(all.half[i]); t.y.append(all.y[i]); t.module.append(all.module[i])
        }
        stagedTable = t
        people.removeAll { p in
            switch p.kind {
            case .walker: return !onStage(module: p.module, at: p.pos, architect: p.architect)
            case .popIn: return !inStage(p.pos)
            }
        }
    }

    // MARK: pop-ins (transient, on a file change)

    /// 1 developer per 5 changed files, clamped to [1, 8] (0 when nothing changed).
    static func count(forChanged n: Int) -> Int { n <= 0 ? 0 : min(8, max(1, Int((Double(n) / 5.0).rounded()))) }

    func spawn(forFiles files: [String], in board: BuiltBoard, now: CFTimeInterval) {
        let n = Self.count(forChanged: files.count)
        people.removeAll { $0.kind == .popIn }
        guard n > 0 else { return }

        var pos: [String: (c: SIMD2<Float>, half: Float, y: Float)] = [:]
        for p in board.picks {
            if case .file(let path) = p.target {
                pos[path] = (SIMD2((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5),
                             max(p.mx.x - p.mn.x, p.mx.z - p.mn.z) * 0.5, p.mn.y)   // p.mn.y = the slab top
            }
        }
        for (path, face) in board.fileFaces where pos[path] == nil {
            pos[path] = (SIMD2(face.center.x, face.center.z), 0.5, face.center.y)
        }
        if stageKey != nil { pos = pos.filter { inStage($0.value.c) } }   // dissect: a change off the stage shows no one
        for i in 0..<n {
            let path = files[i * files.count / n]
            guard let target = pos[path] else { continue }
            let seed = Self.hash01(path)
            let (standXZ, yaw) = standSpot(beside: target.c, half: target.half, seed: seed)
            people.append(Person(kind: .popIn, pos: standXZ, groundY: target.y, yaw: yaw,
                                 skin: Self.skins[Int(seed * 997) % Self.skins.count],
                                 cloth: Self.cloths[(i + Int(seed * 31)) % Self.cloths.count],
                                 glow: Self.glows[(i + Int(seed * 17)) % Self.glows.count],
                                 birth: now, phase: Float(i) * 0.618 + seed, lifetime: 5.0, seed: seed))
            if people.count >= maxPeople { break }
        }
    }

    // MARK: walkers (ambient idle roam + agent-read pointer)

    /// Ensure `n` ambient walkers exist (roaming random board boxes); 0 winds them down.
    /// Every devnion leaves the board now (the person turned them off).
    func removeAll() { people.removeAll() }

    func setWanderers(_ n: Int, now: CFTimeInterval) {
        // No roam targets → remove any existing walkers (the early return left them floating forever).
        let want = table.centers.isEmpty ? 0 : min(n, Self.maxWanderers, architectMode ? max(1, parts.centers.count / 2) : Self.maxWanderers)
        var have = walkerCount
        while have < want, people.count < maxPeople { addWalker(now: now, target: nil); have += 1 }
        if have > want {
            var drop = have - want
            people.removeAll { p in
                if drop > 0, p.kind == .walker { drop -= 1; return true }
                return false
            }
        }
    }

    /// Send a walker to inspect the file/function box nearest `boxCenter` (the MCP "agent is reading X"
    /// pointer): reuse the closest walker (any state — a redirect is fine), or add one. It dwells longer there.
    func walkerVisit(boxCenter: SIMD2<Float>, half: Float, y: Float, module: String, now: CFTimeInterval) {
        if stageKey != nil, !inStage(boxCenter) { return }   // dissect: off the stage nothing is drawn to walk to
        let t = table
        let module = t.centers.indices.min { simd_distance(t.centers[$0], boxCenter) < simd_distance(t.centers[$1], boxCenter) }
            .map { t.module[$0] } ?? module   // the island the box stands on (same key as every other target)
        if let i = people.indices.filter({ people[$0].kind == .walker })
            .min(by: { simd_distance(people[$0].pos, boxCenter) < simd_distance(people[$1].pos, boxCenter) }) {
            retarget(&people[i], to: boxCenter, half: half, y: y, module: module, now: now, dwell: 6)
        } else if people.count < maxPeople {
            addWalker(now: now, target: (boxCenter, half, y, module))
        }
    }

    private func addWalker(now: CFTimeInterval, target: (c: SIMD2<Float>, half: Float, y: Float, module: String)?) {
        let seed = Float.random(in: 0..<1, using: &rng)
        // start STANDING ON a random box (on its plate, at its elevation) — never popping in at the y=0 origin
        let t = table
        let si = t.centers.isEmpty ? 0 : Int.random(in: 0..<t.centers.count, using: &rng)
        let start = t.centers.isEmpty ? SIMD2<Float>(0, 0) : t.centers[si]
        var w = Person(kind: .walker, pos: start, groundY: t.y.isEmpty ? 0 : t.y[si],
                       yaw: Float.random(in: 0..<(2 * .pi), using: &rng),
                       skin: Self.skins[Int(seed * 997) % Self.skins.count],
                       cloth: Self.cloths[Int(seed * 131) % Self.cloths.count],
                       glow: Self.glows[Int(seed * 17) % Self.glows.count],
                       birth: now, phase: seed * 6.0, lifetime: 1e7, seed: seed,
                       module: t.module.isEmpty ? "" : t.module[si], lastTick: now)
        w.architect = architectMode
        w.size = architectMode ? architectHeight : figureHeight
        if let t = target { retarget(&w, to: t.c, half: t.half, y: t.y, module: t.module, now: now, dwell: 6) }
        else { pickNextTarget(&w, now: now) }
        people.append(w)
    }

    private func pickNextTarget(_ w: inout Person, now: CFTimeInterval) {
        let t = table
        guard !t.centers.isEmpty else { return }
        // Roam WITHIN the walker's own plate (same module) so it never strolls across the empty void
        // between floating plates. Fall back to any box only if that plate has no targets. An architect, alone on its
        // platform's only part, goes to another platform's part (a hop) instead of pointing at the same one forever.
        let same = t.module.indices.filter { t.module[$0] == w.module }
        let pool = (same.isEmpty || (w.architect && same.count < 2)) ? Array(t.centers.indices) : same
        let i = pool[Int.random(in: 0..<pool.count, using: &rng)]
        retarget(&w, to: t.centers[i], half: t.half[i], y: t.y[i], module: t.module[i],
                 now: now, dwell: w.architect ? Double.random(in: 3.5...6.0, using: &rng) : Double.random(in: 2.0...4.0, using: &rng))
    }

    private func retarget(_ w: inout Person, to boxCenter: SIMD2<Float>, half: Float, y: Float, module: String,
                          now: CFTimeInterval, dwell: Double) {
        let seed = Float.random(in: 0..<1, using: &rng)
        // A developer stands street-side by a file box; an architect stands ON the part's slab, near its rim, so it
        // points at the part with its stick (and doesn't stand in mid-air beside a floating slab).
        let (stand, _) = w.architect ? standOn(part: boxCenter, half: half, size: w.size, seed: seed)
                                     : standSpot(beside: boxCenter, half: half, seed: seed)
        if module != w.module {
            // Another island: HOP — fade out here, appear beside the box there (the birth fade replays). Walking
            // would cross the water at plate height: the devnion floating in mid-air between islands (QA-12).
            w.pos = stand; w.groundY = y; w.birth = now; w.gait = 0
        }
        w.target = stand; w.lookAt = boxCenter; w.targetY = y; w.module = module
        w.state = .walking; w.dwellUntil = now + dwell
    }

    // MARK: per-frame tick + cull

    func update(now: CFTimeInterval) {
        people.removeAll { $0.kind == .popIn && Float(now - $0.birth) > $0.lifetime + exitFade }
        for i in people.indices where people[i].kind == .walker {
            tickWalker(&people[i], now: now)
        }
    }

    private func tickWalker(_ w: inout Person, now: CFTimeInterval) {
        let dt = Float(min(0.05, max(0, now - w.lastTick))); w.lastTick = now
        switch w.state {
        case .walking:
            w.gait += (1.0 - w.gait) * min(1, dt * 6)
            w.groundY += (w.targetY - w.groundY) * min(1, dt * 2.5)   // ease feet onto the target plate's surface
            let to = w.target - w.pos
            let dist = simd_length(to)
            let stride = w.size / figureHeight   // a bigger figure takes bigger steps: the same gait, to scale
            if dist < arriveRadius * stride {
                w.state = .inspecting
                w.groundY = w.targetY                                 // settle exactly on the plate
                w.dwellUntil = max(w.dwellUntil, now + 2.0)
                let look = w.lookAt - w.pos
                if simd_length(look) > 0.001 { w.yaw = atan2(look.x, look.y) }   // face the box
            } else {
                let step = to / dist * (walkSpeed * stride * dt)
                w.pos += step
                w.yaw = atan2(step.x, step.y)             // face movement
                w.walkPhase += simd_length(step) * 16.0 / stride   // step cadence ∝ distance, in its own strides
            }
        case .inspecting:
            w.gait += (0.0 - w.gait) * min(1, dt * 6)
            if now > w.dwellUntil { pickNextTarget(&w, now: now) }
        }
    }

    // MARK: draw

    func writeInstances(slot: Int, now: CFTimeInterval) {
        let buf = ring[slot % ring.count]
        let n = min(people.count, maxPeople)
        // Write straight into the shared ring buffer — no per-frame throwaway array/closure (this runs at
        // 60 Hz whenever any devnion exists). Mirrors writeUniforms.
        let dst = buf.contents().bindMemory(to: PersonInstance.self, capacity: maxPeople)
        // Developers first, then architects: each run draws with its own mesh.
        var k = 0
        for pass in [false, true] {
            if pass { currentArchitectStart = k }
            for p in people.prefix(n) where p.architect == pass {
                let t = translationMatrix(SIMD3(p.pos.x, p.groundY, p.pos.y))   // stand ON the plate, not the y=0 void
                let r = Self.rotationY(p.yaw)
                dst[k] = PersonInstance(model: t * r * scaleMatrix(SIMD3(repeating: p.size)), skin: p.skin, cloth: p.cloth, glow: p.glow,
                                        age: Float(now - p.birth), phase: p.phase, lifetime: p.lifetime, seed: p.seed,
                                        gait: p.gait, walkPhase: p.walkPhase, kind: p.architect ? 1 : 0)
                k += 1
            }
        }
        currentBuffer = buf
        currentCount = k
    }

    func encodeShadow(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer,
                      pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState) {
        guard currentCount > 0, let buf = currentBuffer else { return }
        enc.setRenderPipelineState(pipeline); enc.setDepthStencilState(depth); enc.setCullMode(.none)
        bind(enc, instances: buf, ubuf: ubuf); drawAll(enc)
    }
    func encodeMain(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer,
                    pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState, shadowMap: MTLTexture?) {
        guard currentCount > 0, let buf = currentBuffer else { return }
        enc.setRenderPipelineState(pipeline); enc.setDepthStencilState(depth); enc.setCullMode(.none)
        bind(enc, instances: buf, ubuf: ubuf)
        enc.setFragmentBuffer(ubuf, offset: 0, index: 2)
        enc.setFragmentTexture(shadowMap, index: 0)
        drawAll(enc)
    }
    private func bind(_ enc: MTLRenderCommandEncoder, instances: MTLBuffer, ubuf: MTLBuffer) {
        enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(instances, offset: 0, index: 1)
        enc.setVertexBuffer(ubuf, offset: 0, index: 2)
    }
    private func drawAll(_ enc: MTLRenderCommandEncoder) {
        let devs = currentArchitectStart, archs = currentCount - currentArchitectStart
        if devs > 0 {
            enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                      indexBuffer: indexBuffer, indexBufferOffset: 0, instanceCount: devs)
        }
        if archs > 0, let buf = currentBuffer {
            enc.setVertexBuffer(architectVertexBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(buf, offset: devs * MemoryLayout<PersonInstance>.stride, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: architectIndexCount, indexType: .uint16,
                                      indexBuffer: architectIndexBuffer, indexBufferOffset: 0, instanceCount: archs)
        }
    }

    // MARK: test seams (range-guarded so a stale/empty index returns a neutral value, never traps)
    var spawnedCount: Int { people.count }
    func spawnedPosition(_ i: Int) -> SIMD3<Float> {
        guard people.indices.contains(i) else { return .zero }
        return SIMD3(people[i].pos.x, people[i].groundY, people[i].pos.y)
    }
    func spawnedFacing(_ i: Int) -> SIMD3<Float> {
        guard people.indices.contains(i) else { return SIMD3(0, 0, 1) }
        let m = Self.rotationY(people[i].yaw) * SIMD4<Float>(0, 0, 1, 0); return simd_normalize(SIMD3(m.x, m.y, m.z))
    }
    func spawnedSize(_ i: Int) -> Float { people.indices.contains(i) ? people[i].size : 0 }
    func spawnedPhase(_ i: Int) -> Float { people.indices.contains(i) ? people[i].phase : 0 }
    var walkerCountForTest: Int { walkerCount }
    var architectCountForTest: Int { people.lazy.filter(\.architect).count }
    /// Where walker `i` is headed (its stand spot) — tests check an architect stands on a part.
    func walkerTarget(_ i: Int) -> SIMD2<Float>? {
        let walkers = people.filter { $0.kind == .walker }
        return walkers.indices.contains(i) ? walkers[i].target : nil
    }
    func walkerGait(_ i: Int) -> Float { people.indices.contains(i) ? people[i].gait : 0 }
    /// Place exactly one figure at a known position + facing for the offscreen art-review.
    func spawnOne(at pos: SIMD3<Float>, yaw: Float, now: CFTimeInterval, gait: Float = 0, walkPhase: Float = 0,
                  architect: Bool = false) {
        var p = Person(kind: .popIn, pos: SIMD2(pos.x, pos.z), groundY: pos.y, yaw: yaw,
                       skin: Self.skins[0], cloth: Self.cloths[0], glow: Self.glows[0],
                       birth: now, phase: 0.3, lifetime: 5.0, seed: 0.5)
        p.gait = gait; p.walkPhase = walkPhase; p.architect = architect
        p.size = architect ? architectHeight : figureHeight
        people = [p]
    }

    // MARK: helpers + palettes

    /// A spot just outside a box's footprint (on its outer side + a little scatter), and the yaw to face
    /// the box centre from there.
    private func standSpot(beside center: SIMD2<Float>, half: Float, seed: Float) -> (SIMD2<Float>, Float) {
        var outward = center
        if simd_length(outward) < 0.001 { outward = SIMD2(0, -1) }
        let ang = atan2(outward.x, outward.y) + (seed - 0.5) * 0.9
        let dir = SIMD2(sin(ang), cos(ang))
        let stand = center + dir * (half + figureHeight * 0.55)   // street-side, not hugging the box
        let toBox = center - stand
        return (stand, atan2(toBox.x, toBox.y))
    }

    /// A spot on a part's slab, inside its rim (≈ 70% out from the middle), and the yaw to face the middle.
    /// On the part's base near its rim (not in mid-air beside a floating part), facing it to point.
    private func standOn(part center: SIMD2<Float>, half: Float, size: Float, seed: Float) -> (SIMD2<Float>, Float) {
        let ang = seed * 2 * .pi
        let stand = center + SIMD2(sin(ang), cos(ang)) * max(half * 0.85, size * 0.35)
        let toPart = center - stand
        return (stand, atan2(toPart.x, toPart.y))
    }

    static func rotationY(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
    }
    static func hash01(_ s: String) -> Float {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Float(h % 100_000) / 100_000.0
    }
    static let skins: [SIMD4<Float>] = [SIMD4(0.96, 0.80, 0.69, 1), SIMD4(0.86, 0.66, 0.52, 1),
                                        SIMD4(0.62, 0.45, 0.34, 1), SIMD4(0.45, 0.32, 0.24, 1)]
    static let cloths: [SIMD4<Float>] = [SIMD4(0.18, 0.48, 0.98, 1), SIMD4(0.95, 0.22, 0.38, 1),
                                         SIMD4(0.12, 0.78, 0.48, 1), SIMD4(0.72, 0.28, 0.92, 1),
                                         SIMD4(0.98, 0.72, 0.12, 1), SIMD4(0.08, 0.82, 0.88, 1)]
    // Laptop-screen tint — kept around 1 (1.7–2.0 HDR bloomed a roaming devnion into a sun-blob). Saturated
    // enough that the screen reads from orbit without blowing the bloom.
    static let glows: [SIMD4<Float>] = [SIMD4(0.35, 0.85, 1.00, 1), SIMD4(0.30, 0.95, 0.50, 1),
                                        SIMD4(1.00, 0.70, 0.28, 1), SIMD4(0.80, 0.45, 1.00, 1)]
}
