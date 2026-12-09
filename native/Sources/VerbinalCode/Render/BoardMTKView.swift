import MetalKit
import AppKit
import simd

// Translates AppKit input into camera moves, click-picks, and hover probes. A press that
// doesn't drag is a click → pick. Mouse movement (via a tracking area) drives hover cards.
final class BoardMTKView: MTKView {
    let camera: Camera
    var onPickRay: ((SIMD3<Float>, SIMD3<Float>, Bool, Int) -> Void)?   // origin, dir, additive, clickCount
    /// Hover ray → returns true when what's under the cursor is grabbable (drives open-hand cursor in ONE raycast!).
    var onHoverRay: ((SIMD3<Float>, SIMD3<Float>, CGSize) -> Bool)?
    var onHoverExit: (() -> Void)?
    private var lastHoverProbeTime: CFTimeInterval = 0
    var onCameraMove: (() -> Void)?   // any orbit/pan/zoom/reset — hide hover cards while moving
    var moveMode = false              // drag relocates the active group instead of orbiting the camera
    weak var editing: BoardEditing?   // the Edit menu's undo / redo / select all / copy / delete (C1)
    // C6 — building in 3-D by hand.
    var onRaiseDrag: ((Float, Bool) -> Void)?                       // ⇧-drag with the Move tool: height change, committed on release
    var onToggleIsland: ((String) -> Void)?                         // ⇧-click a plate with the Move tool: into / out of the hand
    var onNudge: ((IslandHands.Arrow, Bool, Bool) -> Void)?         // arrow keys with the Move tool (⇧ ten, ⌥↑↓ height)
    var pointsPerUnitUp: (() -> Float?)?                            // screen points per world unit of height at the island
    private(set) var dragModifiers: NSEvent.ModifierFlags = []      // held during the drag: ⌘ turns snapping off
    var snapOn: Bool { !dragModifiers.contains(.command) }
    private var raiseStart: NSPoint?
    private var raiseScale: Float = 10
    private var raiseIsland: String?
    var rotateMode = false            // drag SPINS the active plate instead of orbiting (the Rotate button)
    var hasActiveGroup = false
    var onMoveDrag: ((Float, Float, Bool) -> Void)?   // total dx, dz (world XZ), committed-on-release
    var onRotateDrag: ((simd_quatf, Bool) -> Void)?   // total tumble (world quaternion) for the active plate, committed-on-release
    var onMarquee: ((CGRect, Bool, Bool) -> Void)?    // rect (top-left origin), committed-on-release, additive (⇧/⌘ = add; else replace)
    var resizeMode = false                            // drag a slab's edge → its zone radius (the Resize button)
    var moveFilesMode = false                         // the "Move files" toggle: drag SELECTED FILES between islands (the slab itself can't be dragged here)
    var slabCenter: SIMD2<Float>?                     // active slab's zone centre (world XZ) — resize = cursor's distance from it
    var onResizeDrag: ((Float, Bool) -> Void)?        // new radius (world), committed-on-release

    // File-drag (RTS "move selected files to a plate"): a plain drag that STARTS on an already-selected glyph
    // picks the selection up and drops it on the island under the cursor. Orbit only changes when you grab a
    // selection — drag empty space or an unselected glyph still orbits.
    var armsFileDrag: ((SIMD3<Float>, SIMD3<Float>) -> Bool)?   // ray → should this press grab the selection? (selected glyph, or an island holding it)
    var onFileDragBegin: (() -> Void)?
    var onFileDragMove: ((Float, Float) -> Void)?                   // total dx, dz (world XZ) from drag-start
    var onFileDrop: ((SIMD3<Float>, SIMD3<Float>) -> Void)?         // release ray → resolve target island + commit/cancel
    // Slab-move: a plain drag STARTING on a slab's plate relocates the whole island (no mode toggle). Reuses the
    // plate-move pipeline (onGrabSlab makes it the active plate; the drag drives onMoveDrag → setSlabCenter).
    var islandPlateUnder: ((SIMD3<Float>, SIMD3<Float>) -> String?)?   // ray → the island id (base or slab) whose plate is under it, or nil
    var islandCenterUnder: ((SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float>?)?   // ray → the 3-D centre of the island under it (plate OR any glyph on it) — the ⌃-drag inspect-orbit pivot
    var onGrabSlab: ((String) -> Void)?                             // make that island the active plate before the move
    var onEscape: (() -> Void)?                                     // Esc → clear selection + active plate + tool modes
    var onBack: (() -> Bool)?                                       // B → step out of a focus, else the camera's back
    var onReturn: (() -> Bool)?                                     // Return → go one level in (dissect the focused island)
    var onMoveCancel: (() -> Void)?                                 // a live plate/slab move ended without a commit (Esc, or release over the sky) → tear the preview down
    var onMoveCommand: ((SIMD3<Float>, SIMD3<Float>) -> Bool)?      // RIGHT-CLICK a destination island with files selected → move them there (RTS command); true = consumed (skip menu)
    var onFrameView: (() -> Void)?                                  // F key → frame the current selection (or the home framing if nothing's selected)
    var cursorHint: ((SIMD3<Float>, SIMD3<Float>) -> Bool)?         // ray → is what's under the cursor GRABBABLE (draggable plate / selected glyph)? drives the open-hand cursor

    private var didDrag = false
    private var resizing = false
    private var moveStartGround: SIMD3<Float>?
    private var lastResizeRadius: Float?   // last on-ground radius during a resize drag — committed if the release lands over the sky
    private var rotateStart: NSPoint?                // drag origin for a plate tumble (rotate mode, or ⌥ in move mode); vertical drag drives pitch
    private var marqueeStart: NSPoint?
    private var marqueeAdditive = false              // ⇧/⌘ held at marquee-start → add to the selection; else replace
    private var pressOrigin: NSPoint?                // mouse-down point; a drag only "counts" past dragThreshold (keeps clicks/double-clicks robust)
    private static let dragThreshold: CGFloat = 4    // points of movement before a press becomes a drag vs a click
    private var fileDragArmed = false                // press hit a selected glyph; a drag past the threshold moves it
    private var fileDragging = false                 // file-drag is live (past the threshold)
    private var fileDragStart: (ground: SIMD3<Float>, point: NSPoint)?
    private var slabMoving = false                   // press hit a slab plate; a drag relocates the slab (click selects)
    // Flick inertia: orbit/pan drags keep a low-passed velocity; a release while STILL MOVING coasts the
    // camera (Camera.flickOrbit/flickPan). A drag-stop-hold-release must NOT coast (the recency gate).
    private enum CoastKind { case orbit, pan }
    private var dragVel = SIMD2<Float>.zero          // points/second, low-passed over the last few events
    private var dragVelKind: CoastKind?
    private var lastDragStamp: TimeInterval = 0
    private static let fileDragThreshold: CGFloat = 4         // points before a press-on-selection becomes a move (vs a click)
    private static let rotateRadiansPerPoint: Float = 0.012   // ~full-window horizontal drag ≈ a half-turn

    init(frame: CGRect, device: MTLDevice, camera: Camera) {
        self.camera = camera
        super.init(frame: frame, device: device)
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for ta in trackingAreas { removeTrackingArea(ta) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    // Build a world-space ray from a view-space point (origin bottom-left, y up).
    private func worldRay(at p: NSPoint) -> (SIMD3<Float>, SIMD3<Float>)? {
        let b = bounds
        guard b.width > 0, b.height > 0 else { return nil }
        let ndcX = Float(p.x / b.width) * 2 - 1
        let ndcY = Float(p.y / b.height) * 2 - 1
        let inv = camera.viewProjection(aspect: Float(b.width / b.height)).inverse
        let near = unproject(SIMD3<Float>(ndcX, ndcY, 0), inv)
        let far = unproject(SIMD3<Float>(ndcX, ndcY, 1), inv)
        return (near, simd_normalize(far - near))
    }

    // World point under a view point on the ground plane (y=0) — drives dragging a group across the board.
    private func groundPoint(at p: NSPoint) -> SIMD3<Float>? {
        guard let (o, d) = worldRay(at: p), abs(d.y) > 1e-4 else { return nil }
        let t = -o.y / d.y
        guard t > 0 else { return nil }
        return o + d * t
    }

    // Total tumble (world-space quaternion) for a drag from `start` to `p`. Horizontal → yaw about world up
    // (turntable); vertical → pitch about the CAMERA's right axis (tip toward/away, intuitive at any orbit);
    // ⇧ switches horizontal to roll about the view axis — together they reach any orientation (full 360, all
    // axes). It's a TOTAL from drag-start (not incremental), so re-evaluating each event is idempotent and
    // the commit composes `delta·old` exactly (quaternion), with no pop.
    private func rotationDelta(from start: NSPoint, to p: NSPoint, roll: Bool) -> simd_quatf {
        let k = Self.rotateRadiansPerPoint
        let worldUp = SIMD3<Float>(0, 1, 0)
        let fwd = simd_normalize(camera.target - camera.eye)
        let cross = simd_cross(fwd, worldUp)
        let right = simd_length(cross) > 1e-4 ? simd_normalize(cross) : SIMD3<Float>(1, 0, 0)   // looking straight down → fall back
        if roll { return simd_quatf(angle: Float(p.x - start.x) * k, axis: fwd) }
        let yaw   = simd_quatf(angle: Float(p.x - start.x) * k, axis: worldUp)
        let pitch = simd_quatf(angle: Float(p.y - start.y) * k, axis: right)
        return simd_normalize(yaw * pitch)
    }

    /// What a mouse-down arms, decided PURELY from the input context (the active tool modes, the modifiers, and
    /// what's under the cursor). Extracted from `mouseDown` so the precedence is exhaustively unit-testable —
    /// the gesture dispatch is exactly where the drag-arm bug hid. The model (first match wins):
    ///   resize-slab ▸ plate transform (move/rotate mode) ▸ ⌥ PAN ▸ ⇧/⌘ marquee ▸ MOVE-FILES (selected FILE → file-drag)
    ///   ▸ drag an island PLATE → MOVE-SLAB (relocate it) ▸ PLAIN drag = ORBIT (3-D 360° scene rotation).
    /// Plain left-drag rotates the scene (the natural 3-D nav); box-select is ⇧/⌘-drag; pan is ⌥-/right-/middle-drag.
    /// Drag a slab's plate to move the island; flip MOVE-FILES on to drag selected FILES between islands. No function drag.
    enum PressIntent: Equatable { case resizeSlab, tumblePlate, movePlate, raisePlate, moveSlab, marquee, fileDrag, orbit }
    nonisolated static func pressIntent(resizeMode: Bool, moveMode: Bool, rotateMode: Bool, moveFilesMode: Bool,
                                        hasActiveGroup: Bool, hasSlabCenter: Bool, shift: Bool, option: Bool,
                                        control: Bool = false, raise: Bool = false,
                                        onSlabPlate: Bool, hitSelectedFile: Bool) -> PressIntent {
        if resizeMode && hasActiveGroup && hasSlabCenter { return .resizeSlab }   // drag the active slab's edge → resize
        if (moveMode || rotateMode) && hasActiveGroup {                           // a plate is armed for transform…
            if rotateMode || option { return .tumblePlate }                       // …rotate mode / ⌥ tumbles it
            return raise ? .raisePlate : .movePlate                              // …⇧ raises it (C6: up the screen = up); else moves
        }
        if control { return .orbit }                                             // ⌃-drag = INSPECT: orbit around the island under the cursor (wins over move-slab/file-drag — a plate press must not relocate it)
        if option { return .orbit }                                              // ⌥-drag = camera PAN (resolved in the mouseDragged fallback)
        if shift { return .marquee }                                             // ⇧/⌘-drag = box-select (additive)
        if moveFilesMode {                                                        // MOVE-FILES: drag a selected FILE moves it; anything else just orbits
            return hitSelectedFile ? .fileDrag : .orbit
        }
        // Grabbing a SELECTED file moves it in ANY mode — and it wins over the plate under it. The old
        // ladder sent this press to .moveSlab, so "moving a file" dragged the whole island away (the tiny
        // glyph is nearly impossible to hit exactly; `hitSelectedFile` is deliberately forgiving — see
        // ScenePicker.rayHitsAny). A press on a BARE plate (no selected glyph near) still relocates it.
        if hitSelectedFile { return .fileDrag }
        if onSlabPlate { return .moveSlab }                                      // drag an island's PLATE → relocate it
        return .orbit                                                            // PLAIN left-drag = ORBIT the scene (3-D 360° rotation)
    }

    // MARK: flick velocity — fed by the orbit/pan drag paths, consumed on release
    private func trackFlick(_ event: NSEvent, dx: Float, dy: Float, kind: CoastKind) {
        let gap = event.timestamp - lastDragStamp
        if dragVelKind != kind || gap > 0.1 { dragVel = .zero }              // a stall or a kind switch restarts the estimate
        let inst = SIMD2<Float>(dx, dy) / Float(max(gap, 1.0 / 240.0))
        dragVel = dragVel * 0.65 + inst * 0.35                               // low-pass: read the last few events, not one jittery delta
        dragVelKind = kind
        lastDragStamp = event.timestamp
    }
    private func releaseFlick(_ event: NSEvent) {
        defer { dragVelKind = nil; dragVel = .zero }
        guard let kind = dragVelKind, event.timestamp - lastDragStamp < 0.06 else { return }   // hand had stopped → no coast
        switch kind {
        case .orbit: camera.flickOrbit(dragVel)
        case .pan:   camera.flickPan(dragVel)
        }
    }

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        resizing = false; moveStartGround = nil; rotateStart = nil; marqueeStart = nil
        fileDragArmed = false; fileDragging = false; fileDragStart = nil; slabMoving = false
        dragVelKind = nil; dragVel = .zero
        camera.cancelCoast()   // grabbing the world stops a live coast dead (never fight the hand)
        let p = convert(event.locationInWindow, from: nil)
        pressOrigin = p
        // Resolve what's under the cursor up front (one CPU ray test — negligible on a press): a slab PLATE
        // (→ relocate the island) and/or a selected GLYPH (→ move files). The intent picks which wins.
        var hitSelFile = false; var slabID: String?
        if let (o, d) = worldRay(at: p) { slabID = islandPlateUnder?(o, d) ?? nil; hitSelFile = armsFileDrag?(o, d) == true }
        let control = event.modifierFlags.contains(.control)
        dragModifiers = event.modifierFlags
        let raise = event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.command)
        switch Self.pressIntent(resizeMode: resizeMode, moveMode: moveMode, rotateMode: rotateMode, moveFilesMode: moveFilesMode,
                                hasActiveGroup: hasActiveGroup, hasSlabCenter: slabCenter != nil,
                                shift: event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command),
                                option: event.modifierFlags.contains(.option),
                                control: control, raise: raise,
                                onSlabPlate: slabID != nil, hitSelectedFile: hitSelFile) {
        case .resizeSlab:  resizing = true                                   // a drag grows/shrinks the active slab's zone
        case .tumblePlate: rotateStart = p                                   // whole start point — vertical drag drives pitch
        case .movePlate:   moveStartGround = groundPoint(at: p)              // relocate the active plate live
        case .raisePlate:  raiseStart = p; raiseScale = pointsPerUnitUp?() ?? 10; raiseIsland = slabID   // a click instead adds it to the hand
        case .moveSlab:    if let id = slabID { onGrabSlab?(id); slabMoving = true; moveStartGround = groundPoint(at: p) }
        case .marquee:     marqueeStart = p                                  // box-select; ⇧/⌘ adds, plain replaces
                           marqueeAdditive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        case .fileDrag:    if let g = groundPoint(at: p) { fileDragArmed = true; fileDragStart = (g, p) }
        case .orbit:
            // ⌃ = INSPECT the island under the cursor: pivot on its exact 3-D centre (forced — however far),
            // so yaw circles it and tilt tips over it, showing its files/functions from every side. Plain
            // orbit pivots on the spot grabbed; sky / far press → classic centre orbit.
            if control, let (o, d) = worldRay(at: p), let c = islandCenterUnder?(o, d) {
                camera.beginOrbit(pivot: c, force: true)
            } else {
                camera.beginOrbit(pivot: groundPoint(at: p))
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !didDrag {   // ignore sub-threshold jitter so a click / double-click isn't stolen by a 1px "drag"
            guard let o = pressOrigin, abs(p.x - o.x) + abs(p.y - o.y) >= Self.dragThreshold else { return }
            didDrag = true
        }
        onCameraMove?()   // ANY drag (orbit/pan/plate-move/spin/marquee) hides hover popovers — the early
                          // returns below otherwise leave a card pinned to a now-moving box.
        dragModifiers = event.modifierFlags
        // ⇧-drag with the Move tool: the island rises as the hand goes up the screen — at its own depth, one point of
        // drag is the screen size of a unit of height there, so the plate stays under the cursor (Norman: mapping).
        if let start = raiseStart {
            onRaiseDrag?(Float(p.y - start.y) / max(raiseScale, 0.01), false); return
        }
        // Resize mode: a slab's zone radius follows the cursor's distance from the zone centre (drag the edge).
        if resizing, let c = slabCenter, let now = groundPoint(at: p) {
            let r = simd_distance(SIMD2<Float>(now.x, now.z), c)
            lastResizeRadius = r
            onResizeDrag?(r, false); return
        }
        // Rotate mode, or move mode + ⌥: TUMBLE the active plate live — horizontal=yaw, vertical=pitch, ⇧=roll
        // (committed on release; no per-frame board rebuild while dragging).
        if (moveMode || rotateMode), hasActiveGroup, let start = rotateStart {
            onRotateDrag?(rotationDelta(from: start, to: p, roll: event.modifierFlags.contains(.shift)), false); return
        }
        // Move mode + active group: relocate it (live preview) instead of orbiting.
        if moveMode, hasActiveGroup, let start = moveStartGround, let now = groundPoint(at: p) {
            onMoveDrag?(now.x - start.x, now.z - start.z, false); return
        }
        // Slab-move: a plain drag on a slab's plate relocates the whole island — same live pipeline, no toggle.
        if slabMoving, let start = moveStartGround, let now = groundPoint(at: p) {
            NSCursor.closedHand.set()
            onMoveDrag?(now.x - start.x, now.z - start.z, false); return
        }
        if let start = marqueeStart { onMarquee?(marqueeRect(start, p), false, marqueeAdditive); return }   // live marquee
        // File-drag: a press on a selected glyph that moves past the threshold lifts the selection and glides it
        // under the cursor (the actual move + repack happens on drop).
        if fileDragArmed, let start = fileDragStart {
            if !fileDragging {
                guard abs(p.x - start.point.x) + abs(p.y - start.point.y) >= Self.fileDragThreshold else { return }
                fileDragging = true; onFileDragBegin?()
            }
            NSCursor.closedHand.set()
            if let now = groundPoint(at: p) { onFileDragMove?(now.x - start.ground.x, now.z - start.ground.z) }
            return
        }
        // Fallback: the press armed nothing (.orbit) — PLAIN left-drag ORBITS the scene (3-D rotation); ⌥-drag
        // PANS (pan is also on right-drag + middle-drag + WASD).
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        if event.modifierFlags.contains(.option) {
            camera.pan(dx: dx, dy: dy); trackFlick(event, dx: dx, dy: dy, kind: .pan)
        } else {
            camera.orbit(dx: dx, dy: dy); trackFlick(event, dx: dx, dy: dy, kind: .orbit)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let start = raiseStart {
            raiseStart = nil
            if didDrag { onRaiseDrag?(Float(p.y - start.y) / max(raiseScale, 0.01), true) }   // commit the height
            else if let id = raiseIsland { onToggleIsland?(id) }                                // ⇧-click: in or out of the hand
            raiseIsland = nil; return
        }
        if resizing {
            resizing = false
            if didDrag, let c = slabCenter, let now = groundPoint(at: p) {
                onResizeDrag?(simd_distance(SIMD2<Float>(now.x, now.z), c), true)   // commit the new radius
            } else if didDrag, let r = lastResizeRadius {
                onResizeDrag?(r, true)   // released over the sky → commit the last valid radius, not drop the drag
            }
            lastResizeRadius = nil; moveStartGround = nil; rotateStart = nil; marqueeStart = nil; return
        }
        if slabMoving {
            slabMoving = false
            if didDrag, let start = moveStartGround, let now = groundPoint(at: p) {
                onMoveDrag?(now.x - start.x, now.z - start.z, true)        // commit the slab relocation
            } else if didDrag {
                onMoveCancel?()                                            // dragged but released over the sky → no commit possible; restore
            } else if let (o, d) = worldRay(at: p) {                      // a click (no drag) just selects the slab
                onPickRay?(o, d, event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command), event.clickCount)
            }
            moveStartGround = nil; return
        }
        if fileDragArmed {
            let wasDragging = fileDragging
            fileDragArmed = false; fileDragging = false; fileDragStart = nil
            if let (o, d) = worldRay(at: p) {
                if wasDragging { onFileDrop?(o, d) }                                  // drop → resolve target + commit/cancel
                else { let add = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
                       onPickRay?(o, d, add, event.clickCount) }                     // armed but no drag = a click on the glyph
            }
            return
        }
        if (moveMode || rotateMode), hasActiveGroup, didDrag, let start = rotateStart {
            onRotateDrag?(rotationDelta(from: start, to: p, roll: event.modifierFlags.contains(.shift)), true)   // commit the tumble
            rotateStart = nil; moveStartGround = nil; marqueeStart = nil; return
        }
        if moveMode, hasActiveGroup, didDrag, let start = moveStartGround {
            if let now = groundPoint(at: p) {
                onMoveDrag?(now.x - start.x, now.z - start.z, true)    // commit the move
            } else {
                onMoveCancel?()                                        // released over the sky → restore, don't strand the preview
            }
            moveStartGround = nil; rotateStart = nil; marqueeStart = nil; return
        }
        if let start = marqueeStart {
            marqueeStart = nil
            if didDrag { onMarquee?(marqueeRect(start, p), true, marqueeAdditive); return }   // commit the box-select
            // no drag → it was a click; fall through to the pick (single-select / clear)
        }
        moveStartGround = nil
        if didDrag { releaseFlick(event); return }   // a plain orbit/pan drag ended → coast if the hand was still moving
        guard let handler = onPickRay else { return }
        let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if let (o, d) = worldRay(at: p) { handler(o, d, additive, event.clickCount) }   // 1 = select, 2 = open code
    }

    // Two view points (origin bottom-left, y up) → a normalized rect in top-left / y-down coords (the
    // SwiftUI overlay + screen-projection space), for the marquee rectangle and the area-select hit test.
    private func marqueeRect(_ a: NSPoint, _ b: NSPoint) -> CGRect {
        let h = bounds.height, ay = h - a.y, by = h - b.y
        return CGRect(x: min(a.x, b.x), y: min(ay, by), width: abs(a.x - b.x), height: abs(ay - by))
    }

    override func mouseMoved(with event: NSEvent) {
        let now = CACurrentMediaTime()
        guard now - lastHoverProbeTime >= (1.0 / 60.0) else { return }
        lastHoverProbeTime = now
        let p = convert(event.locationInWindow, from: nil)
        guard let (o, d) = worldRay(at: p) else { return }
        let grabbable = onHoverRay?(o, d, bounds.size) ?? (cursorHint?(o, d) ?? false)
        (grabbable ? NSCursor.openHand : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        onHoverExit?()
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        camera.zoom(Float(event.scrollingDeltaY), towardCursor: groundPoint(at: p))   // zoom toward the cursor's world point
        onCameraMove?()
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        camera.zoom(Float(event.magnification) * 100, towardCursor: groundPoint(at: p))
        onCameraMove?()
    }

    // Middle button: drag pans the map (RTS MMB-pan), alongside right-drag.
    override func otherMouseDown(with event: NSEvent) {
        dragVelKind = nil; dragVel = .zero
        camera.cancelCoast()
    }
    override func otherMouseDragged(with event: NSEvent) {
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        camera.pan(dx: dx, dy: dy); trackFlick(event, dx: dx, dy: dy, kind: .pan)
        onCameraMove?()
    }
    override func otherMouseUp(with event: NSEvent) { releaseFlick(event) }

    // Right button: a click pops the contextual menu; a drag pans (so both gestures coexist).
    var buildContextMenu: ((SIMD3<Float>, SIMD3<Float>) -> NSMenu?)?   // world ray → menu (built by the viewport)
    private var didRightDrag = false
    private var rightDownPoint: NSPoint?
    override func rightMouseDown(with event: NSEvent) {
        didRightDrag = false
        rightDownPoint = convert(event.locationInWindow, from: nil)
        dragVelKind = nil; dragVel = .zero
        camera.cancelCoast()
    }
    override func rightMouseDragged(with event: NSEvent) {
        // 4pt Manhattan deadzone: a right-CLICK with a pixel of hand jitter must still open the menu,
        // not register as a pan-drag that swallows it.
        if !didRightDrag, let start = rightDownPoint {
            let p = convert(event.locationInWindow, from: nil)
            if abs(p.x - start.x) + abs(p.y - start.y) < 4 { return }
            didRightDrag = true
        }
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        camera.pan(dx: dx, dy: dy); trackFlick(event, dx: dx, dy: dy, kind: .pan)
        onCameraMove?()
    }
    override func rightMouseUp(with event: NSEvent) {
        if didRightDrag { releaseFlick(event); return }           // a drag was a pan, not a click → maybe coast
        let p = convert(event.locationInWindow, from: nil)
        guard let (o, d) = worldRay(at: p) else { return }
        // RTS "right-click to command": with files selected, right-clicking a DIFFERENT island moves them there
        // (no pixel-precise drag). Consumed → no menu. Returns false (own island / empty / nothing selected) → menu.
        if onMoveCommand?(o, d) == true { return }
        if let menu = buildContextMenu?(o, d) { menu.popUp(positioning: nil, at: p, in: self) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {   // ⌫ / ⌦ — the standard Delete (C1)
            delete(nil); return
        }
        if event.keyCode == 36 || event.keyCode == 76, onReturn?() == true { return }   // Return: dissect the focused island
        if event.keyCode == 53 {   // Escape → cancel any in-progress gesture + clear all selection/mode state
            resizing = false; moveStartGround = nil; rotateStart = nil; marqueeStart = nil; raiseStart = nil; raiseIsland = nil
            fileDragArmed = false; fileDragging = false; fileDragStart = nil; slabMoving = false
            onMarquee?(.zero, true, false)   // clear a half-drawn marquee rect (rect == .zero → no selection change)
            onMoveCancel?()                  // a live plate/slab preview must be torn down, not left stuck
            onEscape?(); return
        }
        let panStep: Float = 20, turnStep: Float = 40
        // With the Move tool and an island in hand, arrows NUDGE it (as in Keynote and Freeform); otherwise they pan.
        if moveMode, hasActiveGroup, let arrow: IslandHands.Arrow = [123: .left, 124: .right, 125: .down, 126: .up][event.keyCode] {
            onNudge?(arrow, event.modifierFlags.contains(.shift), event.modifierFlags.contains(.option)); return
        }
        switch event.keyCode {   // arrow keys pan the map (RTS edge/keyboard nav)
        case 123: camera.pan(dx: +panStep, dy: 0); onCameraMove?(); return   // ←
        case 124: camera.pan(dx: -panStep, dy: 0); onCameraMove?(); return   // →
        case 125: camera.pan(dx: 0, dy: -panStep); onCameraMove?(); return   // ↓
        case 126: camera.pan(dx: 0, dy: +panStep); onCameraMove?(); return   // ↑
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case "p": camera.isOrthographic.toggle(); onCameraMove?()
        case "f": onFrameView?()                                             // frame the selection (or home if none)
        case "b": if onBack?() ?? camera.goBack(now: CACurrentMediaTime()) { onCameraMove?() }   // BACK — step out of a focus, else the camera spot before the last jump
        case "w": camera.pan(dx: 0, dy: +panStep); onCameraMove?()           // WASD pans the map
        case "s": camera.pan(dx: 0, dy: -panStep); onCameraMove?()
        case "a": camera.pan(dx: +panStep, dy: 0); onCameraMove?()
        case "d": camera.pan(dx: -panStep, dy: 0); onCameraMove?()
        case "q": camera.beginOrbit(pivot: nil); camera.orbit(dx: -turnStep, dy: 0); onCameraMove?()   // Q/E rotate about the VIEW CENTRE —
        case "e": camera.beginOrbit(pivot: nil); camera.orbit(dx: +turnStep, dy: 0); onCameraMove?()   // never a stale drag pivot (⌃-drag leaves one armed for its coast)
        case "=", "+": camera.zoom(+25); onCameraMove?()                     // keyboard dolly — rides the eased zoom
        case "-", "_": camera.zoom(-25); onCameraMove?()
        default:  super.keyDown(with: event)
        }
    }
}

// MARK: - the Mac's standard edit keys on the board (C1)

/// What the board's Edit menu does — the model's history, selection and slabs. A protocol so the view stays the view.
@MainActor protocol BoardEditing: AnyObject {
    var undoMenuTitle: String { get }
    var redoMenuTitle: String { get }
    var boardHistory: BoardHistory { get }
    @discardableResult func undoBoard() -> Bool
    @discardableResult func redoBoard() -> Bool
    func selectAllOnBoard()
    func boardSelectionText() -> String?
    var canDeleteOnBoard: Bool { get }
    func deleteOnBoard()
}

extension BoardMTKView: NSMenuItemValidation {
    /// ⌘Z / ⇧⌘Z while the board has focus walk the board's history; the menu names the step and who made it. ⌘A, ⌘C and
    /// Delete act on the board. Cut, Paste and Duplicate are not offered here: a key that seems to work but does
    /// nothing would be a false signifier, so those stay greyed out.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let e = editing else { return false }
        switch item.action {
        case #selector(undo(_:)): item.title = e.undoMenuTitle; return e.boardHistory.canUndo
        case #selector(redo(_:)): item.title = e.redoMenuTitle; return e.boardHistory.canRedo
        case #selector(selectAll(_:)): return true
        case #selector(copy(_:)): return e.boardSelectionText() != nil
        case #selector(delete(_:)): return e.canDeleteOnBoard
        case #selector(zoomIn(_:)), #selector(zoomOut(_:)): return true
        default: return false
        }
    }
    @objc func undo(_ sender: Any?) { if editing?.undoBoard() != true { NSSound.beep() } }
    @objc func redo(_ sender: Any?) { if editing?.redoBoard() != true { NSSound.beep() } }
    @objc override func selectAll(_ sender: Any?) { editing?.selectAllOnBoard() }
    @objc func copy(_ sender: Any?) {
        guard let text = editing?.boardSelectionText() else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc func delete(_ sender: Any?) {
        guard let e = editing, e.canDeleteOnBoard else { NSSound.beep(); return }   // the Mac's "can't do that here"
        e.deleteOnBoard()
    }
    @objc func zoomIn(_ sender: Any?) { camera.zoom(+25); onCameraMove?() }
    @objc func zoomOut(_ sender: Any?) { camera.zoom(-25); onCameraMove?() }
}

/// An NSMenuItem that runs a Swift closure when chosen (NSMenuItem's target/action is selector-based, so
/// the contextual-menu builder uses this to attach AppModel actions inline).
final class ClosureMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: () -> Void
    private let stateProvider: (() -> NSControl.StateValue)?
    /// `checked` sets a one-time checkmark; `state` re-reads it every time the menu opens (AppKit
    /// validates items against their target), so a toggle backed by live model state never goes stale.
    init(_ title: String, checked: Bool = false, state: (() -> NSControl.StateValue)? = nil,
         _ handler: @escaping () -> Void) {
        self.handler = handler
        self.stateProvider = state
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        self.target = self
        self.state = state?() ?? (checked ? .on : .off)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
    @objc private func fire() { handler() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let stateProvider { menuItem.state = stateProvider() }
        return true
    }
}
