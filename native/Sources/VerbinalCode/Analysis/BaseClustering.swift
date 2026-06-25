import Foundation

/// One **isolated base**: a cohesive cluster of the repo, rendered (archipelago layout) as an octagon
/// island. A base owns a set of files (its leaf membership) and a directory `rootPath` it covers; `isHub`
/// marks a God-module that many other bases depend on (the central "sun"), kept whole instead of split.
struct Base: Equatable, Sendable {
    let id: String           // canonical: "base:<rootPath>" ("base:·root" for the loose-files catch-all)
    let name: String         // display name (the dir's last path component, or "·root")
    let rootPath: String?    // directory prefix this base covers; nil for the catch-all root base
    let files: [String]      // member file paths (repo-relative, sorted)
    let loc: Int             // Σ member-file LOC
    let isHub: Bool          // a high-inbound hub (kept whole; the layout places it central)
}

/// A bundled dependency link between two bases — one fat edge per ordered pair, weight = Σ crossing edges.
struct BaseLink: Equatable, Sendable {
    let from: String         // base id
    let to: String           // base id
    let weight: Int
}

/// A deterministic partition of the repo into bases + the bundled links between them. Same `CodeGraph` in →
/// byte-identical partition out (everything is sorted; no Set-iteration order leaks into the result).
struct BasePartition: Equatable, Sendable {
    let bases: [Base]
    let links: [BaseLink]
    let baseByFile: [String: String]    // file path → owning base id
    static let empty = BasePartition(bases: [], links: [], baseByFile: [:])

    func base(forFile path: String) -> String? { baseByFile[path] }
}

/// **Tier-1 base clustering**: adaptive-depth directory clustering + hub extraction over the `CodeGraph`.
///
/// The repo is split along its directory tree, descending into a directory **only when** it is large AND
/// its child directories are *measurably decoupled* — so cohesive modules (e.g. a Redux `store/` whose
/// slices/sagas/selectors cross-reference heavily) stay whole, while genuinely-independent subtrees (e.g.
/// per-role feature folders that never import each other) become separate islands. A directory many others
/// depend on (a **hub** / God-module) is never split and is flagged `isHub`.
///
/// Coupling is read from the **call graph** (function→function, lifted to file→file via each function
/// node's file `path`). It is the reliable cross-language signal already produced by analysis; import-edge
/// enrichment is a deliberate follow-up. Fully deterministic: dirs/files/edges are processed in sorted
/// order and the output arrays are sorted, so the partition is a pure function of the graph.
enum BaseClustering {
    struct Options: Sendable {
        /// Split a directory whose cumulative LOC exceeds this fraction of the whole repo.
        var bigShare: Double = 0.16
        /// Prune a base below this fraction of the repo (its files fall to the nearest enclosing base).
        var minShare: Double = 0.012
        /// Split a big dir only when the share of its internal coupling that crosses child boundaries is
        /// ≤ this (i.e. its children are mutually decoupled). Higher = more eager to split.
        var coupleThreshold: Double = 0.34
        /// A big dir whose external inbound coupling ≥ factor × median(big-dir inbound) AND exceeds its
        /// outbound is a hub (kept whole, placed central).
        var hubFactor: Double = 2.0
        /// Cap on descent depth (guarantees termination) and on the number of emitted bases (legibility).
        var maxDepth: Int = 6
        var maxBases: Int = 16
        static let `default` = Options()
    }

    static func cluster(_ g: CodeGraph, options o: Options = .default) -> BasePartition {
        // ---- Files + total LOC ----------------------------------------------------------------
        let fileNodes = g.nodes.values.filter { $0.kind == .file && $0.path != nil }
        let locByFile = Dictionary(uniqueKeysWithValues: fileNodes.compactMap { n in n.path.map { ($0, n.loc) } })
        let allFiles = locByFile.keys.sorted()
        guard !allFiles.isEmpty else { return .empty }
        let totalLOC = max(1, locByFile.values.reduce(0, +))
        let bigLOC = Double(totalLOC) * o.bigShare

        // ---- File→file coupling from the call graph (function node `.path` = its file) ---------
        // Undirected `coupling` drives the split/decoupling test; `directed` drives hub inbound/outbound
        // and the final inter-base links.
        var coupling: [String: Int] = [:]            // "a\tb" with a<b → Σ weight (undirected)
        var directed: [(from: String, to: String, w: Int)] = []
        func addCoupling(_ a: String, _ b: String, _ w: Int) {
            directed.append((a, b, w))
            coupling[a < b ? a + "\t" + b : b + "\t" + a, default: 0] += w
        }
        for e in g.edges where e.kind == .calls {
            guard let a = g.node(e.from)?.path, let b = g.node(e.to)?.path, a != b else { continue }
            addCoupling(a, b, e.weight)
        }
        // Import coupling (E1): resolve INTERNAL relative imports (file → "../foo") to the target file and
        // count them as coupling too — so a hub depended on by IMPORTS (not just calls) is detected, and
        // import-cohesive subtrees register. Vendor/external imports (pkg detail ≠ "internal") are ignored.
        // The call graph alone misses this on repos like glaciarius where components depend on the store via
        // imports/selectors rather than direct fn→fn calls.
        let knownFiles = Set(allFiles)
        for e in g.edges where e.kind == .imports {
            guard let importer = g.node(e.from)?.path, let pkg = g.node(e.to), pkg.detail == "internal",
                  let target = Self.resolveRelativeImport(importer: importer, spec: pkg.name, known: knownFiles),
                  target != importer else { continue }
            addCoupling(importer, target, e.weight)
        }

        // ---- Path helpers ---------------------------------------------------------------------
        func under(_ file: String, _ dir: String) -> Bool { file.hasPrefix(dir + "/") }
        // The immediate child segment of `file` within `dir`: `dir/<seg>`, or `dir` itself for a direct file.
        func bucket(_ file: String, in dir: String) -> String {
            let rest = file.dropFirst(dir.count + 1)
            if let slash = rest.firstIndex(of: "/") { return dir + "/" + rest[..<slash] }
            return dir
        }
        // All proper directory prefixes of a file path ("a/b/c.ts" → ["a", "a/b"]).
        func ancestorDirs(_ file: String) -> [String] {
            var segs = file.split(separator: "/").map(String.init)
            guard segs.count > 1 else { return [] }
            segs.removeLast()
            var acc: [String] = []; var cur = ""
            for s in segs { cur = cur.isEmpty ? s : cur + "/" + s; acc.append(cur) }
            return acc
        }

        // ---- Per-dir external inbound / outbound coupling (for hub detection) ------------------
        var inbound: [String: Int] = [:], outbound: [String: Int] = [:]
        for (a, b, w) in directed {
            let ancA = Set(ancestorDirs(a)), ancB = Set(ancestorDirs(b))
            for d in ancB where !ancA.contains(d) { inbound[d, default: 0] += w }
            for d in ancA where !ancB.contains(d) { outbound[d, default: 0] += w }
        }

        // ---- Hub set: big dirs that are depended-upon far more than their peers ----------------
        let folderDirs = g.nodes.values.filter { $0.kind == .folder }.compactMap { $0.path }
        let bigDirs = folderDirs.filter { Double(g.node(NodeID.dir($0))?.loc ?? 0) > bigLOC }.sorted()
        let bigInbounds = bigDirs.map { inbound[$0] ?? 0 }.sorted()
        let medianBigInbound: Double = bigInbounds.isEmpty ? 0
            : Double(bigInbounds[bigInbounds.count / 2])
        let hubSet: Set<String> = Set(bigDirs.filter { d in
            let inb = inbound[d] ?? 0
            return Double(inb) >= o.hubFactor * max(1, medianBigInbound) && inb > (outbound[d] ?? 0)
        })

        // ---- Decoupling test: are `dir`'s NON-HUB children mutually independent? ---------------
        // Coupling that targets a hub subtree is excluded: everyone is expected to depend on a God-module,
        // so it must not make otherwise-independent siblings look entangled (nor block descent). `total`
        // counts all non-hub coupling under `dir` (intra- + cross-child) so decoupled siblings that each
        // have internal cohesion still register evidence; `cross` is the part that crosses child boundaries.
        func underAnyHub(_ f: String) -> Bool { hubSet.contains { under(f, $0) } }
        func childrenDecoupled(_ dir: String) -> Bool {
            var cross = 0, total = 0
            for (key, w) in coupling {
                let t = key.firstIndex(of: "\t")!
                let a = String(key[key.startIndex..<t]), b = String(key[key.index(after: t)...])
                guard under(a, dir), under(b, dir) else { continue }
                if underAnyHub(a) || underAnyHub(b) { continue }   // coupling to a hub is "free"
                total += w
                if bucket(a, in: dir) != bucket(b, in: dir) { cross += w }
            }
            guard total > 0 else { return false }   // no non-hub evidence → don't split (stay cohesive)
            return Double(cross) <= o.coupleThreshold * Double(total)
        }
        func childDirs(_ dir: String) -> [String] {
            g.children(of: NodeID.dir(dir)).filter { $0.kind == .folder }.compactMap { $0.path }.sorted()
        }

        // ---- Adaptive descent: which directories are bases? ------------------------------------
        // Seed with the top-level folders (always retained as a safety-net "remainder" home), then split a
        // dir into its children when it is big, multi-child, not a hub, and its children are decoupled.
        var baseDirs = Set<String>()
        let topDirs = g.roots.filter { $0.kind == .folder }.compactMap { $0.path }.sorted()
        var depth: [String: Int] = Dictionary(uniqueKeysWithValues: topDirs.map { ($0, 0) })
        var queue = topDirs
        var qi = 0
        while qi < queue.count {
            let d = queue[qi]; qi += 1
            baseDirs.insert(d)
            let dl = Double(g.node(NodeID.dir(d))?.loc ?? 0)
            guard (depth[d] ?? 0) < o.maxDepth, dl > bigLOC, !hubSet.contains(d) else { continue }
            let kids = childDirs(d)
            guard kids.count >= 2, childrenDecoupled(d) else { continue }
            for k in kids where depth[k] == nil { depth[k] = (depth[d] ?? 0) + 1; queue.append(k) }
        }

        // ---- Assign every file to the deepest base dir that contains it ------------------------
        let rootBaseID = "base:·root"
        func owner(_ file: String, _ dirs: Set<String>) -> String {
            var best: String? = nil
            for d in dirs where under(file, d) {
                if best == nil || d.count > best!.count { best = d }
            }
            return best.map { "base:" + $0 } ?? rootBaseID
        }

        // ---- Prune tiny bases + cap the count (files fall to the nearest enclosing base) -------
        // Top-level dirs are never pruned (they are the safety net). One removal per pass, smallest first
        // (ties by path), so the result is order-independent.
        func locByBaseDir(_ dirs: Set<String>) -> [String: Int] {
            var loc: [String: Int] = [:]
            for f in allFiles { loc[owner(f, dirs), default: 0] += locByFile[f] ?? 0 }
            return loc
        }
        let topSet = Set(topDirs)
        var removable = true
        while removable {
            removable = false
            let loc = locByBaseDir(baseDirs)
            // candidates: emitted base dirs that are prunable (below minShare, or over the count cap), never top.
            let emitted = baseDirs.filter { (loc["base:" + $0] ?? 0) > 0 && !topSet.contains($0) }.sorted()
            let overCap = baseDirs.count - max(o.maxBases, topSet.count)
            let small = emitted.filter { Double(loc["base:" + $0] ?? 0) < Double(totalLOC) * o.minShare }
            let pick: String?
            if !small.isEmpty {
                pick = small.min { (loc["base:" + $0] ?? 0, $0) < (loc["base:" + $1] ?? 0, $1) }
            } else if overCap > 0, !emitted.isEmpty {
                pick = emitted.min { (loc["base:" + $0] ?? 0, $0) < (loc["base:" + $1] ?? 0, $1) }
            } else { pick = nil }
            if let pick { baseDirs.remove(pick); removable = true }
        }

        // ---- Materialize bases ----------------------------------------------------------------
        var filesByBase: [String: [String]] = [:]
        var baseByFile: [String: String] = [:]
        for f in allFiles {
            let oid = owner(f, baseDirs)
            filesByBase[oid, default: []].append(f)
            baseByFile[f] = oid
        }
        var bases: [Base] = filesByBase.map { (bid, files) in
            let dir = bid == rootBaseID ? nil : String(bid.dropFirst("base:".count))
            let name = dir.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? "·root"
            let loc = files.reduce(0) { $0 + (locByFile[$1] ?? 0) }
            return Base(id: bid, name: name, rootPath: dir, files: files.sorted(), loc: loc,
                        isHub: dir.map { hubSet.contains($0) } ?? false)
        }
        bases.sort { $0.id < $1.id }

        // ---- Bundle inter-base links from the directed call edges ------------------------------
        var linkW: [String: Int] = [:]   // "from\tto" → Σ weight
        for (a, b, w) in directed {
            guard let fa = baseByFile[a], let fb = baseByFile[b], fa != fb else { continue }
            linkW[fa + "\t" + fb, default: 0] += w
        }
        let links: [BaseLink] = linkW.map { (key, w) in
            let t = key.firstIndex(of: "\t")!
            return BaseLink(from: String(key[key.startIndex..<t]), to: String(key[key.index(after: t)...]), weight: w)
        }.sorted { ($0.from, $0.to) < ($1.from, $1.to) }

        return BasePartition(bases: bases, links: links, baseByFile: baseByFile)
    }

    /// Resolve a relative JS/TS import spec (`"../../store/slices/x"`) against the importing file's directory
    /// into a known repo-relative file path, trying the usual extension / index-barrel resolutions. Returns
    /// nil for non-relative specs or ones that don't land on a file we know.
    static func resolveRelativeImport(importer: String, spec: String, known: Set<String>) -> String? {
        guard spec.hasPrefix(".") else { return nil }   // only relative specs resolve to in-repo files
        var parts = importer.split(separator: "/").dropLast().map(String.init)   // the importer's directory
        for seg in spec.split(separator: "/") {
            switch seg {
            case ".":  continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default:   parts.append(String(seg))
            }
        }
        let base = parts.joined(separator: "/")
        guard !base.isEmpty else { return nil }
        for ext in ["", ".ts", ".tsx", ".js", ".jsx", ".mjs", "/index.ts", "/index.tsx", "/index.js"] {
            let cand = base + ext
            if known.contains(cand) { return cand }
        }
        return nil
    }
}
