import Foundation

/// WHY a directory became its own island — surfaced in the plate info card so the clustering criteria are
/// legible per-island. The clusterer knows each at materialization: a God-module sink everyone depends on
/// (`hub`), a top-level folder seed (`topLevel`), a big folder the split-biggest loop broke out of its
/// parent (`splitFromParent`), or the loose repo-root files catch-all (`rootCatchAll`).
enum BaseOrigin: Equatable, Sendable {
    case hub
    case topLevel
    case splitFromParent(String)   // display name of the parent folder it was split out of
    case rootCatchAll

    /// Short tag for the plate card + the `list_bases` MCP result.
    var label: String {
        switch self {
        case .hub:                    return "hub"
        case .topLevel:               return "top-level folder"
        case .splitFromParent(let p): return "split from \(p)"
        case .rootCatchAll:           return "root catch-all"
        }
    }
}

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
    let origin: BaseOrigin   // why this directory became its own island (for the plate info card)
}

/// A bundled dependency link between two bases — one fat edge per ordered pair, weight = Σ crossing edges.
struct BaseLink: Equatable, Sendable, Identifiable {
    let from: String         // base id
    let to: String           // base id
    let weight: Int
    var id: String { from + "\t" + to }   // unique: one link per ordered (from,to) pair
}

/// A deterministic partition of the repo into bases + the bundled links between them. Same `CodeGraph` in →
/// byte-identical partition out (everything is sorted; no Set-iteration order leaks into the result).
struct BasePartition: Equatable, Sendable {
    let bases: [Base]
    let links: [BaseLink]
    let baseByFile: [String: String]    // file path → owning base id
    static let empty = BasePartition(bases: [], links: [], baseByFile: [:])

    func base(forFile path: String) -> String? { baseByFile[path] }

    /// Σ LOC across all bases — the denominator for a base's share of the repo (used by the plate card).
    var totalLOC: Int { bases.reduce(0) { $0 + $1.loc } }

    /// The inter-base links touching `id`, split by direction. `inbound` = islands that depend ON this one
    /// (this is a sink for them); `outbound` = islands this one depends on. Both stay sorted (deterministic).
    func links(forBase id: String) -> (inbound: [BaseLink], outbound: [BaseLink]) {
        (inbound: links.filter { $0.to == id }, outbound: links.filter { $0.from == id })
    }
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
        /// KEEP a big non-hub dir whole only when the share of its (non-hub) internal coupling that crosses
        /// child boundaries EXCEEDS this — i.e. its children are so interwoven they are one tangled unit.
        /// High by design: descend by default (directory clustering); hub extraction handles God-modules.
        var coupleThreshold: Double = 0.85
        /// A big dir is a HUB (kept whole, placed central) when it is a strong sink: its inbound coupling is
        /// ≥ `hubSinkRatio` of its total (in + out) coupling AND ≥ `minHubInbound` in absolute terms.
        var hubSinkRatio: Double = 0.62
        var minHubInbound: Int = 3
        /// Don't split a base smaller than this fraction of the repo (keeps small dirs whole).
        var minSplitShare: Double = 0.03
        /// Target number of islands (legibility). nil ⇒ auto-scale by file count. The split-biggest loop
        /// stops once this many bases carry files.
        var maxBases: Int? = nil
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
        // Prefer IMPORTS for structure (clean), fall back to CALLS (E1/E4). The name-matched call graph is
        // dense + noisy on big TS/JS repos — hundreds of thousands of fn→fn edges that swamp the structural
        // signal — so it can't drive the split/hub decisions. Resolved INTERNAL imports are the clean
        // module-dependency truth. Use imports for `coupling`/`directed` whenever the repo has any; the call
        // graph is the fallback only for repos with no resolvable imports.
        let (directed, coupling) = fileEdges(g, knownFiles: Set(allFiles))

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

        // ---- Hub set: big dirs that are strong SINKS (many depend on them; they depend on few) -----
        // The sink RATIO — inbound / (inbound + outbound) — is what distinguishes a God-module (e.g. a Redux
        // store: high in, low out) from a busy intermediary (e.g. a components dir: high in AND high out,
        // since it imports the store/hooks/utils in turn). A median-multiple test fails here because the
        // intermediary's inbound dilutes the median; the sink ratio does not.
        let folderDirs = g.nodes.values.filter { $0.kind == .folder }.compactMap { $0.path }
        let bigDirs = folderDirs.filter { Double(g.node(NodeID.dir($0))?.loc ?? 0) > bigLOC }.sorted()
        let hubSet: Set<String> = Set(bigDirs.filter { d in
            let inb = inbound[d] ?? 0, outb = outbound[d] ?? 0
            return inb >= o.minHubInbound && Double(inb) >= o.hubSinkRatio * Double(inb + outb)
        })

        // ---- Should `dir` split into its child directories? ------------------------------------
        // DESCEND BY DEFAULT (directory clustering): a big non-hub dir splits unless its children are so
        // tightly interwoven they are effectively one tangled unit. A layered app's top dir (components →
        // hooks → utils → store) is cross-coupled but should still split — otherwise we never descend to the
        // feature islands buried inside it. Cohesive God-modules are kept whole by HUB extraction (above),
        // not by this test. Coupling that targets a hub is excluded (everyone depends on the store); `total`
        // counts all remaining intra-+cross-child coupling, `cross` the part crossing child boundaries.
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
            guard total > 0 else { return true }   // no non-hub coupling evidence → split by directory structure
            return Double(cross) <= o.coupleThreshold * Double(total)
        }
        func childDirs(_ dir: String) -> [String] {
            g.children(of: NodeID.dir(dir)).filter { $0.kind == .folder }.compactMap { $0.path }.sorted()
        }

        // ---- Assign every file to the deepest base dir that contains it ------------------------
        let rootBaseID = "base:·root"
        func owner(_ file: String, _ dirs: Set<String>) -> String {
            var best: String? = nil
            for d in dirs where under(file, d) { if best == nil || d.count > best!.count { best = d } }
            return best.map { "base:" + $0 } ?? rootBaseID
        }
        func locByBaseDir(_ dirs: Set<String>) -> [String: Int] {
            var loc: [String: Int] = [:]
            for f in allFiles { loc[owner(f, dirs), default: 0] += locByFile[f] ?? 0 }
            return loc
        }

        // ---- Build the partition: SPLIT THE BIGGEST base until we have `maxBases` islands -------
        // Start from the top-level folders, then repeatedly take the LARGEST base that is splittable (big
        // enough, not a hub, has ≥2 still-unsplit child dirs, children not extremely interwoven) and add its
        // child directories (the parent stays for its direct-file remainder). Growing the count by splitting
        // biggest-first yields a balanced partition of the N largest cohesive units — and never collapses a
        // parent by stripping its children (the old remove-smallest cap's bug). For a layered app this
        // surfaces the top layers as islands; the deep feature folders inside them appear on LOD expand.
        let topDirs = g.roots.filter { $0.kind == .folder }.compactMap { $0.path }.sorted()
        var baseDirs = Set(topDirs)
        let maxBases = o.maxBases ?? max(12, min(24, allFiles.count / 40))
        let minSplitLOC = Double(totalLOC) * o.minSplitShare
        while true {
            let loc = locByBaseDir(baseDirs)
            if loc.values.filter({ $0 > 0 }).count >= maxBases { break }
            let splittable = baseDirs.filter { d in
                let kids = childDirs(d)
                return !hubSet.contains(d) && kids.count >= 2 && !Set(kids).isSubset(of: baseDirs)
                    && Double(loc["base:" + d] ?? 0) >= minSplitLOC && childrenDecoupled(d)
            }
            guard let B = splittable.sorted(by: {
                let la = loc["base:" + $0] ?? 0, lb = loc["base:" + $1] ?? 0
                return la != lb ? la > lb : $0 < $1       // biggest loc first; ties by path asc (deterministic)
            }).first else { break }
            baseDirs.formUnion(childDirs(B))
        }

        // ---- Prune tiny bases (their files fall to the nearest enclosing base) -----------------
        var removable = true
        while removable {
            removable = false
            let loc = locByBaseDir(baseDirs)
            let small = baseDirs.filter { d -> Bool in
                guard !topDirs.contains(d) else { return false }   // top-level dirs are the safety net
                let l = loc["base:" + d] ?? 0
                return l > 0 && Double(l) < Double(totalLOC) * o.minShare
            }
            guard let pick = small.min(by: { (loc["base:" + $0] ?? 0, $0) < (loc["base:" + $1] ?? 0, $1) }) else { continue }
            baseDirs.remove(pick); removable = true
        }

        // ---- Materialize bases ----------------------------------------------------------------
        var filesByBase: [String: [String]] = [:]
        var baseByFile: [String: String] = [:]
        for f in allFiles {
            let oid = owner(f, baseDirs)
            filesByBase[oid, default: []].append(f)
            baseByFile[f] = oid
        }
        // Why each surviving base dir became an island — hub > top-level seed > split-from-parent (the
        // split-biggest loop broke a big folder out of its parent) > the loose-root catch-all.
        func originOf(_ dir: String?) -> BaseOrigin {
            guard let dir else { return .rootCatchAll }
            if hubSet.contains(dir) { return .hub }
            if topDirs.contains(dir) { return .topLevel }
            let segs = dir.split(separator: "/")
            let parent = segs.count >= 2 ? String(segs[segs.count - 2]) : String(segs.first ?? Substring(dir))
            return .splitFromParent(parent)
        }
        var bases: [Base] = filesByBase.map { (bid, files) in
            let dir = bid == rootBaseID ? nil : String(bid.dropFirst("base:".count))
            let name = dir.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? "·root"
            let loc = files.reduce(0) { $0 + (locByFile[$1] ?? 0) }
            return Base(id: bid, name: name, rootPath: dir, files: files.sorted(), loc: loc,
                        isHub: dir.map { hubSet.contains($0) } ?? false, origin: originOf(dir))
        }
        bases.sort { $0.id < $1.id }

        let links = bundleLinks(directed, assignment: baseByFile)
        return BasePartition(bases: bases, links: links, baseByFile: baseByFile)
    }

    /// Directed file→file dependency edges (imports preferred — the clean module-dependency truth — falling
    /// back to the name-matched call graph only when there are no resolvable internal imports), plus the
    /// undirected coupling map the split/decoupling test uses. Extracted so the EFFECTIVE slab partition can
    /// bundle inter-island links from the same edges (`bundleLinks`).
    static func fileEdges(_ g: CodeGraph, knownFiles: Set<String>)
        -> (directed: [(from: String, to: String, w: Int)], coupling: [String: Int]) {
        var importCoupling: [String: Int] = [:], callCoupling: [String: Int] = [:]
        var importDirected: [(from: String, to: String, w: Int)] = []
        var callDirected: [(from: String, to: String, w: Int)] = []
        for e in g.edges where e.kind == .calls {
            guard let a = g.node(e.from)?.path, let b = g.node(e.to)?.path, a != b else { continue }
            callDirected.append((a, b, e.weight))
            callCoupling[a < b ? a + "\t" + b : b + "\t" + a, default: 0] += e.weight
        }
        for e in g.edges where e.kind == .imports {   // resolve "../foo" → target file; vendor imports ignored
            guard let importer = g.node(e.from)?.path, let pkg = g.node(e.to), pkg.detail == "internal",
                  let target = Self.resolveInternalImport(importer: importer, spec: pkg.name, known: knownFiles),
                  target != importer else { continue }
            importDirected.append((importer, target, e.weight))
            importCoupling[importer < target ? importer + "\t" + target : target + "\t" + importer, default: 0] += e.weight
        }
        let useImports = !importDirected.isEmpty
        return (useImports ? importDirected : callDirected, useImports ? importCoupling : callCoupling)
    }

    /// Bundle directed file→file edges into inter-island links for ANY file→key `assignment` (one fat edge
    /// per crossing ordered pair, weight = Σ). Reused by `cluster` (auto bases) AND the effective slab
    /// partition, so user slabs get correct dependency ribbons.
    static func bundleLinks(_ directed: [(from: String, to: String, w: Int)],
                            assignment: [String: String]) -> [BaseLink] {
        var linkW: [String: Int] = [:]   // "from\tto" → Σ weight
        for (a, b, w) in directed {
            guard let fa = assignment[a], let fb = assignment[b], fa != fb else { continue }
            linkW[fa + "\t" + fb, default: 0] += w
        }
        return linkW.map { (key, w) in
            let t = key.firstIndex(of: "\t")!
            return BaseLink(from: String(key[key.startIndex..<t]), to: String(key[key.index(after: t)...]), weight: w)
        }.sorted { ($0.from, $0.to) < ($1.from, $1.to) }
    }

    /// Resolve an INTERNAL import spec to a known repo-relative file path. Returns nil for a spec that doesn't
    /// land on a file we know — `fileEdges` then drops it, so an unresolvable import never invents an edge.
    ///
    /// The search is per language, because "internal" is spelled differently in each:
    ///   • JS/TS — a relative spec (`"../../store/slices/x"`) against the importer's directory, trying the
    ///     usual extension / index-barrel resolutions.
    ///   • C/C++/ObjC — a quoted `#include`. The preprocessor searches the includer's OWN directory first,
    ///     then the build's include path; for a checkout that second search is overwhelmingly the repo root
    ///     (`-I.`), which is how `#include "base/logging.h"` resolves from anywhere in Chromium. A C spec
    ///     carries its own extension, so there is nothing to append.
    ///
    /// Dispatching on the importer's language matters for soundness: resolving non-relative specs against the
    /// repo root UNCONDITIONALLY would let a JS `import "react"` bind to a stray root-level `react.js`.
    static func resolveInternalImport(importer: String, spec: String, known: Set<String>) -> String? {
        let importerDir = importer.split(separator: "/").dropLast().map(String.init)
        if ImportExtractor.isCLike(fileExtension(importer)) {
            if let hit = joined(importerDir, spec), known.contains(hit) { return hit }   // "…" → includer's dir
            if let hit = joined([], spec), known.contains(hit) { return hit }            // include path → repo root
            return nil
        }
        guard spec.hasPrefix(".") else { return nil }   // JS/TS: only relative specs resolve to in-repo files
        guard let base = joined(importerDir, spec) else { return nil }
        for ext in ["", ".ts", ".tsx", ".js", ".jsx", ".mjs", "/index.ts", "/index.tsx", "/index.js"] {
            let cand = base + ext
            if known.contains(cand) { return cand }
        }
        return nil
    }

    /// `spec`'s segments appended to `base`, folding `.` and `..`. A `..` that would climb above the repo root
    /// CLAMPS rather than failing — long-standing JS behaviour this keeps byte-identical. (For a C include
    /// that could in principle bind `"../x.h"` to a root-level `x.h`, which needs both an include escaping the
    /// checkout and a same-named root file to go wrong.) Returns nil when nothing is left to name a file.
    private static func joined(_ base: [String], _ spec: String) -> String? {
        var parts = base
        for seg in spec.split(separator: "/") {
            switch seg {
            case ".":  continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default:   parts.append(String(seg))
            }
        }
        let path = parts.joined(separator: "/")
        return path.isEmpty ? nil : path
    }

    private static func fileExtension(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return "" }
        if let slash = path.lastIndex(of: "/"), slash > dot { return "" }   // the dot belongs to a parent dir
        return String(path[path.index(after: dot)...]).lowercased()
    }
}
