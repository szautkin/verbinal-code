import Metal

/// A grow-only shared `MTLBuffer` for dynamic per-frame geometry. Reallocates ONLY when the requested size
/// exceeds the current capacity; otherwise it `memcpy`s into the existing buffer. This is the Metal
/// best-practice for hot paths (the live plate-drag rubber-bands links/decals/shadows every frame with a
/// CONSTANT element count, so after the first upload it never allocates again — just copies). Replaces the
/// `device.makeBuffer(bytes:)`-per-frame pattern, which churned a fresh allocation each drag frame.
struct GrowBuffer {
    private(set) var buffer: MTLBuffer?
    private var capacity = 0   // bytes

    /// Upload `items`, reusing the buffer if it already fits. Empty input releases the buffer.
    mutating func upload<T>(_ items: [T], device: MTLDevice) {
        let needed = MemoryLayout<T>.stride * items.count
        guard needed > 0 else { buffer = nil; capacity = 0; return }
        if buffer == nil || needed > capacity {
            capacity = needed
            buffer = device.makeBuffer(length: needed, options: .storageModeShared)
        }
        guard let buffer else { return }
        items.withUnsafeBytes { raw in
            buffer.contents().copyMemory(from: raw.baseAddress!, byteCount: needed)
        }
    }
}
