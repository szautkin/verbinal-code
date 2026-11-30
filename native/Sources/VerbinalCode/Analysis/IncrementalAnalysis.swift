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
    }

    /// - Parameters:
    ///   - touched: files added or modified (re-parsed from `readLines`).
    ///   - removed: files deleted (dropped from every map).
    ///   - base: the current cached analysis to patch.
    ///   - readLines: source lines for a repo-relative path, or nil if unreadable (treated as empty).
    ///   - buildCallGraph: false when the repo is past the scale gate (`Analyzer.skipsCallGraph`). The full
    ///     analysis built no call graph for it, so the watcher must not grow one either: splicing would show
    ///     arcs from just the edited file (a partial graph that reads as the whole truth), and the rebuild
    ///     branch would run the very whole-repo `CallGraph.extract` the gate exists to prevent — on a save.
    static func apply(touched: Set<String>, removed: Set<String>, base: Result,
                      buildCallGraph: Bool = true,
                      readLines: (String) -> [String]?) -> Result {
        var fbf = base.functionsByFile, ibf = base.importsByFile, cbf = base.contentsByFile

        // The OLD function ids of every file we're about to change — lets us drop exactly their stale
        // edges/refs without parsing id strings.
        let droppedIds = Set(touched.union(removed).flatMap { (base.functionsByFile[$0] ?? []).map { $0.id } })

        for f in removed { fbf[f] = nil; ibf[f] = nil; cbf[f] = nil }
        for f in touched {
            guard let lines = readLines(f) else { fbf[f] = nil; ibf[f] = nil; cbf[f] = nil; continue }
            let content = lines.joined(separator: "\n")
            let syms = FunctionExtractor.extract(path: f, content: content)
            let imps = ImportExtractor.extract(path: f, content: content)
            fbf[f] = syms.isEmpty ? nil : syms
            ibf[f] = imps.isEmpty ? nil : imps
            cbf[f] = lines
        }

        let oldIDs = Set(base.functionsByFile.values.flatMap { $0.map { $0.id } })
        let newIDs = Set(fbf.values.flatMap { $0.map { $0.id } })

        // Strings/comments blanked for the body scans (call edges + effects) so a token inside a string or
        // comment can't manufacture a false edge/effect — see the FP-free note in CodeGraph. Built only for
        // the files actually scanned, so the body-only-edit splice fast-path stays cheap. (Imports + the
        // retained contentsByFile stay raw.)
        func maskedMap<S: Sequence>(_ files: S) -> [String: [String]] where S.Element == String {
            var m: [String: [String]] = [:]
            // Cache miss → re-read: the retained cache is memory-capped (huge files aren't kept),
            // so the full-rebuild path must fall back to disk instead of silently losing edges.
            for f in files { if let raw = cbf[f] ?? readLines(f) { m[f] = FunctionExtractor.maskedLines(raw, path: f) } }
            return m
        }
        let maskedTouched = maskedMap(touched)   // masked source for the touched files' body scans

        let callEdges: [CallEdge]
        if !buildCallGraph {
            callEdges = []   // gated off — see `buildCallGraph`
        } else if oldIDs == newIDs {
            // Only bodies changed → recompute just the touched files' outgoing edges; everyone else's are
            // unaffected (their bodies didn't change and their targets keep the same ids).
            let index = CallGraph.buildIndex(functionsByFile: fbf)
            var kept = base.callEdges.filter { !droppedIds.contains($0.fromID) }
            for f in touched.sorted() where fbf[f] != nil {   // deterministic: touched-set order isn't stable
                let slice = CallGraph.edges(forFile: f, symbols: fbf[f]!, contentsByFile: maskedTouched, index: index)
                    .sorted { ($0.fromID, $0.toID) < ($1.fromID, $1.toID) }
                kept.append(contentsOf: slice)
            }
            callEdges = kept
        } else {
            callEdges = CallGraph.extract(functionsByFile: fbf, contentsByFile: maskedMap(fbf.keys))   // from cache, CPU-only
        }

        // I/O refs: drop the changed files' old refs, recompute for the touched (still-present) files.
        var externalRefs = base.externalRefs.filter { !droppedIds.contains($0.functionID) }
        for f in touched {
            guard let syms = fbf[f], let lines = maskedTouched[f] else { continue }
            for s in syms {
                let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                guard lo < hi else { continue }
                externalRefs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
            }
        }

        return Result(functionsByFile: fbf, importsByFile: ibf, contentsByFile: cbf,
                      callEdges: callEdges, externalRefs: externalRefs)
    }
}
