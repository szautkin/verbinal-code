import Metal

// A self-contained extra draw layered into the main render pass (baseplate, region
// outlines, …). Each pass owns its pipeline/geometry and draws with the shared uniforms.
protocol ScenePass {
    func encode(into encoder: MTLRenderCommandEncoder, uniformBuffer: MTLBuffer)
}
