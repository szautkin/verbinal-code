import Foundation

/// Patches the analysis maps for just the files that changed on disk, leaving every other file's cached
/// results untouched — the heart of the "optimized, don't overload" watcher. Pure (no `AppModel`, no
/// disk: `readLines` is injected), so it unit-tests with in-memory fixtures.
///
/// The call graph is **spliced** when no function identities changed (a body-only edit → only that
/// file's outgoing edges can differ), and otherwise **rebuilt from the in-memory contents cache** (an
/// add / remove / rename / line-shift can make untouched files' edges resolve differently). Either way
/// it never re-reads unchanged files from disk.
enum IncrementalAnalysis {
    struct Result {
        var functionsByFile: [String: [FunctionSymbol]]
        var importsByFile: [String: [ImportSpec]]
        var contentsByFile: [String: [String]]
        var callEdges: [CallEdge]
        var externalRefs: [ExternalRef]
        /// Per file, parallel to its functions: the names each calls (`FileRecord.calls`). The call graph re-links from
        /// these — a rename re-links the whole repo without reading one line of source (optimization plan B4).
        var callsByFile: [String: [[String]]] = [:]
    }

    /// Patch the analysis with the touched files' NEW records (made through the analysis store, which kept them) and
    /// the removed files. Every other file's results stay as they are. The call graph is **spliced** when no function
    /// identity changed (a body-only edit → only those files' outgoing edges differ), else **re-linked** from every
    /// file's called names. `callsFor`: a file's called names when `base` has none for it (an old analysis).
    static func patch(records: [String: FileRecord], removed: Set<String>, base: Result, buildCallGraph: Bool = true,
                      callsFor: (String) -> [[String]]? = { _ in nil }) -> Result {
        var fbf = base.functionsByFile, ibf = base.importsByFile, calls = base.callsByFile, cbf = base.contentsByFile
        let touched = Set(records.keys)
        // The OLD function ids of every file about to change — their stale edges and refs are dropped by id.
        let droppedIds = Set(touched.union(removed).flatMap { (base.functionsByFile[$0] ?? []).map { $0.id } })
        for f in removed { fbf[f] = nil; ibf[f] = nil; calls[f] = nil; cbf[f] = nil }
        for (f, rec) in records {
            fbf[f] = rec.functions.isEmpty ? nil : rec.functions
            ibf[f] = rec.imports.isEmpty ? nil : rec.imports
            calls[f] = rec.functions.isEmpty ? nil : rec.calls
        }
        func callsOf(_ f: String) -> [[String]] { calls[f] ?? callsFor(f) ?? [] }

        let callEdges: [CallEdge]
        if !buildCallGraph {
            callEdges = []   // gated off — a federation builds no whole-repo graph, so a save must not grow one
        } else if Set(base.functionsByFile.values.flatMap { $0.map(\.id) }) == Set(fbf.values.flatMap { $0.map(\.id) }) {
            // Only bodies changed → recompute just the touched files' outgoing edges; everyone else's are unaffected.
            let index = CallGraph.buildIndex(functionsByFile: fbf)
            var kept = base.callEdges.filter { !droppedIds.contains($0.fromID) }
            for f in touched.sorted() where fbf[f] != nil {   // deterministic: touched-set order isn't stable
                kept.append(contentsOf: CallGraph.edges(symbols: fbf[f]!, calls: callsOf(f), index: index)
                    .sorted { ($0.fromID, $0.toID) < ($1.fromID, $1.toID) })
            }
            callEdges = kept
        } else {
            // An add / remove / rename / line-shift: untouched files' calls can resolve differently — re-link them all,
            // from their kept called names (CPU only, no source).
            let index = CallGraph.buildIndex(functionsByFile: fbf)
            callEdges = fbf.keys.sorted().flatMap { f in
                CallGraph.edges(symbols: fbf[f] ?? [], calls: callsOf(f), index: index)
                    .sorted { ($0.fromID, $0.toID) < ($1.fromID, $1.toID) }
            }
        }

        // I/O refs: drop the changed files' old refs, add the touched files' new ones.
        var externalRefs = base.externalRefs.filter { !droppedIds.contains($0.functionID) }
        for f in touched.sorted() { externalRefs.append(contentsOf: records[f]?.refs ?? []) }

        return Result(functionsByFile: fbf, importsByFile: ibf, contentsByFile: cbf,
                      callEdges: callEdges, externalRefs: externalRefs, callsByFile: calls)
    }

    /// From source lines (tests and in-memory fixtures): the touched files' records derived from `readLines`, their
    /// lines kept; a file `base` has no called names for gets them from its kept lines or `readLines`.
    /// - Parameters:
    ///   - buildCallGraph: false when the repo is past the scale gate (`Analyzer.skipsCallGraph`).
    static func apply(touched: Set<String>, removed: Set<String>, base: Result,
                      buildCallGraph: Bool = true,
                      readLines: (String) -> [String]?) -> Result {
        var records: [String: FileRecord] = [:]
        var withLines = base
        for f in touched {
            guard let lines = readLines(f) else { records[f] = FileRecord(); withLines.contentsByFile[f] = nil; continue }
            records[f] = FileRecord.analyze(path: f, content: lines.joined(separator: "\n"))
            withLines.contentsByFile[f] = lines
        }
        let kept = withLines.contentsByFile
        return patch(records: records, removed: removed, base: withLines, buildCallGraph: buildCallGraph) { f in
            guard let syms = base.functionsByFile[f], let raw = kept[f] ?? readLines(f) else { return nil }
            let masked = FunctionExtractor.maskedLines(raw, path: f)
            return syms.map { CallGraph.body(of: $0, in: masked).map(CallGraph.rawCalledNames) ?? [] }
        }
    }
}
