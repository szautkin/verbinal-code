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

    func renamed(_ name: String) -> Base {
        Base(id: id, name: name, rootPath: rootPath, files: files, loc: loc, isHub: isHub, origin: origin)
    }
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

    /// Every partition is built here, so every island the person sees has a name of its own: bases that share a
    /// folder name are told apart by the shortest end of their path that differs (`ParserKit/Sources`,
    /// `native/Sources` — QA-11). Display only: ids, files and layout are untouched.
    init(bases: [Base], links: [BaseLink], baseByFile: [String: String]) {
        self.bases = Self.distinctNames(bases)
        self.links = links
        self.baseByFile = baseByFile
    }

    /// `bases` with colliding names replaced by their shortest distinguishing path suffix. Order and ids kept.
    static func distinctNames(_ bases: [Base]) -> [Base] {
        var byName: [String: [Int]] = [:]
        for (i, b) in bases.enumerated() { byName[b.name, default: []].append(i) }
        var out = bases
        for (_, indices) in byName where indices.count > 1 {
            let paths = indices.map { bases[$0].rootPath?.split(separator: "/").map(String.init) ?? [] }
            let longest = paths.map(\.count).max() ?? 1
            for (k, i) in indices.enumerated() where !paths[k].isEmpty {
                // the shortest tail of this path that no other same-named base ends with
                var depth = 2
                while depth < paths[k].count,
                      paths.indices.contains(where: { $0 != k && paths[$0].suffix(depth) == paths[k].suffix(depth) }) {
                    depth += 1
                }
                out[i] = bases[i].renamed(paths[k].suffix(min(depth, longest)).joined(separator: "/"))
            }
        }
        return out
    }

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
        let index = DirectoryIndex(files: allFiles, weight: locByFile)
        let bigLOC = Double(index.totalWeight) * o.bigShare

        // ---- File→file coupling from the call graph (function node `.path` = its file) ---------
        // Undirected `coupling` drives the split/decoupling test; `directed` drives hub inbound/outbound
        // and the final inter-base links.
        // Prefer IMPORTS for structure (clean), fall back to CALLS (E1/E4). The name-matched call graph is
        // dense + noisy on big TS/JS repos — hundreds of thousands of fn→fn edges that swamp the structural
        // signal — so it can't drive the split/hub decisions. Resolved INTERNAL imports are the clean
        // module-dependency truth. Use imports for `coupling`/`directed` whenever the repo has any; the call
        // graph is the fallback only for repos with no resolvable imports.
        let (directed, coupling, linkEdges) = fileEdges(g, knownFiles: Set(allFiles))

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

        let baseDirs = splitAndPrune(index, hubSet: hubSet, options: o, childrenDecoupled: childrenDecoupled)
        let (bases, baseByFile) = materialize(allFiles, weight: locByFile, index: index, baseDirs: baseDirs, hubSet: hubSet)
        return BasePartition(bases: bases, links: bundleLinks(linkEdges, assignment: baseByFile), baseByFile: baseByFile)
    }

    /// The **structure-only** partition: the same split-biggest / prune-tiny directory clustering as `cluster`,
    /// over file paths + weights alone — no code graph, so no coupling and no hubs, and `links` is empty
    /// (callers bundle their own edges onto it with `bundleLinks`).
    ///
    /// It IS `cluster` on an edge-free graph, by construction: both run `splitAndPrune` + `materialize`, and
    /// with no edges `cluster` has no hubs and finds every directory decoupled — exactly the two inputs this
    /// passes. What it skips is the per-file graph: on a 506,894-file Chromium checkout `cluster` costs 3.7 s of
    /// `CodeGraph.build` plus 11.2 s of clustering, and yields the very partition this computes from the
    /// listing (100% of files on the same island — imports never move a top-level folder once the island cap
    /// is reached by the top level alone). Huge repos and the Tier 0 skeleton use this.
    static func structural(files: [(path: String, weight: Int)], options o: Options = .default) -> BasePartition {
        var weightByFile: [String: Int] = [:]
        weightByFile.reserveCapacity(files.count)
        for f in files where weightByFile[f.path] == nil { weightByFile[f.path] = f.weight }
        let allFiles = weightByFile.keys.sorted()
        guard !allFiles.isEmpty else { return .empty }
        let index = DirectoryIndex(files: allFiles, weight: weightByFile)
        let baseDirs = splitAndPrune(index, hubSet: [], options: o, childrenDecoupled: { _ in true })
        let (bases, baseByFile) = materialize(allFiles, weight: weightByFile, index: index, baseDirs: baseDirs, hubSet: [])
        return BasePartition(bases: bases, links: [], baseByFile: baseByFile)
    }

    /// Large repos, recursively: each OPENED folder's island becomes islands of its sub-folders — the structural
    /// partition re-rooted at that folder, so an opened folder reads exactly like the repo's top level (every
    /// sub-folder an island, the same split rule below it) and its own direct files stay on an island named for it.
    /// Folders are opened parents-first, so a sub-folder island can itself be opened. A folder that is not an island
    /// of `partition` (stale, or its parent closed) is ignored. Links are not carried — callers re-bundle.
    ///
    /// Only for federations: smaller repos INFER their islands from coupling (`cluster`) and never come here.
    static func openFolders(_ partition: BasePartition, opened: Set<String>,
                            weight: [String: Int], options o: Options = .default) -> BasePartition {
        guard !opened.isEmpty else { return partition }
        var bases = Dictionary(uniqueKeysWithValues: partition.bases.map { ($0.id, $0) })
        var baseByFile = partition.baseByFile
        let order = opened.sorted { a, b in
            let da = a.split(separator: "/").count, db = b.split(separator: "/").count
            return da != db ? da < db : a < b
        }
        for dir in order {
            let id = "base:" + dir
            guard let island = bases[id], island.rootPath == dir else { continue }
            let prefix = dir + "/"
            let inner = island.files.map { (path: String($0.dropFirst(prefix.count)), weight: weight[$0] ?? 0) }
            let sub = structural(files: inner, options: o)
            bases[id] = nil
            for b in sub.bases {
                let path = b.rootPath.map { prefix + $0 }
                let subID = path.map { "base:" + $0 } ?? id                       // direct files stay on `dir`'s island
                let files = b.files.map { prefix + $0 }
                let parent = String(dir.split(separator: "/").last ?? Substring(dir))
                bases[subID] = Base(id: subID, name: path.map { String($0.split(separator: "/").last ?? Substring($0)) } ?? island.name,
                                    rootPath: path ?? dir, files: files, loc: b.loc, isHub: false,
                                    origin: path == nil ? island.origin : .splitFromParent(parent))
                for f in files { baseByFile[f] = subID }
            }
        }
        return BasePartition(bases: bases.values.sorted { $0.id < $1.id }, links: [], baseByFile: baseByFile)
    }

    static let rootBaseID = "base:·root"

    /// Build the partition: SPLIT THE BIGGEST base until we have `maxBases` islands, then prune tiny ones.
    ///
    /// Start from the top-level folders, then repeatedly take the LARGEST base that is splittable (big enough,
    /// not a hub, has ≥2 still-unsplit child dirs, children not extremely interwoven) and add its child
    /// directories (the parent stays for its direct-file remainder). Growing the count by splitting
    /// biggest-first yields a balanced partition of the N largest cohesive units — and never collapses a
    /// parent by stripping its children (the old remove-smallest cap's bug). For a layered app this surfaces
    /// the top layers as islands; the deep feature folders inside them appear on LOD expand. Then bases below
    /// `minShare` are pruned (their files fall to the nearest enclosing base); top-level dirs are never pruned.
    ///
    /// Every candidate partition is priced from the `DirectoryIndex` totals, never by re-walking the files.
    private static func splitAndPrune(_ index: DirectoryIndex, hubSet: Set<String>, options o: Options,
                                      childrenDecoupled: (String) -> Bool) -> Set<String> {
        let topDirs = Set(index.topDirs)
        var baseDirs = topDirs
        let maxBases = o.maxBases ?? max(12, min(24, index.fileCount / 40))
        let minSplitLOC = Double(index.totalWeight) * o.minSplitShare
        while true {
            let loc = index.ownedWeight(baseDirs)
            if loc.values.filter({ $0 > 0 }).count >= maxBases { break }
            let splittable = baseDirs.filter { d in
                let kids = index.children(of: d)
                return !hubSet.contains(d) && kids.count >= 2 && !Set(kids).isSubset(of: baseDirs)
                    && Double(loc["base:" + d] ?? 0) >= minSplitLOC && childrenDecoupled(d)
            }
            guard let B = splittable.sorted(by: {
                let la = loc["base:" + $0] ?? 0, lb = loc["base:" + $1] ?? 0
                return la != lb ? la > lb : $0 < $1       // biggest loc first; ties by path asc (deterministic)
            }).first else { break }
            baseDirs.formUnion(index.children(of: B))
        }

        // ---- Prune tiny bases (their files fall to the nearest enclosing base) -----------------
        var removable = true
        while removable {
            removable = false
            let loc = index.ownedWeight(baseDirs)
            let small = baseDirs.filter { d -> Bool in
                guard !topDirs.contains(d) else { return false }   // top-level dirs are the safety net
                let l = loc["base:" + d] ?? 0
                return l > 0 && Double(l) < Double(index.totalWeight) * o.minShare
            }
            guard let pick = small.min(by: { (loc["base:" + $0] ?? 0, $0) < (loc["base:" + $1] ?? 0, $1) }) else { continue }
            baseDirs.remove(pick); removable = true
        }
        return baseDirs
    }

    /// Assign every file to the deepest base dir that contains it (else the root catch-all) and build the
    /// `Base` values — sorted, with each one's origin (hub > top-level seed > split-from-parent > catch-all).
    private static func materialize(_ allFiles: [String], weight: [String: Int], index: DirectoryIndex,
                                    baseDirs: Set<String>, hubSet: Set<String>) -> ([Base], [String: String]) {
        var filesByBase: [String: [String]] = [:]
        var baseByFile: [String: String] = [:]
        baseByFile.reserveCapacity(allFiles.count)
        for f in allFiles {
            let oid = DirectoryIndex.owner(of: f, in: baseDirs)
            filesByBase[oid, default: []].append(f)
            baseByFile[f] = oid
        }
        let topDirs = Set(index.topDirs)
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
            let loc = files.reduce(0) { $0 + (weight[$1] ?? 0) }
            return Base(id: bid, name: name, rootPath: dir, files: files.sorted(), loc: loc,
                        isHub: dir.map { hubSet.contains($0) } ?? false, origin: originOf(dir))
        }
        bases.sort { $0.id < $1.id }
        return (bases, baseByFile)
    }

    /// Directed file→file dependency edges (imports preferred — the clean module-dependency truth — falling
    /// back to the name-matched call graph only when there are no resolvable internal imports), plus the
    /// undirected coupling map the split/decoupling test uses. Extracted so the EFFECTIVE slab partition can
    /// bundle inter-island links from the same edges (`bundleLinks`).
    static func fileEdges(_ g: CodeGraph, knownFiles: Set<String>)
        -> (directed: [(from: String, to: String, w: Int)], coupling: [String: Int], links: [(from: String, to: String, w: Int)]) {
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
        // The island LINKS decide per FILE (QA-11: this repository showed "12 islands · 0 links"): a file whose
        // imports resolve keeps that stronger evidence; a file with none — Swift, whose files never import each
        // other, in a repo where a vendored C grammar's #includes resolve — contributes its call edges instead of
        // nothing. The clustering (`directed` for hubs, `coupling` for splits) keeps the repo-wide choice, so no
        // island is reshuffled and nothing saved against an island id is orphaned.
        let importers = Set(importDirected.map(\.from))
        let links = useImports ? importDirected + callDirected.filter { !importers.contains($0.from) } : callDirected
        return (useImports ? importDirected : callDirected, useImports ? importCoupling : callCoupling, links)
    }

    /// Directed file→file IMPORT edges resolved straight from `importsByFile` — the import branch of `fileEdges`
    /// without building a `CodeGraph` first. Huge repos need only these (their partition is structural and the
    /// call graph is gated off), and on Chromium the graph build alone is 3.7 s of main-thread work.
    ///
    /// Same edges as the graph route: one per (importer, internal module) with weight = how many times the
    /// file spells that import (the graph's dedup count), importers restricted to `knownFiles`, self-imports
    /// dropped. One deliberate difference: each spec's own `isExternal` decides internal-vs-external, where the
    /// graph labels a module by whichever spec of that name it met FIRST (dictionary order) — the two only
    /// disagree when one module name is imported both ways, and then the per-spec answer is the true one.
    static func importEdges(_ importsByFile: [String: [ImportSpec]],
                            knownFiles: Set<String>) -> [(from: String, to: String, w: Int)] {
        var out: [(from: String, to: String, w: Int)] = []
        for importer in importsByFile.keys.sorted() where knownFiles.contains(importer) {
            let context = Importer(importer)
            var count: [String: Int] = [:]
            var order: [String] = []
            for imp in importsByFile[importer] ?? [] where !imp.isExternal {
                if count[imp.module] == nil { order.append(imp.module) }
                count[imp.module, default: 0] += 1
            }
            for module in order {
                guard let target = resolveInternalImport(module, from: context, known: knownFiles),
                      target != importer else { continue }
                out.append((importer, target, count[module] ?? 1))
            }
        }
        return out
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
        resolveInternalImport(spec, from: Importer(importer), known: known)
    }

    /// What resolution needs to know about an importing file, computed ONCE per file rather than once per
    /// spec — Chromium resolves 1.17M includes from 163k files, and re-splitting the importer's path for each
    /// one was most of the cost.
    struct Importer {
        let dir: [String]          // the importer's directory components
        let dirPrefix: String      // `dir` joined + "/" ("" at the repo root)
        let isCLike: Bool
        init(_ path: String) {
            dir = path.split(separator: "/").dropLast().map(String.init)
            dirPrefix = dir.isEmpty ? "" : dir.joined(separator: "/") + "/"
            isCLike = ImportExtractor.isCLike(BaseClustering.fileExtension(path))
        }
    }

    static func resolveInternalImport(_ spec: String, from importer: Importer, known: Set<String>) -> String? {
        if importer.isCLike {
            // A plain spec (no `.`/`..`/empty segment) normalizes to itself, so the two candidates are plain
            // concatenations; anything else takes the general `joined`. Same answers either way.
            if isPlainRelativePath(spec) {
                let local = importer.dirPrefix + spec
                if known.contains(local) { return local }                                 // "…" → includer's dir
                return known.contains(spec) ? spec : nil                                  // include path → repo root
            }
            if let hit = joined(importer.dir, spec), known.contains(hit) { return hit }
            if let hit = joined([], spec), known.contains(hit) { return hit }
            return nil
        }
        guard spec.hasPrefix(".") else { return nil }   // JS/TS: only relative specs resolve to in-repo files
        guard let base = joined(importer.dir, spec) else { return nil }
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

    /// Whether `spec` is a path `joined` would leave untouched: non-empty, no leading/trailing `/`, no empty,
    /// `.` or `..` segment.
    static func isPlainRelativePath(_ spec: String) -> Bool {
        guard !spec.isEmpty, spec.first != "/", spec.last != "/" else { return false }
        for seg in spec.split(separator: "/", omittingEmptySubsequences: false) where seg.isEmpty || seg == "." || seg == ".." {
            return false
        }
        return true
    }

    static func fileExtension(_ path: String) -> String {
        guard let dot = path.lastIndex(of: ".") else { return "" }
        if let slash = path.lastIndex(of: "/"), slash > dot { return "" }   // the dot belongs to a parent dir
        return String(path[path.index(after: dot)...]).lowercased()
    }
}
