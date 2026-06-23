import Metal

// A self-contained extra draw layered into the main render pass (baseplate, region
// outlines, …). Each pass owns its pipeline/geometry and draws with the shared uniforms.
protocol ScenePass {
    /// `slot` is the renderer's in-flight frame index (0..<maxInFlight). Passes with per-frame dynamic
    /// buffers (see `GrowBuffer`) use it to pick a ring slot the GPU has finished; static passes ignore it.
    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer, slot: Int)
}
