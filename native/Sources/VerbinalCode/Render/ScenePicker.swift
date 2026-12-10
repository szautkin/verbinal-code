import CoreGraphics
import simd

/// Pure CPU pick/marquee/hover queries over the built board's pick table — no Metal, fully unit-testable.
/// Rebuilt by `Renderer` on every `setScene` from the SAME data (picks + their loose AABBs), kept in
/// lockstep. The camera-dependent queries take a view-projection MATRIX in (not a `Camera`) so this stays
/// dependency-light and trivially testable — `Renderer` resolves the matrix and forwards.
struct ScenePicker {
    private struct BVHNode {
        var mn: SIMD3<Float>
        var mx: SIMD3<Float>
        var leftOrStart: Int32    // internal: left child index; leaf: start in bvhOrder
        var rightOrCount: Int32   // internal: right child index (> 0); leaf: -count (< 0)
    }

    private let picks: [PickEntry]
    /// Picks that can't be hit right now: folded away under a walk-through's spotlight (C3).
    var hidden: Set<Int> = []
    /// Dissect: only the stage island's picks answer — `islandOf` is each pick's island index, `keep` the stage's.
    var stage: (islandOf: [UInt32], keep: UInt32)?
    /// Whether pick `i` is out of reach: folded away, or off the stage.
    @inline(__always) func isHidden(_ i: Int) -> Bool {
        if !hidden.isEmpty, hidden.contains(i) { return true }
        if let s = stage, i < s.islandOf.count, s.islandOf[i] != s.keep { return true }
        return false
    }
    let aabbs: [(SIMD3<Float>, SIMD3<Float>)]   // read by the renderer (shadow bounds), set once here
    private let bvhNodes: [BVHNode]
    private let bvhOrder: [Int]
    private let blueprintNodeIndices: [Int]
    private let pickIndexByID: [String: [Int]]   // canonical NodeID → ALL its pick copies (a shared
                                                 // package/channel appears once under each island — a
                                                 // last-wins [String:Int] highlighted the WRONG copy)

    init(picks: [PickEntry]) {
        self.picks = picks
        let boxes = picks.map { ($0.mn, $0.mx) }
        self.aabbs = boxes
        assert(picks.count == boxes.count)
        var idx: [String: [Int]] = [:]
        var bpNodes: [Int] = []
        idx.reserveCapacity(picks.count)
        for (i, p) in picks.enumerated() {
            idx[NodeID.of(p.target), default: []].append(i)
            if !p.backdrop, case .base(let id) = p.target, BlueprintProjection.nodeID(ofSlab: id) != nil {
                bpNodes.append(i)
            }
        }
        self.pickIndexByID = idx
        self.blueprintNodeIndices = bpNodes
        if picks.count > 32 {
            let (nodes, order) = Self.buildBVH(boxes: boxes)
            self.bvhNodes = nodes
            self.bvhOrder = order
        } else {
            self.bvhNodes = []
            self.bvhOrder = []
        }
    }

    private static func buildBVH(boxes: [(SIMD3<Float>, SIMD3<Float>)]) -> ([BVHNode], [Int]) {
        var order = Array(0..<boxes.count)
        let centroids = boxes.map { ($0.0 + $0.1) * 0.5 }
        var nodes: [BVHNode] = []
        nodes.reserveCapacity(boxes.count / 3 + 16)

        func build(start: Int, end: Int) -> Int32 {
            var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
            var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
            var cMin = mn, cMax = mx
            for k in start..<end {
                let i = order[k]
                mn = simd_min(mn, boxes[i].0)
                mx = simd_max(mx, boxes[i].1)
                cMin = simd_min(cMin, centroids[i])
                cMax = simd_max(cMax, centroids[i])
            }
            let count = end - start
            let nodeIdx = Int32(nodes.count)
            nodes.append(BVHNode(mn: mn, mx: mx, leftOrStart: Int32(start), rightOrCount: -Int32(count)))
            if count <= 8 { return nodeIdx }
            let ext = cMax - cMin
            let axis = (ext.x >= ext.y && ext.x >= ext.z) ? 0 : (ext.y >= ext.z ? 1 : 2)
            let splitVal = (cMin[axis] + cMax[axis]) * 0.5
            if ext[axis] < 1e-5 { return nodeIdx }
            // In-place Hoare partition around midpoint centroid along longest axis.
            var l = start, r = end - 1
            while l <= r {
                if centroids[order[l]][axis] < splitVal {
                    l += 1
                } else {
                    order.swapAt(l, r)
                    r -= 1
                }
            }
            let mid = (l > start && l < end) ? l : (start + count / 2)
            let left = build(start: start, end: mid)
            let right = build(start: mid, end: end)
            nodes[Int(nodeIdx)].leftOrStart = left
            nodes[Int(nodeIdx)].rightOrCount = right
            return nodeIdx
        }

        _ = build(start: 0, end: boxes.count)
        return (nodes, order)
    }

    @inline(__always)
    private func visitBVH(origin: SIMD3<Float>, dir: SIMD3<Float>, grow: SIMD3<Float> = .zero,
                          _ body: (Int) -> Void) {
        if bvhNodes.isEmpty {
            for i in 0..<aabbs.count { body(i) }
            return
        }
        var stack: [Int] = []
        stack.reserveCapacity(64)
        stack.append(0)
        while let ni = stack.popLast() {
            let node = bvhNodes[ni]
            if rayAABB(origin: origin, dir: dir, mn: node.mn - grow, mx: node.mx + grow) == nil { continue }
            if node.rightOrCount < 0 {
                let start = Int(node.leftOrStart)
                let end = start + Int(-node.rightOrCount)
                for k in start..<end { body(bvhOrder[k]) }
            } else {
                stack.append(Int(node.leftOrStart))
                stack.append(Int(node.rightOrCount))
            }
        }
    }

    static let empty = ScenePicker(picks: [])

    // MARK: read-only accessors for the GPU-touching siblings on Renderer (setSelection/writeFlag).

    /// The FIRST pick index for a canonical NodeID (single-copy consumers: walker module, capture glow).
    func index(forID id: String) -> Int? { pickIndexByID[id]?.first }
    /// EVERY pick copy of a canonical NodeID (selection/hover flag all of them).
    func indices(forID id: String) -> [Int] { pickIndexByID[id] ?? [] }
    /// The pick entry at a global pick index (caller guarantees range).
    func entry(_ i: Int) -> PickEntry { picks[i] }

    // MARK: ray pick

    private func pickIndex(origin: SIMD3<Float>, dir: SIMD3<Float>) -> Int? {
        var bestT = Float.greatestFiniteMagnitude, best: Int?
        var backT = Float.greatestFiniteMagnitude, back: Int?   // backdrop (plate slab) — only if nothing on it
        let hasHidden = !hidden.isEmpty || stage != nil
        visitBVH(origin: origin, dir: dir) { i in
            if hasHidden && isHidden(i) { return }
            let t: Float?
            if let obb = picks[i].obb {
                let o = obb.inv * SIMD4<Float>(origin, 1), d = obb.inv * SIMD4<Float>(dir, 0)
                t = rayAABB(origin: SIMD3<Float>(o.x, o.y, o.z), dir: SIMD3<Float>(d.x, d.y, d.z), mn: obb.mn, mx: obb.mx)
            } else {
                t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0, mx: aabbs[i].1)
            }
            guard let t else { return }
            if picks[i].backdrop {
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

    /// Unified RTS interactive pick (DRY SSOT shared by hover, grab-cursor, and drag-arm):
    /// 1. Exact non-backdrop surface element (blueprint node, file, function, collapsed monolith body) ALWAYS wins.
    /// 2. Forgiving near-miss on non-backdrop blueprint ghost nodes (`blueprintInflate` world units) so tiny
    ///    wireframes at wide architectural zoom grab reliably instead of falling through to the container floor.
    /// 3. Backdrop plate / expanded container floor (empty floor inside a container grabs the whole district).
    func pickInteractiveIndex(origin: SIMD3<Float>, dir: SIMD3<Float>, blueprintInflate: Float = 1.6) -> Int? {
        var bestT = Float.greatestFiniteMagnitude, best: Int?
        var backT = Float.greatestFiniteMagnitude, back: Int?
        let hasHidden = !hidden.isEmpty || stage != nil
        visitBVH(origin: origin, dir: dir) { i in
            if hasHidden && isHidden(i) { return }
            let t: Float?
            if let obb = picks[i].obb {
                let o = obb.inv * SIMD4<Float>(origin, 1), d = obb.inv * SIMD4<Float>(dir, 0)
                t = rayAABB(origin: SIMD3<Float>(o.x, o.y, o.z), dir: SIMD3<Float>(d.x, d.y, d.z), mn: obb.mn, mx: obb.mx)
            } else {
                t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0, mx: aabbs[i].1)
            }
            guard let t else { return }
            if picks[i].backdrop {
                if t < backT { backT = t; back = i }
            } else if t < bestT { bestT = t; best = i }
        }
        if let best { return best }
        if blueprintInflate > 0 && !blueprintNodeIndices.isEmpty {
            let grow = SIMD3<Float>(repeating: blueprintInflate)
            var nearT = Float.greatestFiniteMagnitude, near: Int?
            for i in blueprintNodeIndices {
                if hasHidden && isHidden(i) { continue }
                if let t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0 - grow, mx: aabbs[i].1 + grow), t < nearT {
                    nearT = t; near = i
                }
            }
            if let near { return near }
        }
        return back
    }

    func pickInteractive(origin: SIMD3<Float>, dir: SIMD3<Float>, blueprintInflate: Float = 1.6) -> HoverTarget? {
        guard let gi = pickInteractiveIndex(origin: origin, dir: dir, blueprintInflate: blueprintInflate) else { return nil }
        return picks[gi].target
    }

    /// EVERY target under a ray, front-to-back — the click-through stack for dense clusters where a tall
    /// tower occludes the small glyphs behind it. Surface elements first (sorted by hit distance, deduped
    /// by target), then the backdrop plate LAST — so cycling a spot walks tower ▸ box behind ▸ … ▸ island.
    func pickAll(origin: SIMD3<Float>, dir: SIMD3<Float>) -> [HoverTarget] {
        var surface: [(t: Float, target: HoverTarget)] = []
        var back: (t: Float, target: HoverTarget)?
        let hasHidden = !hidden.isEmpty || stage != nil
        visitBVH(origin: origin, dir: dir) { i in
            if hasHidden && isHidden(i) { return }
            let t: Float?
            if let obb = picks[i].obb {
                let o = obb.inv * SIMD4<Float>(origin, 1), d = obb.inv * SIMD4<Float>(dir, 0)
                t = rayAABB(origin: SIMD3<Float>(o.x, o.y, o.z), dir: SIMD3<Float>(d.x, d.y, d.z), mn: obb.mn, mx: obb.mx)
            } else {
                t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0, mx: aabbs[i].1)
            }
            guard let t else { return }
            if picks[i].backdrop {
                if back == nil || t < back!.t { back = (t, picks[i].target) }
            } else {
                surface.append((t, picks[i].target))
            }
        }
        var seen = Set<String>()
        var out: [HoverTarget] = []
        for hit in surface.sorted(by: { $0.t < $1.t }) where seen.insert(NodeID.of(hit.target)).inserted {
            out.append(hit.target)
        }
        if let back { out.append(back.target) }
        return out
    }

    /// Near-miss pick assist: nothing (but maybe the plate) sat exactly under the ray — the click still
    /// grabs the CLOSEST small glyph the ray passes within `inflate` world units of. The same forgiveness
    /// the file-drag grab has, for plain selection of tiny glyphs in a packed cluster.
    func pickNear(origin: SIMD3<Float>, dir: SIMD3<Float>, inflate: Float) -> HoverTarget? {
        let grow = SIMD3<Float>(repeating: inflate)
        var best: (t: Float, target: HoverTarget)?
        let hasHidden = !hidden.isEmpty || stage != nil
        visitBVH(origin: origin, dir: dir, grow: grow) { i in
            if picks[i].backdrop || (hasHidden && isHidden(i)) { return }
            let t: Float?
            if let obb = picks[i].obb {
                // Rotated pick: push the ray into the plate's local frame and test its TRUE box (same as
                // pickIndex), so the near-miss assist works on tumbled plates too (they were excluded).
                let o = obb.inv * SIMD4<Float>(origin, 1), d = obb.inv * SIMD4<Float>(dir, 0)
                t = rayAABB(origin: SIMD3<Float>(o.x, o.y, o.z), dir: SIMD3<Float>(d.x, d.y, d.z), mn: obb.mn - grow, mx: obb.mx + grow)
            } else {
                t = rayAABB(origin: origin, dir: dir, mn: aabbs[i].0 - grow, mx: aabbs[i].1 + grow)
            }
            if let t, best == nil || t < best!.t { best = (t, picks[i].target) }
        }
        return best?.target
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
            for i in pickIndexByID[id] ?? [] {   // any copy of the node under the ray counts
                if rayAABB(origin: origin, dir: dir, mn: picks[i].mn - grow, mx: picks[i].mx + grow) != nil { return true }
            }
        }
        return false
    }

    /// World AABB of a single pick (canonical NodeID) — for an RTS-style per-shape selection marker.
    func pickAABB(forID id: String) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        guard let i = pickIndexByID[id]?.first else { return nil }
        return (picks[i].mn, picks[i].mx)
    }

    /// Union world AABB of the picks named by `ids` (canonical NodeIDs) — used to draw a group's bounding
    /// region outline. nil if none of the ids resolve to a current pick (e.g. functions in file view).
    func boundingBox(ofIDs ids: Set<String>) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var any = false
        for id in ids {
            for i in pickIndexByID[id] ?? [] {   // union across every copy of a shared node
                mn = simd_min(mn, picks[i].mn); mx = simd_max(mx, picks[i].mx); any = true
            }
        }
        return any ? (mn, mx) : nil
    }

    /// Hover: pick + project the target's top-center to a view-space point for a card. The caller passes the
    /// camera's current view-projection.
    func hoverInfo(origin: SIMD3<Float>, dir: SIMD3<Float>, viewProjection vp: simd_float4x4,
                   viewSize: CGSize) -> (target: HoverTarget, point: CGPoint)? {
        guard let i = pickInteractiveIndex(origin: origin, dir: dir) else { return nil }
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
        focusBox(forID: id).map { ($0.mn + $0.mx) * 0.5 }
    }

    /// World-space AABB of the pick whose target matches `id` — same resolution rules as `focusPoint`
    /// (including the file→union-of-its-function-glyphs fallback in function view), but the full box, so
    /// `camera_frame` can FIT the element instead of only centering it at whatever the current zoom is.
    func focusBox(forID id: String) -> (mn: SIMD3<Float>, mx: SIMD3<Float>)? {
        for e in picks {
            let match: Bool
            switch e.target {
            case .function(let f):      match = f.id == id
            case .file(let p):          match = p == id
            case .package(let m, _, _): match = "pkg:\(m)" == id
            case .channel(let c):       match = "ch:\(c.rawValue)" == id
            case .base(let bid):        match = bid == id          // a base island's slab (bases layout)
            case .cluster(let i, let p, _, _, _, _): match = NodeID.cluster(island: i, path: p) == id
            case .district(_, let p, _): match = NodeID.dir(p) == id   // a dissected island's district: frame it
            }
            if match { return (e.mn, e.mx) }
        }
        // A FILE in FUNCTION view has no pick of its own — its functions do. Resolve the file to the
        // union bbox of its function glyphs so camera_frame / reveal_node work on files in BOTH views.
        let path = NodeID.plainPath(id)
        var mn = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var mx = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var any = false
        for e in picks {
            if case .function(let f) = e.target, f.filePath == path {
                mn = simd_min(mn, e.mn); mx = simd_max(mx, e.mx); any = true
            }
        }
        return any ? (mn, mx) : nil
    }

    /// The pick indices a node id shines through: its own pick, or — a FILE in function view — every
    /// function glyph belonging to it. Drives the reveal flash.
    func flashIndices(forID id: String) -> [Int] {
        if let copies = pickIndexByID[id] { return copies }
        let path = NodeID.plainPath(id)
        return (0..<picks.count).filter {
            if case .function(let f) = picks[$0].target { return f.filePath == path }
            return false
        }
    }
}

/// The click-through DEPTH CYCLER: a repeat click on the SAME spot selects the next target down the
/// ray's stack (tower ▸ box behind it ▸ … ▸ the island plate), wrapping. Pure value logic so the
/// dense-cluster disambiguation is unit-testable: "same spot" is the ray barely moving (the camera or
/// cursor moving resets the walk), and a DOUBLE-click must KEEP the current target — its first click
/// already advanced; advancing again on the second would open the code of the shape BEHIND the one
/// the user sees selected.
struct PickCycler {
    private var lastOrigin = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
    private var lastDir = SIMD3<Float>(repeating: 0)
    private var cycle = 0

    /// The stack index this click should use. `count` = the ray's target-stack size.
    mutating func index(origin: SIMD3<Float>, dir: SIMD3<Float>, clicks: Int, count: Int) -> Int {
        guard count > 0 else { cycle = 0; return 0 }
        let same = simd_distance(origin, lastOrigin) < 0.01 && simd_dot(dir, lastDir) > 0.99999
        if clicks >= 2 {
            // The double-click's second event: same target as the first click (no advance).
        } else if same {
            cycle = (cycle + 1) % count            // repeat click → the one behind
        } else {
            cycle = 0                              // new spot → front-most
        }
        lastOrigin = origin; lastDir = dir
        return min(cycle, count - 1)
    }
}
