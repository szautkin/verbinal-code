import Metal
import MetalKit

enum MetalError: Error { case noQueue, noLibrary, noFunctions, noBuffer, noDepthState }

/// Shared failure for a render pass that can't build its pipeline/shaders/resources. Replaces the dozen
/// per-pass `enum …Error { case build }` (PassError / Err / CompositeError / EdgePassError /
/// RegionPassError) that all meant the same thing.
enum RenderPassError: Error { case build }

/// Whole-board render configuration. `sampleCount` drives 4× MSAA — universally supported on
/// Apple Silicon and the rasterized equivalent of the CubeViewer's jittered AA: it smooths the
/// geometry/edge aliasing that made boxes and ribbons look jagged. The MTKView's `sampleCount`
/// auto-manages the multisample color/depth targets and the resolve into the drawable; every
/// pipeline's `rasterSampleCount` must match this value or pipeline creation fails.
enum RenderConfig {
    static let sampleCount = 4
    /// Offscreen scene render target — float HDR so PBR highlights, bloom, and AgX tonemapping have
    /// headroom above 1.0 (an 8-bit target clips and reads "plastic"). The main + overlay pipelines
    /// render into this; the composite pass tonemaps it down to `drawableFormat`.
    static let hdrFormat: MTLPixelFormat = .rgba16Float
    /// Bloom mip chain: RG11B10 — the chain's alpha is never sampled (composite reads .rgb), the
    /// values are blurred glow (banding-immune), and it halves the pyramid's bandwidth + footprint.
    static let bloomFormat: MTLPixelFormat = .rg11b10Float
    /// The MTKView drawable — sRGB so the hardware does the linear→sRGB encode on store (the composite
    /// writes linear ACES output, no manual gamma).
    static let drawableFormat: MTLPixelFormat = .bgra8Unorm_srgb
    static let depthFormat: MTLPixelFormat = .depth32Float
    static let shadowSize = 2048
}

struct MeshBuffers {
    let vertex: MTLBuffer
    let index: MTLBuffer
    let indexCount: Int
}

// Device-level immutable objects: the pipeline, depth state, and one mesh per shape class
// (prism/panel share the box). Instance buffers are dynamic and owned by the Renderer.
final class MetalContext {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    /// `fmain` specialised for the far lists (kFarShading): no grain, no clearcoat, a one-tap shadow.
    let farPipeline: MTLRenderPipelineState
    /// `vspeck` + the far shading: a building under a pixel as one screen-facing quad (point splatting).
    let speckPipeline: MTLRenderPipelineState
    /// The speck's quad: four corner ids (the shader places them) and two triangles.
    let speckIndex: MTLBuffer
    let shadowPipeline: MTLRenderPipelineState   // depth-only, from the light's POV
    let prepassPipeline: MTLRenderPipelineState  // depth-only, from the camera (feeds SSAO)
    let personPipeline: MTLRenderPipelineState        // animated minifig — alpha-blended PBR + emissive screen
    let personShadowPipeline: MTLRenderPipelineState  // minifig depth-only (casts a grounding shadow)
    let depthState: MTLDepthStencilState
    let meshes: [ShapeClass: MeshBuffers]
    /// The far level of detail per class — what a glyph a few pixels across, its reflection and its shadow are drawn
    /// with. Shapes whose near mesh is already cheap reuse it.
    let farMeshes: [ShapeClass: MeshBuffers]
    let cullPipeline: MTLComputePipelineState   // `cull_instances`: per-view draw lists for GPU-driven drawing

    // The post-process MSL (PostFXShaders) compiled ONCE — the composite/bloom/SSAO passes all share it
    // (it was being recompiled three times at startup), plus its fullscreen-triangle vertex they all use.
    let postFXLibrary: MTLLibrary
    private let fullscreenVertex: MTLFunction

    init(device: MTLDevice, colorPixelFormat: MTLPixelFormat, depthPixelFormat: MTLPixelFormat) throws {
        self.device = device

        guard let q = device.makeCommandQueue() else { throw MetalError.noQueue }
        self.queue = q

        let postFX = try device.makeLibrary(source: postFXShaderSource, options: nil)
        guard let fsv = postFX.makeFunction(name: "fullscreen_vtx") else { throw MetalError.noFunctions }
        self.postFXLibrary = postFX
        self.fullscreenVertex = fsv

        let library = try device.makeLibrary(source: shaderSource, options: nil)
        // The library declares a function constant (kFarShading), so Metal wants EVERY function in it specialised —
        // the scene's own shading variants pick far/near, everything else is built with the default (near).
        func fn(_ name: String, far: Bool = false) throws -> MTLFunction {
            let cv = MTLFunctionConstantValues()
            var flag = far
            cv.setConstantValue(&flag, type: .bool, index: 0)
            return try library.makeFunction(name: name, constantValues: cv)
        }
        func shading(far: Bool) throws -> MTLFunction { try fn("fmain", far: far) }
        let vfn = try fn("vmain")

        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vfn
        pd.fragmentFunction = try shading(far: false)
        pd.colorAttachments[0].pixelFormat = colorPixelFormat
        pd.depthAttachmentPixelFormat = depthPixelFormat
        pd.rasterSampleCount = RenderConfig.sampleCount
        self.pipeline = try device.makeRenderPipelineState(descriptor: pd)
        pd.fragmentFunction = try shading(far: true)
        self.farPipeline = try device.makeRenderPipelineState(descriptor: pd)
        pd.vertexFunction = try fn("vspeck")
        self.speckPipeline = try device.makeRenderPipelineState(descriptor: pd)
        let quad: [UInt16] = [0, 1, 3, 0, 3, 2]
        guard let qb = device.makeBuffer(bytes: quad, length: quad.count * 2, options: .storageModeShared) else { throw MetalError.noBuffer }
        self.speckIndex = qb

        // Shadow pass: same instance vertex layout, transformed by the light matrix; depth only,
        // single-sample, no color attachment.
        let svfn = try fn("shadow_vertex")
        let sd = MTLRenderPipelineDescriptor()
        sd.vertexFunction = svfn
        sd.fragmentFunction = nil
        sd.depthAttachmentPixelFormat = depthPixelFormat
        sd.rasterSampleCount = 1
        self.shadowPipeline = try device.makeRenderPipelineState(descriptor: sd)

        // Camera depth prepass (single-sample) — same as shadow but transformed by viewProj.
        let pvfn = try fn("prepass_vertex")
        let ppd = MTLRenderPipelineDescriptor()
        ppd.vertexFunction = pvfn
        ppd.fragmentFunction = nil
        ppd.depthAttachmentPixelFormat = depthPixelFormat
        ppd.rasterSampleCount = 1
        self.prepassPipeline = try device.makeRenderPipelineState(descriptor: ppd)

        // People: little-developer minifigs. Main = alpha-blended PBR (over the resolved scene) + an
        // emissive laptop screen; shadow = depth-only so they cast a grounding contact shadow.
        let personV = try fn("person_vertex"), personF = try fn("person_fragment"), personSV = try fn("person_shadow_vertex")
        let perd = MTLRenderPipelineDescriptor()
        perd.vertexFunction = personV
        perd.fragmentFunction = personF
        perd.colorAttachments[0].pixelFormat = colorPixelFormat
        perd.colorAttachments[0].isBlendingEnabled = true
        perd.colorAttachments[0].rgbBlendOperation = .add
        perd.colorAttachments[0].alphaBlendOperation = .add
        perd.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        perd.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        perd.colorAttachments[0].sourceAlphaBlendFactor = .one
        perd.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        perd.depthAttachmentPixelFormat = depthPixelFormat
        perd.rasterSampleCount = RenderConfig.sampleCount
        self.personPipeline = try device.makeRenderPipelineState(descriptor: perd)

        let pesd = MTLRenderPipelineDescriptor()
        pesd.vertexFunction = personSV
        pesd.fragmentFunction = nil
        pesd.depthAttachmentPixelFormat = depthPixelFormat
        pesd.rasterSampleCount = 1
        self.personShadowPipeline = try device.makeRenderPipelineState(descriptor: pesd)

        self.cullPipeline = try device.makeComputePipelineState(function: try fn("cull_instances"))

        guard let ds = MetalContext.makeDepthState(device: device, compare: .less, write: true) else {
            throw MetalError.noDepthState
        }
        self.depthState = ds

        func upload(_ mesh: (vertices: [GPUVertex], indices: [UInt16])) throws -> MeshBuffers {
            guard let vb = device.makeBuffer(bytes: mesh.vertices,
                                             length: MemoryLayout<GPUVertex>.stride * mesh.vertices.count,
                                             options: .storageModeShared),
                  let ib = device.makeBuffer(bytes: mesh.indices,
                                             length: MemoryLayout<UInt16>.stride * mesh.indices.count,
                                             options: .storageModeShared)
            else { throw MetalError.noBuffer }
            return MeshBuffers(vertex: vb, index: ib, indexCount: mesh.indices.count)
        }

        let box = try upload(BoxMesh.make())
        let near: [ShapeClass: MeshBuffers] = [
            .prism: box,
            .panel: box,
            .cappedPrism: try upload(ShapeMesh.cappedPrism()),
            .cylinder: try upload(ShapeMesh.cylinder(segments: 24)),
            .frustum: try upload(ShapeMesh.frustum(segments: 24)),
            .capsule: try upload(ShapeMesh.capsule(segments: 16)),
            // Shape-grammar lexicon.
            .sphere: try upload(ShapeMesh.sphere()),
            .octahedron: try upload(ShapeMesh.octahedron()),
            .icosahedron: try upload(ShapeMesh.icosahedron()),
            .cone: try upload(ShapeMesh.cone()),
            .pyramid: try upload(ShapeMesh.pyramid()),
            .torus: try upload(ShapeMesh.torus()),
            .strata: try upload(ShapeMesh.strata()),
            .spikedSphere: try upload(ShapeMesh.spikedSphere()),
            .shard: try upload(ShapeMesh.shard()),
            .octagon: try upload(ShapeMesh.octagon()),   // default plate base (flat-edge-forward 8-gon)
        ]
        self.meshes = near
        let plainBox = try upload(BoxMesh.makePlain())
        var far = near
        far[.prism] = plainBox
        far[.panel] = plainBox
        far[.cylinder] = try upload(ShapeMesh.cylinder(segments: 8))
        far[.frustum] = try upload(ShapeMesh.frustum(segments: 8))
        far[.capsule] = try upload(ShapeMesh.capsule(segments: 6))
        far[.sphere] = try upload(ShapeMesh.sphere(segments: 8, rings: 5))
        far[.cone] = try upload(ShapeMesh.cone(segments: 8))
        far[.torus] = try upload(ShapeMesh.torus(major: 10, minor: 5))
        far[.strata] = try upload(ShapeMesh.strata(layers: 4, segments: 8))
        self.farMeshes = far
    }

    /// One blend configuration a fullscreen post pass needs: opaque (overwrite), or additive (accumulate,
    /// e.g. the bloom up-tent that adds each mip onto the higher one).
    enum FullscreenBlend { case opaque, additive }

    /// Build a fullscreen-triangle pipeline from the shared post-FX library: the common `fullscreen_vtx`
    /// + the named fragment, single-sample, into `format`. Collapses the ~5 hand-rolled descriptor blocks
    /// the composite/bloom/SSAO passes each duplicated.
    /// THE depth-stencil factory — this three-line descriptor dance was hand-rolled in nine passes
    /// (the classic DRY drift risk: one pass flips a flag, eight don't). nil on device failure.
    static func makeDepthState(device: MTLDevice, compare: MTLCompareFunction,
                               write: Bool) -> MTLDepthStencilState? {
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = compare
        d.isDepthWriteEnabled = write
        return device.makeDepthStencilState(descriptor: d)
    }

    func fullscreenPipeline(fragment: String, format: MTLPixelFormat,
                            blend: FullscreenBlend = .opaque) throws -> MTLRenderPipelineState {
        guard let ffn = postFXLibrary.makeFunction(name: fragment) else { throw RenderPassError.build }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = fullscreenVertex
        pd.fragmentFunction = ffn
        pd.colorAttachments[0].pixelFormat = format
        pd.rasterSampleCount = 1
        if blend == .additive {   // accumulate onto the destination (src*1 + dst*1)
            pd.colorAttachments[0].isBlendingEnabled = true
            pd.colorAttachments[0].rgbBlendOperation = .add
            pd.colorAttachments[0].sourceRGBBlendFactor = .one
            pd.colorAttachments[0].destinationRGBBlendFactor = .one
        }
        return try device.makeRenderPipelineState(descriptor: pd)
    }
}
