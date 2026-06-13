import SwiftUI
import MetalKit

// Bridges the Metal board into SwiftUI. Rebuilds the scene when `version` changes (repo
// load or async function extraction). Reports click/hover targets (functions or file slabs)
// back up to SwiftUI.
struct BoardViewport: NSViewRepresentable {
    let repo: RepoModel?
    let functionsByFile: [String: [FunctionSymbol]]
    let version: Int
    let onPick: (HoverTarget?) -> Void
    let onHover: (HoverTarget?, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not supported on this device")
        }
        let camera = Camera()
        let view = BoardMTKView(frame: .zero, device: device, camera: camera)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1.0)
        view.preferredFramesPerSecond = 60

        do {
            let ctx = try MetalContext(device: device,
                                       colorPixelFormat: view.colorPixelFormat,
                                       depthPixelFormat: view.depthStencilPixelFormat)
            let renderer = Renderer(context: ctx, camera: camera)
            let baseplate = try BaseplatePass(device: device,
                                              colorFormat: view.colorPixelFormat,
                                              depthFormat: view.depthStencilPixelFormat)
            let regions = try RegionLinePass(device: device,
                                             colorFormat: view.colorPixelFormat,
                                             depthFormat: view.depthStencilPixelFormat)
            renderer.setOverlays([baseplate, regions])
            view.delegate = renderer
            renderer.mtkView(view, drawableSizeWillChange: view.drawableSize)

            let pick = onPick
            view.onPickRay = { [weak renderer] origin, dir in
                pick(renderer?.clickHighlight(origin: origin, dir: dir))
            }
            let hover = onHover
            view.onHoverRay = { [weak renderer] origin, dir, size in
                if let info = renderer?.hoverInfo(origin: origin, dir: dir, viewSize: size) {
                    hover(info.target, info.point)
                } else {
                    hover(nil, .zero)
                }
            }
            view.onHoverExit = { hover(nil, .zero) }

            context.coordinator.device = device
            context.coordinator.camera = camera
            context.coordinator.renderer = renderer
            context.coordinator.regionPass = regions
            applyScene(to: context.coordinator)
        } catch {
            fatalError("Renderer init failed: \(error)")
        }
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        applyScene(to: context.coordinator)
    }

    private func applyScene(to coord: Coordinator) {
        if coord.appliedVersion == version { return }
        coord.appliedVersion = version

        let board = repo.map { BoardScene.build(repo: $0, functionsByFile: functionsByFile) } ?? .empty
        coord.renderer?.setScene(board)
        if let dev = coord.device {
            coord.regionPass?.setRegions(board.dirRegions + board.fileRegions, device: dev)
        }
        if repo != nil, let cam = coord.camera {
            cam.target = SIMD3<Float>(0, 0, 0)
            cam.distance = 30
            cam.elevation = 0.7
            cam.azimuth = 0.7
        }
    }

    final class Coordinator {
        var device: MTLDevice?
        var renderer: Renderer?
        var camera: Camera?
        var regionPass: RegionLinePass?
        var appliedVersion = -1
    }
}
