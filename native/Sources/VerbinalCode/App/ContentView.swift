import SwiftUI
import UniformTypeIdentifiers

// Repo-viewer shell: the 3D visualizer is the main area; the tree/code tabs are the right
// panel. The board's smallest unit is the function; hovering shows a function (or file) card.
struct ContentView: View {
    /// The board's bottom chrome (minimap, walk-through bar) sits this far above the board's bottom edge — clear of
    /// the activity bar, one line for both (Gestalt: aligned edges read as one region).
    static let boardBottomInset: CGFloat = 24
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
    @State private var minimapFolded = false           // user manually collapsed the docked minimap into its corner icon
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
                              offsets: (model.isPureBlueprintMode || model.isAllCodeIslandsCollapsed) ? [:] : model.memberFileOffsets(),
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
                                  // Wiring a blueprint part (spec 06 §3.2): this click is the wire's end — a part, or anything else to stop.
                                  if model.blueprintWiringFrom != nil {
                                      if case .base(let id)? = target { model.finishWiring(onSlab: id) } else { model.finishWiring(onSlab: nil) }
                                      return
                                  }
                                  model.blueprintEditingEdge = nil
                                  // Blueprint Container platforms: drag moves the whole district; double-click toggles
                                  // collapse/expand; single-click focuses it (never accidentally collapsing on click).
                                  // The District Header badge's chevron always toggles collapse/expand in one click.
                                  if case .base(let id)? = target, let cid = BlueprintProjection.containerID(ofKey: id) {
                                      pinnedPlate = nil; pinnedFile = nil; hoveredBase = nil
                                      if clicks >= 2 {
                                          model.toggleBlueprintContainer(cid)
                                      } else {
                                          model.selectPicked(target, additive: additive)
                                      }
                                      return
                                  }
                                  // Double-click the water: one level out (a single click there only deselects on a stage).
                                  if clicks >= 2, target == nil {
                                      if !model.focusPath.isEmpty || model.pendingDissect != nil { _ = model.stepOut() }
                                      return
                                  }
                                  // Double-click an island: dissect it — it becomes the stage (D5). A blueprint part keeps its own.
                                  if clicks >= 2, case .base(let id)? = target, BlueprintProjection.nodeID(ofSlab: id) == nil,
                                     model.basesMode {
                                      model.dissectIsland(id); return
                                  }
                                  // …and a district of a dissected island: take it apart into its own folders.
                                  if clicks >= 2, case .district(let island, let path, _)? = target {
                                      model.dissectDistrict(island: island, path: path); return
                                  }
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
                                  // Track live cursor while click-to-wire is active so the rubber-band curve follows it.
                                  if model.blueprintWiringFrom != nil {
                                      model.boardPointerPoint = point
                                      return
                                  }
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
                    .ignoresSafeArea(edges: [.leading, .trailing, .bottom])
                // Names under the cards (a card covers the names behind it); an island's pill opens its card (B1),
                // and a blueprint wire's pill opens its inline wire editor.
                BoardLabelsOverlay(model: model,
                                   hoveredBase: hoveredBase,
                                   pinnedPlate: pinnedPlate,
                                   onPinIsland: { model.blueprintEditingEdge = nil; pinBase($0) },
                                   onHoverIsland: { id in if pinnedPlate == nil, livePinnedFile == nil { hoveredBase = id } },
                                   onSelectBlueprintEdge: { edgeID in
                                       pinnedPlate = nil; pinnedFile = nil; hoveredBase = nil
                                       model.blueprintLabelPrompt = nil
                                       model.blueprintEditingEdge = (model.blueprintEditingEdge == edgeID ? nil : edgeID)
                                   },
                                   onToggleContainer: { cid in
                                       pinnedPlate = nil; pinnedFile = nil; hoveredBase = nil
                                       model.toggleBlueprintContainer(cid)
                                   })
                BlueprintConnectionsOverlay(model: model, hoveredBase: hoveredBase, pinnedPlate: pinnedPlate,
                                            onDismissCards: { pinnedPlate = nil; hoveredBase = nil; pinnedFile = nil })
                hoverCard
                baseCard
                // The pinned island card as a presentation (QA4 phase 0): list_ui_targets lists it while it is up,
                // open_ui on an island's name pill pins it, close_ui "Island Card" unpins it — as the person does.
                Color.clear.frame(width: 0, height: 0)
                    .uiPresented("Island Card", .popover, isPresented: Binding(get: { pinnedPlate != nil },
                                                                              set: { if !$0 { pinnedPlate = nil } }))
                fileCard
                if let r = marqueeRect {
                    Rectangle().fill(Color.cyan.opacity(0.12))
                        .overlay(Rectangle().stroke(Color.cyan.opacity(0.9), lineWidth: 1))
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .allowsHitTesting(false)
                }
                if model.repo == nil { emptyState }
                BoardTopHUD(model: model)   // ONE top-centre column: status pills, agent activity, info, scale notices
                FocusBreadcrumb(model: model)   // "World › island › district": where you are, every way back (Esc)
                    .padding(.leading, 12).padding(.top, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // The focused island's card stays pinned while you're there — however you got there (click, the
                    // card's Focus, focus_base) — and goes when you step back out to the world.
                    .onChange(of: model.focusPath.first?.island) { _, island in
                        if let island { pinnedPlate = island; pinnedFile = nil } else if pinnedPlate != nil { pinnedPlate = nil }
                    }
                    // A level in or out changes the board under the pointer: a hovered island's card (say one now off
                    // the stage) goes, and comes back on the next hover (it stayed up over the stage, the pointer still).
                    .onChange(of: model.focusPath) { _, _ in if hoveredBase != nil { hoveredBase = nil } }
                    // Inside a district the breadcrumb's panel speaks for it; the island's card would cover it.
                    .onChange(of: model.focusedDistrict) { _, d in
                        if d != nil { pinnedPlate = nil } else if let island = model.focusPath.first?.island { pinnedPlate = island }
                    }
                GeometryReader { chromeGeo in
                    let boardW = max(chromeGeo.size.width, 480)
                    let mapMode = BoardChromeLayout.minimapMode(boardWidth: boardW,
                                                                islandCount: model.minimapIslands.count,
                                                                userCollapsed: minimapFolded)
                    let compactKey = BoardChromeLayout.useCompactKey(boardWidth: boardW)
                    let compactDock = BoardChromeLayout.useCompactDockControls(boardWidth: boardW)
                    let hasFit = model.repo != nil
                    let dockMaxW = BoardChromeLayout.maxDockWidth(boardWidth: boardW, minimap: mapMode, hasFitButton: hasFit)
                    let trailingReserve: CGFloat = hasFit ? (14 + CenterFitButton.reserve) : 14

                    ZStack {
                        BoardKeyView(model: model, compact: compactKey, maxCardWidth: min(340, boardW * 0.36))   // E4: responsive key — folds cleanly on narrow viewports so it never clips
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(.top, BoardTopHUD.topInset).padding(.trailing, 12)
                        MinimapView(onScrub: { dismissCard() }, model: model, mode: mapMode,
                                    onToggleFold: { withAnimation(.easeOut(duration: 0.18)) { minimapFolded.toggle() } })   // responsive RTS minimap: full → compact → 34×34 icon + popover
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.minimapFrame = $0 }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(.leading, 12).padding(.bottom, Self.boardBottomInset)
                        CodeFlowPlayer(model: model)   // the walk-through bar (CF-03): bottom-centre, clear of the minimap and the fit button
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.leading, max(mapMode.bottomLeftReserve, 64))
                            .padding(.trailing, trailingReserve)
                            .padding(.bottom, Self.boardBottomInset)
                            .animation(.easeOut(duration: 0.2), value: model.lensActive)
                        if hasFit {
                            BoardViewportToolbar(model: model)   // bottom-right grouped panel: Projection Globe · Zoom · Center & Fit
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(.trailing, 14).padding(.bottom, Self.boardBottomInset)
                        }
                        if model.blueprint != nil, model.codeFlow == nil {
                            VStack(spacing: 8) {
                                dockBuildProgress   // on the dock's centre line, right above it
                                BlueprintWiringBanner(model: model)
                                BlueprintLabelPrompt(model: model)
                                ShapeDock(model: model, maxWidth: dockMaxW, compactControls: compactDock)   // adaptive scrollable ribbon — never overflows or squishes the minimap
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.blueprintDockFrame = $0 }
                                    .onDisappear { model.blueprintDockFrame = nil }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .padding(.leading, mapMode.bottomLeftReserve)
                            .padding(.trailing, trailingReserve)
                            .padding(.bottom, Self.boardBottomInset)
                        }
                    }
                    .frame(width: chromeGeo.size.width, height: chromeGeo.size.height)
                }
                BlueprintStarterCue(model: model)   // an empty blueprint says what to do first
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                bottomNotices   // the work in progress, over the first-run hints
                if let ct = model.blueprintCustomizeTarget {
                    VStack {
                        HStack {
                            Spacer()
                            BlueprintCustomizePopover(model: model, target: ct,
                                                      onClose: { model.blueprintCustomizeTarget = nil })
                                .padding(.top, 52).padding(.trailing, 14)
                        }
                        Spacer()
                    }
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
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.boardFrame = $0 }   // Center & Fit measures it
            .onExitCommand { model.clearAllInteraction() }   // Esc cancels wiring, popovers, and selection regardless of focus
            .frame(minWidth: 480, minHeight: 400)
            .layoutPriority(1)   // spare width goes to the BOARD: without this the HStack grew the right
                                 // panel to its 560 max and opened the 3-D world as a portrait porthole
            .animation(.easeInOut(duration: 0.2), value: editTarget)
            .onChange(of: model.shapeEditMode) { _, on in if !on { editTarget = nil } }   // toolbar Edit off → close the editor popover
            .onChange(of: model.blueprintPinRequest) { _, req in   // the dock added a part / the list opened one: pin its card
                guard let id = req else { return }
                model.blueprintPinRequest = nil
                model.blueprintEditingEdge = nil
                pinBase(id)
            }
            .onChange(of: model.blueprintWiringFrom) { _, from in
                if from != nil {
                    pinnedPlate = nil; hoveredBase = nil; pinnedFile = nil
                } else {
                    model.boardPointerPoint = nil
                }
            }
            .animation(.easeInOut(duration: 0.25), value: model.buildProgress)

            if model.inspectorVisible { RightPanel(model: model) }
        }
        // Verbinal's bottom activity bar: what the app is doing, what went wrong — and "N assistants" beside it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ActivityStatusBar()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.activityBarFrame = $0 }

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

    // The single card: appears (fading in) once the cursor is still on a box for Self.cardShowDelay, then sticks —
    // anchored to that box — interactive (spray) with a close button, until the cursor is away from
    // both box and card for 350ms, or you close it. It does NOT chase the cursor box-to-box.
    /// The base-island info card, ANCHORED IN 3-D: it floats above its island and TRACKS it as the camera
    /// orbits (re-projected from the live camera on each camera tick), always straight to the person so its text is
    /// sharp, and joined to the island by a glowing projection tether. Shows on hover (transient) and pins on
    /// click (`pinnedPlate`, sticky + closable). Camera + render proxy are on the model → no viewport plumbing.
    @ViewBuilder private var baseCard: some View {
        // NO popover while a plate is being DRAGGED (livePlateDragCenter is set during the move + rebuild window)
        // — a clean view while moving. The card returns (pinned, or on hover after the shared dwell) once the
        // move settles and applyBuiltBoard clears livePlateDragCenter.
        // ONE popover at a time: a pinned FILE card suppresses the transient island hover card too.
        if model.livePlateDragCenter == nil, let id = pinnedPlate ?? (livePinnedFile == nil ? hoveredBase : nil) {
            let pinned = (pinnedPlate == id)
            // A blueprint part's slab: its own card — what to build, its contracts, its role, its PSL, its gaps.
            if let node = BlueprintProjection.nodeID(ofSlab: id), let n = model.blueprint?.node(node) {
                anchoredCard(id: id, tint: Color(hex: model.shapeCatalog[n.shapeID]?.color ?? ""), pinned: pinned) {
                    BlueprintCard(model: model, nodeID: node, pinned: pinned)
                        .pointableArea("board.blueprintCard", label: "Blueprint part: \(n.name)")
                }
            } else
            // D2: ONE card for every island, base or slab — its summary, and the pinned card edits it.
            if let s = model.cachedIslandSummary(id) {
                anchoredCard(id: id, tint: s.kind == "slab" ? s.color.swiftColor : (s.hub ? .holoAmber : .holoCyan), pinned: pinned) {
                    IslandCard(model: model, key: id, pinned: pinned, onJump: pinBase,
                               footer: pinned ? AnyView(VStack(alignment: .leading, spacing: 6) { IslandTransformFields(model: model, key: id); IslandRuleBreaks(model: model, key: id) }) : nil)
                        .equatable()   // a camera tick re-places the card; its content re-renders only on its own data
                        .pointableArea("board.islandCard", label: "Island card: \(s.name)")
                }
            }
        }
    }

    /// `pinnedFile` only while the file still exists in the repo — a watcher delete/rename must not leave
    /// a ghost pin invisibly suppressing every hover card (the anchored card itself already vanishes,
    /// because its focusPoint stops resolving).
    private var livePinnedFile: String? {
        guard let p = pinnedFile else { return nil }
        return model.fileEntry(p) != nil ? p : nil   // O(1): was a scan of every file, on every render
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
            // Re-placed when the CAMERA moves (its clock ticks at up to 60 Hz while it moves, never at rest) — not every
            // display frame: a `TimelineView(.animation)` here re-ran the card's whole body 60–120 times a second with
            // the camera still (+10–19 points of CPU with one card up; optimization plan F9).
            CameraTickHost(clock: model.cameraClock) {
                if let anchor = plateScreenPoint(id, in: geo.size) {
                    let room = cardRoom(geo, island: id)
                    PlacedCard(anchor: anchor, viewport: geo.size, bounds: room.bounds, chrome: room.chrome, own: room.own,
                               avoid: room.islands, roomHeight: room.height, tether: tint) {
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

    /// Where a floating card may go (QA4-04, A1/A4): the board less a margin and anything at its bottom edge that isn't
    /// board (the activity bar); the board's own controls at their real frames — the status column, the key, the
    /// walk-through bar, the minimap — never to be covered; the island the card is about; and every other island,
    /// projected at its OWN height range (its plate up to its tallest building), not at the ground.
    private func cardRoom(_ geo: GeometryProxy, island: String?)
        -> (bounds: CGRect, chrome: [CGRect], own: CGRect?, islands: [CGRect], height: CGFloat?) {
        let size = geo.size
        let room = model.boardRoom(origin: geo.frame(in: .global).origin, size: size)   // shared with Center & Fit
        let bounds = room?.bounds ?? CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 10)
        let chrome = room?.chrome ?? []
        var islands: [CGRect] = [], own: CGRect?
        if let cam = model.boardCamera, size.width > 0, size.height > 0 {
            let vp = cam.viewProjection(aspect: Float(size.width / size.height))
            let reaches = model.islandReaches(), hidden = model.hiddenIslandsForBuild
            for (key, g) in model.islandGeometry() where !hidden.contains(key) {
                let lo = g.center.y - BoardScene.plateThickness, hi = g.center.y + max(reaches[key]?.above ?? 0, 1)
                var mn = CGPoint(x: CGFloat.greatestFiniteMagnitude, y: .greatestFiniteMagnitude)
                var mx = CGPoint(x: -CGFloat.greatestFiniteMagnitude, y: -.greatestFiniteMagnitude), n = 0
                for y in [lo, hi] {
                    for c in [SIMD3<Float>(g.minX, y, g.minZ), SIMD3<Float>(g.maxX, y, g.minZ),
                              SIMD3<Float>(g.minX, y, g.maxZ), SIMD3<Float>(g.maxX, y, g.maxZ)] {
                        guard let p = projectWorldToScreen(c, viewProjection: vp, screenSize: size) else { continue }
                        mn = CGPoint(x: min(mn.x, p.x), y: min(mn.y, p.y)); mx = CGPoint(x: max(mx.x, p.x), y: max(mx.y, p.y)); n += 1
                    }
                }
                guard n >= 4, mx.x > mn.x, mx.y > mn.y else { continue }
                // Reserve room beside and beneath the island's own rim so the card doesn't cover its centered floating pill.
                let isOwn = (key == island)
                let padX: CGFloat = isOwn ? 32 : 0
                let padBottom: CGFloat = isOwn ? 30 : 0
                let r = CGRect(x: mn.x - padX, y: mn.y, width: (mx.x - mn.x) + padX * 2, height: (mx.y - mn.y) + padBottom)
                if isOwn { own = r } else { islands.append(r) }
            }
        }
        // The tallest a card may be: the free band between the chrome along the top and along the bottom (a card taller
        // than that can sit nowhere without covering the bar or the pills; its lower part scrolls instead).
        let height = room.map { AppModel.framingRect($0).height }
        return (bounds, chrome, own, islands, height)
    }

    private var closeButton: some View {
        Button { withAnimation(.easeIn(duration: 0.15)) { pinnedPlate = nil; hoveredBase = nil; pinnedFile = nil } } label: {
            Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).padding(5)
        }
        .buttonStyle(.plain).help("Unpin")
    }

    /// Screen point (board-view space) of a base island's centre, projected through the live camera — drives
    /// the card's anchor so it follows the island during orbit/zoom. nil if the board/camera isn't ready.
    private func plateScreenPoint(_ id: String, in size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, let cam = model.boardCamera else { return nil }
        // While THIS island is being dragged, anchor to the LIVE dragged centre so the card + tether track it in
        // real time; otherwise the static build position (focusPoint).
        let live = (id == model.activePlateModule) ? model.livePlateDragCenter : nil
        // The board's own island centres first: a scan of every pick, every frame, for an exploded island (no slab pick
        // to stop at) cost most of the main actor on Chromium.
        guard let world = live ?? model.drawnBoardGeometry?.centers[id].map({ SIMD3($0.x, $0.y - 1.5, $0.z) })
                ?? model.boardRenderProxy?.focusPoint(forID: id) else { return nil }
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
                let room = cardRoom(geo, island: nil)
                PlacedCard(anchor: hoverPoint, viewport: geo.size, bounds: room.bounds, chrome: room.chrome,
                           avoid: room.islands, roomHeight: room.height) {   // placed clear of the shape, islands + chrome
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
        case .cluster(_, let path, let count, let loc, let role, let canSubdivide):
            InfoCard.forCluster(path: path, fileCount: count, loc: loc, role: role, canSubdivide: canSubdivide)
        case .district(_, let path, let files):
            InfoCard.forDistrict(path: path, files: files, focused: model.focusPath.last?.path == path,
                                 dissected: model.focusPath.contains { $0.path == path && $0.dissected })
        case .base:
            EmptyView()   // base islands use the 3-D-anchored, island-tracking `baseCard` overlay, not a cursor card
        }
    }

    // Slim build-progress bar (load → analyze → compose); fades out as the board assembles in.
    /// The build's progress, bottom centre. With the blueprint dock on the board (in the Code view, the Blueprint · Both ·
    /// Code picker) it stands in the dock's own stack instead (`dockBuildProgress`), right above it on the same centre
    /// line — the dock is centred between the minimap and the bottom-right panel, not on the board, so a bar centred on
    /// the board sat off to one side of it.
    /// ONE bottom-centre column: the work in progress ABOVE the first-run control hints, which stay put (the user,
    /// 2026-12-09: "loading indicator… on top of the fixed not changing navigation panel"). They were two overlays pinned
    /// to the same spot, so a load during the first run printed "Composing board · 100%" through the hints. The board
    /// view draws under the activity bar (it ignores the bottom safe area), so this layer reaches the window's bottom
    /// edge: the column is lifted by the bar's height and a gap — before, the progress sank under the bar. Its frame is
    /// chrome: a floating card keeps clear of it (`boardRoom`).
    @ViewBuilder private var bottomNotices: some View {
        let hints = model.repo != nil && !model.controlHintsSeen && !model.lensActive && model.codeFlow == nil && model.blueprint == nil
        let progress = dockShown ? nil : model.buildProgress
        if hints || progress != nil {
            VStack(spacing: 8) {
                if let bp = progress { buildProgressCapsule(bp).transition(.opacity).allowsHitTesting(false) }
                if hints { ControlHintsChip(model: model) }   // first-run only (X → never again)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.bottomNoticesFrame = $0 }
            .onDisappear { model.bottomNoticesFrame = nil }
            .padding(.bottom, Self.noticesGap + (model.activityBarFrame?.height ?? 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
    private static let noticesGap: CGFloat = 12
    private var dockShown: Bool { model.blueprint != nil && model.codeFlow == nil }
    @ViewBuilder private var dockBuildProgress: some View {
        if let bp = model.buildProgress {
            buildProgressCapsule(bp).transition(.opacity).allowsHitTesting(false)
        }
    }
    private func buildProgressCapsule(_ bp: AppModel.BuildProgress) -> some View {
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
                .contentTransition(.identity)   // a new phase replaces the words; a cross-fade overprinted two of them
                .transaction { $0.animation = nil }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.black.opacity(0.5), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
    }

    private func progressLabel(_ bp: AppModel.BuildProgress) -> String {
        if let subject = bp.subject { return "\(bp.phase.rawValue) \(subject) · \(Int((bp.fraction * 100).rounded()))%" }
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
            // First run: the way to an assistant is on the first screen too (Verbinal's "Set up the AI assistant").
            Button { AgentSetupWindow.shared.show() } label: {
                Label { Text("Set up an AI assistant…") } icon: { AgentIcon.image }
            }
            .buttonStyle(.link)
            .pointable("empty.setupAssistant", opens: "Connect an AI Agent")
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

