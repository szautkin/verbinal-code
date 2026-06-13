import Foundation
import Metal
import MetalKit
import simd

// The MTKView delegate: one instanced draw call per shape class plus layered ScenePasses
// (baseplate, region outlines), triple-buffered uniforms via a semaphore. Owns the dynamic
// scene — per-class instance buffers, a global pick table, and click highlight.
final class Renderer: NSObject, MTKViewDelegate {
    private let context: MetalContext
    let camera: Camera

    private let maxInFlight = 3
    private let semaphore: DispatchSemaphore
    private var uniformBuffers: [MTLBuffer] = []
    private var frameIndex = 0
    private var aspect: Float = 1

    // Dynamic scene: instances grouped by shape class.
    private var groups: [ShapeClass: (buffer: MTLBuffer?, count: Int)] = [:]
    private var baseColorsByClass: [ShapeClass: [SIMD4<Float>]] = [:]
    private var picks: [PickEntry] = []
    private var aabbs: [(SIMD3<Float>, SIMD3<Float>)] = []
    private var selectedGlobal: Int?
    private let highlight = SIMD4<Float>(1.0, 0.92, 0.45, 1)

    private var overlays: [ScenePass] = []

    init(context: MetalContext, camera: Camera) {
        self.context = context
        self.camera = camera
        self.semaphore = DispatchSemaphore(value: maxInFlight)
        super.init()
        for _ in 0..<maxInFlight {
            guard let b = context.device.makeBuffer(length: MemoryLayout<GPUUniforms>.stride,
                                                    options: .storageModeShared) else {
                fatalError("failed to allocate uniform buffer")
            }
            uniformBuffers.append(b)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        aspect = size.height > 0 ? Float(size.width / size.height) : 1
    }

    func setOverlays(_ passes: [ScenePass]) { overlays = passes }

    // MARK: scene

    func setScene(_ board: BuiltBoard) {
        selectedGlobal = nil
        groups = [:]
        baseColorsByClass = [:]
        for (cls, insts) in board.instancesByClass {
            baseColorsByClass[cls] = insts.map { $0.color }
            if insts.isEmpty {
                groups[cls] = (nil, 0)
            } else {
                let len = MemoryLayout<GPUInstance>.stride * insts.count
                let buf = context.device.makeBuffer(bytes: insts, length: len, options: .storageModeShared)
                groups[cls] = (buf, insts.count)
            }
        }
        picks = board.picks
        aabbs = picks.map { ($0.mn, $0.mx) }
    }

    // MARK: picking

    private func pickIndex(origin: SIMD3<Float>, dir: SIMD3<Float>) -> Int? {
        var bestT = Float.greatestFiniteMagnitude
        var best: Int?
        for i in 0..<aabbs.count {
            if let t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0, mx: aabbs[i].1), t < bestT {
                bestT = t
                best = i
            }
        }
        return best
    }

    /// Click: pick a function/file, toggle its highlight, return what was hit.
    func clickHighlight(origin: SIMD3<Float>, dir: SIMD3<Float>) -> HoverTarget? {
        let gi = pickIndex(origin: origin, dir: dir)
        if gi != selectedGlobal {
            if let old = selectedGlobal { setHighlight(old, on: false) }
            if let gi { setHighlight(gi, on: true) }
            selectedGlobal = gi
        }
        if let gi { return picks[gi].target }
        return nil
    }

    /// Hover: pick + project the target's top-center to a view-space point for a card.
    func hoverInfo(origin: SIMD3<Float>, dir: SIMD3<Float>, viewSize: CGSize) -> (target: HoverTarget, point: CGPoint)? {
        guard let i = pickIndex(origin: origin, dir: dir) else { return nil }
        let e = picks[i]
        let top = SIMD3<Float>((e.mn.x + e.mx.x) * 0.5, e.mx.y, (e.mn.z + e.mx.z) * 0.5)
        let asp = viewSize.height > 0 ? Float(viewSize.width / viewSize.height) : 1
        let clip = camera.viewProjection(aspect: asp) * SIMD4<Float>(top, 1)
        guard clip.w != 0 else { return nil }
        let nx = clip.x / clip.w, ny = clip.y / clip.w
        let px = (CGFloat(nx) * 0.5 + 0.5) * viewSize.width
        let py = (1 - (CGFloat(ny) * 0.5 + 0.5)) * viewSize.height
        return (e.target, CGPoint(x: px, y: py))
    }

    private func setHighlight(_ gi: Int, on: Bool) {
        let e = picks[gi]
        let base = baseColorsByClass[e.shape]?[e.local] ?? highlight
        writeColor(on ? highlight : base, shape: e.shape, local: e.local)
    }

    private func writeColor(_ color: SIMD4<Float>, shape: ShapeClass, local: Int) {
        guard let buf = groups[shape]?.buffer, local < (groups[shape]?.count ?? 0) else { return }
        let colorOffset = MemoryLayout<simd_float4x4>.stride   // color follows the model matrix (=64)
        let byteOffset = MemoryLayout<GPUInstance>.stride * local + colorOffset
        withUnsafeBytes(of: color) { raw in
            buf.contents().advanced(by: byteOffset).copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }
    }

    // MARK: draw

    func draw(in view: MTKView) {
        _ = semaphore.wait(timeout: .distantFuture)
        frameIndex = (frameIndex + 1) % maxInFlight

        let uniforms = GPUUniforms(
            viewProj: camera.viewProjection(aspect: aspect),
            lightDir: SIMD4<Float>(-0.5, -1.0, -0.35, 0),
            cameraPos: SIMD4<Float>(camera.eye, 1)
        )
        let ubuf = uniformBuffers[frameIndex]
        withUnsafeBytes(of: uniforms) { raw in
            ubuf.contents().copyMemory(from: raw.baseAddress!, byteCount: raw.count)
        }

        let sem = semaphore
        guard let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = context.queue.makeCommandBuffer() else {
            sem.signal(); return
        }
        cmd.addCompletedHandler { _ in sem.signal() }

        guard let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else {
            sem.signal(); return
        }

        // Functions/files: one instanced draw per shape class.
        enc.setRenderPipelineState(context.pipeline)
        enc.setDepthStencilState(context.depthState)
        enc.setCullMode(.none)   // enable back-face culling at the N4 look pass
        enc.setVertexBuffer(ubuf, offset: 0, index: 2)
        enc.setFragmentBuffer(ubuf, offset: 0, index: 2)
        for cls in ShapeClass.allCases {
            guard let g = groups[cls], g.count > 0, let buf = g.buffer,
                  let mesh = context.meshes[cls] else { continue }
            enc.setVertexBuffer(mesh.vertex, offset: 0, index: 0)
            enc.setVertexBuffer(buf, offset: 0, index: 1)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: mesh.indexCount,
                indexType: .uint16,
                indexBuffer: mesh.index,
                indexBufferOffset: 0,
                instanceCount: g.count
            )
        }

        // Baseplate + region outlines (always — gives an empty drafting table with no repo).
        for pass in overlays {
            pass.encode(into: enc, uniformBuffer: ubuf)
        }

        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
