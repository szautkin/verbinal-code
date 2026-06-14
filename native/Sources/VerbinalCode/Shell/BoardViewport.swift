import SwiftUI
import MetalKit

// Bridges the Metal board into SwiftUI. Rebuilds the scene when `version` changes (repo load
// or async analysis), feeds the EdgePass its strata connector segments, and frames the camera
// to show all three tiers (underground / surface / sky). Reports click/hover targets up.
struct BoardViewport: NSViewRepresentable {
    let repo: RepoModel?
    let functionsByFile: [String: [FunctionSymbol]]
    let importsByFile: [String: [ImportSpec]]
    let callEdges: [CallEdge]
    let externalRefs: [ExternalRef]
    let version: Int
    let selectedID: String?        // function id (function view) or file path (file view)
    let viewMode: ViewMode
    let probe: BoardProbe          // shared with ContentView for spray-label projection
    let onPick: (HoverTarget?) -> Void
    let onHover: (HoverTarget?, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not supported on this device")
        }
        let camera = Camera()
        probe.camera = camera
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
            let edges = try EdgePass(device: device,
                                     colorFormat: view.colorPixelFormat,
                                     depthFormat: view.depthStencilPixelFormat)
            let selectionEdges = try EdgePass(device: device,
                                              colorFormat: view.colorPixelFormat,
                                              depthFormat: view.depthStencilPixelFormat)
            renderer.setOverlays([baseplate, regions, edges, selectionEdges])
            view.delegate = renderer
            renderer.mtkView(view, drawableSizeWillChange: view.drawableSize)

            let pick = onPick
            view.onPickRay = { [weak renderer] origin, dir, _ in
                // selecting a box = glow the whole box + focus its links (clicking empty clears it).
                pick(renderer?.click(origin: origin, dir: dir, glow: true))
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
            context.coordinator.edgePass = edges
            context.coordinator.selectionEdges = selectionEdges
            applyScene(to: context.coordinator)
        } catch {
            fatalError("Renderer init failed: \(error)")
        }
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        applyScene(to: context.coordinator)
        // Focus: the selected file/function's links go bold+bright; everything else dims.
        let coord = context.coordinator
        if coord.appliedSelectionID != selectedID {
            coord.appliedSelectionID = selectedID
            let segs = selectedID.flatMap { coord.linksBySelectable[$0] } ?? []
            if let dev = coord.device { coord.selectionEdges?.setSegments(segs, device: dev) }
            coord.edgePass?.brightness = segs.isEmpty ? 1.0 : 0.18
        }
    }

    private func applyScene(to coord: Coordinator) {
        if coord.appliedVersion == version { return }
        coord.appliedVersion = version

        let board = repo.map {
            BoardScene.build(repo: $0,
                             functionsByFile: functionsByFile,
                             importsByFile: importsByFile,
                             callEdges: callEdges,
                             externalRefs: externalRefs,
                             mode: viewMode)
        } ?? .empty
        coord.renderer?.setScene(board)
        coord.linksBySelectable = board.linksBySelectable
        probe.filePositions = board.filePositions
        if let dev = coord.device {
            coord.regionPass?.setRegions(board.dirRegions + board.fileRegions, device: dev)
            coord.edgePass?.setSegments(board.segments, device: dev)
            coord.selectionEdges?.setSegments([], device: dev)   // cleared until something is selected
        }
        coord.edgePass?.brightness = 1.0
        coord.selectionEdges?.halfWidth = 0.06    // bolder focus ribbons
        coord.selectionEdges?.brightness = 1.4
        coord.appliedSelectionID = nil   // re-apply selection against the rebuilt board
        if repo != nil, let cam = coord.camera {
            cam.target = SIMD3<Float>(0, 1.5, 0)   // between underground and sky
            cam.distance = 46
            cam.elevation = 0.5
            cam.azimuth = 0.7
            cam.saveHome()                          // F snaps back here
        }
    }

    final class Coordinator {
        var device: MTLDevice?
        var renderer: Renderer?
        var camera: Camera?
        var regionPass: RegionLinePass?
        var edgePass: EdgePass?
        var selectionEdges: EdgePass?
        var linksBySelectable: [String: [LineSeg]] = [:]
        var appliedSelectionID: String?
        var appliedVersion = -1
    }
}
