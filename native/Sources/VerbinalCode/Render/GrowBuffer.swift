import Metal

/// A frame-ring of grow-only shared buffers for dynamic per-frame geometry. Holds `slots` independent
/// buffers so the CPU can restage geometry for the next frame while the GPU is still reading the PREVIOUS
/// frames out of OTHER slots — the same triple-buffering discipline `Renderer` already uses for its uniform
/// and people-instance buffers.
///
/// Why a ring and not one buffer: the live plate-drag rubber-bands links / decals / shadows EVERY frame
/// with a constant element count. A single `.storageModeShared` buffer overwritten in place each drag-frame
/// races the in-flight GPU reads (the renderer is triple-buffered), so a frame can sample half-old /
/// half-new vertices — a torn read. Ringing the buffer removes the race while keeping the no-allocation
/// hot path.
///
/// Writes are DEFERRED to draw time. `set(_:)` only stamps the CPU bytes and marks every slot stale;
/// `buffer(slot:device:)` — called from a pass's `encode` with the frame's slot, which `Renderer.draw`
/// only advances past `semaphore.wait()` (i.e. once the GPU has finished that slot) — lazily (re)uploads
/// ONLY the requested slot when it is stale. So after a change each slot refreshes exactly once over the
/// next `slots` frames, and unchanging geometry uploads zero times per frame. Allocation stays grow-only,
/// per slot.
struct GrowBuffer {
    private var buffers: [MTLBuffer?]
    private var capacities: [Int]   // bytes, per slot
    private var staleMask: UInt32   // bit i set ⇒ slot i still needs the latest bytes copied in
    private var bytes: [UInt8] = []
    private var count = 0           // element count of the last `set` (0 ⇒ empty / cleared)

    init(slots: Int = 3) {
        precondition(slots >= 1 && slots <= 32, "GrowBuffer ring must hold 1...32 slots")
        buffers = Array(repeating: nil, count: slots)
        capacities = Array(repeating: 0, count: slots)
        staleMask = 0
    }

    /// Stage `items` as the geometry for upcoming frames and mark every slot stale (each re-uploads at its
    /// next draw). Empty input clears: every slot then returns nil until the next non-empty `set`.
    mutating func set<T>(_ items: [T]) {
        count = items.count
        guard count > 0 else { bytes = []; staleMask = 0; return }
        bytes = items.withUnsafeBytes { Array($0) }
        staleMask = buffers.count >= 32 ? .max : (UInt32(1) << UInt32(buffers.count)) - 1
    }

    /// The buffer for `slot`, copying the staged bytes into it first if this slot is stale. Returns nil when
    /// empty. MUST be called only once the GPU has finished `slot` (after the frame semaphore wait), so the
    /// in-place copy cannot race an in-flight read.
    mutating func buffer(slot: Int, device: MTLDevice) -> MTLBuffer? {
        guard count > 0 else { return nil }
        let bit = UInt32(1) << UInt32(slot)
        if staleMask & bit != 0 {
            let needed = bytes.count
            if buffers[slot] == nil || needed > capacities[slot] {
                capacities[slot] = needed
                buffers[slot] = device.makeBuffer(length: needed, options: .storageModeShared)
            }
            if let buf = buffers[slot] {
                bytes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { buf.contents().copyMemory(from: base, byteCount: needed) }
                }
            }
            staleMask &= ~bit
        }
        return buffers[slot]
    }
}
