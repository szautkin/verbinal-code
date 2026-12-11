import SwiftUI
import MetalKit
import AppKit

// Bridges the Metal board into SwiftUI. Rebuilds the scene when `version` changes (repo load
// or async analysis), feeds the EdgePass its strata connector segments, and frames the camera
// to show all three tiers (underground / surface / sky). Reports click/hover targets up.
struct BoardViewport: NSViewRepresentable {
    let repo: RepoModel?
    /// A load's Tier 0 preview (`RepoSkeleton`): while set, the board shows its prebuilt islands instead of
    /// building `repo` — which during the preview is still the PREVIOUS repo, or nil.
    var skeleton: RepoSkeleton? = nil
    let functionsByFile: [String: [FunctionSymbol]]
    let importsByFile: [String: [ImportSpec]]
    let callEdges: [CallEdge]
    let externalRefs: [ExternalRef]
    let version: Int
    let selectedID: String?        // function id (function view) or file path (file view) — primary focus
    let selection: Set<String>     // canonical NodeIDs of the full selection set (drives multi-glow)
    let highlightedFiles: Set<String>      // History tab: files a commit touched → they glow amber
    let cycleFiles: Set<String>            // dependency-cycle diagnostic: files in a call-graph cycle → magenta
    let groups: [AppModel.ResolvedGroup]   // logical groups → tinted footprint outlines
    let offsets: [String: SIMD2<Float>]    // file path → XZ rearrange offset (group moves)
    let showLinks: Bool                    // global link on/off (declutter)
    let hiddenLinkKinds: Set<LinkKind>     // per-kind declutter (imports / calls / external)
    let moveMode: Bool                     // drag relocates the active group/plate instead of orbiting
    let rotateMode: Bool                   // drag spins the active plate instead of orbiting
    let resizeMode: Bool                   // drag a slab's edge → its zone radius
    let moveFilesMode: Bool                // "Move files": drag selected FILES between islands (slab can't be dragged)
    let activeGroupID: String?             // the authored group a Move-drag relocates
    let activePlateModule: String?         // the plate (module) a Move-drag relocates when no group is active
    let visibleTiers: Set<Tier>            // sky / surface / underground on-off
    let viewMode: ViewMode
    let paradigmHue: Bool                  // tint functions by their module's detected paradigm (hue = paradigm)
    let sprays: [String: SprayTag] // graffiti tags → painted as GPU decals on box top faces
    let legend: BoardLegend        // user-editable primitive → shape/color/material mapping
    let onPick: (HoverTarget?, Bool, Int) -> Void   // target, additive (shift/cmd), clickCount (1=select, 2=code)
    let onMarquee: (CGRect?, Bool) -> Void          // live rect to draw (nil clears), committed-on-release
    let onHover: (HoverTarget?, CGPoint) -> Void
    let onCameraMove: () -> Void   // orbit/pan/zoom → dismiss any hover card

    /// Default brightness for the (many) import/beam links when nothing is selected — kept low so
    /// the wiring reads as an ambient texture instead of a crisscrossing tangle.
    private static let ambientLinkBrightness: Float = 0.5

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        guard let device = MTLCreateSystemDefaultDevice() else {
            // Headless / unsupported GPU: degrade instead of crashing the whole app.
            return Self.boardSetupFailure("Metal is not supported on this device — the 3-D board is unavailable.")
        }
        let camera = Camera()
        AppModel.shared.boardCamera = camera   // MCP camera tools drive this
        let view = BoardMTKView(frame: .zero, device: device, camera: camera)
        AppModel.shared.boardView = view       // aspect SSOT for the load fit + capture defaults
        // The MTKView drawable is now only the COMPOSITE target: single-sample sRGB, no depth. All MSAA
        // + depth + HDR live on the renderer's offscreen targets (the scene renders there, then a
        // fullscreen tonemap pass writes the drawable). Every scene/overlay pipeline therefore targets
        // the HDR format, not the view's.
        view.colorPixelFormat = RenderConfig.drawableFormat
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.clearColor = MTLClearColor(red: 0.012, green: 0.015, blue: 0.025, alpha: 1.0)
        view.preferredFramesPerSecond = 60

        let hdr = RenderConfig.hdrFormat
        let depth = RenderConfig.depthFormat
        do {
            let ctx = try MetalContext(device: device, colorPixelFormat: hdr, depthPixelFormat: depth)
            let renderer = try Renderer(context: ctx, camera: camera)
            AppModel.shared.boardRenderProxy = renderer   // MCP capture_scene/camera_frame + File ▸ Export
            renderer.onCameraPoseChanged = { [weak cam = camera] in
                let m = AppModel.shared
                m.cameraClock.bump()
                if let cam, m.worldStreamingEnabled {
                    // Detail where the person looks: the islands on screen, nearest first (WorldStreaming.select).
                    let size = m.boardView?.bounds.size ?? .zero
                    let aspect = size.height > 1 ? Float(size.width / size.height) : 1.6
                    m.updateStreamingWindow(focusXZ: SIMD2<Float>(cam.target.x, cam.target.z), cameraDistance: cam.distance,
                                            eye: cam.eye, forward: cam.target - cam.eye,
                                            viewProjection: cam.viewProjection(aspect: aspect))
                }
            }
            // Atlas-label flip: cartographic island names reorient 180° when the camera crosses to the far
            // side of the world, so they never read upside-down (user captions + sprays are PAINT and stay
            // put). Hysteresis (±0.05 on the side-on cosine) so orbiting along the boundary can't flap; a
            // live plate drag owns the decal set, so the flip waits for the next tick after it ends.
            renderer.onFrameTick = { [weak coord = context.coordinator] in
                coord?.animateFlowBeads()   // a code flow's beads travel along its hops (CF-02) — a no-op without one
                guard let coord, let cam = coord.camera, !coord.platePreviewActive,
                      !coord.packageLabelSource.isEmpty else { return }
                let side = cos(cam.azimuth - Self.atlasReadAzimuth)
                let want = coord.labelsFlipped ? (side < 0.05) : (side < -0.05)
                guard want != coord.labelsFlipped else { return }
                coord.labelsFlipped = want
                coord.packageDecals = Self.packageDecals(from: coord.packageLabelSource,
                                                         cache: coord.textureCache, flipped: want)
                let all = Self.composedDecals(coord)
                coord.decalPass?.setDecals(all)
                coord.currentDecals = all
            }
            let baseplate = try BaseplatePass(device: device, colorFormat: hdr, depthFormat: depth)
            let regions = try RegionLinePass(device: device, colorFormat: hdr, depthFormat: depth)
            let edges = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth, softGlow: true)   // links = energy beams
            let selectionEdges = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            let groupEdges = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            groupEdges.halfWidth = 0.04; groupEdges.brightness = 1.3   // tinted group footprint outlines
            let selectionOutline = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            selectionOutline.halfWidth = 0.07; selectionOutline.brightness = 2.6   // RTS-style selection marker
            let districtOutline = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            districtOutline.halfWidth = 0.06; districtOutline.brightness = 1.9     // a district hovered / focused (dissect)
            let cycleHighlight = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            let collisionRings = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)   // placed islands that collide (C2)
            cycleHighlight.halfWidth = 0.06; cycleHighlight.brightness = 2.4       // diagnostics: magenta dependency-cycle cages
            let flowTrack = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth)
            flowTrack.halfWidth = 0.05; flowTrack.brightness = 1.6                 // a code flow's hop arcs (CF-02)
            let flowBeads = try EdgePass(device: device, colorFormat: hdr, depthFormat: depth, softGlow: true)
            flowBeads.halfWidth = 0.09; flowBeads.pixelHalfWidth = SIMD2(1.5, 5)   // the beads travelling them: hot, blooming
            let decals = try DecalPass(device: device, colorFormat: hdr, depthFormat: depth)
            let plateGlow = try PlateGlowPass(device: device, colorFormat: hdr, depthFormat: depth)
            let contactShadow = try ContactShadowPass(device: device, colorFormat: hdr, depthFormat: depth)
            baseplate.shadowMap = renderer.targets.shadowMap   // the ground receives box shadows
            baseplate.reflectionTex = renderer.targets.reflection   // glassy floor reflects the bright elements
            // Layer order: baseplate → CONTACT SHADOWS (ground the floating plates) → region/group outlines →
            // decals → links → focus ribbons → commit highlight → selection markers (topmost). NOTE: the
            // additive plate glow-pools are intentionally NOT in the live view — on a real repo their radius
            // (∝ module size) balloons into blown-out "light blobs", which the user does not want. The contact
            // shadow is the deliberate INVERSE: a subtractive dark disc that grounds each plate. (plateGlow is
            // still built/wired so the drag rubber-band keeps compiling; just not rendered.)
            _ = plateGlow
            renderer.setOverlays([baseplate, contactShadow, regions, groupEdges, decals, edges, selectionEdges, cycleHighlight, collisionRings, flowTrack, flowBeads, districtOutline, selectionOutline])
            view.delegate = renderer
            renderer.mtkView(view, drawableSizeWillChange: view.drawableSize)

            let pick = onPick
            view.onPickRay = { [weak renderer, weak coordHolder = context.coordinator] origin, dir, additive, clicks in
                guard let renderer, let coord = coordHolder else { pick(nil, additive, clicks); return }
                // Dense-cluster selection: the full front-to-back stack under the ray. A repeat click on
                // the SAME spot cycles to the shape BEHIND (…down to the island plate); a near-miss that
                // would fall through to the plate still grabs the closest small glyph (pick assist).
                var stack = renderer.pickAll(origin: origin, dir: dir)
                if let interactive = renderer.pickInteractive(origin: origin, dir: dir),
                   stack.first.map({ NodeID.of($0) != NodeID.of(interactive) }) ?? true {
                    stack.removeAll { NodeID.of($0) == NodeID.of(interactive) }
                    stack.insert(interactive, at: 0)
                } else if stack.allSatisfy({ switch $0 { case .base, .district: return true; default: return false } }),
                          let near = renderer.pickNear(origin: origin, dir: dir, inflate: 0.3) {
                    stack.insert(near, at: 0)
                }
                let idx = coord.pickCycler.index(origin: origin, dir: dir, clicks: clicks, count: stack.count)
                let target = stack.isEmpty ? nil : stack[idx]
                if idx > 0, clicks < 2, let target {
                    let name: String
                    switch target {
                    case .file(let p):      name = (p as NSString).lastPathComponent
                    case .function(let f):  name = f.name
                    case .base(let id):     name = AppModel.shared.islandDisplayName(id)
                    case .package(let m, _, _): name = m
                    case .channel(let c):   name = c.rawValue
                    case .cluster(_, let p, _, _, _, _): name = (p as NSString).lastPathComponent
                    case .district(_, let p, _): name = DissectLayout.name(ofPiece: p, folders: 0)
                    }
                    AppModel.shared.flashInfo("Selected \(name) (\(idx + 1)/\(stack.count) in this stack) — click again for the one behind")
                }
                // Pick only; the glow is driven by the selection set (updateNSView → setSelection).
                pick(target, additive, clicks)
            }
            let marqueeDraw = onMarquee
            view.onMarquee = { [weak renderer, weak view] rect, committed, additive in
                marqueeDraw(committed ? nil : rect, committed)              // draw while dragging; clear on release
                // A real box (non-zero) commits a box-select: plain drag REPLACES the selection (RTS default),
                // ⇧/⌘ ADDS. A .zero commit is just the Escape/clear path tidying the drawn rect — it must NOT
                // touch the selection (onEscape owns clearing).
                if committed, rect != .zero, let renderer, let size = view?.bounds.size {
                    AppModel.shared.setMarqueeSelection(renderer.idsInScreenRect(rect, viewSize: size), additive: additive)
                }
            }
            let hover = onHover
            let coordForHover = context.coordinator
            view.onHoverRay = { [weak renderer] origin, dir, size in
                if let info = renderer?.hoverInfo(origin: origin, dir: dir, viewSize: size) {
                    renderer?.setHover(id: NodeID.of(info.target))   // instant rim on what's under the cursor
                    if case .district(_, let p, _) = info.target { Self.outlineDistricts(coordForHover, hovered: p) }
                    else if coordForHover.hoveredDistrict != nil { Self.outlineDistricts(coordForHover, hovered: nil) }
                    hover(info.target, info.point)
                    let m = AppModel.shared
                    return m.moveFilesMode ? m.pickArmsFileDrag(info.target) : (m.islandPlateUnder(info.target) != nil)
                } else {
                    renderer?.setHover(id: nil)
                    if coordForHover.hoveredDistrict != nil { Self.outlineDistricts(coordForHover, hovered: nil) }
                    hover(nil, .zero)
                    return false
                }
            }
            view.onHoverExit = { [weak renderer] in
                renderer?.setHover(id: nil); hover(nil, .zero)
                if coordForHover.hoveredDistrict != nil { Self.outlineDistricts(coordForHover, hovered: nil) }
            }
            let cameraMove = onCameraMove
            view.onCameraMove = {
                AppModel.shared.syncCameraProjectionFromCamera()
                cameraMove()
            }

            // File-drag (RTS "move to plate"): grab the SELECTED glyphs and drop them on an island. While
            // dragging they lift + glide in-buffer (no rebuild); the drop re-homes the files (slab member or
            // base pin) and the rebuild repacks. A drop on no island (or their own) snaps them back.
            view.armsFileDrag = { [weak renderer] o, d in
                guard let renderer else { return false }
                let exact = renderer.pick(origin: o, dir: d)
                if let t = exact, AppModel.shared.pickArmsFileDrag(t) { return true }
                // Forgiving near-miss: the exact pick resolved to something else (usually the PLATE — the
                // selected glyph is tiny), but the ray passes close to a selected FILE glyph → grab the file.
                // EXCEPT when the press is on an island's plate and the selection IS that whole island
                // (the just-clicked-the-island state): there, dragging the plate must relocate the ISLAND —
                // with every file selected, some glyph is always within tolerance and the island would
                // become undraggable except by its empty rim.
                if case .base(let key)? = exact, AppModel.shared.selectionCoversIsland(key) { return false }
                let ids = AppModel.shared.fileDragGrabIDs()
                return !ids.isEmpty && renderer.rayHitsAny(ids: ids, origin: o, dir: d, inflate: 0.6)
            }
            view.onFileDragBegin = { [weak renderer] in
                AppModel.shared.fileDragActive = true   // → the "Moving N files" HUD pill
                renderer?.beginGlyphDrag(ids: AppModel.shared.selection)
            }
            view.onFileDragMove = { [weak renderer] dx, dz in renderer?.updateGlyphDrag(dx: dx, dz: dz, lift: 2.5) }
            view.onFileDrop = { [weak renderer] o, d in
                guard let renderer else { return }
                // The PRECISE island under the release ray wins (explicit intent — works even when two slabs
                // overlap, where proximity-capture would mis-score or exclude the source). Capture is the
                // fallback for a release over open water near a mostly-overlapped island.
                let key = AppModel.shared.islandKey(forPick: renderer.pick(origin: o, dir: d)) ?? renderer.captureTargetKey
                let moved = key.map { AppModel.shared.moveSelectionToIsland($0) } ?? 0
                renderer.endGlyphDrag(restore: moved == 0)   // committed → rebuild snaps them onto the island; else snap back
                AppModel.shared.fileDragActive = false   // drag over → drop the HUD pill
            }
            // Island-move: a plain drag starting on ANY blueprint node, container floor, or island plate relocates it.
            // Uses pickInteractive (same SSOT as hover & cursorHint) so what glows under the cursor is ALWAYS what moves.
            view.islandPlateUnder = { [weak renderer] o, d in AppModel.shared.islandPlateUnder(renderer?.pickInteractive(origin: o, dir: d)) }
            // ⌃-drag inspect-orbit: the pivot is the 3-D centre of the island under the press — its plate or
            // any glyph riding it — so the camera circles THAT island. nil (open water / no island) → the
            // grabbed-point orbit fallback.
            view.islandCenterUnder = { [weak renderer] o, d in
                guard let key = AppModel.shared.islandKey(forPick: renderer?.pickInteractive(origin: o, dir: d)) else { return nil }
                return renderer?.plateCenter(of: key)
            }
            view.onGrabSlab = { id in AppModel.shared.grabActivePlateForMove(id) }   // active plate = the slab, WITHOUT a mid-drag rebuild (no snap-back)
            view.onEscape = { AppModel.shared.escapePressed() }                       // Esc → cancel a mode, else step out of a focus, else clear
            view.onBack = { AppModel.shared.navigateBack() }                          // B → the same way back as the toolbar's ‹
            view.onReturn = { AppModel.shared.stepIn() }                              // Return → one level in (dissect)
            view.onMoveCancel = { [weak coord = context.coordinator] in coord?.cancelLivePreviews() }         // Esc / sky-release mid-move → tear down the live plate/glyph preview
            // RTS move-command: right-click a destination island while files are selected → re-home them there,
            // no pixel-precise drag. Returns true (consumed → skip the menu) only when it actually moved files;
            // right-clicking the island they're already on, open water, or with nothing selected → false → menu.
            view.onMoveCommand = { [weak renderer] o, d in
                let m = AppModel.shared
                // Right-click while wiring immediately cancels wiring mode (StarCraft/CAD cancel convention).
                if m.blueprintWiringFrom != nil {
                    m.blueprintWiringFrom = nil
                    m.boardPointerPoint = nil
                    m.interactionResetTick += 1
                    return true
                }
                guard m.basesMode, !m.selection.isEmpty,
                      let key = m.islandKey(forPick: renderer?.pick(origin: o, dir: d)) else { return false }
                let moved = m.moveSelectionToIsland(key)
                if moved > 0 {
                    let name = m.overlay.slabs.first(where: { $0.id == key })?.name ?? key
                    m.flashInfo("Moved \(moved) file\(moved == 1 ? "" : "s") → \(name)")
                }
                return moved > 0
            }
            // F key: FLY the camera to frame the current selection — glide the target to its bounding-box
            // centre AND fit the distance to its extent (a true frame, not just a re-pivot) — or ease home if none.
            view.onFrameView = {   // the same as the toolbar's Frame and Go ▸ Center & Fit (QA4-05: one fit)
                AppModel.shared.frameSelectionOrHome()
                cameraMove()
            }
            // Grab cursor: one pick → open-hand over what's draggable RIGHT NOW. In move-files mode that's a
            // selected FILE; by default it's an island PLATE. (So the cursor always tells the truth about the
            // current mode — no false "grabbable" over a file you can't drag, or a slab you can't drag in file mode.)
            view.cursorHint = { [weak renderer] o, d in
                guard let t = renderer?.pickInteractive(origin: o, dir: d) else { return false }
                let m = AppModel.shared
                return m.moveFilesMode ? m.pickArmsFileDrag(t) : (m.islandPlateUnder(t) != nil)
            }

            // Move-drag. A PLATE glides live under the cursor (instances + links transform in-buffer, no
            // rebuild); an authored GROUP previews with member cages. Commit relocates.
            view.onMoveDrag = { [weak renderer, weak coord = context.coordinator, weak view] dx, dz, committed in
                guard let renderer, let coord else { return }
                if Self.livePlateDrag(coord, renderer, dx: dx, dz: dz, rotation: .identityRotation, committed: committed,
                                      snap: view?.snapOn ?? true) { return }
                let m = AppModel.shared
                if committed { if m.activeGroupID != nil { m.nudgeActiveGroup(dx: dx, dz: dz) }; return }
                let memberIDs: [String] = m.activeGroupID.map { Array(m.groupMembers($0)) } ?? []
                let shift = SIMD3<Float>(dx, 0, dz)
                var segs: [LineSeg] = []
                for id in memberIDs {
                    guard let b = renderer.pickAABB(forID: id) else { continue }
                    segs += BoardViewport.boxOutline((min: b.min + shift, max: b.max + shift), inflate: 0.06,
                                                     color: SIMD3<Float>(0.25, 1.0, 0.85))
                }
                if let dev = coord.device { coord.selectionOutline?.setSegments(segs, device: dev) }
            }
            // Rotate-drag (⌥ in move mode): the plate spins LIVE under the cursor (same in-buffer path).
            // C6 — ⇧-drag raises the island(s) in hand; ⇧-click adds an island to the hand; arrows nudge.
            view.onRaiseDrag = { [weak renderer, weak coord = context.coordinator, weak view] dy, committed in
                guard let renderer, let coord else { return }
                _ = Self.liveIslandDrag(coord, renderer, delta: SIMD3<Float>(0, dy, 0), rotation: .identityRotation,
                                        committed: committed, snap: view?.snapOn ?? true)
            }
            view.onToggleIsland = { id in AppModel.shared.toggleIslandInHand(id) }
            view.onNudge = { [weak coord = context.coordinator] arrow, shift, option in
                AppModel.shared.nudgeIslandsInHand(IslandHands.nudge(arrow, shift: shift, option: option, cameraAzimuth: coord?.camera?.azimuth ?? 0))
            }
            view.pointsPerUnitUp = { [weak renderer, weak view, weak coord = context.coordinator] in
                guard let renderer, let view, let camera = coord?.camera, let key = AppModel.shared.activePlateModule,
                      let c = renderer.plateCenter(of: key), view.bounds.height > 1 else { return nil }
                let vp = camera.viewProjection(aspect: Float(view.bounds.width / view.bounds.height))
                func y(_ p: SIMD3<Float>) -> Float { let q = vp * SIMD4<Float>(p, 1); return q.y / q.w * 0.5 * Float(view.bounds.height) }
                return abs(y(c + SIMD3(0, 1, 0)) - y(c))
            }
            view.onRotateDrag = { [weak renderer, weak coord = context.coordinator] q, committed in
                guard let renderer, let coord else { return }
                _ = Self.livePlateDrag(coord, renderer, dx: 0, dz: 0, rotation: q, committed: committed)
            }
            // Right-click contextual menu: actions for the plate/element under the cursor (select, move/
            // rotate, foundation shape) + selection (group) + layout — the RTS "right-click to command" feel.
            view.buildContextMenu = { [weak renderer] origin, dir in
                Self.contextMenu(target: renderer?.pickInteractive(origin: origin, dir: dir))
            }
            // Resize-drag: a slab's zone radius follows the cursor (live rebuild, no persist; commit on release).
            view.onResizeDrag = { radius, committed in
                let m = AppModel.shared
                guard let id = m.activePlateModule, id.isSlabKey else { return }
                if committed { m.commitLiveSlabRadius() } else { m.setLiveSlabRadius(id, radius) }
            }
            view.moveMode = moveMode
            view.rotateMode = rotateMode
            view.resizeMode = resizeMode
            view.moveFilesMode = moveFilesMode
            view.slabCenter = Self.activeSlabCenter(resizeMode: resizeMode, active: activePlateModule)
            view.hasActiveGroup = activeGroupID != nil || activePlateModule != nil

            context.coordinator.device = device
            context.coordinator.camera = camera
            context.coordinator.renderer = renderer
            context.coordinator.baseplate = baseplate
            context.coordinator.regionPass = regions
            context.coordinator.edgePass = edges
            context.coordinator.collisionRings = collisionRings
            context.coordinator.selectionEdges = selectionEdges
            context.coordinator.groupEdges = groupEdges
            context.coordinator.selectionOutline = selectionOutline
            context.coordinator.districtOutline = districtOutline
            context.coordinator.cycleHighlight = cycleHighlight
            context.coordinator.flowTrack = flowTrack
            context.coordinator.flowBeads = flowBeads
            context.coordinator.decalPass = decals
            context.coordinator.plateGlow = plateGlow
            context.coordinator.contactShadow = contactShadow
            context.coordinator.textureCache = SprayTextureCache(device: device)
            applyScene(to: context.coordinator)
            rebuildVisibleLinks(context.coordinator)
            AppModel.shared.boardSetupFailed = nil   // the board is up — clear any prior failure signal
        } catch {
            // Renderer / pass init threw (old GPU, missing feature, shader compile) — degrade, don't crash.
            return Self.boardSetupFailure("The 3-D board could not start on this GPU.\n\(error)")
        }
        return view
    }

    /// Record the board-setup failure on the single observable path and return a placeholder NSView (an error
    /// panel) for SwiftUI to host in place of the Metal view — so a headless / old-GPU host degrades instead
    /// of `fatalError` crashing the whole app. The view-building half is split into the device-free, testable
    /// `failurePlaceholder(message:)`.
    @MainActor private static func boardSetupFailure(_ message: String) -> NSView {
        AppModel.shared.boardSetupFailed = message
        return failurePlaceholder(message: message)
    }

    /// A plain, GPU-free placeholder: a dark panel with a centred multi-line error label. Pure AppKit, so it
    /// builds on any host and is unit-testable without a Metal device. (`accessibilityIdentifier` lets a test
    /// — or UI automation — find the panel deterministically.)
    static func failurePlaceholder(message: String) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(red: 0.012, green: 0.015, blue: 0.025, alpha: 1).cgColor
        container.setAccessibilityIdentifier("board-setup-failed")

        let label = NSTextField(labelWithString: message)
        label.alignment = NSTextAlignment.center
        label.maximumNumberOfLines = 0          // wrap the multi-line error
        label.lineBreakMode = .byWordWrapping
        label.isSelectable = true               // let the user copy the error text
        label.textColor = NSColor(red: 0.85, green: 0.86, blue: 0.9, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.8),
        ])
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // The board may have degraded to the error placeholder (no GPU / renderer init threw): there's no
        // MTKView to drive, so skip the scene/overlay updates rather than poke a half-wired coordinator.
        guard let bv = nsView as? BoardMTKView else { return }
        bv.editing = AppModel.shared   // the Edit menu: undo / redo / select all / copy / delete (C1)
        bv.moveMode = moveMode
        bv.rotateMode = rotateMode
        bv.resizeMode = resizeMode
        bv.moveFilesMode = moveFilesMode
        bv.slabCenter = Self.activeSlabCenter(resizeMode: resizeMode, active: activePlateModule)
        bv.hasActiveGroup = activeGroupID != nil || activePlateModule != nil
        // Appearance (lighting/material/background sliders) is a cheap uniform push — apply it whenever
        // it differs, WITHOUT forcing a full board rebuild. The sliders used to bump sceneVersion,
        // rebuilding the whole board (BoardScene.build) per drag tick.
        let app = AppModel.shared.appearance
        if context.coordinator.lastAppliedAppearance != app {
            context.coordinator.renderer?.apply(app)
            context.coordinator.lastAppliedAppearance = app
        }
        // Render detail (cathedral / house): the renderer's half — resolution, screen-space effects, LOD — is a push too.
        context.coordinator.renderer?.apply(AppModel.shared.drawnRenderDetail)   // a stage: full light, whatever the choice
        context.coordinator.renderer?.peopleEnabled = AppModel.shared.showPeople   // the panel toggle acts at once, no rebuild
        // The Blueprint layer's devnions are architects pointing at the plan (D3: that layer only).
        context.coordinator.renderer?.setArchitectMode(AppModel.shared.blueprintLayer == .blueprint && AppModel.shared.blueprint != nil)
        if context.coordinator.renderer?.onSustainedHeavyFrames == nil {
            context.coordinator.renderer?.onSustainedHeavyFrames = { ms in AppModel.shared.suggestOptimized(gpuMs: ms) }
        }
        applyScene(to: context.coordinator)
        let coord = context.coordinator
        // Git glow (GIT-02): the look is a uniform push, which glyphs carry which change an in-place poke — no rebuild.
        let m = AppModel.shared
        if let r = coord.renderer {
            if r.gitGlow != m.gitGlow { r.gitGlow = m.gitGlow }
            r.gitBreathes = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            // A commit picked in History is shown in the same glow (steady amber) — it replaces the working tree's
            // while it is up, as a deliberate look back; the working glow returns when History lets go.
            r.setGitCodes(GitGlowStyle.boardCodes(history: highlightedFiles, working: m.gitWorking, style: m.gitGlow))
            // A walk-through step keeps its own files lit; the rest fades (B3) — a cut under Reduce Motion.
            r.spotlightCuts = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            r.setSpotlight(m.codeFlow?.spotlight)
            // Dissect: the stage — an island, or a district one level down; the rest folds away (the same ease).
            r.setIsolation(m.dissectedIsland, district: m.focusedDistrict, stage: m.stageDistrict)
        }
        Self.outlineDistricts(coord, hovered: coord.hoveredDistrict)   // the focused district keeps its outline
        // Focus: the selected file/function's links go bold+bright; everything else dims.
        let flowOnly = m.flowOnlyLinks
        if coord.appliedSelectionID != selectedID || coord.appliedFlowOnly != flowOnly {
            coord.appliedSelectionID = selectedID
            coord.appliedFlowOnly = flowOnly
            let segs = Self.selectionLinks(coord, selectedID, flowOnly: flowOnly)
            if let dev = coord.device { coord.selectionEdges?.setSegments(segs, device: dev) }
            // Ambient wiring stays subtle by default; on selection the rest fades further so the
            // focused links stand out. (Hundreds of import/beam links at full strength were a mess.)
            coord.edgePass?.brightness = segs.isEmpty ? Self.ambientLinkBrightness : 0.12
        }
        // Multi-glow + RTS-style markers: push the selection to the renderer (board click / MCP land here).
        if coord.appliedSelection != selection {
            coord.appliedSelection = selection
            coord.renderer?.setSelection(selection)
            // In ANY plate/island layout the selected glyph already GLOWS (and the glow rides a plate move
            // in-buffer), so the per-box cyan cages are redundant clutter — AND, recomputed only on a selection
            // CHANGE (not on a move), a cage is left FLOATING where the glyph used to be when its slab moves.
            // So skip cages in plates / galaxy / BASES (archipelago); only the single board keeps them.
            let islandLayout = AppModel.shared.platesEnabled || AppModel.shared.galaxyMode || AppModel.shared.basesMode
            var segs: [LineSeg] = []
            if !islandLayout {
                for id in selection {
                    if let box = coord.renderer?.pickAABB(forID: id) {
                        segs += Self.boxOutline(box, inflate: 0.06, color: SIMD3<Float>(0.25, 1.0, 0.85))   // bright cyan cage
                    }
                }
            }
            if let dev = coord.device { coord.selectionOutline?.setSegments(segs, device: dev) }
        }
        // History tab: the files the picked commit touched glow amber (the git glow's language — set above with the
        // git codes); the separate amber cages it used to draw are gone, one visual language for git.
        // Diagnostics: magenta cages around files in a dependency cycle (independent of selection/commit).
        if coord.appliedCycles != cycleFiles {
            coord.appliedCycles = cycleFiles
            var segs: [LineSeg] = []
            for path in cycleFiles {
                if let box = coord.renderer?.pickAABB(forID: NodeID.file(path)) {
                    segs += Self.boxOutline(box, inflate: 0.10, color: SIMD3<Float>(1.0, 0.16, 0.62))   // magenta
                }
            }
            if let dev = coord.device { coord.cycleHighlight?.setSegments(segs, device: dev) }
        }
        // Only rebuild outlines/links/decals/flow when the 3D Metal board matches `version`, so outlines and wires
        // never jump ahead of the rendered meshes during an async Code/Both rebuild (zero stale-frame tear).
        if coord.appliedVersion == version {
            rebuildStageOverlays(coord)
            rebuildGroupOutlines(coord)
            rebuildVisibleLinks(coord)
            rebuildDecals(coord)
            rebuildFlow(coord)
        }
    }

    /// The shown code-flow step's hops (CF-02): an arc per hop from node to node, its beads, and what travels named
    /// at the arc's top. Rebuilt when the step changes or the board does (the nodes may have moved).
    private func rebuildFlow(_ coord: Coordinator) {
        guard !coord.platePreviewActive else { return }   // live slab drag owns flowTrack / flowPaths until release
        let m = AppModel.shared
        let wires = m.blueprintWires
        let containerStateSig = (m.blueprint?.containers ?? []).map { "\($0.id):\($0.collapsed)" }.joined(separator: ",")
        let sig = (m.codeFlow.map { "\($0.spec.title)#\($0.index)" } ?? "") + "#\(version)#\(containerStateSig)#"
            + wires.map { "\($0.edge.id):\($0.edge.from)>\($0.edge.to):\($0.edge.label):\($0.kind.rawValue)" }.joined(separator: ",")
        guard coord.appliedFlowSig != sig, let dev = coord.device else { return }
        coord.appliedFlowSig = sig
        var paths: [FlowHopPath] = []
        for hop in m.codeFlow?.step?.flow ?? [] {
            guard let a = Self.flowPoint(hop.from, coord), let b = Self.flowPoint(hop.to, coord) else { continue }
            paths.append(FlowHopPath(points: FlowPaths.arc(from: a, to: b),
                                     color: BoardLayout.groupColor(hop.color, hop.from + "→" + hop.to), label: hop.label))
        }
        // The blueprint's wires (R1): when containers are collapsed (C4 Level 1), hide internal wires and aggregate
        // cross-container wires into clean summary boundary arcs (`bpcontainerwire:...`); inside an expanded container,
        // use calm low-profile curves so intra-district links stay sleek and architectural.
        let platforms = m.blueprintPlatformsForBuild
        let platformByID = Dictionary(uniqueKeysWithValues: platforms.map { ($0.id, $0) })
        let graph = m.blueprint
        struct BoundaryBucketKey: Hashable { let fromKey: String; let toKey: String; let feedback: Bool }
        var boundaryBuckets: [BoundaryBucketKey: (a: SIMD3<Float>, b: SIMD3<Float>, color: SIMD3<Float>, labels: [String], dashed: Bool)] = [:]

        for w in wires {
            let fromNode = graph?.node(w.edge.from)
            let toNode = graph?.node(w.edge.to)
            let fromC = fromNode?.container.flatMap { platformByID[$0] }
            let toC = toNode?.container.flatMap { platformByID[$0] }
            let fromCollapsed = fromC?.collapsed == true
            let toCollapsed = toC?.collapsed == true

            // Both endpoints inside the SAME collapsed container → hidden at Level 1.
            if fromCollapsed, toCollapsed, fromC?.id == toC?.id { continue }

            let c = BoardLayout.parseHexColor(w.color) ?? SIMD3(0.8, 0.8, 0.8)
            let wireColor = w.kind == .call ? c : simd_mix(c, SIMD3(repeating: 1), SIMD3(repeating: 0.45))

            if fromCollapsed || toCollapsed {
                // Aggregate cross-boundary wire onto the container monolith's top crown.
                let fromKey = fromCollapsed ? BlueprintProjection.containerKey(fromC!.id) : BlueprintProjection.slabID(w.edge.from)
                let toKey = toCollapsed ? BlueprintProjection.containerKey(toC!.id) : BlueprintProjection.slabID(w.edge.to)
                let ptA: SIMD3<Float>? = fromCollapsed
                    ? SIMD3<Float>(fromC!.centerX, fromC!.y + 9.6, fromC!.centerZ)
                    : coord.renderer?.focusPoint(forID: fromKey)
                let ptB: SIMD3<Float>? = toCollapsed
                    ? SIMD3<Float>(toC!.centerX, toC!.y + 9.6, toC!.centerZ)
                    : coord.renderer?.focusPoint(forID: toKey)
                guard let a = ptA, let b = ptB else { continue }
                let bKey = BoundaryBucketKey(fromKey: fromKey, toKey: toKey, feedback: w.kind == .feedback)
                let lbl = w.edge.label.isEmpty ? "calls" : w.edge.label
                if var existing = boundaryBuckets[bKey] {
                    if !existing.labels.contains(lbl) { existing.labels.append(lbl) }
                    boundaryBuckets[bKey] = existing
                } else {
                    let bColor = fromCollapsed ? fromC!.color : wireColor
                    boundaryBuckets[bKey] = (a, b, bColor, [lbl], w.kind == .feedback)
                }
                continue
            }

            guard let r = coord.renderer,
                  let a = r.focusPoint(forID: BlueprintProjection.slabID(w.edge.from)),
                  let b = r.focusPoint(forID: BlueprintProjection.slabID(w.edge.to)) else { continue }
            let sameContainer = (fromC != nil && fromC?.id == toC?.id)
            let wireLabel = w.edge.label.isEmpty ? "→ wire" : "→ " + w.edge.label
            paths.append(FlowHopPath(points: FlowPaths.arc(from: a, to: b, elevated: w.kind == .feedback, lowProfile: sameContainer),
                                     color: wireColor, label: wireLabel, dashed: w.kind == .feedback, edgeID: w.edge.id))
        }
        // Emit one sleek aggregated boundary arc per (from, to) container pair at Level 1.
        for (bKey, b) in boundaryBuckets.sorted(by: { ($0.key.fromKey, $0.key.toKey) < ($1.key.fromKey, $1.key.toKey) }) {
            let summary = b.labels.count <= 2 ? b.labels.joined(separator: " · ") : "\(b.labels[0]) +\(b.labels.count - 1)"
            let id = "container:\(bKey.fromKey)>\(bKey.toKey)\(bKey.feedback ? ":fb" : "")"
            paths.append(FlowHopPath(points: FlowPaths.arc(from: b.a, to: b.b, elevated: b.dashed),
                                     color: b.color, label: "→ " + summary, dashed: b.dashed, edgeID: id))
        }
        coord.flowPaths = paths
        coord.flowTrack?.setSegments(paths.flatMap(FlowPaths.track), device: dev)
        if paths.isEmpty { coord.flowBeads?.setSegments([], device: dev) }
        let anchors = paths.enumerated().compactMap { i, p -> BoardLabelAnchor? in
            guard let label = p.label, let top = p.points.max(by: { $0.y < $1.y }) else { return nil }
            if let edgeID = p.edgeID {
                if edgeID.hasPrefix("container:") {
                    return BoardLabelAnchor(id: "bpcontainerwire:\(edgeID)", text: label, kind: .flow,
                                            point: top, size: 1, weight: 2, tint: p.color, detail: nil, allowStagger: true)
                }
                let unnamed = (label == "→ wire")
                return BoardLabelAnchor(id: "bpwire:\(edgeID)", text: unnamed ? "name wire…" : label,
                                        kind: .flow, point: top, size: 1, weight: 1,
                                        tint: p.color, detail: unnamed ? nil : nil, allowStagger: true)
            }
            return BoardLabelAnchor(id: "flow:\(i)", text: label, kind: .flow, point: top, size: 1, weight: 1)
        }
        if m.flowLabelAnchors != anchors { DispatchQueue.main.async { m.flowLabelAnchors = anchors } }
    }

    /// Where a flow names a node: the top of a file or function, an island's centre, or a folder's files' centre.
    @MainActor static func flowPoint(_ id: String, _ coord: Coordinator) -> SIMD3<Float>? {
        guard let r = coord.renderer else { return nil }
        func top(_ b: (mn: SIMD3<Float>, mx: SIMD3<Float>)) -> SIMD3<Float> { SIMD3((b.mn.x + b.mx.x) / 2, b.mx.y, (b.mn.z + b.mx.z) / 2) }
        if let key = AppActions(model: .shared).islandKey(id) { return r.focusPoint(forID: key) }
        if let dir = NodeID.dirPath(id) {
            let ids = Set((AppModel.shared.repo?.files ?? []).map(\.path).filter { $0.hasPrefix(dir + "/") }.map(NodeID.file))
            return r.boundingBox(ofIDs: ids).map { top((mn: $0.min, mx: $0.max)) }
        }
        let raw = NodeID.filePath(id) ?? NodeID.functionID(id) ?? id
        return (r.focusBox(forID: id) ?? r.focusBox(forID: raw)).map(top)
    }

    /// A flat ring of line pieces round `center` (a collision mark round a plate).
    nonisolated static func ring(center: SIMD3<Float>, radius: Float, color: SIMD3<Float>, segments: Int = 48) -> [LineSeg] {
        (0..<segments).map { i in
            let a0 = Float(i) / Float(segments) * 2 * .pi, a1 = Float(i + 1) / Float(segments) * 2 * .pi
            return LineSeg(a: center + SIMD3(cos(a0) * radius, 0, sin(a0) * radius),
                           b: center + SIMD3(cos(a1) * radius, 0, sin(a1) * radius), color: color)
        }
    }

    /// The arcs a selection lights: its own links — none while a walk-through says `flowOnly` (QA2-03: dozens of pale
    /// selection arcs competed with the flow's own hops). The rim still marks what is selected.
    static func selectionLinks(_ coord: Coordinator, _ id: String?, flowOnly: Bool) -> [LineSeg] {
        selectionLinks(id, flowOnly: flowOnly, links: coord.linksBySelectable)
    }
    nonisolated static func selectionLinks(_ id: String?, flowOnly: Bool, links: [String: [LineSeg]]) -> [LineSeg] {
        flowOnly ? [] : id.flatMap { links[$0] } ?? []
    }

    /// Feed the ambient EdgePass only the links whose kind is visible (per-kind declutter), or none when
    /// links are globally off. Visibility-only — no scene rebuild. Signature-gated.
    private func rebuildVisibleLinks(_ coord: Coordinator) {
        // ISLANDS view: the inter-island story is the bundled `.base` link, and the dense HORIZONTAL tangle that
        // bloomed into a white blob is the per-function call-flow (`.calls`). But the VERTICAL strata — import
        // risers down to each island's package basement (`.imports` → the underground / libraries) and channel
        // beams up to its sky anchors (`.external` → the heavens) — ARE the three-strata grammar, local to each
        // plate, not the blob; they stay. So declutter trims only the call-arc tangle (toggle: declutterBaseLinks).
        let hidden = Self.hiddenAmbientKinds(hiddenLinkKinds)
        let sig = "\(showLinks)|" + hidden.map { $0.rawValue }.sorted().joined(separator: ",") + "|\(version)"
        if coord.appliedLinkSig == sig { return }
        coord.appliedLinkSig = sig
        // Dissected, the links out to the folded-away world don't show: the pass clips to the stage (`EdgePass.clip`).
        let links = Self.ambientLinks(coord, show: showLinks, hidden: hidden)
        if let dev = coord.device { coord.edgePass?.setSegments(links, device: dev) }
    }

    /// The link kinds the ambient pass leaves out: the per-kind toggles plus the islands-mode declutter (`.calls`).
    @MainActor static func hiddenAmbientKinds(_ toggled: Set<LinkKind>) -> Set<LinkKind> {
        var hidden = toggled
        if AppModel.shared.basesMode, AppModel.shared.declutterBaseLinks { hidden.insert(.calls) }
        return hidden
    }

    /// The ambient links as drawn — visible kinds, density-attenuated (LinkDensity). ONE source for the steady board
    /// and a live plate drag, so a drag never re-shows (or re-brightens) what the board had quieted.
    /// Outline the district under the cursor and the one focused (dissect): a ring round a piece's plate, a rectangle
    /// round a neighbourhood's footprint. Only when either changes (or the board does) — a hover moves every frame.
    @MainActor static func outlineDistricts(_ coord: Coordinator, hovered: String?) {
        coord.hoveredDistrict = hovered
        let focused = AppModel.shared.focusedDistrict
        let sig = "\(focused ?? "")|\(hovered ?? "")|\(coord.appliedVersion)"
        guard sig != coord.districtOutlineSig, let r = coord.renderer, let dev = coord.device else { return }
        coord.districtOutlineSig = sig
        var segs: [LineSeg] = []
        for (path, color) in [(focused, SIMD3<Float>(0.35, 0.9, 1.0)), (hovered == focused ? nil : hovered, SIMD3<Float>(0.85, 0.9, 1.0))] {
            guard let path, let o = r.districtOutline(path) else { continue }
            let y = o.max.y + 0.03
            if o.round {
                let c = SIMD3<Float>((o.min.x + o.max.x) / 2, y, (o.min.z + o.max.z) / 2)
                segs += ring(center: c, radius: (o.max.x - o.min.x) / 2, color: color, segments: 64)
            } else {
                let p = [SIMD3(o.min.x, y, o.min.z), SIMD3(o.max.x, y, o.min.z), SIMD3(o.max.x, y, o.max.z), SIMD3(o.min.x, y, o.max.z)]
                for i in 0..<4 { segs.append(LineSeg(a: p[i], b: p[(i + 1) % 4], color: color)) }
            }
        }
        coord.districtOutline?.setSegments(segs, device: dev)
    }

    /// The segments with both ends over `box` (in plan view, a little slack) — a dissected island's own links.
    nonisolated static func links(_ segs: [LineSeg], within box: (min: SIMD3<Float>, max: SIMD3<Float>)) -> [LineSeg] {
        EdgePass.clipped(segs, to: [GroundRect(min: SIMD2(box.min.x, box.min.z), max: SIMD2(box.max.x, box.max.z))], slack: 1)
    }

    // MARK: the stage (dissect) — nothing is drawn over the world that folded away
    //
    // Two rules, one place each. Every line overlay that is plain geometry (links, a selection's beams, cycle cages,
    // walk-through arcs and beads, district and selection outlines, drag guides) clips itself to the stage
    // (`EdgePass.clip`), set here. What belongs to an island by name — its ground shadow, its collision ring, its slab
    // outlines, its painted names — is kept or dropped by that name where it is made.

    /// The dissected island's footprint (its pieces too when exploded) — nil: no island dissected, the whole world.
    @MainActor static func stageRect(_ coord: Coordinator) -> GroundRect? {
        AppModel.shared.dissectedIsland == nil ? nil : coord.renderer?.stageBox
    }
    nonisolated static func stageSig(_ r: GroundRect?) -> String { r.map { "\($0.min.x),\($0.min.y),\($0.max.x),\($0.max.y)" } ?? "" }
    /// The line passes that clip to the stage: every one that is plain geometry. (Collision rings and slab outlines
    /// are an island's by name and may reach past its plate: they are kept by owner instead.)
    @MainActor static func clippedLinePasses(_ coord: Coordinator) -> [EdgePass] {
        [coord.edgePass, coord.selectionEdges, coord.cycleHighlight, coord.flowTrack, coord.flowBeads,
         coord.districtOutline, coord.selectionOutline].compactMap { $0 }
    }
    /// The decals that stay with the stage: a name that belongs to an island (its atlas label, its caption) by its
    /// owner — an atlas label lies on the water beside its island, outside any footprint test; the rest (package
    /// names, spray tags) by where they are painted. A name left over a folded-away island would hang in the air.
    /// On a district stage (`districtStage`) the island's own names (its atlas label, its caption) go with its plate:
    /// only what is painted over the district stays.
    nonisolated static func staged(_ decals: [DecalPass.Decal], stage: String?, rect: GroundRect?,
                                   districtStage: Bool = false) -> [DecalPass.Decal] {
        guard let stage, let rect else { return decals }
        return decals.filter { d in
            if let owner = d.owner, !districtStage { return owner == stage }
            return rect.contains(SIMD3(d.model.columns.3.x, 0, d.model.columns.3.z), slack: 1)
        }
    }
    /// The plates' ground shadows the stage keeps: its own (a dark disc where a folded island was reads as a hole).
    @MainActor static func stagedGlows(_ coord: Coordinator) -> [PlateGlow] {
        let glows = coord.plateGlow?.glows ?? []
        guard let r = stageRect(coord) else { return glows }
        return glows.filter { r.contains(SIMD2($0.posRadius.x, $0.posRadius.z), slack: 1) }
    }

    /// Dissected: clip every line pass to the stage, and drop the ground shadows and collision rings of the islands
    /// that folded away. Only when the stage or the board changes.
    private func rebuildStageOverlays(_ coord: Coordinator) {
        let stage = AppModel.shared.dissectedIsland
        let rect = Self.stageRect(coord)
        let sig = "\(stage ?? "")|\(version)|" + Self.stageSig(rect)
        guard coord.appliedStageSig != sig, let dev = coord.device else { return }
        coord.appliedStageSig = sig
        for pass in Self.clippedLinePasses(coord) { pass.setClip(rect.map { [$0] } ?? [], device: dev) }
        coord.contactShadow?.setShadows(Self.stagedGlows(coord), device: dev)
        coord.collisionRings?.setSegments(coord.collisionRingSegs.filter { stage == nil || $0.key == stage }
                                            .sorted { $0.key < $1.key }.flatMap(\.value), device: dev)
    }
    @MainActor static func ambientLinks(_ coord: Coordinator, show: Bool, hidden: Set<LinkKind>) -> [LineSeg] {
        guard show else { return [] }
        return LinkDensity.attenuate(LinkKind.allCases.filter { !hidden.contains($0) }.flatMap { coord.segmentsByKind[$0] ?? [] })
    }

    /// Shared snapshot of all active blueprint wires (both Level-2 slab-to-slab wires and Level-1 aggregated
    /// container-boundary wires) so `rebuildFlow` and `liveIslandDrag` use one exact geometry model.
    @MainActor static func blueprintWireSpecs(_ m: AppModel, renderer: Renderer) -> [FlowPaths.WireDragSpec] {
        let wires = m.blueprintWires
        guard !wires.isEmpty else { return [] }
        let platforms = m.blueprintPlatformsForBuild
        let platformByID = Dictionary(uniqueKeysWithValues: platforms.map { ($0.id, $0) })
        let graph = m.blueprint
        struct BoundaryBucketKey: Hashable { let fromKey: String; let toKey: String; let feedback: Bool }
        var boundaryBuckets: [BoundaryBucketKey: (a: SIMD3<Float>, b: SIMD3<Float>, color: SIMD3<Float>, labels: [String], dashed: Bool)] = [:]
        var specs: [FlowPaths.WireDragSpec] = []

        for w in wires {
            let fromNode = graph?.node(w.edge.from)
            let toNode = graph?.node(w.edge.to)
            let fromC = fromNode?.container.flatMap { platformByID[$0] }
            let toC = toNode?.container.flatMap { platformByID[$0] }
            let fromCollapsed = fromC?.collapsed == true
            let toCollapsed = toC?.collapsed == true
            if fromCollapsed, toCollapsed, fromC?.id == toC?.id { continue }

            let c = BoardLayout.parseHexColor(w.color) ?? SIMD3(0.8, 0.8, 0.8)
            let wireColor = w.kind == .call ? c : simd_mix(c, SIMD3(repeating: 1), SIMD3(repeating: 0.45))

            if fromCollapsed || toCollapsed {
                let fromKey = fromCollapsed ? BlueprintProjection.containerKey(fromC!.id) : BlueprintProjection.slabID(w.edge.from)
                let toKey = toCollapsed ? BlueprintProjection.containerKey(toC!.id) : BlueprintProjection.slabID(w.edge.to)
                let ptA: SIMD3<Float>? = fromCollapsed
                    ? SIMD3<Float>(fromC!.centerX, fromC!.y + 9.6, fromC!.centerZ)
                    : renderer.focusPoint(forID: fromKey)
                let ptB: SIMD3<Float>? = toCollapsed
                    ? SIMD3<Float>(toC!.centerX, toC!.y + 9.6, toC!.centerZ)
                    : renderer.focusPoint(forID: toKey)
                guard let a = ptA, let b = ptB else { continue }
                let bKey = BoundaryBucketKey(fromKey: fromKey, toKey: toKey, feedback: w.kind == .feedback)
                let lbl = w.edge.label.isEmpty ? "calls" : w.edge.label
                if var existing = boundaryBuckets[bKey] {
                    if !existing.labels.contains(lbl) { existing.labels.append(lbl) }
                    boundaryBuckets[bKey] = existing
                } else {
                    let bColor = fromCollapsed ? fromC!.color : wireColor
                    boundaryBuckets[bKey] = (a, b, bColor, [lbl], w.kind == .feedback)
                }
                continue
            }

            let fromSlab = BlueprintProjection.slabID(w.edge.from)
            let toSlab = BlueprintProjection.slabID(w.edge.to)
            guard let a = renderer.focusPoint(forID: fromSlab),
                  let b = renderer.focusPoint(forID: toSlab) else { continue }
            let sameContainer = (fromC != nil && fromC?.id == toC?.id)
            let wireLabel = w.edge.label.isEmpty ? "→ wire" : "→ " + w.edge.label
            specs.append(FlowPaths.WireDragSpec(fromSlab: fromSlab, toSlab: toSlab, baseFrom: a, baseTo: b,
                                                color: wireColor, label: wireLabel, dashed: w.kind == .feedback,
                                                elevated: w.kind == .feedback, lowProfile: sameContainer, edgeID: w.edge.id))
        }
        for (bKey, b) in boundaryBuckets.sorted(by: { ($0.key.fromKey, $0.key.toKey) < ($1.key.fromKey, $1.key.toKey) }) {
            let summary = b.labels.count <= 2 ? b.labels.joined(separator: " · ") : "\(b.labels[0]) +\(b.labels.count - 1)"
            let id = "container:\(bKey.fromKey)>\(bKey.toKey)\(bKey.feedback ? ":fb" : "")"
            specs.append(FlowPaths.WireDragSpec(fromSlab: bKey.fromKey, toSlab: bKey.toKey, baseFrom: b.a, baseTo: b.b,
                                                color: b.color, label: "→ " + summary, dashed: b.dashed,
                                                elevated: b.dashed, lowProfile: false, edgeID: id))
        }
        return specs
    }

    /// A tinted footprint outline per group (single-board mode), or a clean architectural base halo ring under each
    /// planned blueprint ghost (islands mode, replacing the heavy octagon slab until real code lands).
    private func rebuildGroupOutlines(_ coord: Coordinator) {
        let m = AppModel.shared
        let shells = m.blueprintShellsForBuild
        let platforms = m.blueprintPlatformsForBuild
        let shellSig = shells.sorted(by: { $0.key < $1.key }).map { "\($0.key):\($0.value.building):\($0.value.shape.rawValue):\(Int($0.value.scale * 100)):\(Int($0.value.color.x * 255)),\(Int($0.value.color.y * 255)),\(Int($0.value.color.z * 255))" }.joined(separator: ",")
        let platSig = platforms.map { "\($0.id):\($0.collapsed):\($0.shape.rawValue):\(Int($0.scale * 100)):\(Int($0.color.x * 255)),\(Int($0.color.y * 255)),\(Int($0.color.z * 255)):\(Int($0.minX)):\(Int($0.maxX)):\(Int($0.minZ)):\(Int($0.maxZ))" }.joined(separator: ",")
        let sig = groups.map { "\($0.id):\($0.color):\($0.memberIDs.sorted().joined(separator: ","))" }
            .joined(separator: ";") + "#\(version)#\(shellSig)#\(platSig)#\(m.dissectedIsland ?? "")#" + Self.stageSig(Self.stageRect(coord))
        if coord.appliedGroupsSig == sig { return }
        coord.appliedGroupsSig = sig
        var owned: [(owner: String, seg: LineSeg)] = []
        // Group footprints are flat ground outlines (single-board concept); in ANY island layout (plates/
        // galaxy/bases) they'd strand as giant rects across the water — a group's members usually span
        // islands, so its bbox covers the sea (the "dashed rectangles" artifact). Selection glow is the
        // group's rendering there; keep the outlines for the single board only.
        if !(m.platesEnabled || m.galaxyMode || m.basesMode) {
            for g in groups {
                guard let box = coord.renderer?.boundingBox(ofIDs: g.memberIDs) else { continue }
                owned += Self.rectOutline(box, y: 0.08, color: g.color).map { (g.id, $0) }
            }
        } else if m.basesMode {
            // Crisp architectural perimeter trim frames around every Blueprint Container platform (rect / octagon / circle).
            for p in platforms {
                let cKey = BlueprintProjection.containerKey(p.id)
                let foot = p.footprintScaleXZ
                owned += Self.platformOutline(shape: p.shape, centerX: p.centerX, centerZ: p.centerZ,
                                              sizeX: foot.x, sizeZ: foot.z, y: p.y + 0.08,
                                              color: p.color * 1.15).map { (cKey, $0) }
                if !p.collapsed {
                    owned += Self.platformOutline(shape: p.shape, centerX: p.centerX, centerZ: p.centerZ,
                                                  sizeX: max(foot.x - 2.8, 4), sizeZ: max(foot.z - 2.8, 4),
                                                  y: p.y + 0.08, color: p.color * 0.45).map { (cKey, $0) }
                }
            }
            if !shells.isEmpty {
                let hidden = m.hiddenIslandsForBuild
                let geo = m.islandGeometry()
                for (key, shell) in shells.sorted(by: { $0.key < $1.key }) where !hidden.contains(key) {
                    guard let g = geo[key] else { continue }
                    let s = min(max(shell.scale, 0.5), 2.5)
                    let radius = max(min(g.maxX - g.minX, g.maxZ - g.minZ) * 0.36, 2.4) * s
                    let col = shell.color * (shell.building ? 1.25 : 0.85)
                    owned += Self.ring(center: SIMD3(g.center.x, g.center.y + 0.04, g.center.z), radius: radius, color: col).map { (key, $0) }
                }
            }
        }
        if let key = m.dissectedIsland, let stage = Self.stageRect(coord) {   // an outline over a folded-away island would hang in the air
            owned = owned.filter { $0.owner == key || (stage.contains($0.seg.a, slack: 1) && stage.contains($0.seg.b, slack: 1)) }
        }
        coord.currentGroupEdges = owned
        if let dev = coord.device { coord.groupEdges?.setSegments(owned.map(\.seg), device: dev) }
    }

    /// The active slab's zone centre, for the edge-resize gesture (cursor distance from it = the new radius).
    /// nil unless Resize mode is on AND the active plate is a slab.
    @MainActor private static func activeSlabCenter(resizeMode: Bool, active: String?) -> SIMD2<Float>? {
        guard resizeMode, let id = active, id.isSlabKey else { return nil }
        return AppModel.shared.slabZonesForBuild[id]?.center
    }

    /// Drive a live plate drag (move when `rotation` is identity, tumble when dx==dz==0) entirely in-buffer —
    /// the plate's instances AND its links transform under the cursor each frame with no board rebuild. On
    /// commit it ends the preview and applies the delta to the overlay (the now-instant rebuild lands at the
    /// same spot). Returns true if a plate handled the drag (so the caller skips the group-cage path).
    @MainActor static func livePlateDrag(_ coord: Coordinator, _ renderer: Renderer,
                                         dx: Float, dz: Float, rotation: simd_quatf, committed: Bool, snap: Bool = false) -> Bool {
        liveIslandDrag(coord, renderer, delta: SIMD3<Float>(dx, 0, dz), rotation: rotation, committed: committed, snap: snap)
    }

    /// A hand moving islands live (C6): the active island — and any others in hand (⇧-click), as ONE structure — slide,
    /// rise (⇧-drag: `delta.y`) or tumble, in the buffer, with no rebuild until release. Unless ⌘ is held the move
    /// snaps to whole units and to other islands' lines, and the board draws the guide and says where it is (Norman:
    /// constraints with feedback). On release each island stores its own move and turn — one undo step.
    @MainActor static func liveIslandDrag(_ coord: Coordinator, _ renderer: Renderer, delta rawDelta: SIMD3<Float>,
                                          rotation: simd_quatf, committed: Bool, snap: Bool) -> Bool {
        let m = AppModel.shared
        let mods = m.islandsInHand
        guard m.activeGroupID == nil, !mods.isEmpty else { return false }   // plates, not a group
        var delta = rawDelta
        var guides: [LineSeg] = []
        var alignedNames: [String] = []
        if snap, !rotation.isMeaningfulRotation, coord.platePreviewActive || committed {
            let stageKey = m.dissectedIsland   // dissected: line up with nothing that folded away
            let geo = m.islandGeometry().filter { stageKey == nil || $0.key == stageKey }
            var others = geo.filter { !mods.contains($0.key) }.map { (name: m.islandDisplayName($0.key), center: $0.value.center) }
            let raise = rawDelta.y != 0
            if raise, let me = mods.first, let mine = geo[me] {
                // C4: one more height to snap to — just clear of an island under (or over) this one: its packages over
                // the other's buildings, or the other's packages over its own.
                let reaches = m.islandReaches()
                others += IslandHands.clearHeights(mine: mine, reach: reaches[me] ?? .plate, others: geo.filter { !mods.contains($0.key) }.map {
                    (name: m.islandDisplayName($0.key), geometry: $0.value, reach: reaches[$0.key] ?? .plate)
                })
            }
            let s = IslandHands.snap(delta: rawDelta, from: renderer.previewCenter, others: others,
                                     axes: raise ? SIMD3(0, 1, 0) : SIMD3(1, 0, 1))
            delta = s.delta
            let at = renderer.previewCenter + delta
            for a in s.aligned {
                alignedNames.append(a.name)
                if let o = others.first(where: { $0.name == a.name })?.center {
                    guides.append(LineSeg(a: at, b: a.axis == 1 ? SIMD3(o.x, at.y, o.z) : o, color: SIMD3<Float>(1.0, 0.85, 0.2)))
                }
            }
        }
        let at = renderer.previewCenter + delta
        if delta.y != 0 || at.y > 0.01 {   // a riser from the water: how high, at a glance
            guides.append(LineSeg(a: SIMD3(at.x, 0, at.z), b: at, color: SIMD3<Float>(0.6, 0.85, 1.0)))
        }
        if committed {
            // Keep the card/tether pinned to the FINAL dragged centre through the rebuild window. focusPoint(id)
            // stays at the OLD build position until the off-main rebuild lands (~1-2s), so clearing the live
            // centre HERE is what made the popover "stay behind then jump after a second or two". applyBuiltBoard
            // clears it once the rebuild's focusPoint is fresh, so the hand-off is seamless. (previewCenter is the
            // drag-start centre; + the delta = where the island now sits. Captured before endPlatePreview.)
            let pivot = renderer.previewCenter
            let centers = mods.map { renderer.plateCenter(of: $0) ?? pivot }
            renderer.endPlatePreview(); coord.platePreviewActive = false
            coord.previewBaseLinks = nil; coord.previewBaseDecals = nil; coord.previewBaseGlows = nil; coord.previewBaseSelLinks = nil
            coord.previewBaseGroupEdges = nil
            coord.previewFlowSpecs = nil; coord.previewBaseBoardAnchors = nil; coord.previewBaseFlowAnchors = nil
            // Clear alignment & vertical elevation riser guides immediately on release so no white stem strands beneath the shape.
            if let dev = coord.device { coord.selectionOutline?.setSegments([], device: dev) }
            // Discard any board built DURING the drag: it was held back by `!platePreviewActive`, carries the
            // OLD position, and would be applied on the next updateNSView (before the move's own debounced
            // renderTick supersedes it) — THE 1-2s "snap back". The commit's rebuild below is the only one wanted.
            coord.pendingBoard = nil; coord.pendingPrepared = nil; coord.pendingLabels = nil; coord.pendingBoardVersion = -1
            m.livePlateDragCenter = at   // card stays ON the island; cleared by applyBuiltBoard when focusPoint catches up
            m.liveDragReadout = nil
            // If dragging a Blueprint Container platform (expanded or collapsed), commit as ONE atomic container move
            // (moving its offset + all member slabs together in a single undo step without double-translating members).
            if let active = m.activePlateModule, BlueprintProjection.containerID(ofKey: active) != nil, m.selectedIslands.isEmpty {
                if simd_length(delta) > 1e-4 { m.movePlate(active, dx: delta.x, dy: delta.y, dz: delta.z) }
                return true
            }
            // Turning them together about the structure's centre = each moves round it and turns the same (IslandHands).
            let moves = IslandHands.structureMoves(centers: centers, pivot: pivot, rotation: rotation, translation: delta)
            for (mod, mv) in zip(mods, moves) {
                if rotation.isMeaningfulRotation { m.rotatePlate(mod, byQuat: rotation) }
                if simd_length(mv) > 1e-4 { m.movePlate(mod, dx: mv.x, dy: mv.y, dz: mv.z) }
            }
            return true
        }
        if !coord.platePreviewActive {
            renderer.beginPlatePreview(modules: mods); coord.platePreviewActive = true
            // Capture EXACTLY the links the board is currently rendering — the same source as rebuildVisibleLinks
            // (per-kind toggles + the bases-mode declutter + density). A different set here re-showed decluttered
            // call-arcs mid-drag (a bright burst) that then "disappeared" on rebuild.
            coord.previewBaseLinks = Self.ambientLinks(coord, show: m.showLinks, hidden: Self.hiddenAmbientKinds(m.hiddenLinkKinds))
            coord.previewBaseDecals = coord.currentDecals
            coord.previewBaseGlows = Self.stagedGlows(coord)
            coord.previewBaseSelLinks = Self.selectionLinks(coord, coord.appliedSelectionID, flowOnly: coord.appliedFlowOnly)
            coord.previewBaseGroupEdges = coord.currentGroupEdges
            coord.previewBaseBoardAnchors = m.boardLabelAnchors
            coord.previewBaseFlowAnchors = m.flowLabelAnchors
            coord.previewFlowSpecs = Self.blueprintWireSpecs(m, renderer: renderer)
            if let dev = coord.device {
                coord.selectionOutline?.setSegments([], device: dev)   // drop the cages — the rebuild re-applies
                coord.cycleHighlight?.setSegments([], device: dev)     // magenta (diagnostics) cages likewise
            }
        }
        renderer.updatePlatePreview(delta: delta, rotation: rotation)
        m.livePlateDragCenter = at   // card + tether track the island LIVE
        let dragSubject: String = {
            if let active = m.activePlateModule, BlueprintProjection.containerID(ofKey: active) != nil {
                return "\(m.islandDisplayName(active)) · "
            }
            return ""
        }()
        m.liveDragReadout = dragSubject + String(format: "x %.1f · y %.1f · z %.1f", at.x, at.y, at.z)
            + (alignedNames.isEmpty ? "" : " · lined up with " + alignedNames.map { "“\($0)”" }.joined(separator: ", "))
            + (dragSubject.isEmpty && mods.count > 1 ? " · \(mods.count) islands" : "")
        let xf = plateTransform(delta: delta, rotation: rotation, center: renderer.previewCenter)
        // Dissected and moving the stage: the lines clip to where it was and where it is now — they ride it.
        if let key = m.dissectedIsland, mods.contains(key), let stage = Self.stageRect(coord), let dev = coord.device {
            for pass in Self.clippedLinePasses(coord) { pass.setClip([stage, stage.carried(by: xf)], device: dev, redraw: false) }
        }
        if let dev = coord.device { coord.selectionOutline?.setSegments(guides, device: dev) }
        guard let b = renderer.previewBounds else { return true }
        // The SAME padded footprint the renderer gathered the plate's instances by (and the build rotates by)
        // — so every overlay rides the plate by the SSOT membership test, not a fourth hand-copied one.
        let foot = PlateFootprint(minX: b.minX, maxX: b.maxX, minZ: b.minZ, maxZ: b.maxZ)
        // Rubber-band the links (any endpoint inside the footprint) and the captions / sprays (decals
        // whose anchor is inside the footprint) so they ride the plate instead of being left behind.
        if let base = coord.previewBaseLinks, let dev = coord.device {
            coord.edgePass?.setSegments(base.map { PlateRide.segment($0, in: foot, by: xf) }, device: dev)
        }
        if let base = coord.previewBaseSelLinks, let dev = coord.device {   // the selected node's bright beams ride the plate too
            coord.selectionEdges?.setSegments(base.map { PlateRide.segment($0, in: foot, by: xf) }, device: dev)
        }
        let movingSet = Set(mods)
        if let base = coord.previewBaseGroupEdges, let dev = coord.device {   // explicit-ownership riding: rectangular container trim corners + child halo rings move 100% cleanly
            coord.groupEdges?.setSegments(base.map { entry in
                guard movingSet.contains(entry.owner) else { return entry.seg }
                return LineSeg(a: plateRidePoint(xf, entry.seg.a), b: plateRidePoint(xf, entry.seg.b), color: entry.seg.color,
                               joinsNext: entry.seg.joinsNext)
            }, device: dev)
        }
        if let base = coord.previewBaseDecals {
            coord.decalPass?.setDecals(base.map { d in
                let c = d.model.columns.3
                // Transform the caption RIGIDLY with the plate (anchor + orientation), so it stays stuck to its
                // package/box face — matches the rebuild, which bakes the same plate quaternion into the decal.
                // (DecalPass.Decal is a Render-layer type, so the membership test rides via foot.contains here
                // rather than a PlateRide overload, but it's the SAME footprint as the links/glows.)
                // billboard: PROPAGATED — the rubber-band used to reset it, which would flatten a billboard decal mid-drag.
                // An island's name lies on the water beside it, outside the footprint: it rides by OWNER.
                return foot.contains(c.x, c.z) || d.owner.map(mods.contains) == true
                    ? DecalPass.Decal(model: xf * d.model, texture: d.texture, billboard: d.billboard, owner: d.owner) : d
            })
        }
        // The plate's light-pool AND its contact shadow ride too (both are separate per-plate overlays, not
        // instances). The contact shadow is the subtractive disc that GROUNDS the plate — the "foundation"; if
        // it doesn't ride, it's left as a dark mark at the old spot while the slab moves away. Same footprint
        // + transform as the glow (both come from the build's plateGlows).
        if let base = coord.previewBaseGlows, let dev = coord.device {
            let ridden = base.map { PlateRide.glow($0, in: foot, by: xf) }
            coord.plateGlow?.setGlows(ridden, device: dev)
            coord.contactShadow?.setShadows(ridden, device: dev)
        }
        // Live rubber-band of blueprint wires (flowTrack + beads) and component/container/wire pills so dragging a
        // blueprint part or an entire container district never detaches or breaks its connecting curves.
        if let specs = coord.previewFlowSpecs, !specs.isEmpty, let dev = coord.device {
            let paths = FlowPaths.rubberBanded(specs, moving: movingSet, by: xf)
            coord.flowPaths = paths
            coord.flowTrack?.setSegments(paths.flatMap(FlowPaths.track), device: dev)
            let wireAnchors = paths.compactMap { p -> BoardLabelAnchor? in
                guard let label = p.label, let edgeID = p.edgeID, let top = p.points.max(by: { $0.y < $1.y }) else { return nil }
                if edgeID.hasPrefix("container:") {
                    return BoardLabelAnchor(id: "bpcontainerwire:\(edgeID)", text: label, kind: .flow,
                                            point: top, size: 1, weight: 2, tint: p.color, detail: nil, allowStagger: true)
                }
                let unnamed = (label == "→ wire")
                return BoardLabelAnchor(id: "bpwire:\(edgeID)", text: unnamed ? "name wire…" : label,
                                        kind: .flow, point: top, size: 1, weight: 1, tint: p.color, detail: nil, allowStagger: true)
            }
            if m.flowLabelAnchors != wireAnchors { m.flowLabelAnchors = wireAnchors }
        }
        if let baseAnchors = coord.previewBaseBoardAnchors {
            let movedAnchors = baseAnchors.map { a -> BoardLabelAnchor in
                let rides: Bool
                if a.kind == .island { rides = movingSet.contains(BoardLabelsOverlay.islandKey(a)) }
                else if a.kind == .container { rides = movingSet.contains(a.id) }
                else { rides = false }
                guard rides else { return a }
                let v = xf * SIMD4<Float>(a.point.x, a.point.y, a.point.z, 1)
                return BoardLabelAnchor(id: a.id, text: a.text, kind: a.kind, point: SIMD3<Float>(v.x, v.y, v.z),
                                        size: a.size, weight: a.weight, tint: a.tint, detail: a.detail, alert: a.alert, rim: a.rim, allowStagger: a.allowStagger)
            }
            if m.boardLabelAnchors != movedAnchors { m.boardLabelAnchors = movedAnchors }
        }
        return true
    }

    /// The right-click contextual menu for the element under the cursor — RTS "right-click to command".
    @MainActor static func contextMenu(target: HoverTarget?) -> NSMenu? {
        let m = AppModel.shared
        let platesActive = m.platesEnabled || m.galaxyMode || m.basesMode   // islands are plates too (shape/move/reset)
        let menu = NSMenu()

        // Dedicated contextual commands when right-clicking a Semantic Cluster Super-Shape.
        if case .cluster(let island, let path, let count, _, let role, let canSubdivide) = target {
            let shortName = path.hasSuffix("/·other") || path == "·other" ? "Other Subsystems" : (path as NSString).lastPathComponent
            let header = menu.addItem(withTitle: "Cluster “\(shortName)” · \(role) (\(count.formatted()) files)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            let verb = canSubdivide
                ? "Ungroup “\(shortName)” into Sub-Clusters"
                : "Ungroup “\(shortName)” into Files (\(count.formatted()))"
            menu.addItem(ClosureMenuItem(verb) { m.ungroupCluster(path: path, island: island) })
            menu.addItem(ClosureMenuItem("Focus Island “\(m.islandDisplayName(island))”") { m.focusPlate(island) })
            if m.hasUngroupedClusters(inIsland: island) {
                menu.addItem(ClosureMenuItem("Regroup Clusters on “\(m.islandDisplayName(island))”") {
                    m.regroupAllClusters(inIsland: island)
                })
            }
            if !m.ungroupedClusters.isEmpty {
                menu.addItem(ClosureMenuItem("Regroup All Clusters") { m.regroupAllClusters() })
            }
            menu.addItem(.separator())
        }

        // The plate (module) under the cursor → plate actions.
        var module: String?
        if platesActive, let t = target {
            switch t {
            case .file(let p):           module = m.baseKeyByFile[p] ?? ParadigmClassifier.module(of: p)
            case .function(let f):       module = m.baseKeyByFile[f.filePath] ?? ParadigmClassifier.module(of: f.filePath)
            case .package(let mod, _, _): module = mod
            case .base(let id):          module = id          // bases layout: the plate key IS the base id
            case .cluster(let island, _, _, _, _, _): module = island
            case .district(let island, _, _): module = island
            case .channel:               break
            }
        }
        // A district of a dissected island: focus it, take it apart, or put it back.
        if case .district(let island, let path, let files) = target {
            let name = DissectLayout.name(ofPiece: path, folders: 0)
            let header = menu.addItem(withTitle: "District “\(name)” (\(files.formatted()) files)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(ClosureMenuItem("Focus", checked: m.focusPath.last?.path == path) { m.focusDistrict(island: island, path: path) })
            // The island's own verbs, one level down: Dissect (the stage), then Explode (its folders apart).
            if let step = m.focusPath.first(where: { $0.path == path }), step.dissected {
                menu.addItem(ClosureMenuItem("Explode Districts", checked: step.exploded) {
                    m.dissectDistrict(island: island, path: path, explode: !step.exploded)
                })
                menu.addItem(ClosureMenuItem("Put “\(name)” Back Together") { m.focusDistrict(island: island, path: path); m.stepOut() })
            } else {
                menu.addItem(ClosureMenuItem("Dissect “\(name)”") { m.dissectDistrict(island: island, path: path) })
                menu.addItem(ClosureMenuItem("Dissect and Explode") { m.dissectDistrict(island: island, path: path, explode: true) })
            }
            menu.addItem(.separator())
        }
        if let mod = module, let cid = BlueprintProjection.containerID(ofKey: mod), let c = m.blueprint?.container(cid) {
            let header = menu.addItem(withTitle: "Foundation “\(c.name)”", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(ClosureMenuItem(c.collapsed ? "Expand “\(c.name)” (C4 Detailed)" : "Collapse “\(c.name)” (C4 Overview)") {
                m.toggleBlueprintContainer(cid)
            })
            menu.addItem(ClosureMenuItem("Customize Foundation…") {
                m.blueprintCustomizeTarget = .container(cid)
            })
            let addHereMenu = NSMenu()
            for r in m.shapeCatalog.ordered {
                addHereMenu.addItem(ClosureMenuItem("\(r.glyph2D) \(r.displayName)") {
                    _ = m.addBlueprintPart(r.id, intoContainer: cid)
                })
            }
            let addHereItem = NSMenuItem(title: "Add Piece Here", action: nil, keyEquivalent: "")
            addHereItem.submenu = addHereMenu
            menu.addItem(addHereItem)
            let shapeMenu = NSMenu()
            for s in PlateShape.allCases {
                shapeMenu.addItem(ClosureMenuItem(s.rawValue.capitalized, checked: c.shape == s) {
                    m.updateBlueprintContainerStyle(cid, shape: s)
                })
            }
            shapeMenu.addItem(.separator())
            shapeMenu.addItem(ClosureMenuItem("Apply “\(c.shape.rawValue.capitalized)” to All Foundations") {
                m.updateBlueprintContainerStyle(cid, shape: c.shape, applyShapeToAll: true)
            })
            let shapeItem = NSMenuItem(title: "Foundation Shape", action: nil, keyEquivalent: "")
            shapeItem.submenu = shapeMenu
            menu.addItem(shapeItem)

            let colorMenu = NSMenu()
            for sw in BlueprintColorSwatch.all {
                colorMenu.addItem(ClosureMenuItem(sw.name, checked: c.color.caseInsensitiveCompare(sw.hex) == .orderedSame) {
                    m.updateBlueprintContainerStyle(cid, color: sw.hex)
                })
            }
            colorMenu.addItem(.separator())
            colorMenu.addItem(ClosureMenuItem("Custom Color…") { m.blueprintCustomizeTarget = .container(cid) })
            let colorItem = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
            colorItem.submenu = colorMenu
            menu.addItem(colorItem)

            let sizeMenu = NSMenu()
            for (label, val) in [("Compact (0.8×)", Float(0.8)), ("Standard (1.0×)", 1.0),
                                 ("Roomy (1.25×)", 1.25), ("Grand (1.5×)", 1.5)] {
                sizeMenu.addItem(ClosureMenuItem(label, checked: abs(c.scale - val) < 0.04) {
                    m.updateBlueprintContainerStyle(cid, scale: val)
                })
            }
            sizeMenu.addItem(.separator())
            sizeMenu.addItem(ClosureMenuItem("Custom Size…") { m.blueprintCustomizeTarget = .container(cid) })
            let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
            sizeItem.submenu = sizeMenu
            menu.addItem(sizeItem)

            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Focus “\(c.name)”") { m.focusPlate(mod, fit: true) })
            menu.addItem(ClosureMenuItem("Arrange All Containers") { m.arrangeBlueprint() })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Remove Foundation (Keep Pieces)") { m.removeBlueprintContainer(cid) })
            let onIt = m.blueprintPartCount(onContainer: cid)
            if onIt > 0 {
                menu.addItem(ClosureMenuItem("Delete “\(c.name)” and Its \(onIt) Piece\(onIt == 1 ? "" : "s")") {
                    m.removeBlueprintContainer(cid, withParts: true)
                })
            }
            if !m.isPureBlueprintMode { menu.addItem(.separator()) }
        } else if let mod = module, let nid = BlueprintProjection.nodeID(ofSlab: mod), let n = m.blueprint?.node(nid) {
            let role = m.shapeCatalog[n.shapeID]
            let effShape = n.customShape ?? role?.shapeClass ?? .prism
            let effColor = n.customColor ?? role?.color ?? "#94A3B8"
            let effScale = n.customScale ?? 1.0
            let header = menu.addItem(withTitle: "Part “\(n.name)” · \(role?.displayName ?? n.shapeID)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(ClosureMenuItem("Customize Piece…") { m.blueprintCustomizeTarget = .node(nid) })
            menu.addItem(ClosureMenuItem("Inspect Card") { m.blueprintPinRequest = mod })
            menu.addItem(ClosureMenuItem("Wire from “\(n.name)”…") { m.blueprintWiringFrom = nid })

            let shapeMenu = NSMenu()
            shapeMenu.addItem(ClosureMenuItem("Default (\(role?.shapeClass?.label ?? "Prism"))", checked: n.customShape == nil) {
                m.updateBlueprintNodeStyle(nid, customShape: .some(nil))
            })
            shapeMenu.addItem(.separator())
            for sc in ShapeClass.allCases {
                shapeMenu.addItem(ClosureMenuItem(sc.label, checked: n.customShape == sc) {
                    m.updateBlueprintNodeStyle(nid, customShape: .some(sc))
                })
            }
            shapeMenu.addItem(.separator())
            shapeMenu.addItem(ClosureMenuItem("Apply “\(effShape.label)” to All \(role?.displayName ?? n.shapeID)") {
                m.updateBlueprintNodeStyle(nid, customShape: .some(effShape), applyToRole: true)
            })
            let shapeItem = NSMenuItem(title: "Shape", action: nil, keyEquivalent: "")
            shapeItem.submenu = shapeMenu
            menu.addItem(shapeItem)

            let sizeMenu = NSMenu()
            for (label, val) in [("Compact (0.75×)", Float(0.75)), ("Standard (1.0×)", 1.0),
                                 ("Large (1.35×)", 1.35), ("Hero (1.75×)", 1.75)] {
                sizeMenu.addItem(ClosureMenuItem(label, checked: abs(effScale - val) < 0.04) {
                    m.updateBlueprintNodeStyle(nid, customScale: .some(val))
                })
            }
            sizeMenu.addItem(.separator())
            sizeMenu.addItem(ClosureMenuItem("Custom Size…") { m.blueprintCustomizeTarget = .node(nid) })
            let sizeItem = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
            sizeItem.submenu = sizeMenu
            menu.addItem(sizeItem)

            let colorMenu = NSMenu()
            colorMenu.addItem(ClosureMenuItem("Default (\(role?.displayName ?? "Role"))", checked: n.customColor == nil) {
                m.updateBlueprintNodeStyle(nid, customColor: .some(nil))
            })
            colorMenu.addItem(.separator())
            for sw in BlueprintColorSwatch.all {
                colorMenu.addItem(ClosureMenuItem(sw.name, checked: effColor.caseInsensitiveCompare(sw.hex) == .orderedSame) {
                    m.updateBlueprintNodeStyle(nid, customColor: .some(sw.hex))
                })
            }
            colorMenu.addItem(.separator())
            colorMenu.addItem(ClosureMenuItem("Custom Color…") { m.blueprintCustomizeTarget = .node(nid) })
            let colorItem = NSMenuItem(title: "Color", action: nil, keyEquivalent: "")
            colorItem.submenu = colorMenu
            menu.addItem(colorItem)

            let roleMenu = NSMenu()
            for r in m.shapeCatalog.ordered {
                roleMenu.addItem(ClosureMenuItem("\(r.glyph2D) \(r.displayName)", checked: n.shapeID == r.id) {
                    m.updateBlueprintNodeStyle(nid, shapeID: r.id)
                })
            }
            let roleItem = NSMenuItem(title: "Architectural Role", action: nil, keyEquivalent: "")
            roleItem.submenu = roleMenu
            menu.addItem(roleItem)

            let foundMenu = NSMenu()
            for c in (m.blueprint?.containers ?? []).sorted(by: { ($0.order, $0.id) < ($1.order, $1.id) }) {
                foundMenu.addItem(ClosureMenuItem(c.name, checked: n.container == c.id) {
                    m.assignBlueprintNode(nid, toContainer: c.id)
                })
            }
            if !(m.blueprint?.containers.isEmpty ?? true) { foundMenu.addItem(.separator()) }
            foundMenu.addItem(ClosureMenuItem("Free-floating (No Foundation)", checked: n.container == nil) {
                m.assignBlueprintNode(nid, toContainer: nil)
            })
            foundMenu.addItem(ClosureMenuItem("New Foundation Around Piece…") {
                _ = m.createBlueprintContainer(aroundNode: nid)
            })
            let foundItem = NSMenuItem(title: "Foundation Group", action: nil, keyEquivalent: "")
            foundItem.submenu = foundMenu
            menu.addItem(foundItem)

            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Focus “\(n.name)”") { m.focusPlate(mod, fit: true) })
            menu.addItem(ClosureMenuItem("Move Piece") { m.activePlateModule = mod; m.moveMode = true })
            if n.customShape != nil || n.customColor != nil || n.customScale != nil {
                menu.addItem(ClosureMenuItem("Reset Piece Style") {
                    m.updateBlueprintNodeStyle(nid, customShape: .some(nil), customColor: .some(nil), customScale: .some(nil))
                })
            }
            if !m.isPureBlueprintMode { menu.addItem(.separator()) }
        } else if let mod = module {
            let header = menu.addItem(withTitle: "Plate “\(m.islandDisplayName(mod))”", action: nil, keyEquivalent: "")
            header.isEnabled = false
            if m.basesMode {   // an island: the click's focus (a fit + the breadcrumb)
                menu.addItem(ClosureMenuItem("Focus", checked: m.focusPath.first?.island == mod) { m.focusIsland(mod) })
            } else {           // a plates/galaxy module plate: select it, as before
                menu.addItem(ClosureMenuItem("Select / focus", checked: m.activePlateModule == mod) { m.focusPlate(mod) })
            }
            if m.basesMode, mod.hasPrefix("base:") || mod.hasPrefix("slab:") {
                // Dissect (double-click): the island becomes the stage; Explode sets its districts apart (D2: on request).
                let dissected = m.dissectedIsland == mod
                if dissected {
                    menu.addItem(ClosureMenuItem("Explode Districts", checked: m.explodeDissection) {
                        m.setExplodeDissection(!m.explodeDissection)
                    })
                    menu.addItem(ClosureMenuItem("Put “\(m.islandDisplayName(mod))” Back Together") { m.stepOut() })
                } else {
                    menu.addItem(ClosureMenuItem("Dissect “\(m.islandDisplayName(mod))”") { m.dissectIsland(mod) })
                    menu.addItem(ClosureMenuItem("Dissect and Explode") { m.dissectIsland(mod, explode: true) })
                }
            }
            if m.basesMode {
                let isCollapsed = m.collapsedBasesForBuild.contains(mod)
                menu.addItem(ClosureMenuItem(isCollapsed ? "Expand Island (Show Files)" : "Collapse Island (District Overview)") {
                    m.setBaseCollapsed(mod, !isCollapsed)
                })
                if m.hasUngroupedClusters(inIsland: mod) {
                    menu.addItem(ClosureMenuItem("Regroup Clusters on “\(m.islandDisplayName(mod))”") {
                        m.regroupAllClusters(inIsland: mod)
                    })
                }
                if !m.ungroupedClusters.isEmpty {
                    menu.addItem(ClosureMenuItem("Regroup All Clusters") { m.regroupAllClusters() })
                }
            }
            menu.addItem(ClosureMenuItem("Move / rotate (drag moves · ⌥-drag spins)") { m.activePlateModule = mod; m.moveMode = true })
            let shape = NSMenuItem(title: "Foundation shape", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let effective = m.plateShape(for: mod)   // this plate's own shape (override, else the default)
            for s in PlateShape.allCases { sub.addItem(ClosureMenuItem(s.rawValue.capitalized, checked: effective == s) { m.setPlateShape(s, for: mod) }) }
            shape.submenu = sub
            menu.addItem(shape)
            menu.addItem(ClosureMenuItem("All plates → this shape") { m.setAllPlateShapes(effective) })
            menu.addItem(.separator())
        } else if let t = target, case .file(let p) = t {
            menu.addItem(ClosureMenuItem("Open in Code") { m.openInCode(.file(p)) })
            // Move this file onto a slab by hand (wins over slab rules) — pick an existing slab or make one.
            let fileID = NodeID.file(p)
            let slabMenu = NSMenu()
            for sl in m.slabsOrdered { slabMenu.addItem(ClosureMenuItem(sl.name) { m.assignToSlab(sl.id, [fileID]) }) }
            if !m.slabsOrdered.isEmpty { slabMenu.addItem(.separator()) }
            slabMenu.addItem(ClosureMenuItem("New slab from this file…") {
                m.assignToSlab(m.createSlab(name: (p as NSString).lastPathComponent), [fileID])
            })
            let move = NSMenuItem(title: "Move to slab", action: nil, keyEquivalent: ""); move.submenu = slabMenu
            menu.addItem(move)
            menu.addItem(.separator())
        }

        // Selection-based.
        if !m.selection.isEmpty {
            menu.addItem(ClosureMenuItem("Group selection (\(m.selection.count))") { _ = m.createGroupFromSelection(name: "Group") })
            // Move the whole selection (files + functions → their files) onto a slab — wins over rules, and
            // moves them off any other slab. The headline "move selected files/functions to a custom slab".
            let toSlab = NSMenu()
            for sl in m.slabsOrdered { toSlab.addItem(ClosureMenuItem(sl.name.isEmpty ? "Slab" : sl.name) { m.assignSelectionToSlab(sl.id) }) }
            if !m.slabsOrdered.isEmpty { toSlab.addItem(.separator()) }
            toSlab.addItem(ClosureMenuItem("New slab from selection…") { m.assignSelectionToSlab(m.createSlab(name: "Slab \(m.overlay.slabs.count + 1)")) })
            let moveSel = NSMenuItem(title: "Move selection (\(m.selection.count)) to slab", action: nil, keyEquivalent: ""); moveSel.submenu = toSlab
            menu.addItem(moveSel)
            // Undo any slab/base override on the selection → back to the auto-cluster. Only when something IS overridden.
            if m.selectionHasIslandOverride {
                menu.addItem(ClosureMenuItem("Send to auto-base") { m.sendSelectionToAutoBase() })
            }
            menu.addItem(ClosureMenuItem("Clear selection") { m.selectPicked(nil, additive: false) })
            menu.addItem(.separator())
        }

        // Empty-canvas right-click in pure Blueprint mode: quick create foundation or add piece.
        if m.isPureBlueprintMode && module == nil {
            let addMenu = NSMenu()
            for r in m.shapeCatalog.ordered {
                addMenu.addItem(ClosureMenuItem("\(r.glyph2D) \(r.displayName)") {
                    _ = m.addBlueprintPart(r.id, inheritActiveContainer: false)
                })
            }
            let addItem = NSMenuItem(title: "Add Architecture Piece", action: nil, keyEquivalent: "")
            addItem.submenu = addMenu
            menu.addItem(addItem)
            menu.addItem(ClosureMenuItem("New Foundation Group…") { _ = m.createBlueprintContainer() })
            if !(m.blueprint?.containers.isEmpty ?? true) {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem("Arrange Blueprint") { m.arrangeBlueprint() })
            }
        }
        // Plate moves reset + layout toggles (hidden on pure Blueprint targets to avoid code-only clutter).
        if !m.isPureBlueprintMode {
            if platesActive, !(m.overlay.plateOffsets.isEmpty && m.overlay.plateRotations.isEmpty) {
                menu.addItem(ClosureMenuItem("Reset plate moves + spins") { m.resetPlateOffsets() })
            }
            menu.addItem(BoardToggle.plates.menuItem(m, short: true))
            menu.addItem(BoardToggle.galaxy.menuItem(m, short: true))
        }
        return menu.items.isEmpty ? nil : menu
    }

    /// All 12 edges of an AABB (slightly inflated) — a glowing wireframe "cage" around a selected shape,
    /// the clearest RTS-style selection marker (always visible, never occluded by the shape itself).
    static func boxOutline(_ box: (min: SIMD3<Float>, max: SIMD3<Float>), inflate m: Float, color: SIMD3<Float>) -> [LineSeg] {
        let lo = SIMD3<Float>(box.min.x - m, box.min.y - m, box.min.z - m)
        let hi = SIMD3<Float>(box.max.x + m, box.max.y + m, box.max.z + m)
        let c = [SIMD3<Float>(lo.x, lo.y, lo.z), SIMD3<Float>(hi.x, lo.y, lo.z), SIMD3<Float>(hi.x, lo.y, hi.z), SIMD3<Float>(lo.x, lo.y, hi.z),
                 SIMD3<Float>(lo.x, hi.y, lo.z), SIMD3<Float>(hi.x, hi.y, lo.z), SIMD3<Float>(hi.x, hi.y, hi.z), SIMD3<Float>(lo.x, hi.y, hi.z)]
        func s(_ i: Int, _ j: Int) -> LineSeg { LineSeg(a: c[i], b: c[j], color: color) }
        return [s(0, 1), s(1, 2), s(2, 3), s(3, 0),  s(4, 5), s(5, 6), s(6, 7), s(7, 4),  s(0, 4), s(1, 5), s(2, 6), s(3, 7)]
    }

    /// Four ground-plane segments forming a rectangle border at height `y` over the box's x/z extent.
    private static func rectOutline(_ box: (min: SIMD3<Float>, max: SIMD3<Float>), y: Float, color: SIMD3<Float>) -> [LineSeg] {
        let mn = box.min, mx = box.max
        let c0 = SIMD3<Float>(mn.x, y, mn.z), c1 = SIMD3<Float>(mx.x, y, mn.z)
        let c2 = SIMD3<Float>(mx.x, y, mx.z), c3 = SIMD3<Float>(mn.x, y, mx.z)
        return [LineSeg(a: c0, b: c1, color: color), LineSeg(a: c1, b: c2, color: color),
                LineSeg(a: c2, b: c3, color: color), LineSeg(a: c3, b: c0, color: color)]
    }

    /// Shape-matched perimeter outline for a Blueprint Container foundation (`rect`, `octagon` with `π/8` flat-edge
    /// alignment matching `ShapeMesh.octagon()`, or `circle` 32-segment ellipse).
    private static func platformOutline(shape: PlateShape, centerX: Float, centerZ: Float,
                                        sizeX: Float, sizeZ: Float, y: Float, color: SIMD3<Float>) -> [LineSeg] {
        let rx = sizeX * 0.5, rz = sizeZ * 0.5
        switch shape {
        case .rect:
            return rectOutline((min: SIMD3<Float>(centerX - rx, y, centerZ - rz),
                                max: SIMD3<Float>(centerX + rx, y, centerZ + rz)), y: y, color: color)
        case .octagon:
            return polygonOutline(centerX: centerX, centerZ: centerZ, rx: rx, rz: rz, y: y,
                                  segments: 8, startAngle: Float.pi / 8, color: color)
        case .circle:
            return polygonOutline(centerX: centerX, centerZ: centerZ, rx: rx, rz: rz, y: y,
                                  segments: 32, startAngle: 0, color: color)
        }
    }

    private static func polygonOutline(centerX: Float, centerZ: Float, rx: Float, rz: Float, y: Float,
                                       segments: Int, startAngle: Float, color: SIMD3<Float>) -> [LineSeg] {
        let step = Float.pi * 2 / Float(segments)
        return (0..<segments).map { i in
            let a0 = startAngle + Float(i) * step
            let a1 = startAngle + Float(i + 1) * step
            return LineSeg(a: SIMD3<Float>(centerX + cos(a0) * rx, y, centerZ + sin(a0) * rz),
                           b: SIMD3<Float>(centerX + cos(a1) * rx, y, centerZ + sin(a1) * rz),
                           color: color)
        }
    }

    /// The half-extent (max |x|,|z| over the scene's pick AABBs) the ground must cover so a spread-out
    /// layout (plates / galaxy / onion / scatter) never overhangs the table. Never below the default 13.
    static func sceneHalfExtent(_ board: BuiltBoard) -> Float {
        var e: Float = 13
        for p in board.picks { e = max(e, abs(p.mn.x), abs(p.mx.x), abs(p.mn.z), abs(p.mx.z)) }
        return e + 2.5
    }

    /// The content's full 3-D bounding box (over the pick AABBs) — the load-time framing target. Centres
    /// on the content itself (an off-centre archipelago frames tight instead of orbiting empty water) and
    /// keeps Y so the frustum fit sees the sky beacons — but EXCLUDES the underground (picks entirely
    /// below the surface): the package basement hangs hidden beneath the plates, and letting its depth
    /// drive the fit zoomed the flask first view out ~2× to frame geometry nobody can see from above.
    static func sceneBox(_ board: BuiltBoard) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for p in board.picks where p.mx.y > -0.2 { mn = simd_min(mn, p.mn); mx = simd_max(mx, p.mx) }
        // A board with nothing to pick (the Tier 0 preview drops its picks) is framed by its islands' plates — it fell
        // back to a fixed 26-unit box, so Show all's 47-island preview opened as a close-up of four plates.
        if mn.x > mx.x {
            for r in board.plateBounds.values {
                mn = simd_min(mn, SIMD3(r.x, 0, r.z)); mx = simd_max(mx, SIMD3(r.x + r.w, 3, r.z + r.d))
            }
        }
        guard mn.x <= mx.x else { return (SIMD3<Float>(-13, 0, -13), SIMD3<Float>(13, 3, 13)) }
        let pad = SIMD3<Float>(2.5, 0, 2.5)   // a small ground apron; Y is already exact
        return (mn - pad, mx + pad)
    }

    /// The camera azimuth the atlas labels are authored to read from (the load framing's compass).
    static let atlasReadAzimuth: Float = 0.7

    /// Package/caption labels → decals. `flipped` yaws the ATLAS labels (muted faceUp — the cartographic
    /// island names on the sea) 180° in place so they never read upside-down from the far side of the
    /// world; user floor captions and sprays are PAINT on their surfaces and never reorient, and the
    /// underside package labels already read from below.
    static func packageDecals(from labels: [PackageLabel], cache: SprayTextureCache?,
                              flipped: Bool) -> [DecalPass.Decal] {
        // Read once: a persisted setting reads the defaults on every get, and this runs per label.
        let side = Glossary.packageLabelSize * AppModel.shared.labelScale   // user font-size setting
        return labels.compactMap { label in
            if label.faceUp {
                // An island's NAME painted FLAT on its floor (etched map lettering, NOT a 3-D billboard):
                // +side reads upright from above (so it's not mirrored), rotated with the plate tumble so
                // it stays painted on the surface as the island moves/tilts. Muted = auto-base default
                // name; bright = user-authored (a named island still reads as "mine").
                guard let tex = cache?.captionTexture(text: label.text, muted: label.muted) else { return nil }
                let flip = (flipped && label.atlas)   // a map label turns to face the reader
                    ? rotationMatrix(simd_quatf(angle: .pi, axis: SIMD3<Float>(0, 1, 0)))
                    : matrix_identity_float4x4
                // The quad takes the caption canvas's shape (2:1), so the lettering is neither stretched nor clipped.
                let depth = label.half * SprayTextureCache.captionAspect
                return DecalPass.Decal(model: translationMatrix(label.center) * rotationMatrix(simd_quatf(stored: label.rotation))
                                              * flip * scaleMatrix(SIMD3<Float>(label.half, 1, depth)),
                                       texture: tex, owner: label.owner)
            }
            guard let tex = cache?.texture(text: label.text, colorIndex: SprayTextureCache.packageColorIndex) else { return nil }
            // Stuck FLAT to the resistor's bottom cap (not billboarded — billboarding made them wobble
            // independently as the camera moved) at a CONSISTENT fixed world size (not scaled by the package
            // radius, so all labels read the same). Negative X reads upright from below the board.
            // The plate's tumble is baked into the label's orientation (rotationMatrix) so it stays RIGID on
            // its package face — not keeping a world-fixed heading while the package spins under it.
            return DecalPass.Decal(model: translationMatrix(label.center) * rotationMatrix(simd_quatf(stored: label.rotation))
                                          * scaleMatrix(SIMD3<Float>(-side, 1, side)),
                                   texture: tex, underground: true)
        }
    }

    /// The decals as painted now: the package names (not while a walk-through folds the packages, C3) and the spray
    /// tags — only the stage's while an island is dissected.
    @MainActor static func composedDecals(_ coord: Coordinator) -> [DecalPass.Decal] {
        let spotlit = AppModel.shared.foldsOtherIslands
        let all = (spotlit ? coord.packageDecals.filter { !$0.underground } : coord.packageDecals) + coord.sprayDecals
        return staged(all, stage: AppModel.shared.dissectedIsland, rect: stageRect(coord),
                      districtStage: AppModel.shared.stageDistrict != nil)
    }

    // Repaint the spray decals whenever the tag set changes (signature) — looked up against the
    // current board's file faces, with textures from the cache.
    private func rebuildDecals(_ coord: Coordinator) {
        // Under a walk-through's spotlight the packages fold away (C3) — and their names with them.
        let spotlit = AppModel.shared.foldsOtherIslands
        let sig = sprays.map { "\($0.key)=\($0.value.text)/\($0.value.colorIndex)" }.sorted().joined(separator: ";") + (spotlit ? "|spot" : "")
            + "|" + (AppModel.shared.dissectedIsland ?? "") + "|" + Self.stageSig(Self.stageRect(coord))
        if coord.appliedSpraysSig == sig { return }
        coord.appliedSpraysSig = sig

        var sprayDecals: [DecalPass.Decal] = []   // kept separate: the atlas-label flip recomposes package + spray
        for (path, tag) in sprays {
            guard let face = coord.fileFaces[path],
                  let tex = coord.textureCache?.texture(text: tag.text, colorIndex: tag.colorIndex) else { continue }
            let side = max(min(face.halfX, face.halfZ) * 2 * Glossary.sprayDecalScale, 0.08)
            let model = translationMatrix(face.center) * rotationMatrix(simd_quatf(stored: face.rotation))
                      * translationMatrix(SIMD3<Float>(0, Glossary.decalLift, 0)) * scaleMatrix(SIMD3<Float>(side, 1, side))
            sprayDecals.append(DecalPass.Decal(model: model, texture: tex))
        }
        coord.sprayDecals = sprayDecals
        let decals = Self.composedDecals(coord)
        coord.decalPass?.setDecals(decals)
        coord.currentDecals = decals   // cached so a live plate drag can rubber-band the captions
    }

    private static let buildQueue = DispatchQueue(label: "verbinal.board.build", qos: .userInitiated)   // serial: one build at a time

    /// Release `tables` on a background queue a moment from now — after the main actor has dropped its own references,
    /// so the last release (half a million picks, faces and instances on a huge repo) happens there, not on the main actor.
    nonisolated static func retire<T>(_ tables: T) {
        nonisolated(unsafe) let held = tables
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) { withExtendedLifetime(held) {} }
    }

    private func applyScene(to coord: Coordinator) {
        if coord.appliedVersion == version { return }
        let v = version
        // An OFF-MAIN build finished for this version → apply it now (cheap, on main). Skip mid plate-drag (the
        // live preview owns the buffer); the drag commit re-triggers a fresh build.
        // A build that finished DURING a live plate drag is parked in pendingBoard; while the preview is
        // active we must HOLD it, not enqueue another build for the same version (buildingVersion was
        // already reset to -1 on completion, so the guard below wouldn't stop the re-launch → an
        // endless off-main rebuild loop that pins a core and floods boardBuildFinished).
        if coord.pendingBoardVersion == v, coord.platePreviewActive { return }
        if coord.pendingBoardVersion == v, let board = coord.pendingBoard, !coord.platePreviewActive {
            let prepared = coord.pendingPrepared, labels = coord.pendingLabels
            coord.pendingBoard = nil; coord.pendingPrepared = nil; coord.pendingLabels = nil
            coord.pendingBoardVersion = -1; coord.appliedVersion = v
            applyBuiltBoard(board, prepared: prepared, labels: labels, to: coord)
            Self.retire((board, prepared))   // the board's own tables: whatever the renderer didn't keep is freed off-main
            return
        }
        if let sk = skeleton {                       // Tier 0: the preview is already built — apply it as is
            coord.buildingVersion = -1                 // and drop any build still running for the previous repo
            coord.appliedVersion = v
            applyBuiltBoard(sk.board, islandInfo: Self.previewPillInfo(sk), to: coord)
            return
        }
        // A load draws once, when its analysis is in: until then the progress shows over what is on screen — this repo's
        // last board (a reload) or its Tier 0 preview; another repo's board is cleared (it is not this one's).
        if AppModel.shared.boardWaitsForAnalysis {
            if let shown = coord.appliedRepoRoot, shown != repo?.root, !shown.hasPrefix("tier0:") {
                let reveal = AppModel.shared.animateNextReveal
                applyBuiltBoard(.empty, to: coord)
                AppModel.shared.animateNextReveal = reveal   // the real board still rises in
                coord.appliedRepoRoot = nil                   // …and is framed when it lands
            }
            return
        }
        if coord.buildingVersion == v { return }   // a build for this version is already in flight
        let platesOn = AppModel.shared.platesEnabled || AppModel.shared.galaxyMode || AppModel.shared.basesMode
        guard let repo = repo else {                // empty board — no heavy build, apply straight away
            coord.appliedVersion = v; applyBuiltBoard(.empty, to: coord); return
        }
        // Snapshot every build input on the MAIN actor (BoardBuildRequest is a value type), then run the heavy
        // BoardScene.build OFF the main thread so a structural rebuild (assign / rule / layout toggle / watcher)
        // never FREEZES the UI. The result is stored + applied next runloop via boardReadyTick. (Colour/resize
        // already update in-buffer with no build; this covers the rebuilds.) NOTE: capture_scene now reflects an
        // edit only after the board settles (~the build time) rather than synchronously.
        let m = AppModel.shared
        let pureBP = m.isPureBlueprintMode
        let allCollapsed = m.isAllCodeIslandsCollapsed
        let clusterCfg = pureBP ? nil : m.codeClusterConfigForBuild
        let streamSel = pureBP ? nil : m.streamingSelectionForBuild()
        let useStreamFast = !pureBP && allCollapsed && streamSel != nil
        let streamAtlas = useStreamFast ? m.worldAtlasForBuild : nil
        let preClusters = (useStreamFast && clusterCfg != nil && streamSel != nil)
            ? m.precomputedClustersForBuild(activeIslands: streamSel!.activeIslands)
            : nil
        let hasUngrouped = !(clusterCfg?.ungroupedPaths.isEmpty ?? true)
        // In pure Architecture (`Blueprint`) mode OR O(islands) streamed overview, avoid copying/scanning 507k raw files.
        let buildRepo = (pureBP || useStreamFast) ? RepoModel(root: repo.root, files: []) : repo
        var request = BoardBuildRequest(
            repo: buildRepo,
            functionsByFile: (pureBP || (allCollapsed && !hasUngrouped)) ? [:] : functionsByFile,
            importsByFile: (pureBP || allCollapsed) ? [:] : importsByFile,
            callEdges: (pureBP || allCollapsed) ? [] : callEdges,
            externalRefs: (pureBP || allCollapsed) ? [] : externalRefs,
            legend: legend, offsets: (pureBP || allCollapsed) ? [:] : offsets, visibleTiers: visibleTiers,
            paradigmHue: paradigmHue, platesActive: platesOn,
            elevations: (pureBP || allCollapsed) ? [:] : m.memberFileElevations(),
            plateShape: m.plateShape, plateShapes: m.plateShapes,
            plateColors: m.slabColorsForBuild, plateCaptions: m.plateCaptionsForBuild,
            plateAutoCaptions: m.plateAutoCaptionsForBuild,
            plateSubcaptions: m.plateSubcaptionsForBuild,
            slabZones: m.slabZonesForBuild, baseOf: (pureBP || useStreamFast) ? [:] : m.baseKeyByFile,
            baseLinks: pureBP ? [] : m.baseLinksForBuild,
            linkVerdicts: pureBP ? [:] : m.islandLinkVerdicts(),
            hiddenIslands: m.hiddenIslandsForBuild,
            collapsedBases: pureBP ? [] : m.collapsedBasesForBuild,
            hubBases: pureBP ? [] : m.hubBasesForBuild, dimmedBases: pureBP ? [] : m.dimmedBasesForBuild,
            focusedModule: platesOn ? m.activePlateModule : nil,
            rotations: m.plateRotations, mode: viewMode,
            globalTreemap: (pureBP || allCollapsed) ? nil : m.globalTreemap,   // the same once-per-file-list treemap the offsets used
            precomputedClassifications: (pureBP || allCollapsed) ? nil : m.classifications,
            collapsedPlateCenters: allCollapsed ? m.collapsedBaseCentersForBuild : [:],
            clusterConfig: clusterCfg,
            streamingSelection: streamSel,
            streamedAtlas: streamAtlas,
            precomputedClusters: preClusters,
            plateElevations: m.plateElevationsForBuild)
        request.waterNames = AppModel.shared.waterNames   // names pills by default; lettering on the water when asked (B2)
        request.blueprintShells = AppModel.shared.blueprintShellsForBuild   // planned parts with no code yet: ghosts (R2)
        request.unreadIslands = pureBP ? [] : m.unreadIslandsForBuild          // unknown functions ≠ no functions
        request.explodeIsland = pureBP ? nil : m.explodedIslandForBuild        // dissect ▸ explode: its districts apart
        request.explodeChain = pureBP ? [] : m.explodeChainForBuild            // …and the districts taken apart in turn
        request.districtPicks = pureBP ? nil : m.districtPicksForBuild         // a dissected island's neighbourhoods: pickable
        request.blueprintPlatforms = AppModel.shared.blueprintPlatformsForBuild   // high-level architectural districts (C4 L1/L2)
        if pureBP || useStreamFast {
            // Pure Blueprint AND O(islands) Game-World Streamed builds touch ~34 slabs + ~120 cached clusters (< 1 ms).
            // Running synchronously eliminates cancelled mid-pan builds (empty void frames), snap-back on slab drag,
            // and labels sticking behind after releasing a dragged island.
            coord.buildingVersion = -1
            coord.pendingBoard = nil; coord.pendingPrepared = nil; coord.pendingLabels = nil; coord.pendingBoardVersion = -1
            coord.appliedVersion = v
            applyBuiltBoard(BoardScene.build(request), to: coord)
            return
        }
        coord.buildingVersion = v
        let device = coord.device   // MTLDevice is thread-safe; buffers made on the queue are only read after
        let islandRoots = Self.islandRootFolders()
        let labelTextures = coord.textureCache
        Self.buildQueue.async {
            let board = BoardScene.build(request)
            labelTextures?.warm(board.packageLabels)   // painted here, not on the main actor when the board is applied
            // The renderer's half of the hand-over too — instance buffers, pick index, BVH — so the main actor only swaps.
            let prepared = device.map { PreparedScene.make(board, device: $0) }
            let labels = Self.codeLabels(board, islandRoots: islandRoots)
            DispatchQueue.main.async {
                guard coord.buildingVersion == v else {   // a newer version superseded this build → drop it — off the main
                    Self.retire((board, prepared, labels))   // actor: freeing a dropped 500k-building board here cost 260 ms
                    return
                }
                coord.buildingVersion = -1
                coord.pendingBoard = board; coord.pendingPrepared = prepared; coord.pendingLabels = labels
                coord.pendingBoardVersion = v
                AppModel.shared.boardBuildFinished()   // re-render → updateNSView → applyScene applies the pending board
            }
        }
    }

    /// Apply a built board to the live renderer (instances + camera recenter + decals / links / glows / regions).
    /// MAIN actor; called from `applyScene` once a build (empty-sync or off-main) is ready.
    /// The board's own code labels — landmark files, packages, channels and the districts (big folders) — pure, so the
    /// build queue makes them with the board.
    nonisolated static func codeLabels(_ board: BuiltBoard, islandRoots: Set<String>) -> [BoardLabelAnchor] {
        var districts = BoardLabels.districtAnchors(from: board, islandRoots: islandRoots)
        // An exploded island's pieces are named on their own plates; a district of the same folder would say it twice.
        let pieceKeys = Set(board.pieces.map { "dir:" + $0.key })
        districts.removeAll { pieceKeys.contains($0.id) }
        districts += BoardLabels.pieceAnchors(board.pieces)
        let rest = BoardLabels.anchors(from: board)
        return (districts + rest).sorted { ($0.kind, -$0.weight, $0.id) < ($1.kind, -$1.weight, $1.id) }
    }
    /// Folders that are islands themselves (a federation's `base:<folder>` islands): their pill already names them.
    static func islandRootFolders() -> Set<String> {
        Set(AppModel.shared.onBoardIslandKeys.compactMap { $0.hasPrefix("base:") ? String($0.dropFirst(5)) : nil })
    }

    /// The Tier 0 preview's own pills: its islands' names and real file counts from git's index (its sizes are bytes, so
    /// no line count) — the pills of the board on screen before it told the old, capped numbers over the new islands.
    static func previewPillInfo(_ sk: RepoSkeleton) -> [String: BoardLabels.IslandInfo] {
        var out: [String: BoardLabels.IslandInfo] = [:]
        for b in sk.partition.bases {
            out[b.id] = .init(name: b.name.isEmpty ? b.id : b.name, files: b.files.count, loc: 0,
                              color: Glossary.districtColor(b.id), statusDetail: "\(b.files.count.formatted()) files · reading…")
        }
        return out
    }

    private func applyBuiltBoard(_ board: BuiltBoard, prepared: PreparedScene? = nil, labels: [BoardLabelAnchor]? = nil,
                                 islandInfo: [String: BoardLabels.IslandInfo]? = nil, to coord: Coordinator) {
        let platesOn = AppModel.shared.platesEnabled || AppModel.shared.galaxyMode || AppModel.shared.basesMode
        let footprint = AppModel.shared.dissectedIsland.flatMap { board.explodedBounds[$0] ?? board.plateBounds[$0] }
        if AppModel.shared.stageFootprint != footprint { AppModel.shared.stageFootprint = footprint }
        // Plate selection changed → re-centre the camera's orbit on the selected plate (or back to the
        // scene centroid on deselect), once. Watcher/layout rebuilds don't set the flag, so they never yank.
        if AppModel.shared.pendingPlateRecenter {
            AppModel.shared.pendingPlateRecenter = false
            let fit = AppModel.shared.pendingPlateRecenterFit
            AppModel.shared.pendingPlateRecenterFit = false
            let nowT = CACurrentMediaTime()
            if let f = AppModel.shared.activePlateModule, let c = board.plateCenters[f] {
                if fit, let cam = coord.camera, let rect = board.explodedBounds[f] ?? board.plateBounds[f] {   // an exploded island: all its pieces
                    // The island-commit beat (MCP focus_base): fly target AND distance so the island fills
                    // the shot. Envelope = the plate footprint + glyph headroom, fitted vertically-balanced
                    // at the current view angle and the real viewport aspect (same fit as the load framing).
                    let vs = AppModel.shared.boardView?.bounds.size
                    let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
                    let mn = SIMD3<Float>(rect.x, c.y - 0.5, rect.z)
                    let mx = SIMD3<Float>(rect.x + rect.w, c.y + 6, rect.z + rect.d)
                    let pose = cam.fitPose(boxMin: mn, boxMax: mx, around: c, aspect: aspect, floor: 10)
                    cam.flyTo(target: pose.target, distance: pose.distance, duration: 0.55, now: nowT)
                } else {
                    coord.camera?.glideTarget(to: c, now: nowT)
                }
            } else if !board.plateCenters.isEmpty {
                let vals = Array(board.plateCenters.values)
                coord.camera?.glideTarget(to: vals.reduce(SIMD3<Float>(0, 0, 0), +) / Float(vals.count), now: nowT)
            }
            onCameraMove()   // dismiss hover cards + reset the idle clock, like any camera move
        }
        // The assemble-in rise plays ONCE per repo load — it's one-shot. Every later rebuild (plate move/
        // rotate/focus, layout toggle, watcher save) is instant, so interacting doesn't make the board
        // "disappear and grow again" each time. A fresh load re-arms animateNextReveal.
        let animate = AppModel.shared.animateNextReveal
        // Rebuilds MORPH (matched picks glide from their on-screen spots to the new layout — a file move, a
        // slab commit, or a layout toggle never hard-cuts); the fresh-load reveal keeps its assemble-in rise.
        if let prepared, prepared.board.picks.count == board.picks.count {
            coord.renderer?.setScene(prepared, animate: animate, morph: !animate)
        } else {
            coord.renderer?.setScene(board, animate: animate, morph: !animate)
        }
        // A district focused or taken apart while this board was being built: fit it where it landed.
        if let p = AppModel.shared.pendingDistrictFrame, coord.appliedVersion >= AppModel.shared.pendingDistrictFrameVersion,
           let box = coord.renderer?.districtExtent(p), let cam = coord.camera {
            AppModel.shared.pendingDistrictFrame = nil
            let pose = AppModel.shared.stageFitPose(boxMin: box.min, boxMax: box.max, camera: cam)
            cam.flyTo(target: pose.target, distance: pose.distance, duration: 0.55, now: CACurrentMediaTime())
        }
        coord.districtOutlineSig = nil   // re-outline against the rebuilt picks
        // The islands as drawn — `islandGeometry` (list_islands, the island card, set_island) reads them instead of
        // building the board a second time on the main actor.
        AppModel.shared.drawnBoardGeometry = (coord.appliedVersion, board.plateBounds, board.plateCenters)
        AppModel.shared.cityLanded(version: coord.appliedVersion)   // "Building the city" ends with the city on screen
        if animate { AppModel.shared.animateNextReveal = false }
        // Auto-frame a blueprint when it first populates (0 → N), re-arranges, or toggles C4 detail; and on every
        // incremental addition, smoothly ease out if any part/container stepped outside the screen viewport.
        if AppModel.shared.pendingBlueprintAutoFit, !board.picks.isEmpty {
            AppModel.shared.pendingBlueprintAutoFit = false
            AppModel.shared.pendingBlueprintEnsureVisible = false
            AppModel.shared.fitWhatIsShown()
        } else if AppModel.shared.pendingBlueprintEnsureVisible, !board.picks.isEmpty {
            AppModel.shared.pendingBlueprintEnsureVisible = false
            AppModel.shared.fitIfBlueprintClipped()
        }
        // Plate focus: the selected plate's footprint feeds the shader dim (the OTHER plates fade out
        // smoothly via focusDim — no baked muting). Recomputed against the rebuilt picks. (`platesOn`
        // computed above for the build request — same value, AppModel flags don't change mid-build.)
        coord.renderer?.setFocus(module: platesOn ? AppModel.shared.activePlateModule : nil)
        coord.renderer?.peopleEnabled = AppModel.shared.showPeople   // gates idle/agent walkers too
        coord.renderer?.apply(AppModel.shared.appearance)   // all renderer-bound look settings as one value
        // On a watcher rebuild, send the "little developers" to visit the changed files (consumed once).
        if AppModel.shared.showPeople, !AppModel.shared.lastChangedFiles.isEmpty {
            coord.renderer?.spawnPeople(forFiles: AppModel.shared.lastChangedFiles, in: board)
            AppModel.shared.lastChangedFiles = []
        }
        Self.retire((coord.linksBySelectable, coord.fileFaces))   // the outgoing board's tables go off-main
        coord.linksBySelectable = board.linksBySelectable
        coord.fileFaces = board.fileFaces
        // Feed the minimap the full geography: when spatial streaming is active, source all islands from the
        // permanent World Atlas so culled Zone 2 districts stay visible and clickable for instant minimap jumps.
        let isles: [MinimapIsland]
        if AppModel.shared.streamingSelection != nil {
            let atlas = AppModel.shared.worldAtlasForBuild
            var byKey = Dictionary(uniqueKeysWithValues: atlas.entries.map { ($0.id, $0.rect) })
            for (k, r) in board.plateBounds where byKey[k] == nil { byKey[k] = r }
            isles = byKey.map { MinimapIsland(key: $0.key, rect: $0.value) }.sorted { $0.key < $1.key }
            if let cam = coord.camera { cam.sceneRadius = max(cam.sceneRadius, atlas.worldRadius) }
        } else {
            isles = board.plateBounds.map { MinimapIsland(key: $0.key, rect: $0.value) }.sorted { $0.key < $1.key }
        }
        if AppModel.shared.minimapIslands != isles { AppModel.shared.minimapIslands = isles }
        // What the board names without hovering (QA-06): container headers first, then each island, then code landmarks.
        // When spatial streaming is active, label ONLY active Zone 0 islands (plus Blueprint parts) so 20 distant
        // horizon discs don't flood the viewport with overlapping pills or slow down 60 Hz SwiftUI layout.
        let allowedLabelKeys: Set<String>? = AppModel.shared.streamingSelection?.activeIslands
        let names = AppModel.shared.blueprintContainerLabelAnchors
            + BoardLabels.islandAnchors(from: board, info: islandInfo ?? AppModel.shared.islandPillInfo(), allowedKeys: allowedLabelKeys)
            + (labels ?? Self.codeLabels(board, islandRoots: Self.islandRootFolders()))
        if AppModel.shared.boardLabelAnchors != names { AppModel.shared.boardLabelAnchors = names }
        let plates = BoardLabels.plates(from: board)
        if AppModel.shared.boardLabelPlates != plates { AppModel.shared.boardLabelPlates = plates }
        // Default package-name decals (white) painted under each resistor — rebuilt with the scene.
        // Slab name captions ride in the same array (faceUp) so they reuse the text-texture cache + decal pass.
        coord.packageLabelSource = board.packageLabels   // kept so the atlas-label flip can re-derive decals
        coord.packageDecals = Self.packageDecals(from: board.packageLabels, cache: coord.textureCache,
                                                 flipped: coord.labelsFlipped)
        coord.appliedSpraysSig = nil   // re-pin decals against the rebuilt faces
        coord.segmentsByKind = board.segmentsByKind   // edgePass is fed by rebuildVisibleLinks (declutter)
        if let dev = coord.device {
            // Directory district outlines live at the ORIGINAL treemap center (no plate offsets), so in
            // plates/galaxy/BASES mode they strand as orphaned wireframes under/between the moved plates —
            // in the archipelago that read as a giant empty square in the water where the single board used
            // to be. Suppress them in every island layout; single board keeps its ground districts.
            coord.regionPass?.setRegions(platesOn ? [] : board.dirRegions + board.fileRegions, device: dev)
            coord.selectionEdges?.setSegments([], device: dev)   // cleared until something is selected
            coord.cycleHighlight?.setSegments([], device: dev)   // re-applied below against the rebuilt picks
            coord.baseplate?.setExtent(Self.sceneHalfExtent(board), device: dev)   // grow the table to fit the layout
            // Plates/galaxy/bases: each module plate / island is its own foundation, so suppress the global
            // ground under them (it reads as a redundant "strange base"). Single board keeps its gridded baseplate.
            coord.baseplate?.hidden = platesOn
            coord.plateGlow?.setGlows(board.plateGlows, device: dev)   // (built but not rendered; kept for drag rubber-band)
            coord.contactShadow?.setShadows(board.plateGlows, device: dev)   // ground the floating plates
        }
        coord.edgePass?.halfWidth = 0.016         // thin ambient wiring (was 0.035 — too heavy en masse)
        coord.edgePass?.brightness = Self.ambientLinkBrightness
        coord.edgePass?.glowScale = AppModel.shared.glowLevel   // user Glow slider also tames the beam bloom
        coord.selectionEdges?.halfWidth = 0.06    // bolder focus ribbons
        coord.selectionEdges?.brightness = 1.5
        coord.appliedSelectionID = nil   // re-apply link focus against the rebuilt board
        coord.appliedSelection = []      // re-push the multi-glow (setScene cleared it)
        coord.appliedCycles = []         // re-apply the cycle highlight against the rebuilt picks
        coord.appliedGroupsSig = nil     // re-derive group outlines against the rebuilt pick AABBs
        coord.appliedLinkSig = nil       // re-feed the visible links against the rebuilt scene
        // A walk-through's hop arcs end on nodes the rebuild may have moved — a flow's own slabs move EVERY file — so
        // they are laid again against the new picks, now (pass-2 capture: arcs drawn to the old spots, feet in the water).
        coord.appliedFlowSig = ""
        rebuildFlow(coord)
        // Placed islands that collide are allowed, but never silent (C2): an amber ring round each, on its plate.
        // Kept per island: while one is dissected only its own ring shows (`rebuildStageOverlays` pushes them).
        let hit = Set(AppModel.shared.placedCollisions().flatMap { [$0.a, $0.b] })
        coord.collisionRingSegs = Dictionary(uniqueKeysWithValues: hit.compactMap { key -> (String, [LineSeg])? in
            guard let c = board.plateCenters[key] else { return nil }
            let r = board.plateBounds[key].map { max($0.w, $0.d) / 2 } ?? 4
            return (key, Self.ring(center: SIMD3(c.x, c.y - 1.2, c.z), radius: r + BoardScene.platePad + 0.4, color: SIMD3<Float>(1.0, 0.62, 0.12)))
        })
        coord.appliedStageSig = nil   // the stage's overlays again, against this board
        rebuildStageOverlays(coord)
        AppModel.shared.livePlateDragCenter = nil   // rebuild landed → focusPoint(id) is now the moved position; the card hands off from the held drag-centre to it with no jump
        // The board a walk-through step shows is in: frame the step now, against it (X-4) — next turn, outside the update.
        AppModel.shared.boardAppliedVersion = coord.appliedVersion
        if AppModel.shared.codeFlow?.frameWhenBuilt == true {
            DispatchQueue.main.async {
                let m = AppModel.shared
                guard m.codeFlow?.frameWhenBuilt == true, m.boardIsCurrent else { return }
                m.codeFlow?.frameWhenBuilt = false
                AppActions(model: m).frameCurrentCodeFlowStep()
            }
        }
        // Frame the camera only when the REPO changes — not on the async-analysis re-bump of the
        // same repo, which would otherwise throw away the user's orbit/pan/zoom mid-inspection. A Tier 0
        // preview frames under its own key, so it is framed even when it previews the repo already on screen
        // (Show all: a 506,894-file world in a 6,000-file camera), and the real board frames again after it.
        let frameKey = skeleton.map { "tier0:" + $0.root } ?? repo?.root
        if let key = frameKey, coord.appliedRepoRoot != key, let cam = coord.camera {
            coord.appliedRepoRoot = key
            let box = Self.sceneBox(board)
            cam.elevation = 0.5                     // pose BEFORE the fit — the fit reads azimuth/elevation
            cam.azimuth = 0.7
            // A CORNER-EXACT, vertically-BALANCED frustum fit of the whole surface world at the viewport's
            // REAL aspect — the affine frameDistance curve cropped the near island of a spread archipelago
            // on first load (F2 in dev_info/first-run-experience-plan.md), and the raw midpoint fit left a
            // band of empty sky (D3). The aspect comes from the view's bounds, not the renderer's cached
            // value (stale in a not-yet-drawn window, overwritten by captures).
            let vs = AppModel.shared.boardView?.bounds.size
            let aspect: Float = (vs.map { $0.height > 1 ? Float($0.width / $0.height) : 1.45 }) ?? 1.45
            let centre = SIMD3<Float>((box.min.x + box.max.x) / 2, 1.5, (box.min.z + box.max.z) / 2)
            let pose = cam.fitPose(boxMin: box.min, boxMax: box.max, around: centre, aspect: aspect)
            cam.target = pose.target
            cam.distance = pose.distance
            cam.targetDistance = cam.distance       // sync eased-zoom target, else advanceAnimations would chase back to the old distance on load
            cam.saveHome()                          // F snaps back here
        }
    }

    final class Coordinator {
        var device: MTLDevice?
        var renderer: Renderer?
        var camera: Camera?
        var pickCycler = PickCycler()   // click-through depth cycling for dense clusters (same-spot repeat clicks)
        var baseplate: BaseplatePass?
        var lastAppliedAppearance: Appearance?   // diff-guard: skip re-pushing unchanged look uniforms
        var platePreviewActive = false   // a plate is being live-dragged (instances poked in-buffer, no rebuild)

        /// Tear down a live plate/glyph preview WITHOUT committing (Esc, or a release over the sky):
        /// restore the captured overlay sets, drop the parked build, and force a rebuild from the
        /// (unchanged) committed state so the poked-in-buffer instances snap back.
        @MainActor func cancelLivePreviews() {
            guard let renderer else { return }
            if platePreviewActive {
                renderer.endPlatePreview()
                platePreviewActive = false
                previewBaseLinks = nil; previewBaseDecals = nil; previewBaseGlows = nil; previewBaseSelLinks = nil
                previewBaseGroupEdges = nil
                previewFlowSpecs = nil
                if let a = previewBaseBoardAnchors { AppModel.shared.boardLabelAnchors = a }
                if let a = previewBaseFlowAnchors { AppModel.shared.flowLabelAnchors = a }
                previewBaseBoardAnchors = nil; previewBaseFlowAnchors = nil
                appliedFlowSig = ""
                pendingBoard = nil; pendingPrepared = nil; pendingLabels = nil; pendingBoardVersion = -1
                AppModel.shared.requestBoardRebuild()   // rebuild from committed state → instances + overlays restore
            }
            renderer.endGlyphDrag(restore: true)   // no-op when no glyph drag is active (empty glyphPreview)
            AppModel.shared.fileDragActive = false
        }
        var previewBaseLinks: [LineSeg]?  // links captured at drag-start, rubber-banded to the plate each frame
        var previewBaseSelLinks: [LineSeg]?  // the SELECTED node's bright links (its beams to heaven) — rubber-banded too, else they freeze mid-drag and snap on release
        var previewBaseGroupEdges: [(owner: String, seg: LineSeg)]? // container perimeter trim & ghost halos captured with explicit owner at drag-start
        var currentGroupEdges: [(owner: String, seg: LineSeg)] = [] // last pushed groupEdges segments with explicit owner (for drag capture)
        var previewBaseDecals: [DecalPass.Decal]?  // package captions / sprays captured at drag-start, rubber-banded
        var previewBaseGlows: [PlateGlow]?  // plate light-pools captured at drag-start, rubber-banded to the plate
        var previewFlowSpecs: [FlowPaths.WireDragSpec]?  // blueprint wires captured at drag-start, re-arched live per frame
        var previewBaseBoardAnchors: [BoardLabelAnchor]? // island name pills captured at drag-start, shifted live per frame
        var previewBaseFlowAnchors: [BoardLabelAnchor]?  // wire pills captured at drag-start, restored on cancel
        var currentDecals: [DecalPass.Decal] = []  // the decal set last pushed to decalPass (for the drag snapshot)
        var regionPass: RegionLinePass?
        var edgePass: EdgePass?
        var selectionEdges: EdgePass?
        var groupEdges: EdgePass?
        var selectionOutline: EdgePass?
        var districtOutline: EdgePass?
        var hoveredDistrict: String?        // the district under the cursor (dissect): outlined
        var districtOutlineSig: String?
        var cycleHighlight: EdgePass?
        var collisionRings: EdgePass?
        var appliedCycles: Set<String> = []
        var flowTrack: EdgePass?               // the shown code-flow step's hop arcs (CF-02)
        var flowBeads: EdgePass?               // …and the beads travelling them, re-set every frame
        var flowPaths: [FlowHopPath] = []
        var appliedFlowSig = ""

        /// Moves the beads along the hops — once per frame from the renderer's tick; still markers under Reduce Motion.
        func animateFlowBeads() {
            guard !flowPaths.isEmpty, let dev = device else { return }
            let t = Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 10_000))
            flowBeads?.setSegments(FlowPaths.beads(flowPaths, time: t,
                                                   reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion),
                                   device: dev)
        }
        var decalPass: DecalPass?
        var plateGlow: PlateGlowPass?
        var contactShadow: ContactShadowPass?
        var textureCache: SprayTextureCache?
        var fileFaces: [String: FileFace] = [:]
        var packageDecals: [DecalPass.Decal] = []
        var sprayDecals: [DecalPass.Decal] = []       // composed after packageDecals; the flip recombines both
        var packageLabelSource: [PackageLabel] = []   // the applied board's labels — the flip re-derives decals from these
        var labelsFlipped = false                     // atlas labels currently yawed 180° (camera on the far side)
        var appliedRepoRoot: String?   // frame the camera once per repo, not per version bump
        var linksBySelectable: [String: [LineSeg]] = [:]
        var appliedSelectionID: String?
        var appliedFlowOnly = false            // a walk-through's `flowOnly` drew the selection without its arcs
        var appliedSelection: Set<String> = []
        var appliedGroupsSig: String?
        var segmentsByKind: [LinkKind: [LineSeg]] = [:]
        var appliedLinkSig: String?
        var appliedStageSig: String?                  // the stage's overlays (dissect) as last pushed
        var collisionRingSegs: [String: [LineSeg]] = [:]   // amber rings of colliding placed islands, by island
        var appliedSpraysSig: String?
        var appliedVersion = -1
        var buildingVersion = -1            // version whose BoardScene.build is running off-main (-1 = none)
        var pendingBoard: BuiltBoard?       // a finished off-main build awaiting apply on the next updateNSView
        var pendingPrepared: PreparedScene? // …with its GPU buffers + pick index already made off-main (nil: make on apply)
        var pendingLabels: [BoardLabelAnchor]?   // …and its code labels (landmarks, packages, districts), made off-main too
        var pendingBoardVersion = -1
    }
}
