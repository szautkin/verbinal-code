import SwiftUI
import UniformTypeIdentifiers

// Repo-viewer shell: the 3D visualizer is the main area; the tree/code tabs are the right
// panel. The board's smallest unit is the function; hovering shows a function (or file) card.
struct ContentView: View {
    @ObservedObject private var model = AppModel.shared
    @State private var dropTargeted = false            // a Finder folder is hovering over the window
    @State private var hoveredTarget: HoverTarget?     // the SHOWN card (anchored to its shape)
    @State private var hoverPoint: CGPoint = .zero
    @State private var showWork: DispatchWorkItem?     // pending dwell-to-show
    @State private var clearWork: DispatchWorkItem?    // pending away dismiss
    @State private var closedID: String?               // user-closed card: suppress reshow while still on it
    @State private var suppressShowUntil: CFTimeInterval = 0   // no hover card during / just after a camera/plate gesture
    @State private var editTarget: EditTarget?         // shape-edit mode: the instance being edited
    @State private var marqueeRect: CGRect?            // live area-select rectangle
    @State private var pinnedPlate: String?            // a clicked base island: its info card pins + tracks the island
    @State private var pinnedFile: String?             // a clicked FILE: its card pins over the box (mark/spray one click away)
    @State private var hoveredBase: String?            // a hovered base island: transient tracked card (no cursor card)
    @State private var islandShowWork: DispatchWorkItem?  // dwell timer for the island card (so sweeping islands doesn't spam cards)
    private static let cardShowDelay: Double = 0.9        // ONE dwell for EVERY popover (island + file) — deliberate, not on a hair-trigger

    struct EditTarget: Identifiable, Equatable {
        let id: String
        let category: PrimitiveCategory
        let name: String
    }

    private func editTargetFor(_ target: HoverTarget?) -> EditTarget? {
        switch target {
        case .function(let f):      return EditTarget(id: f.id, category: .function, name: f.name)
        case .file(let p):          return EditTarget(id: p, category: .file, name: p.pathFileName)
        case .package(let m, _, _): return EditTarget(id: "pkg:\(m)", category: .package, name: m)
        default:                    return nil
        }
    }

    var body: some View {
        HSplitView {
            ZStack(alignment: .topLeading) {
                BoardViewport(repo: model.displayRepo,   // low-signal files shrunk/hidden per noiseDisplay
                              skeleton: model.skeleton,   // a load's Tier 0 preview, shown until the real board lands
                              functionsByFile: model.functionsByFile,
                              importsByFile: model.importsByFile,
                              callEdges: model.effectiveCallEdges,   // whole-repo graph, or the entered islands' own
                              externalRefs: model.externalRefs,
                              version: model.renderTick,   // coalesced rebuild gate (see AppModel.scheduleRender)
                              selectedID: model.selectedFocusID,
                              selection: model.selection,
                              highlightedFiles: model.highlightedFiles,
                              cycleFiles: model.cycleFiles,
                              groups: model.resolvedGroups(),
                              offsets: model.memberFileOffsets(),
                              showLinks: model.showLinks,
                              hiddenLinkKinds: model.hiddenLinkKinds,
                              moveMode: model.moveMode,
                              rotateMode: model.rotateMode,
                              resizeMode: model.resizeMode,
                              moveFilesMode: model.moveFilesMode,
                              activeGroupID: model.activeGroupID,
                              activePlateModule: model.activePlateModule,
                              visibleTiers: model.visibleTiers,
                              viewMode: model.viewMode,
                              paradigmHue: model.paradigmHue,
                              sprays: model.sprays,
                              legend: model.legend,
                              onPick: { target, additive, clicks in
                                  // Double-click ALWAYS opens the code — even in shape-edit mode, so you can
                                  // restyle a shape (single-click) and still jump to its source without first
                                  // leaving Edit mode (the "double-click stopped opening code" report).
                                  if clicks >= 2 { model.openInCode(target); return }     // double → show code
                                  if model.shapeEditMode {           // edit mode: single-click a shape to restyle it
                                      if let et = editTargetFor(target) { editTarget = et }
                                      return
                                  }
                                  model.selectPicked(target, additive: additive)          // single → select (⇧/⌘ add)
                                  // Pin the info card when a whole island is clicked; any other click dismisses it.
                                  if case .base(let id)? = target { pinnedPlate = id } else { pinnedPlate = nil }
                                  // Selecting a FILE pins ITS card (spray/mark controls one click away — no
                                  // hover dwell, no Edit mode). ⇧-click adds silently; click-away unpins.
                                  if case .file(let p)? = target, !additive { pinnedFile = p } else { pinnedFile = nil }
                              },
                              onMarquee: { rect, _ in marqueeRect = rect },
                              onHover: { target, point in
                                  // A base island uses the 3-D-anchored, island-tracking card (not a cursor card):
                                  // hovering one shows it transiently above its island; moving off clears it.
                                  if case .base(let id)? = target {            // an island: DWELL before showing its card so sweeping the archipelago no longer spams cards
                                      cancelShow()
                                      if hoveredBase != id {
                                          if hoveredBase != nil { hoveredBase = nil }   // moved to a DIFFERENT island → drop the old card now
                                          scheduleIslandShow(id)
                                      }
                                      cancelClear(); return
                                  }
                                  cancelIslandShow()
                                  if hoveredBase != nil { hoveredBase = nil }
                                  if target?.hoverID != closedID { closedID = nil }   // moved off the closed shape
                                  if let target {
                                      cancelClear()                                    // over a shape: not "away"
                                      if hoveredTarget?.hoverID == target.hoverID { return }   // already shown: keep
                                      if target.hoverID == closedID { return }                 // suppressed after close
                                      // Reschedule on every move so the card only appears once the
                                      // cursor has been still on this box for Self.cardShowDelay (not while sweeping).
                                      scheduleShow(target, point)
                                  } else {
                                      cancelShow()                         // left the box before it showed
                                      scheduleClear()                      // dismiss after moving away
                                  }
                              },
                              onCameraMove: { dismissCard() })
                    .ignoresSafeArea()
                hoverCard
                baseCard
                fileCard
                if let r = marqueeRect {
                    Rectangle().fill(Color.cyan.opacity(0.12))
                        .overlay(Rectangle().stroke(Color.cyan.opacity(0.9), lineWidth: 1))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .allowsHitTesting(false)
                }
                if model.repo == nil { emptyState }
                buildProgressBar
                MCPActivityBadge(pulse: model.mcpToolPulse, tool: model.mcpLastTool, total: model.mcpToolTotal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 10).allowsHitTesting(false)
                rtsHUD   // selection-count + active-tool-mode pills (always know what's selected / what mode)
                MinimapView(onScrub: { dismissCard() }, model: model)   // RTS minimap — click/drag to move (dismisses cards like a viewport drag)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(12)
                if model.repo != nil, !model.controlHintsSeen {
                    ControlHintsChip(model: model)   // first-run only: how to drive the world (X → never again)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 16)
                        .transition(.opacity)
                }
                if let info = model.mcpInfo {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill").foregroundStyle(.blue)
                            Text(info).font(.system(size: 11, design: .monospaced)).lineLimit(3)
                            Button { model.mcpInfo = nil } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.black.opacity(0.6), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                        .padding(.top, 56)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
                }
                if RepoScaleNotices.isShowing(model) {
                    RepoScaleNotices(model: model)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .transition(.opacity)
                }
                if let et = editTarget {
                    VStack {
                        HStack {
                            Spacer()
                            ShapeEditPopover(model: model, id: et.id, category: et.category, name: et.name,
                                             onClose: { editTarget = nil })
                                .padding(.top, 52).padding(.trailing, 14)
                        }
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .frame(minWidth: 480, minHeight: 400)
            .layoutPriority(1)   // spare width goes to the BOARD: without this the HStack grew the right
                                 // panel to its 560 max and opened the 3-D world as a portrait porthole
            .animation(.easeInOut(duration: 0.2), value: editTarget)
            .onChange(of: model.shapeEditMode) { _, on in if !on { editTarget = nil } }   // toolbar Edit off → close the editor popover
            .animation(.easeInOut(duration: 0.25), value: model.buildProgress)

            if model.inspectorVisible { RightPanel(model: model) }
        }
        .frame(minWidth: 960, minHeight: 600)
        // Drop a repo folder anywhere on the window to open it — the native first move a Mac user tries
        // before hunting for a menu. (The Dock icon can't take drops as a bare SwiftPM binary — no
        // Info.plist document types — so the window is the drop surface.)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { model.openDroppedFolder(url) } }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.cyan.opacity(0.85), lineWidth: 3)
                    .background(Color.cyan.opacity(0.06))
                    .overlay(
                        Label("Drop to open in CodeWorld", systemImage: "cube.transparent")
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(.black.opacity(0.65), in: Capsule())
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: RTS HUD — selection count + active tool mode, stacked top-centre below the MCP badge. Cyan = the
    // SELECTION, amber = the active ISLAND/mode, so the two never read alike. Camera-independent (app state,
    // not a frozen screen point), so it survives orbit/zoom unlike the hover card.
    @ViewBuilder private var rtsHUD: some View {
        VStack(spacing: 6) {
            if model.fileDragActive {   // a live file-drag: how many are riding the cursor + where to drop them
                let n = model.selectionFileIDs().count
                hudPill("Moving \(n) file\(n == 1 ? "" : "s") — drop on an island", icon: "hand.draw.fill",
                        tint: Color(red: 0.3, green: 1.0, blue: 0.5))   // green = the live drop action (matches the command-flash)
            }
            if !model.selection.isEmpty {
                hudPill("\(model.selection.count) selected", icon: "square.dashed",
                        tint: Color(red: 0.25, green: 1.0, blue: 0.85))
            }
            if let mode = activeModeLabel {
                hudPill(mode.text, icon: mode.icon, tint: Color(red: 1.0, green: 0.72, blue: 0.2))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 40).allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.15), value: model.selection.count)
        .animation(.easeInOut(duration: 0.15), value: model.fileDragActive)
    }
    private var activeModeLabel: (text: String, icon: String)? {
        if model.moveFilesMode { return ("MOVE FILES — drag the selected files onto a slab", "doc.on.doc.fill") }
        if model.moveMode   { return ("MOVE — drag the plate · ⌥ tumbles", "arrow.up.and.down.and.arrow.left.and.right") }
        if model.rotateMode { return ("ROTATE — drag to spin · ⇧ rolls", "arrow.clockwise") }
        if model.resizeMode { return ("RESIZE — drag the slab edge", "arrow.up.left.and.arrow.down.right") }
        return nil
    }
    private func hudPill(_ text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) { Image(systemName: icon); Text(text) }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.5)))
    }

    // The single card: appears (fading in) once the cursor is still on a box for Self.cardShowDelay, then sticks —
    // anchored to that box — interactive (spray) with a close button, until the cursor is away from
    // both box and card for 350ms, or you close it. It does NOT chase the cursor box-to-box.
    /// The base-island info card, ANCHORED IN 3-D: it floats above its island and TRACKS it as the camera
    /// orbits (a `TimelineView(.animation)` re-projects the plate's world centre from the live camera each
    /// frame), tilts/yaws with the view, and is joined to the island by a glowing projection tether — so it
    /// reads as a hologram standing in the scene, not a flat overlay. Shows on hover (transient) and pins on
    /// click (`pinnedPlate`, sticky + closable). Camera + render proxy are on the model → no viewport plumbing.
    @ViewBuilder private var baseCard: some View {
        // NO popover while a plate is being DRAGGED (livePlateDragCenter is set during the move + rebuild window)
        // — a clean view while moving. The card returns (pinned, or on hover after the shared dwell) once the
        // move settles and applyBuiltBoard clears livePlateDragCenter.
        // ONE popover at a time: a pinned FILE card suppresses the transient island hover card too.
        if model.livePlateDragCenter == nil, let id = pinnedPlate ?? (livePinnedFile == nil ? hoveredBase : nil) {
            let pinned = (pinnedPlate == id)
            if let base = model.basePartition.bases.first(where: { $0.id == id }) {
                anchoredCard(id: id, tint: base.isHub ? .holoAmber : .holoCyan, pinned: pinned) {
                    PlateCard(base: base, partition: model.basePartition, onJump: pinBase, yawDegrees: cameraYaw(),
                              colorHex: model.overlay.baseColors[id], displayName: model.overlay.baseNames[id],
                              caption: model.overlay.baseCaptions[id],
                              onSetColor: pinned ? { model.setIslandColor(id, $0) } : nil,
                              onSetName: pinned ? { model.setIslandName(id, $0) } : nil,
                              onSetCaption: pinned ? { model.setIslandCaption(id, $0) } : nil)
                }
            } else if let slab = model.overlay.slabs.first(where: { $0.id == id }) {   // a user slab island gets its own card
                anchoredCard(id: id, tint: BoardLayout.groupColor(slab.colorHex, slab.id).swiftColor, pinned: pinned) {
                    SlabCard(slab: slab, fileCount: model.effectivePartition.slabFileCount[slab.id] ?? 0, yawDegrees: cameraYaw(),
                             onSetColor: pinned ? { model.setSlabColor(id, $0) } : nil,
                             onRename: pinned ? { model.renameSlab(id, $0) } : nil,
                             caption: model.overlay.baseCaptions[id],
                             onSetCaption: pinned ? { model.setIslandCaption(id, $0) } : nil)
                }
            }
        }
    }

    /// `pinnedFile` only while the file still exists in the repo — a watcher delete/rename must not leave
    /// a ghost pin invisibly suppressing every hover card (the anchored card itself already vanishes,
    /// because its focusPoint stops resolving).
    private var livePinnedFile: String? {
        guard let p = pinnedFile else { return nil }
        return model.repo?.files.contains(where: { $0.path == p }) == true ? p : nil
    }

    /// The pinned FILE card: selecting a file (plain click) anchors its full card — commit info + MARK
    /// (colour/shape) + SPRAY — over the box, so marking is one click away (no hover dwell, no Edit mode).
    @ViewBuilder private var fileCard: some View {
        if model.livePlateDragCenter == nil, !model.fileDragActive,
           let p = livePinnedFile, let repo = model.repo {
            anchoredCard(id: p, tint: .holoCyan, pinned: true) {
                ScreenCard(path: p, repo: repo, model: model)
            }
        }
    }

    /// The 3-D-anchored card chrome (tether + island-tracking position + pin/close), shared by the base,
    /// slab and file cards. `card` floats near the anchor `id`, placed by `CardPlacement` scored against
    /// the projected ISLAND footprints + the chrome (toolbar strip, minimap) — so it lands over open sea
    /// beside the shape, never on the island you're working on or under the toolbar.
    @ViewBuilder private func anchoredCard<Card: View>(id: String, tint: Color, pinned: Bool,
                                                       @ViewBuilder card: @escaping () -> Card) -> some View {
        GeometryReader { geo in
            TimelineView(.animation) { _ in
                if let anchor = plateScreenPoint(id, in: geo.size) {
                    PlacedCard(anchor: anchor, viewport: geo.size, avoid: avoidRects(in: geo.size), tether: tint) {
                        card()
                            .overlay(alignment: .topTrailing) { if pinned { closeButton } }
                    }
                    .id(id)   // switching islands/files REPLACES the card — @State drafts (rename/caption)
                }             // must never leak from island A into island B's fields
            }
        }
        .allowsHitTesting(pinned)        // a transient hover card mustn't eat board clicks; a pinned one is interactive
        .transition(.opacity)
    }

    /// The screen regions a floating card should stay OFF: the toolbar/HUD strip, the minimap, and every
    /// island's projected footprint (ground rect swept up to typical glyph height, so tall towers count).
    private func avoidRects(in size: CGSize) -> [CGRect] {
        var rects: [CGRect] = [
            CGRect(x: 0, y: 0, width: size.width, height: 48),                      // the floating HUD pills (the toolbar is real chrome now, above the scene)
            CGRect(x: 0, y: max(0, size.height - 350), width: 370, height: 350),    // RTS minimap
        ]
        guard let cam = model.boardCamera, size.width > 0, size.height > 0 else { return rects }
        let vp = cam.viewProjection(aspect: Float(size.width / size.height))
        for isle in model.minimapIslands {
            let r = isle.rect
            var mnX = CGFloat.greatestFiniteMagnitude, mnY = CGFloat.greatestFiniteMagnitude
            var mxX = -CGFloat.greatestFiniteMagnitude, mxY = -CGFloat.greatestFiniteMagnitude
            var corners = 0
            for y in [Float(0), 6] {                       // ground plane + a typical glyph height
                for c in [SIMD3<Float>(r.x, y, r.z), SIMD3<Float>(r.x + r.w, y, r.z),
                          SIMD3<Float>(r.x, y, r.z + r.d), SIMD3<Float>(r.x + r.w, y, r.z + r.d)] {
                    guard let p = projectWorldToScreen(c, viewProjection: vp, screenSize: size) else { continue }
                    mnX = min(mnX, p.x); mxX = max(mxX, p.x); mnY = min(mnY, p.y); mxY = max(mxY, p.y)
                    corners += 1
                }
            }
            if corners >= 4, mxX > mnX, mxY > mnY {
                rects.append(CGRect(x: mnX, y: mnY, width: mxX - mnX, height: mxY - mnY))
            }
        }
        return rects
    }

    private var closeButton: some View {
        Button { withAnimation(.easeIn(duration: 0.15)) { pinnedPlate = nil; hoveredBase = nil; pinnedFile = nil } } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).padding(5)
        }
        .buttonStyle(.plain).help("Unpin")
    }

    /// A subtle camera-azimuth-driven yaw so the card turns a few degrees as you orbit — it reads as a plane
    /// standing in 3-D, while staying legibly toward the viewer.
    private func cameraYaw() -> Double {
        guard let cam = model.boardCamera else { return 0 }
        return Double(sin(cam.azimuth)) * 5
    }

    /// Screen point (board-view space) of a base island's centre, projected through the live camera — drives
    /// the card's anchor so it follows the island during orbit/zoom. nil if the board/camera isn't ready.
    private func plateScreenPoint(_ id: String, in size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, let cam = model.boardCamera else { return nil }
        // While THIS island is being dragged, anchor to the LIVE dragged centre so the card + tether track it in
        // real time; otherwise the static build position (focusPoint).
        let live = (id == model.activePlateModule) ? model.livePlateDragCenter : nil
        guard let world = live ?? model.boardRenderProxy?.focusPoint(forID: id) else { return nil }
        return projectWorldToScreen(world, viewProjection: cam.viewProjection(aspect: Float(size.width / size.height)),
                                    screenSize: size)
    }

    /// Focus an island (camera frame + select its files, via selectPicked) and pin its card — used by the
    /// card's tappable dependency rows so you can hop island→island.
    private func pinBase(_ id: String) {
        model.selectPicked(.base(id), additive: false)
        withAnimation(.easeOut(duration: 0.18)) { pinnedPlate = id }
    }

    @ViewBuilder private var hoverCard: some View {
        // ONE popover at a time: while ANY card is pinned (file or island), transient hover cards stay
        // away entirely — hovering must never stack a second card over the one you're working in.
        // Click another shape to move the pin instead. (livePinnedFile: a file DELETED under the pin
        // stops counting, or the ghost pin would suppress hovers forever.)
        if model.livePlateDragCenter == nil, livePinnedFile == nil, pinnedPlate == nil,
           let target = hoveredTarget {
            GeometryReader { geo in
                PlacedCard(anchor: hoverPoint, viewport: geo.size, avoid: avoidRects(in: geo.size)) {   // placed clear of the shape, islands + chrome
                    cardView(for: target)
                        .overlay(alignment: .topTrailing) {
                            Button(action: closeCard) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                                    .padding(5)
                            }
                            .buttonStyle(.plain)
                            .help("Close")
                        }
                        .onHover { inside in
                            if inside { cancelClear() } else { scheduleClear() }   // keep open while hovered
                        }
                }
            }
            .id(target.hoverID)        // switch = remove old / insert new → cross-fade
            .transition(.opacity)
        }
    }

    private func scheduleShow(_ target: HoverTarget, _ point: CGPoint) {
        if CACurrentMediaTime() < suppressShowUntil { return }   // mid-gesture / settling → don't pop a card
        cancelShow()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.18)) {
                hoveredTarget = target
                hoverPoint = point
            }
            showWork = nil
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cardShowDelay, execute: work)   // shared dwell (DRY)
    }
    private func cancelShow() { showWork?.cancel(); showWork = nil }

    /// Show the island card only after the cursor has DWELLED on the island a moment — so sweeping across the
    /// archipelago doesn't pop a card for every island you pass over ("too many popovers"). Clicking still pins
    /// it instantly (pinnedPlate). Cancelled if you move off / a gesture starts.
    private func scheduleIslandShow(_ id: String) {
        if CACurrentMediaTime() < suppressShowUntil { return }   // mid-gesture / settling → don't pop a card
        islandShowWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.18)) { hoveredBase = id }
            islandShowWork = nil
        }
        islandShowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.cardShowDelay, execute: work)   // same shared dwell as the file card
    }
    private func cancelIslandShow() { islandShowWork?.cancel(); islandShowWork = nil }

    private func scheduleClear() {
        guard clearWork == nil else { return }   // idempotent: don't keep pushing the deadline
        let work = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.2)) { hoveredTarget = nil }
            clearWork = nil
        }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)   // 350ms away → dismiss
    }
    private func cancelClear() { clearWork?.cancel(); clearWork = nil }

    private func closeCard() {
        closedID = hoveredTarget?.hoverID   // don't immediately reshow while the cursor stays on it
        cancelShow(); cancelClear()
        withAnimation(.easeIn(duration: 0.2)) { hoveredTarget = nil }
    }

    // Camera moved (orbit/pan/zoom): hide the card immediately — its box anchor is now stale and
    // a panel over a moving scene is noise.
    private func dismissCard() {
        cancelShow(); cancelClear(); cancelIslandShow()   // don't let a pending card pop mid-gesture
        suppressShowUntil = CACurrentMediaTime() + 0.7   // hold off reshow well past the gesture so it never blocks a moving view
        closedID = nil   // the box moved; don't let close-suppression outlive the interaction
        if hoveredTarget != nil { hoveredTarget = nil }
        if hoveredBase != nil { hoveredBase = nil }   // any drag (move OR camera) drops the hover island card too — it re-appears on dwell once you settle
    }

    @ViewBuilder private func cardView(for target: HoverTarget) -> some View {
        switch target {
        case .function(let f):
            FunctionCard(symbol: f)
        case .file(let p):
            if let repo = model.repo { ScreenCard(path: p, repo: repo, model: model) }
        case .package(let m, let ext, let n):
            InfoCard.forPackage(module: m, external: ext, importers: n)
        case .channel(let c):
            InfoCard.forChannel(c)
        case .base:
            EmptyView()   // base islands use the 3-D-anchored, island-tracking `baseCard` overlay, not a cursor card
        }
    }

    // Slim build-progress bar (load → analyze → compose); fades out as the board assembles in.
    @ViewBuilder private var buildProgressBar: some View {
        if let bp = model.buildProgress {
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    if bp.isIndeterminate {
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                    } else {
                        ProgressView(value: bp.fraction).progressViewStyle(.linear).frame(width: 190)
                            .animation(.easeOut(duration: 0.2), value: bp.fraction)
                    }
                    Text(progressLabel(bp))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.black.opacity(0.5), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
            }
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    private func progressLabel(_ bp: AppModel.BuildProgress) -> String {
        if bp.isIndeterminate { return "\(bp.phase.rawValue)…" }
        // One monotonic percent across every phase — legible and always climbing, so no phase ever
        // looks "stuck" (the count denominators differ per phase, but the global fraction doesn't).
        return "\(bp.phase.rawValue) · \(Int((bp.fraction * 100).rounded()))%"
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "cube.transparent")
                .font(.system(size: 40, weight: .thin))
                .foregroundStyle(.secondary)
            Text("No repository open")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
            Text("Open a git repository to explore it in CodeWorld — a live 3D map of its files, functions, and dependencies.")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
            Button {
                model.promptAndLoad()
            } label: {
                Label("Open Folder…", systemImage: "folder")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 6)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("o", modifiers: .command)
            Text("…or drop a repository folder anywhere in this window.")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.tertiary)
            // Coming back is one click: the last few projects, newest first (same source as File ▸
            // Open Recent — but a stranger's second launch shouldn't require finding a menu).
            let recents = model.recentProjects.prefix(4)
            if !recents.isEmpty {
                Divider().frame(width: 320)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(recents) { p in
                        Button { model.openRepoFromUI(root: p.repoRoot) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text(p.name).font(.system(size: 12, weight: .medium, design: .monospaced))
                                Text((p.repoRoot as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.vertical, 3).padding(.horizontal, 6)
                            .frame(maxWidth: 360, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(28)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// First-run control hints — nothing else tells a stranger that drag orbits and ⇧drag selects (the RTS
/// grammar is invisible until guessed). Shows over the board once per install while a repo is open;
/// the X (or a generous read-timeout) persists `VerbinalHintsSeen` and it never returns.
private struct ControlHintsChip: View {
    @ObservedObject var model: AppModel

    private func hint(_ key: String, _ does: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 11, weight: .bold, design: .monospaced))
            Text(does).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
    private var dot: some View { Circle().fill(.white.opacity(0.25)).frame(width: 3, height: 3) }

    var body: some View {
        HStack(spacing: 10) {
            hint("drag", "orbits"); dot
            hint("⇧ drag", "selects"); dot
            hint("scroll", "zooms"); dot
            hint("F", "frames"); dot
            hint("double-click", "opens code")
            Button { withAnimation(.easeOut(duration: 0.3)) { model.controlHintsSeen = true } } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Got it — don't show again")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.black.opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .onAppear {   // read-timeout: after a minute and a half it has been seen, whatever was clicked
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                if !model.controlHintsSeen { withAnimation(.easeOut(duration: 0.6)) { model.controlHintsSeen = true } }
            }
        }
    }
}

/// A transient HUD chip that flashes when an MCP tool runs — so you can SEE when an agent is driving the 3D
/// world. Re-shows on every `pulse` bump (one per tool dispatch) and fades a couple of seconds after activity
/// stops. Non-interactive; lives top-centre over the board.
private struct MCPActivityBadge: View {
    let pulse: Int
    let tool: String
    let total: Int
    @State private var visible = false
    @State private var hide: Task<Void, Never>?

    var body: some View {
        Group {
            if visible {
                HStack(spacing: 7) {
                    Image(systemName: "bolt.horizontal.circle.fill")
                    Text("agent · \(tool)").font(.system(.caption, design: .monospaced).weight(.semibold))
                    Text("#\(total)").font(.system(.caption2, design: .monospaced)).opacity(0.7)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(.black)
                .background(Color.cyan.opacity(0.9), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .shadow(color: .cyan.opacity(0.7), radius: 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: visible)
        .onChange(of: pulse) {
            visible = true
            hide?.cancel()
            hide = Task { try? await Task.sleep(for: .seconds(2.2)); if !Task.isCancelled { visible = false } }
        }
    }
}
