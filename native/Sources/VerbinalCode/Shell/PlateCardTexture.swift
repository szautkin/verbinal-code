import SwiftUI
import MetalKit

/// Rasterizes the SwiftUI `PlateCard` (flat) to an `MTLTexture` for the in-world holographic billboard
/// (`BoardViewport` draws it on a camera-facing quad via `DecalPass`). Using `ImageRenderer` keeps the text
/// razor-sharp at 2× — far better than rasterizing a Metal-side font atlas by hand. Cached by base id +
/// content signature so hovering doesn't re-render every frame; the CGImage→MTLTexture path mirrors
/// `SprayTextureCache`.
@MainActor
final class PlateCardTextureCache {
    private let loader: MTKTextureLoader
    private var cache: [String: (tex: MTLTexture, aspect: CGFloat)] = [:]

    init(device: MTLDevice) { loader = MTKTextureLoader(device: device) }

    /// The card texture + its width/height aspect, or nil if rendering failed. `aspect` sizes the billboard
    /// quad so the card isn't stretched.
    func texture(for base: Base, partition: BasePartition) -> (tex: MTLTexture, aspect: CGFloat)? {
        let lk = partition.links(forBase: base.id)
        let key = "\(base.id)|\(base.loc)|\(base.files.count)|\(lk.inbound.count)|\(lk.outbound.count)|\(base.isHub)"
        if let hit = cache[key] { return hit }

        let card = PlateCard(base: base, partition: partition, flat: true).fixedSize()
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2                                  // retina-crisp text
        renderer.isOpaque = false                           // transparent outside the rounded glass
        // .SRGB:true — ImageRenderer's CGImage is sRGB-encoded, so the GPU must decode sRGB→linear when
        // sampling (the scene is linear HDR). Without it the card samples ~2× too bright → a washed-out,
        // see-through blob. (Spray uses .SRGB:false only because it pre-linearizes its own bitmap.)
        guard let cg = renderer.cgImage,
              let tex = try? loader.newTexture(cgImage: cg, options: [.SRGB: true]) else { return nil }
        let result = (tex, CGFloat(cg.width) / CGFloat(max(1, cg.height)))
        cache[key] = result
        return result
    }
}
