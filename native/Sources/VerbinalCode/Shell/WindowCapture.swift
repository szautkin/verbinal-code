import AppKit

/// A window as the person sees it — titlebar, toolbar, panels — drawn by the app itself into an image, so it needs no
/// screen-recording permission (it can only ever show Verbinal Code's own windows). Verbinal's capture_view.
@MainActor
enum WindowCapture {
    /// The windows an assistant can ask for, by the name it uses.
    static func window(named name: String) -> NSWindow? {
        let visible = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && !($0 is NSPanel && $0.title.isEmpty) }
        switch name.lowercased() {
        case "", "main":
            return NSApp.mainWindow.flatMap { visible.contains($0) ? $0 : nil }
                ?? visible.first { $0.title.isEmpty || $0.title.hasPrefix("Verbinal") || $0.toolbar != nil && $0.title != "Settings" }
                ?? visible.first
        case "settings": return visible.first { $0.toolbarStyle == .preference } ?? visible.first { $0.title.contains("Settings") }
        default: return visible.first { $0.title.lowercased() == name.lowercased() }
        }
    }

    /// The window drawn into a PNG, at most `maxWidth` pixels wide. Nil when the window is not open.
    static func png(of window: NSWindow, maxWidth: Int = 1600) -> (data: Data, width: Int, height: Int)? {
        guard let frameView = window.contentView?.superview ?? window.contentView else { return nil }
        let bounds = frameView.bounds
        guard bounds.width > 0, bounds.height > 0, let rep = frameView.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        frameView.cacheDisplay(in: bounds, to: rep)
        compositeBoard(into: rep, window: window, frameView: frameView)
        var image = rep
        if rep.pixelsWide > maxWidth {
            let scale = Double(maxWidth) / Double(rep.pixelsWide)
            let w = maxWidth, h = max(1, Int(Double(rep.pixelsHigh) * scale))
            if let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
                NSGraphicsContext.current?.imageInterpolation = .high
                rep.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
                NSGraphicsContext.restoreGraphicsState()
                image = small
            }
        }
        guard let data = image.representation(using: .png, properties: [:]) else { return nil }
        return (data, image.pixelsWide, image.pixelsHigh)
    }

    /// The 3D board is Metal, which a view snapshot leaves blank — so it is rendered the way capture_scene renders it and
    /// laid in where the board's empty background shows, leaving whatever floats over it (the banner, the minimap,
    /// the buttons) on top, as the person sees them.
    private static func compositeBoard(into rep: NSBitmapImageRep, window: NSWindow, frameView: NSView) {
        let model = AppModel.shared
        // Under the Terms gate the board is covered: its opaque backdrop is then "the most common colour", and the board
        // would be painted over the gate — a picture of what the person cannot see (seen 2026-12-02).
        guard LegalAgreementService.shared.hasAcceptedCurrent else { return }
        guard let board = model.boardView, board.window === window, let proxy = model.boardRenderProxy else { return }
        let rect = board.convert(board.bounds, to: frameView)
        let scale = Double(rep.pixelsWide) / Double(frameView.bounds.width)
        let px = Int((rect.minX * scale).rounded()), pw = Int((rect.width * scale).rounded()), ph = Int((rect.height * scale).rounded())
        let top = frameView.isFlipped ? rect.minY : frameView.bounds.height - rect.maxY
        let py = Int((top * scale).rounded())
        guard pw > 8, ph > 8, px >= 0, py >= 0, px + pw <= rep.pixelsWide, py + ph <= rep.pixelsHigh,
              let png = proxy.snapshotPNG(width: pw, height: ph), let shot = NSBitmapImageRep(data: png),
              shot.pixelsWide > 0, shot.pixelsHigh > 0 else { return }
        let n = rep.samplesPerPixel, m = shot.samplesPerPixel
        guard n >= 3, m >= 3, rep.bitsPerSample == 8, shot.bitsPerSample == 8 else { return }
        var pixel = [Int](repeating: 0, count: n), from = [Int](repeating: 0, count: m)
        // The board's empty background: the most common colour on a coarse grid over it.
        var counts: [Int: Int] = [:]
        for y in stride(from: py, to: py + ph, by: 9) {
            for x in stride(from: px, to: px + pw, by: 9) {
                rep.getPixel(&pixel, atX: x, y: y)
                counts[pixel[0] << 16 | pixel[1] << 8 | pixel[2], default: 0] += 1
            }
        }
        guard let background = counts.max(by: { $0.value < $1.value })?.key else { return }
        let (br, bg, bb) = (background >> 16 & 0xFF, background >> 8 & 0xFF, background & 0xFF)
        for y in 0..<ph {
            let sy = min(shot.pixelsHigh - 1, y * shot.pixelsHigh / ph)
            for x in 0..<pw {
                rep.getPixel(&pixel, atX: px + x, y: py + y)
                guard abs(pixel[0] - br) <= 3, abs(pixel[1] - bg) <= 3, abs(pixel[2] - bb) <= 3 else { continue }
                shot.getPixel(&from, atX: min(shot.pixelsWide - 1, x * shot.pixelsWide / pw), y: sy)
                pixel[0] = from[0]; pixel[1] = from[1]; pixel[2] = from[2]
                if n > 3 { pixel[3] = 255 }
                rep.setPixel(&pixel, atX: px + x, y: py + y)
            }
        }
    }

    /// The names of the windows open now, for an assistant that asked for one that is not.
    static var openNames: [String] {
        NSApp.windows.filter(\.isVisible).map { $0.title.isEmpty ? "main" : $0.title }
    }
}
