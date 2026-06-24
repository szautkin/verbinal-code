import Metal
import Foundation
import CoreGraphics
import AppKit

/// Reads a rendered color texture back into PNG data — the shared texture→image path for both the
/// offscreen snapshot tests and the production "capture board image" feature (the MCP `capture_scene`
/// tool + the user File ▸ Export Board Image…).
///
/// The board renders into a `bgra8Unorm(_srgb)` target; we wrap those bytes in a CGImage with the sRGB
/// color space (BGRA, premultiplied-first, little-endian) and encode PNG via `NSBitmapImageRep`. The
/// source texture MUST be CPU-readable (`.shared`/`.managed`); the live MTKView drawable is not, so
/// capture always renders into a private offscreen `.shared` texture first.
enum ImageExport {
    static func pngData(from tex: MTLTexture) -> Data? {
        let w = tex.width, h = tex.height
        guard w > 0, h > 0 else { return nil }
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rowBytes = w * 4
        var raw = [UInt8](repeating: 0, count: rowBytes * h)
        let copied = raw.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return false }
            tex.getBytes(base, bytesPerRow: rowBytes,
                         from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            return true
        }
        guard copied else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Little.rawValue)
        return raw.withUnsafeMutableBytes { ptr -> Data? in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: rowBytes, space: cs, bitmapInfo: info.rawValue),
                  let img = ctx.makeImage() else { return nil }
            return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
        }
    }
}
