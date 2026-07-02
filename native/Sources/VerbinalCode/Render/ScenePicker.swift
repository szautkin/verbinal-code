import CoreGraphics
import simd

/// Pure CPU pick/marquee/hover queries over the built board's pick table — no Metal, fully unit-testable.
/// Rebuilt by `Renderer` on every `setScene` from the SAME data (picks + their loose AABBs), kept in
/// lockstep. The camera-dependent queries take a view-projection MATRIX in (not a `Camera`) so this stays
/// dependency-light and trivially testable — `Renderer` resolves the matrix and forwards.
struct ScenePicker {
    private let picks: [PickEntry]
    private let aabbs: [(SIMD3<Float>, SIMD3<Float>)]
    private let pickIndexByID: [String: Int]   // canonical NodeID → pick index (drives setSelection)

    init(picks: [PickEntry]) {
        self.picks = picks
        self.aabbs = picks.map { ($0.mn, $0.mx) }
        var idx: [String: Int] = [:]
        for (i, p) in picks.enumerated() { idx[NodeID.of(p.target)] = i }
        self.pickIndexByID = idx
    }

    static let empty = ScenePicker(picks: [])

    // MARK: read-only accessors for the GPU-touching siblings on Renderer (setSelection/writeFlag).

    /// Pick index for a canonical NodeID, or nil.
    func index(forID id: String) -> Int? { pickIndexByID[id] }
    /// The pick entry at a global pick index (caller guarantees range).
    func entry(_ i: Int) -> PickEntry { picks[i] }

    // MARK: ray pick

    private func pickIndex(origin: SIMD3<Float>, dir: SIMD3<Float>) -> Int? {
        var bestT = Float.greatestFiniteMagnitude, best: Int?
        var backT = Float.greatestFiniteMagnitude, back: Int?   // backdrop (plate slab) — only if nothing on it
        for i in 0..<aabbs.count {
            let t: Float?
            if i < picks.count, let obb = picks[i].obb {
                // EXACT ray-OBB for a rotated pick: push the ray into the plate's local (un-rotated) frame
                // and test the pick's TRUE box, so a tilted big shape's loose AABB can't shadow the small
                // shapes beside it. The transform is rigid, so `t` stays comparable across picks.
                let o = obb.inv * SIMD4<Float>(origin, 1), d = obb.inv * SIMD4<Float>(dir, 0)
                t = rayAABB(origin: SIMD3<Float>(o.x, o.y, o.z), dir: SIMD3<Float>(d.x, d.y, d.z), mn: obb.mn, mx: obb.mx)
            } else {
                t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0, mx: aabbs[i].1)
            }
            guard let t else { continue }
            if i < picks.count, picks[i].backdrop {
                if t < backT { backT = t; back = i }
            } else if t < bestT { bestT = t; best = i }
        }
        // A surface element (file/function/package) wins over the module plate it rides — so a rotated
        // plate's loose pick box can't swallow a double-click meant for a function. Plate is the fallback.
        return best ?? back
    }

    /// Pick the function/file/package/channel under a ray (no side effects). The glow is driven
    /// separately by `setSelection`, off the selection set — so click, marquee, and MCP all share it.
    func pick(origin: SIMD3<Float>, dir: SIMD3<Float>) -> HoverTarget? {
        guard let gi = pickIndex(origin: origin, dir: dir) else { return nil }
        return picks[gi].target
    }

    /// The pick's TRUE world centre. For a rotated plate's element the loose axis-aligned AABB centre
    /// `(mn+mx)*0.5` is DISPLACED off the shape (the rotated box's corners blow the bound out asymmetrically),
    /// so a marquee membership test or a hover card anchored there floats off-shape. Recover the real centre
    /// via the stored OBB exactly as `pickIndex` recovers the exact box: the OBB holds the un-rotated box
    /// (`obb.mn/mx`) plus `obb.inv` (world→local); its inverse (local→world) maps the local-box centre back
    /// to the true world point. Falls back to the loose AABB centre when the pick isn't rotated (no OBB).
    private func trueCenter(_ e: PickEntry) -> SIMD3<Float> {
        guard let obb = e.obb else { return (e.mn + e.mx) * 0.5 }
        let lc = (obb.mn + obb.mx) * 0.5
        let w = obb.inv.inverse * SIMD4<Float>(lc, 1)
        return SIMD3<Float>(w.x, w.y, w.z)
    }

    // MARK: marquee / hover / bbox

    /// Canonical NodeIDs whose pick centre projects inside a screen rectangle (top-left origin, y down) —
    /// the marquee / area-select hit test. The caller passes the camera's current view-projection.
    func idsInScreenRect(_ rect: CGRect, viewProjection vp: simd_float4x4, viewSize: CGSize) -> Set<String> {
        var ids = Set<String>()
        for p in picks {
            // Box-select UNITS only (file/function glyphs). Skip island PLATES (.base) — their canonical id has no
            // graph node, so a marqueed island key would glow yet contribute 0 files to move/group (the "ghost
            // selection" bug). The files ON the island are their own glyphs and get picked up directly if covered.
            switch p.target { case .file, .function: break; default: continue }
            let c = trueCenter(p)   // OBB-exact for rotated plates; loose AABB centre otherwise
            let clip = vp * SIMD4<Float>(c, 1)
            guard clip.w > 0 else { continue }
            let sx = (CGFloat(clip.x / clip.w) * 0.5 + 0.5) * viewSize.width
            let sy = (1 - (CGFloat(clip.y / clip.w) * 0.5 + 0.5)) * viewSize.height
            if rect.contains(CGPoint(x: sx, y: sy)) { ids.insert(NodeID.of(p.target)) }
        }
        return ids
    }

    /// Forgiving grab test for the file-drag: does the ray pass within `inflate` world units of any pick
    /// named by `ids`? A selected file glyph can be TINY on a huge slab, so an exact-pixel grab is nearly
    /// impossible — and the near-miss resolved to the PLATE, so "moving a file" dragged the whole island
    /// away. Inflating only the SELECTED glyphs' boxes keeps the tolerance intentional.
    func rayHitsAny(ids: Set<String>, origin: SIMD3<Float>, dir: SIMD3<Float>, inflate: Float) -> Bool {
        let grow = SIMD3<Float>(repeating: inflate)
        for id in ids {
            guard let i = pickIndexByID[id] else { continue }
            if rayAABB(origin: origin, dir: dir, mn: picks[i].mn - grow, mx: picks[i].mx + grow) != nil { return true }
        }
        return false
    }

    /// World AABB of a single pick (canonical NodeID) — for an RTS-style per-shape selection marker.
    func pickAABB(forID id: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard let i = pickIndexByID[id] else { return nil }
        return (picks[i].mn, picks[i].mx)
    }

    /// Union world AABB of the picks named by `ids` (canonical NodeIDs) — used to draw a group's bounding
    /// region outline. nil if none of the ids resolve to a current pick (e.g. functions in file view).
    func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var any = false
        for id in ids where pickIndexByID[id] != nil {
            let p = picks[pickIndexByID[id]!]
            mn = simd_min(mn, p.mn); mx = simd_max(mx, p.mx); any = true
        }
        return any ? (mn, mx) : nil
    }

    /// Hover: pick + project the target's top-center to a view-space point for a card. The caller passes the
    /// camera's current view-projection.
    func hoverInfo(origin: SIMD3<Float>, dir: SIMD3<Float>, viewProjection vp: simd_float4x4,
                   viewSize: CGSize) -> (target: HoverTarget, point: CGPoint)? {
        guard let i = pickIndex(origin: origin, dir: dir) else { return nil }
        let e = picks[i]
        // Anchor the card over the shape's TRUE centre (OBB-exact on a rotated plate, where the loose AABB
        // centre is displaced off-shape) at the loose AABB's top — `e.mx.y` is the highest visible point, so
        // the card still floats clear above the silhouette rather than punching through it.
        let c = trueCenter(e)
        let top = SIMD3<Float>(c.x, e.mx.y, c.z)
        let clip = vp * SIMD4<Float>(top, 1)
        guard clip.w != 0 else { return nil }
        let nx = clip.x / clip.w, ny = clip.y / clip.w
        let px = (CGFloat(nx) * 0.5 + 0.5) * viewSize.width
        let py = (1 - (CGFloat(ny) * 0.5 + 0.5)) * viewSize.height
        return (e.target, CGPoint(x: px, y: py))
    }

    /// World-space center of the pick whose target matches `id` (function id / file path / "pkg:…" /
    /// "ch:…"), so the camera can frame it. nil when no current pick matches.
    func focusPoint(forID id: String) -> SIMD3<Float>? {
        for e in picks {
            let match: Bool
            switch e.target {
            case .function(let f):      match = f.id == id
            case .file(let p):          match = p == id
            case .package(let m, _, _): match = "pkg:\(m)" == id
            case .channel(let c):       match = "ch:\(c.rawValue)" == id
            case .base(let bid):        match = bid == id          // a base island's slab (bases layout)
            }
            if match { return SIMD3<Float>((e.mn.x + e.mx.x) * 0.5, (e.mn.y + e.mx.y) * 0.5, (e.mn.z + e.mx.z) * 0.5) }
        }
        return nil
    }
}
