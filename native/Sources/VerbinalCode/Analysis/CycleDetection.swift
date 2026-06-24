import Foundation

/// Dependency-cycle detection over the (heuristic) call graph — the first of the shape grammar's diagnostic
/// overlays (`arc-dec/repo-to-3d-shape-grammar.md` §6.2 / §7). A cycle is a strongly-connected component:
/// at **function** level it surfaces mutual recursion / cyclic call clusters; lifted to **file** level it
/// surfaces files that mutually depend through cross-file calls — a genuine architectural smell.
///
/// Call edges are name-matched heuristics, so these are approximate by construction (consistent with the
/// grammar's "heuristic honesty" stance) — useful signal, not a proof.
enum CycleDetection {
    /// Tarjan's strongly-connected components, **iterative** (an explicit work stack, not recursion) so a
    /// deep call chain in a large repo can't overflow the native stack. Returns every SCC, singletons
    /// included; callers filter to the cyclic ones.
    static func stronglyConnectedComponents(nodes: Set<String>, adjacency: [String: [String]]) -> [[String]] {
        var counter = 0
        var index: [String: Int] = [:]
        var low: [String: Int] = [:]
        var onStack: Set<String> = []
        var sccStack: [String] = []
        var result: [[String]] = []

        for start in nodes where index[start] == nil {
            var work: [(v: String, child: Int)] = [(start, 0)]
            while let top = work.last {
                let v = top.v
                if top.child == 0 {                       // first time we reach v
                    index[v] = counter; low[v] = counter; counter += 1
                    sccStack.append(v); onStack.insert(v)
                }
                let children = adjacency[v] ?? []
                if top.child < children.count {
                    work[work.count - 1].child += 1
                    let w = children[top.child]
                    if index[w] == nil {
                        work.append((w, 0))               // descend into w
                    } else if onStack.contains(w) {
                        low[v] = min(low[v]!, index[w]!)  // back / cross edge to a node still on the stack
                    }
                } else {                                  // v's children exhausted
                    if low[v]! == index[v]! {              // v roots an SCC → pop it
                        var component: [String] = []
                        while let w = sccStack.popLast() {
                            onStack.remove(w); component.append(w)
                            if w == v { break }
                        }
                        result.append(component)
                    }
                    work.removeLast()
                    if let parent = work.last?.v { low[parent] = min(low[parent]!, low[v]!) }
                }
            }
        }
        return result
    }

    /// Cyclic **function** clusters: call-graph SCCs of size > 1, plus self-recursive functions (a size-1
    /// SCC with a self-loop is still a real cycle). Only CONFIDENT edges participate (see `confident(_:)`), so
    /// the name-only over-linking can't fabricate mutual recursion between coincidentally same-named functions.
    static func functionCycles(callEdges: [CallEdge]) -> [[String]] {
        var nodes = Set<String>()
        var adjacency: [String: [String]] = [:]
        var selfLoops = Set<String>()
        for e in confident(callEdges) {
            nodes.insert(e.fromID); nodes.insert(e.toID)
            if e.fromID == e.toID { selfLoops.insert(e.fromID) }
            else { adjacency[e.fromID, default: []].append(e.toID) }
        }
        var cycles = stronglyConnectedComponents(nodes: nodes, adjacency: adjacency).filter { $0.count > 1 }
        for s in selfLoops where !cycles.contains(where: { $0.contains(s) }) { cycles.append([s]) }
        return cycles
    }

    /// Cyclic **file** dependencies: lift cross-file call edges to file→file edges, then take SCCs of size
    /// > 1 — each group is a set of files that mutually depend through calls. (Intra-file recursion is not
    /// a file cycle, so same-file edges are dropped.) Only CONFIDENT edges participate (see `confident(_:)`):
    /// a file cycle closed solely by an ambiguous 3-char-name link is manufactured, not a real smell.
    static func fileCycles(callEdges: [CallEdge]) -> [[String]] {
        var nodes = Set<String>()
        var adjacency: [String: Set<String>] = [:]
        for e in confident(callEdges) {
            guard let a = SymbolID.file(of: e.fromID), let b = SymbolID.file(of: e.toID), a != b else { continue }
            nodes.insert(a); nodes.insert(b)
            adjacency[a, default: []].insert(b)
        }
        return stronglyConnectedComponents(nodes: nodes, adjacency: adjacency.mapValues(Array.init))
            .filter { $0.count > 1 }
    }

    /// Drops the manufactured edges of the name-only over-linking (see `CallGraph`) using only what the edge
    /// endpoints reveal — no symbol index is passed here. A target NAME is treated as ambiguous when it appears
    /// on call-target nodes in MORE THAN ONE distinct file; a CROSS-file edge to such a name is untrustworthy
    /// (one call site fanned out to every same-named function) and is removed. Same-file edges and cross-file
    /// edges to a uniquely-named target are kept, so genuine recursion / file cycles still surface.
    static func confident(_ edges: [CallEdge]) -> [CallEdge] {
        var filesByName: [String: Set<String>] = [:]
        for e in edges {
            if let to = SymbolID.parse(e.toID) { filesByName[to.name, default: []].insert(to.file) }
        }
        return edges.filter { edge in
            guard let to = SymbolID.parse(edge.toID) else { return true }
            let crossFile = SymbolID.file(of: edge.fromID) != to.file
            let ambiguous = (filesByName[to.name]?.count ?? 0) > 1
            return !(crossFile && ambiguous)
        }
    }
}
