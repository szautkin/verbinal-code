import Foundation

/// A read-only, queryable view of the repo's structure + dependencies — the single "source of truth"
/// the scene, selection, grouping, and MCP tools all speak to. It aggregates the analysis we already
/// compute (`FileTree` + functions + imports + call edges + external refs) into one graph with stable
/// **canonical NodeIDs**, typed nodes/edges, and adjacency/ancestry indices.
///
/// Pure data (no Metal/SwiftUI), rebuilt from analysis — never mutated in place. The editable *overlay*
/// (groups, layers, layout, visibility) is a separate, persisted model layered on top (see the plan in
/// `next_dev_info/3d-scene-graph-plan.md`).
///
/// **Canonical NodeID scheme** (one identity for every element):
///   `dir:<path>` · `file:<path>` · `fn:<filePath#name#startLine>` · `pkg:<module>` · `ch:<channel>`
/// (`group:<uuid>` / `layer:<name>` arrive with the overlay.) `NodeID` builds/parses these so selection,
/// links, and MCP all agree — resolving the historical split between `HoverTarget.hoverID` (`file:<p>`)
/// and `selectedFocusID` (raw path).
enum NodeID {
    static func dir(_ path: String) -> String { "dir:\(path)" }
    static func file(_ path: String) -> String { "file:\(path)" }
    static func function(_ symbolID: String) -> String { "fn:\(symbolID)" }
    static func module(_ module: String) -> String { "pkg:\(module)" }
    static func channel(_ c: ExternalChannel) -> String { "ch:\(c.rawValue)" }
    static func cluster(island: String, path: String) -> String { "cluster:\(island)|\(path)" }

    /// The canonical id for a `HoverTarget` (so a board pick speaks the same language as the graph).
    static func of(_ target: HoverTarget) -> String {
        switch target {
        case .function(let f):                  return function(f.id)
        case .file(let p):                      return file(p)
        case .package(let m, _, _):             return module(m)
        case .channel(let c):                   return channel(c)
        case .base(let id):                     return id          // base ids are already canonical ("base:…")
        case .cluster(let i, let p, _, _, _, _): return cluster(island: i, path: p)
        case .district(_, let p, _):            return dir(p)      // a district is its folder
        }
    }

    // MARK: - decode (the parsing half the doc-comment promised) — the ONE place prefixes are stripped,
    // so 40+ hand-rolled dropFirst/hasPrefix sites can't drift on a prefix length. GUARDED decoders return
    // nil for a non-matching id (never raw-passthrough); `plainPath` is the raw-passthrough variant.

    /// Repo-relative path for a `file:` id, else nil. (`file:` is 5 chars.)
    nonisolated static func filePath(_ id: String) -> String? { id.hasPrefix("file:") ? String(id.dropFirst(5)) : nil }
    /// The symbol id inside a `fn:` id, else nil. (`fn:` is 3 chars. The symbol id itself may contain
    /// `#`-separated fields — this does NOT split them; use `fileOf` for the owning path.)
    nonisolated static func functionID(_ id: String) -> String? { id.hasPrefix("fn:") ? String(id.dropFirst(3)) : nil }
    /// Module name for a `pkg:` id, else nil. (`pkg:` is 4 chars.)
    nonisolated static func moduleName(_ id: String) -> String? { id.hasPrefix("pkg:") ? String(id.dropFirst(4)) : nil }
    /// Directory path for a `dir:` id, else nil. (`dir:` is 4 chars.)
    nonisolated static func dirPath(_ id: String) -> String? { id.hasPrefix("dir:") ? String(id.dropFirst(4)) : nil }

    /// Strip a `file:` prefix if present, else return the id UNCHANGED — the raw-passthrough decode that
    /// slab/base keys (`base:`/`slab:` are already canonical) and plain-path callers rely on.
    nonisolated static func plainPath(_ id: String) -> String { filePath(id) ?? id }

    /// Idempotent `file:` prefix: the id unchanged if already a `file:` id, else `file:`-prefixed. The one
    /// home for the `x.hasPrefix("file:") ? x : "file:" + x` pattern that was copy-pasted across the MCP
    /// slab/assign verbs (an agent may pass either a plain path or a canonical file id).
    nonisolated static func ensureFile(_ id: String) -> String { id.hasPrefix("file:") ? id : file(id) }

    /// The owning FILE path of any node: a `file:` id → its path; a `fn:<path>#…` id → the path before the
    /// first `#`; anything else → nil. (A `fn:` id with no `#` yields nil — matches the original behaviour.)
    nonisolated static func fileOf(_ id: String) -> String? {
        if let p = filePath(id) { return p }
        if let body = functionID(id), let hash = body.firstIndex(of: "#") { return String(body[..<hash]) }
        return nil
    }
}

enum NodeKind: String, Codable, Sendable, CaseIterable {
    case folder, file, function, module, channel
}

enum EdgeKind: String, Codable, Sendable {
    case contains     // structural: dir→file, dir→subdir, file→function
    case imports      // file → module (package)
    case calls        // function → function
    case external     // function → channel
}

/// One node in the structure graph. `loc` is own LOC for files/functions, cumulative for folders, 0 for
/// modules/channels. `detail` carries the function kind, or "external"/"internal" for a module.
struct GraphNode: Sendable, Equatable {
    let id: String
    let kind: NodeKind
    let name: String
    let parent: String?     // canonical NodeID of the structural parent (nil for top-level dirs/modules/channels)
    let loc: Int
    let path: String?       // repo-relative path for folders/files
    let detail: String?
}

struct GraphEdge: Sendable, Equatable {
    let from: String
    let to: String
    let kind: EdgeKind
    let weight: Int
}

enum EdgeDirection: String { case out, `in`, both }

struct CodeGraph: Sendable {
    let nodes: [String: GraphNode]
    let edges: [GraphEdge]
    private let childrenByParent: [String: [String]]   // parent id → child ids (structural order)
    private let outByNode: [String: [GraphEdge]]        // dependency edges only (imports/calls/external)
    private let inByNode: [String: [GraphEdge]]

    static let empty = CodeGraph(nodes: [:], edges: [], childrenByParent: [:], outByNode: [:], inByNode: [:])

    // MARK: build

    static func build(repo: RepoModel?,
                      functionsByFile: [String: [FunctionSymbol]],
                      importsByFile: [String: [ImportSpec]],
                      callEdges: [CallEdge],
                      externalRefs: [ExternalRef]) -> CodeGraph {
        guard let repo else { return .empty }

        var nodes: [String: GraphNode] = [:]
        var children: [String: [String]] = [:]
        func contain(_ parent: String, _ child: String) { children[parent, default: []].append(child) }

        // Structural tree: folders → files → functions (reuse FileTree for cumulative LOC + hierarchy).
        func walk(_ node: FileTreeNode, parent: String?) {
            if node.isDir {
                let id = NodeID.dir(node.id)
                nodes[id] = GraphNode(id: id, kind: .folder, name: node.name, parent: parent, loc: node.loc, path: node.id, detail: nil)
                if let parent { contain(parent, id) }
                for c in node.children ?? [] { walk(c, parent: id) }
            } else {
                let id = NodeID.file(node.id)
                nodes[id] = GraphNode(id: id, kind: .file, name: node.name, parent: parent, loc: node.loc, path: node.id, detail: nil)
                if let parent { contain(parent, id) }
                for fn in functionsByFile[node.id] ?? [] {
                    let fid = NodeID.function(fn.id)
                    nodes[fid] = GraphNode(id: fid, kind: .function, name: fn.name, parent: id, loc: fn.loc, path: node.id, detail: fn.kind.rawValue)
                    contain(id, fid)
                }
            }
        }
        for top in FileTree.build(from: repo.files) { walk(top, parent: nil) }

        // Dependency edges, deduplicated with a count weight.
        // The dedup key is a STRUCT, not the interpolated "from|to|kind" string it used to be: that allocated
        // one fresh String per edge, which on a repo-scale graph is millions of heap allocations (gigabytes)
        // spent purely to index a dictionary. It is also a correctness fix — a path containing "|" could
        // previously collide two distinct edges onto one key.
        struct EdgeKey: Hashable { let from: String; let to: String; let kind: EdgeKind }
        var weights: [EdgeKey: GraphEdge] = [:]
        func addEdge(_ from: String, _ to: String, _ kind: EdgeKind) {
            guard nodes[from] != nil, nodes[to] != nil else { return }   // skip dangling endpoints
            let key = EdgeKey(from: from, to: to, kind: kind)
            if let e = weights[key] { weights[key] = GraphEdge(from: from, to: to, kind: kind, weight: e.weight + 1) }
            else { weights[key] = GraphEdge(from: from, to: to, kind: kind, weight: 1) }
        }

        // Modules (packages) + import edges.
        for (path, imps) in importsByFile {
            let fileID = NodeID.file(path)
            for imp in imps {
                let pid = NodeID.module(imp.module)
                if nodes[pid] == nil {
                    nodes[pid] = GraphNode(id: pid, kind: .module, name: imp.module, parent: nil, loc: 0, path: nil,
                                           detail: imp.isExternal ? "external" : "internal")
                }
                addEdge(fileID, pid, .imports)
            }
        }
        // Call edges (function → function).
        for ce in callEdges { addEdge(NodeID.function(ce.fromID), NodeID.function(ce.toID), .calls) }
        // External channels + edges.
        for er in externalRefs {
            let cid = NodeID.channel(er.channel)
            if nodes[cid] == nil {
                nodes[cid] = GraphNode(id: cid, kind: .channel, name: er.channel.rawValue, parent: nil, loc: 0, path: nil, detail: nil)
            }
            addEdge(NodeID.function(er.functionID), cid, .external)
        }

        let depEdges = Array(weights.values)
        var outByNode: [String: [GraphEdge]] = [:]
        var inByNode: [String: [GraphEdge]] = [:]
        for e in depEdges { outByNode[e.from, default: []].append(e); inByNode[e.to, default: []].append(e) }

        // Materialize `contains` into the public edge list too (so callers can see structure as edges).
        var allEdges = depEdges
        for (parent, kids) in children { for k in kids { allEdges.append(GraphEdge(from: parent, to: k, kind: .contains, weight: 1)) } }

        return CodeGraph(nodes: nodes, edges: allEdges, childrenByParent: children, outByNode: outByNode, inByNode: inByNode)
    }

    // MARK: queries

    func node(_ id: String) -> GraphNode? { nodes[id] }

    /// Top-level structural nodes (folders + root files), in structural order.
    var roots: [GraphNode] {
        nodes.values.filter { $0.parent == nil && ($0.kind == .folder || $0.kind == .file) }
            .sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
    }

    func children(of id: String) -> [GraphNode] {
        (childrenByParent[id] ?? []).compactMap { nodes[$0] }
    }

    /// Dependency edges (imports/calls/external — not `contains`) touching `id`.
    func dependencies(of id: String, direction: EdgeDirection) -> [GraphEdge] {
        switch direction {
        case .out:  return outByNode[id] ?? []
        case .in:   return inByNode[id] ?? []
        case .both: return (outByNode[id] ?? []) + (inByNode[id] ?? [])
        }
    }

    /// Filtered node search. `query` = case-insensitive substring on name or path; `under` = path prefix;
    /// `importsModule` = files that import that module. Returns up to `limit` matches + the total found.
    func find(kind: NodeKind?, query: String?, under: String?, importsModule: String?, limit: Int)
        -> (matches: [GraphNode], total: Int) {
        find(kind: kind, query: query, folders: under.map { [$0] } ?? [], importsModule: importsModule, limit: limit)
    }

    /// The same, with several path prefixes: a node under ANY of `folders` passes (none given: every path does).
    func find(kind: NodeKind?, query: String?, folders: [String], importsModule: String?, limit: Int)
        -> (matches: [GraphNode], total: Int) {
        let q = query?.lowercased()
        var importerSet: Set<String>?
        if let m = importsModule {
            let pid = NodeID.module(m)
            importerSet = Set((inByNode[pid] ?? []).filter { $0.kind == .imports }.map { $0.from })
        }
        var hits: [GraphNode] = []
        var total = 0
        for n in nodes.values {
            if let kind, n.kind != kind { continue }
            if let q, !(n.name.lowercased().contains(q) || (n.path?.lowercased().contains(q) ?? false)) { continue }
            if !folders.isEmpty, !(n.path.map { p in folders.contains { p.hasPrefix($0) } } ?? false) { continue }
            if let importerSet, !importerSet.contains(n.id) { continue }
            total += 1
            if hits.count < limit { hits.append(n) }
        }
        hits.sort { ($0.kind.rawValue, $0.path ?? $0.name, $0.name) < ($1.kind.rawValue, $1.path ?? $1.name, $1.name) }
        return (hits, total)
    }

    /// Unsorted file-only match for slab partitioning: skips all non-file nodes (functions, modules) and avoids the
    /// O(N log N) string sort of `find(...)` when callers only need the set of matching repo-relative file paths.
    func findFilePaths(query: String?, folders: [String], importsModule: String?) -> Set<String> {
        let q = query?.lowercased()
        var importerSet: Set<String>?
        if let m = importsModule {
            let pid = NodeID.module(m)
            importerSet = Set((inByNode[pid] ?? []).filter { $0.kind == .imports }.map { $0.from })
        }
        var out = Set<String>()
        for n in nodes.values where n.kind == .file {
            guard let p = n.path else { continue }
            if let q, !(n.name.lowercased().contains(q) || p.lowercased().contains(q)) { continue }
            if !folders.isEmpty, !folders.contains(where: { p.hasPrefix($0) }) { continue }
            if let importerSet, !importerSet.contains(n.id) { continue }
            out.insert(p)
        }
        return out
    }

    /// Counts per node kind + per edge kind (for `get_repo_summary`-style overviews).
    func counts() -> (nodes: [NodeKind: Int], edges: [EdgeKind: Int]) {
        var nc: [NodeKind: Int] = [:]
        for n in nodes.values { nc[n.kind, default: 0] += 1 }
        var ec: [EdgeKind: Int] = [:]
        for e in edges { ec[e.kind, default: 0] += 1 }
        return (nc, ec)
    }
}
