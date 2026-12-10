import Foundation

/// Tier 2 — the call graph of ONE island, for a repo whose whole-repo graph is gated off.
///
/// Past `Analyzer.maxCallGraphFiles` the repo-wide graph is not built: name matching across a federation of
/// unrelated projects links things that merely share a word, and it does not fit in memory. Inside one island it
/// is an ordinary repo's call graph again — `tools/` in Chromium is 6,667 files with 17,580 Python functions — so
/// entering an island builds exactly that: the island's functions, resolved against each other only. A call that
/// leaves the island resolves to nothing (cross-island coupling is drawn by the island links, from imports), so
/// every edge it draws is one the island itself contains.
enum IslandCallGraph {
    /// The edges among `islandFiles`' functions. Masked source comes from `cachedLines` when present (the analyzer's
    /// memory-capped cache) and otherwise from `readLines` — the same cache-or-disk contract the watcher uses.
    /// Deterministic: sorted by (from, to).
    static func build(islandFiles: [String], functionsByFile: [String: [FunctionSymbol]],
                      cachedLines: [String: [String]], readLines: (String) -> [String]?) -> [CallEdge] {
        let island = Set(islandFiles)
        var fbf: [String: [FunctionSymbol]] = [:]
        for (f, syms) in functionsByFile where island.contains(f) && !syms.isEmpty { fbf[f] = syms }
        guard !fbf.isEmpty else { return [] }
        var masked: [String: [String]] = [:]
        for f in fbf.keys.sorted() {
            guard let raw = cachedLines[f] ?? readLines(f) else { continue }
            masked[f] = FunctionExtractor.maskedLines(raw, path: f)
        }
        return CallGraph.extract(functionsByFile: fbf, contentsByFile: masked)
            .sorted { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
    }

    /// The same edges from the island's kept called names (`FileRecord.calls`, made through the analysis store):
    /// entering an island again reads no source at all (optimization plan B4). A file with functions but no called
    /// names here resolves nothing — the caller makes them through the store first.
    static func build(islandFiles: [String], functionsByFile: [String: [FunctionSymbol]],
                      calls: [String: [[String]]]) -> [CallEdge] {
        let island = Set(islandFiles)
        var fbf: [String: [FunctionSymbol]] = [:]
        for (f, syms) in functionsByFile where island.contains(f) && !syms.isEmpty { fbf[f] = syms }
        guard !fbf.isEmpty else { return [] }
        let index = CallGraph.buildIndex(functionsByFile: fbf)
        return fbf.keys.sorted().flatMap { f in CallGraph.edges(symbols: fbf[f]!, calls: calls[f] ?? [], index: index) }
            .sorted { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
    }
}
