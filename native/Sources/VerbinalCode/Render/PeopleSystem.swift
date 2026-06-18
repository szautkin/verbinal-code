import Metal
import simd
import QuartzCore   // CACurrentMediaTime

/// The transient "little developers" layer: on a watcher rebuild it spawns minifigs at the changed files,
/// the shader animates them (pop-in → type/sway → dissolve), and they self-cull after a short linger.
/// Owned by the Renderer; NOT part of the static `BuiltBoard`. Frame-ring safe (per-inflight-frame
/// instance buffers, like the uniform ring).
final class PeopleSystem {
    private struct Person {
        var model: simd_float4x4
        var skin: SIMD4<Float>
        var cloth: SIMD4<Float>
        var glow: SIMD4<Float>
        var birth: CFTimeInterval
        var phase: Float
        var lifetime: Float
        var seed: Float
    }

    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private let maxPeople = 8
    private var ring: [MTLBuffer] = []
    private var people: [Person] = []
    private var currentBuffer: MTLBuffer?
    private var currentCount = 0

    private let exitFade: Float = 0.8
    private let figureHeight: Float = 0.45   // canonical ~0.98 tall → ~0.44u (tiny vs the file/function boxes)

    var hasPeople: Bool { !people.isEmpty }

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

    // MARK: spawn / update

    /// 1 developer per 5 changed files, clamped to [1, 8] (0 when nothing changed).
    static func count(forChanged n: Int) -> Int { n <= 0 ? 0 : min(8, max(1, Int((Double(n) / 5.0).rounded()))) }

    /// Replace the current crowd with figures at a spread sample of the changed files. Each stands just
    /// outside its file's footprint (on the box's outer side, with a little scatter) and faces the box.
    func spawn(forFiles files: [String], in board: BuiltBoard, mode: ViewMode, now: CFTimeInterval) {
        let n = Self.count(forChanged: files.count)
        people.removeAll(keepingCapacity: true)
        guard n > 0 else { return }

        // file path → (ground centre, footprint half-extent): prefer the .file pick AABB, else the face.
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
            let path = files[i * files.count / n]            // spread across the changed set
            guard let target = pos[path] else { continue }
            let seed = Self.hash01(path)
            var outward = target.c
            if simd_length(outward) < 0.001 { outward = SIMD2(0, -1) }
            let ang = atan2(outward.x, outward.y) + (seed - 0.5) * 0.9   // outer side + a little scatter
            let dir = SIMD2(sin(ang), cos(ang))
            let standXZ = target.c + dir * (target.half + 0.35)
            let toBox = target.c - standXZ                    // face the box
            let yaw = atan2(toBox.x, toBox.y)
            let model = translationMatrix(SIMD3(standXZ.x, 0, standXZ.y))
                      * Self.rotationY(yaw)
                      * scaleMatrix(SIMD3(repeating: figureHeight))
            people.append(Person(model: model,
                                 skin: Self.skins[Int(seed * 997) % Self.skins.count],
                                 cloth: Self.cloths[(i + Int(seed * 31)) % Self.cloths.count],
                                 glow: Self.glows[(i + Int(seed * 17)) % Self.glows.count],
                                 birth: now, phase: Float(i) * 0.618 + seed, lifetime: 5.0, seed: seed))
            if people.count >= maxPeople { break }
        }
    }

    func update(now: CFTimeInterval) {
        people.removeAll { Float(now - $0.birth) > $0.lifetime + exitFade }
    }

    /// Test seam: place exactly one figure at a known position + facing (no board lookup), so the
    /// offscreen art-review can frame it cleanly in the open.
    func spawnOne(at pos: SIMD3<Float>, yaw: Float, now: CFTimeInterval) {
        let model = translationMatrix(pos) * Self.rotationY(yaw) * scaleMatrix(SIMD3(repeating: figureHeight))
        people = [Person(model: model, skin: Self.skins[0], cloth: Self.cloths[0], glow: Self.glows[0],
                         birth: now, phase: 0.3, lifetime: 5.0, seed: 0.5)]
    }

    /// Pack ages into this frame's ring buffer; `encode*` then draws from it.
    func writeInstances(slot: Int, now: CFTimeInterval) {
        let buf = ring[slot % ring.count]
        var arr = people.prefix(maxPeople).map { p in
            PersonInstance(model: p.model, skin: p.skin, cloth: p.cloth, glow: p.glow,
                           age: Float(now - p.birth), phase: p.phase, lifetime: p.lifetime, seed: p.seed)
        }
        if !arr.isEmpty {
            buf.contents().copyMemory(from: &arr, byteCount: MemoryLayout<PersonInstance>.stride * arr.count)
        }
        currentBuffer = buf
        currentCount = arr.count
    }

    // MARK: draw (inherits the board's depth-bias in the shadow pass)

    func encodeShadow(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer,
                      pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState) {
        guard currentCount > 0, let buf = currentBuffer else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depth)
        enc.setCullMode(.none)
        bind(enc, instances: buf, ubuf: ubuf)
        drawAll(enc)
    }

    func encodeMain(into enc: MTLRenderCommandEncoder, uniformBuffer ubuf: MTLBuffer,
                    pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState, shadowMap: MTLTexture?) {
        guard currentCount > 0, let buf = currentBuffer else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depth)
        enc.setCullMode(.none)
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
    func spawnedPosition(_ i: Int) -> SIMD3<Float> { let c = people[i].model.columns.3; return SIMD3(c.x, c.y, c.z) }
    func spawnedFacing(_ i: Int) -> SIMD3<Float> {
        let f = people[i].model * SIMD4<Float>(0, 0, 1, 0); return simd_normalize(SIMD3(f.x, f.y, f.z))
    }
    func spawnedPhase(_ i: Int) -> Float { people[i].phase }

    // MARK: helpers + palettes

    static func rotationY(_ a: Float) -> simd_float4x4 {
        let c = cos(a), s = sin(a)
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1)))
    }
    static func hash01(_ s: String) -> Float {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Float(h % 100_000) / 100_000.0
    }
    // Authored as sRGB-display values (the shader pow-2.2s them); inclusive skin tones, varied hoodies,
    // and bright (> 1) screen glows so the laptop blooms.
    static let skins: [SIMD4<Float>] = [SIMD4(0.96, 0.80, 0.69, 1), SIMD4(0.86, 0.66, 0.52, 1),
                                        SIMD4(0.62, 0.45, 0.34, 1), SIMD4(0.45, 0.32, 0.24, 1)]
    static let cloths: [SIMD4<Float>] = [SIMD4(0.30, 0.42, 0.78, 1), SIMD4(0.78, 0.34, 0.40, 1),
                                         SIMD4(0.34, 0.60, 0.44, 1), SIMD4(0.55, 0.45, 0.70, 1),
                                         SIMD4(0.85, 0.62, 0.28, 1), SIMD4(0.36, 0.39, 0.45, 1)]
    static let glows: [SIMD4<Float>] = [SIMD4(0.45, 1.70, 2.00, 1), SIMD4(0.50, 1.90, 0.90, 1),
                                        SIMD4(2.00, 1.35, 0.50, 1), SIMD4(1.40, 0.85, 2.00, 1)]
}
