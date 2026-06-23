import Metal

/// Where a finished frame's composite (tonemapped) output is written. Decouples `Renderer.renderFrame`
/// from the MTKView so the same pipeline can target either the live drawable (`draw(in:)`) or an
/// arbitrary offscreen texture (the render-snapshot test harness — the dev can't screen-capture Metal).
struct RenderDestination {
    let colorTexture: MTLTexture   // the final sRGB target (drawable texture, or a shared offscreen one)
    // NB: the frame size is `targets.size` (the single source) — a `size` here was dead AND a footgun (it
    // could disagree with the targets and silently mis-size the SSAO/DoF screen-UV), so it was removed.
}
