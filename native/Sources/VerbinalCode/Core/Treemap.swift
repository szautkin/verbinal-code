import Foundation

// A footprint on the ground plane (XZ). Pure value type.
struct Rect: Equatable {
    var x: Float
    var z: Float
    var w: Float
    var d: Float

    var centerX: Float { x + w / 2 }
    var centerZ: Float { z + d / 2 }

    func inset(by p: Float) -> Rect {
        let pw = min(p, w / 2), pd = min(p, d / 2)
        return Rect(x: x + pw, z: z + pd, w: max(0, w - 2 * pw), d: max(0, d - 2 * pd))
    }
}

// N2: nested squarified treemap. Directories become regions; files become lots within.
// Deterministic by construction (children sorted by weight desc, then name) — same input
// ⇒ same layout, which the drift test at N5 will assert across history.
enum TreemapLayout {
    final class Node {
        let name: String
        let path: String
        let isDir: Bool
        var children: [Node] = []
        var childMap: [String: Node] = [:]
        var file: FileEntry?
        var weight: Double = 0
        init(name: String, path: String, isDir: Bool) {
            self.name = name; self.path = path; self.isDir = isDir
        }
    }

    static func compute(files: [FileEntry], rect: Rect)
        -> (cells: [(FileEntry, Rect)], regions: [(String, Rect, Int)]) {

        let root = Node(name: "", path: "", isDir: true)
        for f in files {
            let parts = f.path.split(separator: "/").map(String.init)
            var cur = root
            var acc = ""
            for (i, part) in parts.enumerated() {
                acc = acc.isEmpty ? part : acc + "/" + part
                if i == parts.count - 1 {
                    let leaf = Node(name: part, path: acc, isDir: false)
                    leaf.file = f
                    leaf.weight = Double(max(f.loc, 1))
                    cur.children.append(leaf)
                } else if let next = cur.childMap[part] {
                    cur = next
                } else {
                    let dir = Node(name: part, path: acc, isDir: true)
                    cur.childMap[part] = dir
                    cur.children.append(dir)
                    cur = dir
                }
            }
        }
        _ = computeWeights(root)

        var cells: [(FileEntry, Rect)] = []
        var regions: [(String, Rect, Int)] = []
        layout(node: root, rect: rect, depth: 0, cells: &cells, regions: &regions)
        return (cells, regions)
    }

    /// Lay out `weights` as a squarified treemap inside `rect` (one level, index-aligned).
    /// Used by BoardScene to place a file's functions within the file's footprint.
    static func squarifyRects(_ weights: [Double], in rect: Rect) -> [Rect] {
        squarify(weights: weights, rect: rect)
    }

    @discardableResult
    private static func computeWeights(_ n: Node) -> Double {
        if !n.isDir { return n.weight }
        var s = 0.0
        for c in n.children { s += computeWeights(c) }
        n.weight = max(s, 1)
        return n.weight
    }

    private static func layout(node: Node, rect: Rect, depth: Int,
                               cells: inout [(FileEntry, Rect)],
                               regions: inout [(String, Rect, Int)]) {
        if !node.isDir {
            if let f = node.file { cells.append((f, rect)) }
            return
        }
        if depth > 0 { regions.append((node.path, rect, depth)) }
        let pad: Float = depth == 0 ? 0.0 : 0.12
        var inner = rect.inset(by: pad)
        // A tiny directory cell used to RETURN, silently dropping its whole subtree from the board.
        // Fall back to the un-padded rect so the files still lay out (packed, but present).
        if inner.w <= 0.001 || inner.d <= 0.001 { inner = rect }
        if inner.w <= 0.001 || inner.d <= 0.001 { return }   // the rect itself is degenerate — nothing to place

        let kids = node.children.sorted {
            $0.weight != $1.weight ? $0.weight > $1.weight : $0.name < $1.name
        }
        let rects = squarify(weights: kids.map { $0.weight }, rect: inner)
        for (i, child) in kids.enumerated() {
            layout(node: child, rect: rects[i], depth: depth + 1, cells: &cells, regions: &regions)
        }
    }

    // Squarified treemap (Bruls et al.). Output rects are index-aligned to `weights`.
    private static func squarify(weights: [Double], rect: Rect) -> [Rect] {
        let n = weights.count
        var rects = [Rect](repeating: Rect(x: rect.x, z: rect.z, w: 0, d: 0), count: n)
        let total = weights.reduce(0, +)
        guard total > 0, rect.w > 0, rect.d > 0 else { return rects }

        let area = Double(rect.w) * Double(rect.d)
        let areas = weights.map { $0 / total * area }

        func worst(_ slice: ArraySlice<Double>, _ side: Double) -> Double {
            let s = slice.reduce(0, +)
            guard s > 0, side > 0 else { return .greatestFiniteMagnitude }
            let mx = slice.max() ?? 0, mn = slice.min() ?? 0
            let s2 = s * s, side2 = side * side
            return Swift.max(side2 * mx / s2, s2 / (side2 * mn))
        }

        var free = rect
        var i = 0
        while i < n {
            let side = Double(min(free.w, free.d))
            var j = i + 1
            while j < n, worst(areas[i..<(j + 1)], side) <= worst(areas[i..<j], side) { j += 1 }

            let rowSum = areas[i..<j].reduce(0, +)
            let thickness = side > 0 ? rowSum / side : 0
            let alongW = free.w <= free.d
            var pos = 0.0
            for k in i..<j {
                let cellLen = thickness > 0 ? areas[k] / thickness : 0
                if alongW {
                    rects[k] = Rect(x: free.x + Float(pos), z: free.z, w: Float(cellLen), d: Float(thickness))
                } else {
                    rects[k] = Rect(x: free.x, z: free.z + Float(pos), w: Float(thickness), d: Float(cellLen))
                }
                pos += cellLen
            }
            if alongW {
                free = Rect(x: free.x, z: free.z + Float(thickness), w: free.w, d: free.d - Float(thickness))
            } else {
                free = Rect(x: free.x + Float(thickness), z: free.z, w: free.w - Float(thickness), d: free.d)
            }
            i = j
        }
        return rects
    }
}

/// The repo-wide squarified treemap every board layout starts from — one cell per file over the board square,
/// plus the directory regions. A pure function of the file list.
///
/// It used to be recomputed on EVERY scene change, twice: once on the main actor for the island / plate offsets
/// (`BoardLayout.treemapCenters` — 88% of `memberFileOffsets`, 1.3 s on a 506,894-file checkout) and again
/// off-main for the scene (`BoardScene.computeLayout` — 53% of the build). Selection, overlay edits and island
/// collapse never change it, so `AppModel` computes it once per file list and hands the same value to both.
struct GlobalTreemap {
    /// The file list this was computed from — what `matches` compares against.
    let files: [FileEntry]
    let cells: [(FileEntry, Rect)]
    let regions: [(String, Rect, Int)]
    let centers: [String: SIMD2<Float>]

    init(repo: RepoModel) {
        let b = Glossary.boardSize
        let (cells, regions) = TreemapLayout.compute(files: repo.files, rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var centers: [String: SIMD2<Float>] = [:]
        centers.reserveCapacity(cells.count)
        for (file, r) in cells { centers[file.path] = SIMD2<Float>(r.centerX, r.centerZ) }
        self.files = repo.files
        self.cells = cells
        self.regions = regions
        self.centers = centers
    }

    /// Whether this treemap was computed from exactly `repo`'s file list (same paths and weights, same order) —
    /// the guard a consumer handed a cached value checks before trusting it over computing its own.
    /// O(1) in the normal case: `AppModel` hands the SAME memoized file array to both sides, and `Array ==`
    /// returns at once for a shared buffer; any other array is compared element by element.
    func matches(_ repo: RepoModel) -> Bool { files == repo.files }
}
