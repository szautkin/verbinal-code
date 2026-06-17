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

    private var didDrag = false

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

    override func mouseDown(with event: NSEvent) {
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        didDrag = true
        let dx = Float(event.deltaX), dy = Float(event.deltaY)
        if event.modifierFlags.contains(.option) {
            camera.pan(dx: dx, dy: dy)
        } else {
            camera.orbit(dx: dx, dy: dy)
        }
        onCameraMove?()
    }

    override func mouseUp(with event: NSEvent) {
        guard !didDrag, let handler = onPickRay else { return }
        let p = convert(event.locationInWindow, from: nil)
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
