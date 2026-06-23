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
        var state: WalkState = .inspecting
        var dwellUntil: CFTimeInterval = 0
        var walkPhase: Float = 0
        var gait: Float = 0
        var lastTick: CFTimeInterval = 0
    }

    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let maxPeople = 12
    private var ring: [MTLBuffer] = []
    private var people: [Person] = []
    private var currentBuffer: MTLBuffer?
    private var currentCount = 0

    private var boardTargets: [SIMD2<Float>] = []   // file/function box centres walkers roam between
    private var boardHalf: [Float] = []             // footprint half-extent per target (stand-off distance)

    private let exitFade: Float = 0.8
    private let figureHeight: Float = 0.45
    private let walkSpeed: Float = 1.3              // world units / sec
    private let arriveRadius: Float = 0.45

    var hasPeople: Bool { !people.isEmpty }
    private var walkerCount: Int { people.lazy.filter { $0.kind == .walker }.count }

    init?(device: MTLDevice, ringSize: Int) {
        let mesh = PersonMesh.make()
        guard let vb = device.makeBuffer(bytes: mesh.vertices,
                                         length: MemoryLayout<PersonVertex>.stride * mesh.vertices.count,
                                         options: .storageModeShared),
              let ib = device.makeBuffer(bytes: mesh.indices,
                                         length: MemoryLayout<UInt16>.stride * mesh.indices.count,
                                         options: .storageModeShared) else { return nil }
        vertexBuffer = vb; indexBuffer = ib; indexCount = mesh.indices.count
        for _ in 0..<max(1, ringSize) {
            guard let b = device.makeBuffer(length: MemoryLayout<PersonInstance>.stride * maxPeople,
                                            options: .storageModeShared) else { return nil }
            ring.append(b)
        }
    }

    // MARK: board geometry (where walkers can go)

    /// Cache the file/function box footprints from the freshly-built board so walkers know where to roam.
    func setBoardTargets(_ board: BuiltBoard) {
        boardTargets.removeAll(keepingCapacity: true); boardHalf.removeAll(keepingCapacity: true)
        for p in board.picks {
            switch p.target {
            case .file, .function:
                boardTargets.append(SIMD2((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5))
                boardHalf.append(max(p.mx.x - p.mn.x, p.mx.z - p.mn.z) * 0.5)
            default: break
            }
        }
    }

    // MARK: pop-ins (transient, on a file change)

    /// 1 developer per 5 changed files, clamped to [1, 8] (0 when nothing changed).
    static func count(forChanged n: Int) -> Int { n <= 0 ? 0 : min(8, max(1, Int((Double(n) / 5.0).rounded()))) }

    func spawn(forFiles files: [String], in board: BuiltBoard, mode: ViewMode, now: CFTimeInterval) {
        let n = Self.count(forChanged: files.count)
        people.removeAll { $0.kind == .popIn }
        guard n > 0 else { return }

        var pos: [String: (c: SIMD2<Float>, half: Float)] = [:]
        for p in board.picks {
            if case .file(let path) = p.target {
                pos[path] = (SIMD2((p.mn.x + p.mx.x) * 0.5, (p.mn.z + p.mx.z) * 0.5),
                             max(p.mx.x - p.mn.x, p.mx.z - p.mn.z) * 0.5)
            }
        }
        for (path, face) in board.fileFaces where pos[path] == nil {
            pos[path] = (SIMD2(face.center.x, face.center.z), 0.5)
        }
        for i in 0..<n {
            let path = files[i * files.count / n]
            guard let target = pos[path] else { continue }
            let seed = Self.hash01(path)
            let (standXZ, yaw) = standSpot(beside: target.c, half: target.half, seed: seed)
            people.append(Person(kind: .popIn, pos: standXZ, yaw: yaw,
                                 skin: Self.skins[Int(seed * 997) % Self.skins.count],
                                 cloth: Self.cloths[(i + Int(seed * 31)) % Self.cloths.count],
                                 glow: Self.glows[(i + Int(seed * 17)) % Self.glows.count],
                                 birth: now, phase: Float(i) * 0.618 + seed, lifetime: 5.0, seed: seed))
            if people.count >= maxPeople { break }
        }
    }

    // MARK: walkers (ambient idle roam + agent-read pointer)

    /// Ensure `n` ambient walkers exist (roaming random board boxes); 0 winds them down.
    func setWanderers(_ n: Int, now: CFTimeInterval) {
        guard !boardTargets.isEmpty else { return }
        let want = min(n, 4)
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
    /// pointer): reuse the closest idle walker, or add one. It dwells longer there.
    func walkerVisit(boxCenter: SIMD2<Float>, half: Float, now: CFTimeInterval) {
        if let i = people.indices.filter({ people[$0].kind == .walker })
            .min(by: { simd_distance(people[$0].pos, boxCenter) < simd_distance(people[$1].pos, boxCenter) }) {
            retarget(&people[i], to: boxCenter, half: half, now: now, dwell: 6)
        } else if people.count < maxPeople {
            addWalker(now: now, target: (boxCenter, half))
        }
    }

    private func addWalker(now: CFTimeInterval, target: (SIMD2<Float>, Float)?) {
        let seed = Float.random(in: 0..<1)
        // start near a random box so it doesn't pop in at the origin
        let startIdx = Int.random(in: 0..<max(1, boardTargets.count))
        let start = boardTargets.isEmpty ? SIMD2<Float>(0, 0) : boardTargets[min(startIdx, boardTargets.count - 1)]
        var w = Person(kind: .walker, pos: start, yaw: Float.random(in: 0..<(2 * .pi)),
                       skin: Self.skins[Int(seed * 997) % Self.skins.count],
                       cloth: Self.cloths[Int(seed * 131) % Self.cloths.count],
                       glow: Self.glows[Int(seed * 17) % Self.glows.count],
                       birth: now, phase: seed * 6.0, lifetime: 1e7, seed: seed, lastTick: now)
        if let t = target { retarget(&w, to: t.0, half: t.1, now: now, dwell: 6) }
        else { pickNextTarget(&w, now: now) }
        people.append(w)
    }

    private func pickNextTarget(_ w: inout Person, now: CFTimeInterval) {
        guard !boardTargets.isEmpty else { return }
        let i = Int.random(in: 0..<boardTargets.count)
        retarget(&w, to: boardTargets[i], half: boardHalf[i], now: now, dwell: Double.random(in: 2.0...4.0))
    }

    private func retarget(_ w: inout Person, to boxCenter: SIMD2<Float>, half: Float, now: CFTimeInterval, dwell: Double) {
        let seed = Float.random(in: 0..<1)
        let (stand, _) = standSpot(beside: boxCenter, half: half, seed: seed)
        w.target = stand; w.lookAt = boxCenter; w.state = .walking; w.dwellUntil = now + dwell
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
            let to = w.target - w.pos
            let dist = simd_length(to)
            if dist < arriveRadius {
                w.state = .inspecting
                w.dwellUntil = max(w.dwellUntil, now + 2.0)
                let look = w.lookAt - w.pos
                if simd_length(look) > 0.001 { w.yaw = atan2(look.x, look.y) }   // face the box
            } else {
                let step = to / dist * (walkSpeed * dt)
                w.pos += step
                w.yaw = atan2(step.x, step.y)             // face movement
                w.walkPhase += simd_length(step) * 16.0   // step cadence ∝ distance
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
        let scale = scaleMatrix(SIMD3(repeating: figureHeight))
        for i in 0..<n {
            let p = people[i]
            let t = translationMatrix(SIMD3(p.pos.x, 0, p.pos.y))
            let r = Self.rotationY(p.yaw)
            dst[i] = PersonInstance(model: t * r * scale, skin: p.skin, cloth: p.cloth, glow: p.glow,
                                    age: Float(now - p.birth), phase: p.phase, lifetime: p.lifetime, seed: p.seed,
                                    gait: p.gait, walkPhase: p.walkPhase)
        }
        currentBuffer = buf
        currentCount = n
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
        enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                  indexBuffer: indexBuffer, indexBufferOffset: 0, instanceCount: currentCount)
    }

    // MARK: test seams
    var spawnedCount: Int { people.count }
    func spawnedPosition(_ i: Int) -> SIMD3<Float> { SIMD3(people[i].pos.x, 0, people[i].pos.y) }
    func spawnedFacing(_ i: Int) -> SIMD3<Float> {
        let m = Self.rotationY(people[i].yaw) * SIMD4<Float>(0, 0, 1, 0); return simd_normalize(SIMD3(m.x, m.y, m.z))
    }
    func spawnedPhase(_ i: Int) -> Float { people[i].phase }
    var walkerCountForTest: Int { walkerCount }
    func walkerGait(_ i: Int) -> Float { people[i].gait }
    /// Place exactly one figure at a known position + facing for the offscreen art-review.
    func spawnOne(at pos: SIMD3<Float>, yaw: Float, now: CFTimeInterval, gait: Float = 0, walkPhase: Float = 0) {
        var p = Person(kind: .popIn, pos: SIMD2(pos.x, pos.z), yaw: yaw,
                       skin: Self.skins[0], cloth: Self.cloths[0], glow: Self.glows[0],
                       birth: now, phase: 0.3, lifetime: 5.0, seed: 0.5)
        p.gait = gait; p.walkPhase = walkPhase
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
        let stand = center + dir * (half + 0.35)
        let toBox = center - stand
        return (stand, atan2(toBox.x, toBox.y))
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
    static let cloths: [SIMD4<Float>] = [SIMD4(0.30, 0.42, 0.78, 1), SIMD4(0.78, 0.34, 0.40, 1),
                                         SIMD4(0.34, 0.60, 0.44, 1), SIMD4(0.55, 0.45, 0.70, 1),
                                         SIMD4(0.85, 0.62, 0.28, 1), SIMD4(0.36, 0.39, 0.45, 1)]
    // Laptop-screen tint — kept BELOW 1 (was 1.7–2.0 HDR, which bloomed a roaming devnion into a sun-blob).
    static let glows: [SIMD4<Float>] = [SIMD4(0.20, 0.62, 0.78, 1), SIMD4(0.22, 0.72, 0.38, 1),
                                        SIMD4(0.78, 0.52, 0.22, 1), SIMD4(0.55, 0.34, 0.78, 1)]
}
