import MetalKit
import AppKit
import simd

// Translates AppKit input into camera moves, click-picks, and hover probes. A press that
// doesn't drag is a click → pick. Mouse movement (via a tracking area) drives hover cards.
final class BoardMTKView: MTKView {
    let camera: Camera
    var onPickRay: ((SIMD3<Float>, SIMD3<Float>, Bool) -> Void)?   // origin, dir, additive (shift/cmd held)
    var onHoverRay: ((SIMD3<Float>, SIMD3<Float>, CGSize) -> Void)?
    var onHoverExit: (() -> Void)?
    var onCameraMove: (() -> Void)?   // any orbit/pan/zoom/reset — hide hover cards while moving
    var moveMode = false              // drag relocates the active group instead of orbiting the camera
    var hasActiveGroup = false
    var onMoveDrag: ((Float, Float, Bool) -> Void)?   // total dx, dz (world XZ), committed-on-release

    private var didDrag = false
    private var moveStartGround: SIMD3<Float>?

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

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        moveStartGround = (moveMode && hasActiveGroup) ? groundPoint(at: convert(event.locationInWindow, from: nil)) : nil
    }

    override func mouseDragged(with event: NSEvent) {
        didDrag = true
        // Move mode + an active group: drag relocates it (live preview) instead of orbiting.
        if moveMode, hasActiveGroup, let start = moveStartGround,
           let now = groundPoint(at: convert(event.locationInWindow, from: nil)) {
            onMoveDrag?(now.x - start.x, now.z - start.z, false)
            return
        }
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        if event.modifierFlags.contains(.option) {
            camera.pan(dx: dx, dy: dy)
        } else {
            camera.orbit(dx: dx, dy: dy)
        }
        onCameraMove?()
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        // Commit a Move-drag (the group snaps to where the preview cages landed).
        if moveMode, hasActiveGroup, didDrag, let start = moveStartGround, let now = groundPoint(at: p) {
            onMoveDrag?(now.x - start.x, now.z - start.z, true)
            moveStartGround = nil
            return
        }
        moveStartGround = nil
        guard !didDrag, let handler = onPickRay else { return }
        let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        if let (o, d) = worldRay(at: p) { handler(o, d, additive) }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let (o, d) = worldRay(at: p) { onHoverRay?(o, d, bounds.size) }
    }

    override func mouseExited(with event: NSEvent) {
        onHoverExit?()
    }

    override func scrollWheel(with event: NSEvent) {
        camera.zoom(Float(event.scrollingDeltaY))
        onCameraMove?()
    }

    override func magnify(with event: NSEvent) {
        camera.zoom(Float(event.magnification) * 100)
        onCameraMove?()
    }

    // Right-button drag pans the scene (rightMouseDown is a no-op stub so AppKit delivers the drag).
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {
        camera.pan(dx: Float(event.deltaX), dy: Float(event.deltaY))
        onCameraMove?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case "p": camera.isOrthographic.toggle(); onCameraMove?()
        case "f": camera.goHome(); onCameraMove?()   // reset to the home framing
        default:  super.keyDown(with: event)
        }
    }
}
