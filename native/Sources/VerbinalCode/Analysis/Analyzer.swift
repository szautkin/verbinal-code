import Foundation

/// The heavy, off-main *computation* of a full repo analysis — the read+parse loop (FunctionExtractor /
/// ImportExtractor), the string/comment-masked source build, the call-graph (CallGraph.buildIndex + edges),
/// the I/O classification (ExternalClassifier), the warm-snapshot fast path, and the snapshot read/write.
///
/// Pure of `AppModel`: a non-isolated `enum` whose one entry point returns an `Outcome` *value*. It mirrors
/// `IncrementalAnalysis` (which already does this for the incremental path) for the FULL path. The supersede
/// gate (`loadGen`), the `@Published` analysis maps, and the @MainActor commit all stay on `AppModel`; the
/// progress-bar hops and the warm path's instant paint are kept *byte-equivalent* by firing AppModel-supplied
/// callbacks at exactly the points they ran before — so the model still owns every `objectWillChange` /
/// `sceneVersion` trigger and the off-main → @MainActor ordering is unchanged.
/// The one size-gated source read for analysis: stat-implied via `bytes`, then read + decode only when
/// under the cap. The 1.5MB literal + the read/decode dance were copy-pasted across the warm path, the
/// parallel extract, and the incremental watcher reader.
enum SourceRead {
    static let maxAnalyzedBytes = 1_500_000
    /// Raw text of `fullPath`, or nil if it's oversize (by `bytes` when known, else by the read) or won't
    /// decode. Callers that only feed the extractors should use THIS and never split: one `[String]` per
    /// file costs a separate heap allocation per line, which is the dominant cost of analysing a huge repo.
    static func content(fullPath: String, bytes: Int? = nil) -> String? {
        if let b = bytes, b >= maxAnalyzedBytes { return nil }
        guard let data = FileManager.default.contents(atPath: fullPath), data.count < maxAnalyzedBytes,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// Lines of `fullPath`, or nil if it's oversize (by `bytes` when known, else by the read) or won't decode.
    static func lines(fullPath: String, bytes: Int? = nil) -> [String]? {
        content(fullPath: fullPath, bytes: bytes)?.components(separatedBy: "\n")
    }
}

enum Analyzer {
    /// Above this file count the whole-repo call graph is skipped — see the SCALE GATE note in `run`. Matches
    /// `AppModel.aggregateAboveFiles`: the same judgement ("this checkout is a federation, not a project")
    /// drives both aggregating the board and declining to name-match calls across it.
    static let maxCallGraphFiles = 60_000

    /// THE scale-gate predicate. One definition, because three places must agree on it: the full analysis
    /// (`run`), the live watcher (`AppModel.applyRepoChanges` → `IncrementalAnalysis.apply`), and every surface
    /// that has to SAY the graph is off rather than present an empty one as an answer (`AppModel.callGraphOff`).
    static func skipsCallGraph(fileCount: Int, limit: Int = maxCallGraphFiles) -> Bool { fileCount > limit }

    /// How many slices each parallel band is reported in. ~40 gives a bar that visibly advances a couple of
    /// times a second on a huge repo without the barriers costing measurable throughput.
    static let progressSlices = 40
    /// Fewest items a slice may carry. Each item here is a file read + parse, so ~100 per slice keeps every
    /// core busy while still giving a small repo a handful of beats.
    static let minItemsPerSlice = 100

    /// `ParallelMerge.map` over `inputs`, but in slices, awaiting `report(done)` between them so the bar MOVES
    /// during the work instead of jumping when it finishes. A single whole-band `map` is why "Analyzing files"
    /// sat at 6% for 34 s on a 506k-file checkout and then snapped to 50%.
    ///
    /// The result is identical to one `ParallelMerge.map`: slices are taken in order, each slice is itself
    /// order-preserving, and they are concatenated in order — so determinism is unchanged. `transform` must
    /// stay pure of the others (same contract as `map`), since slicing only changes *when* work runs, never
    /// what it depends on. Cancellation is honoured at slice boundaries, which also makes a superseded load
    /// bail in a fraction of a band instead of after the whole one.
    static func mapReporting<In: Sendable, Out: Sendable>(
        _ inputs: [In],
        slices: Int = progressSlices,
        report: (Int) async -> Void,
        _ transform: @Sendable (In) -> Out
    ) async -> [Out]? {
        let n = inputs.count
        guard n > 0 else { return [] }
        // Never slice so finely that a slice stops parallelising: `ParallelMerge.map` runs serially below
        // `minParallel`, so blindly cutting a 200-file repo into 40 pieces would trade a smooth bar for a
        // fully serial analysis. Below `minItemsPerSlice` items we take one slice — byte-identical to the
        // old single `map`, just with one beat.
        let effectiveSlices = min(slices, max(1, n / minItemsPerSlice))
        let sliceSize = max(1, (n + effectiveSlices - 1) / effectiveSlices)
        var out: [Out] = []
        out.reserveCapacity(n)
        var start = 0
        while start < n {
            if Task.isCancelled { return nil }
            let end = min(n, start + sliceSize)
            out.append(contentsOf: ParallelMerge.map(Array(inputs[start..<end]), transform))
            start = end
            await report(out.count)
        }
        return out
    }

    /// The analysis maps the caller commits into the `@Published` state on the main actor.
    struct AnalysisResult: Sendable {
        var functionsByFile: [String: [FunctionSymbol]]
        var importsByFile: [String: [ImportSpec]]
        var callEdges: [CallEdge]
        var externalRefs: [ExternalRef]
        /// Per file, parallel to its functions: the names each calls (`FileRecord.calls`) — so a later change re-links
        /// the call graph without reading any source. Empty past the call-graph gate (no graph to re-link).
        var callsByFile: [String: [[String]]] = [:]
        /// How many files the store answered and how many had to be read (the probe and the activity bar say so).
        var kept = 0, read = 0
    }

    /// What `run` computed off-main, for the caller to commit (or skip) on the main actor.
    enum Outcome: Sendable {
        /// A newer load superseded this analysis mid-flight (`Task.isCancelled`) — the caller commits nothing.
        case cancelled
        /// A full analysis — the caller does the gen-gated commit of these maps + the rebuild trigger.
        case full(AnalysisResult)
    }

    /// The per-file work is sliced this fine for the bar: small enough to advance in small steps, big enough to
    /// keep every core busy.
    static let minFilesPerSlice = 25

    /// Run the analysis off the main actor (optimization plan B2). Every file's record comes from the analysis store
    /// when its stamp and analysis version match, else from its source (read, extracted, masked, classified, its
    /// calls collected — `FileRecord.analyze`) and is kept. The call graph is then resolved from the records' called
    /// names: no source is read twice, and nothing is read at all for a file that hasn't changed.
    /// - Parameters:
    ///   - live: only a live working tree is kept in the store (a historical commit's files would overwrite it).
    ///   - freshOnly: `reanalyze()` — derive every file again (and keep the result).
    static func run(repo r: RepoModel, readRoot: String, live: Bool, freshOnly: Bool,
                    analysisStore: AnalysisStore?,
                    maxCallGraphFiles: Int = Analyzer.maxCallGraphFiles,
                    progress: @escaping @Sendable (AppModel.BuildProgress) async -> Void) async -> Outcome {
        let store = live ? analysisStore : nil
        let analyzable = r.files.filter { FunctionExtractor.handles(path: $0.path) || ImportExtractor.handles(path: $0.path) }
        let total = analyzable.count
        let skipCallGraph = skipsCallGraph(fileCount: r.files.count, limit: maxCallGraphFiles)
        @Sendable func beat(_ phase: AppModel.BuildProgress.Phase, _ done: Int, _ of: Int) -> AppModel.BuildProgress {
            AppModel.BuildProgress(phase: phase, done: done, total: of, linkingSkipped: skipCallGraph)
        }
        if Task.isCancelled { return .cancelled }
        await progress(beat(.analyzing, 0, total))

        // READ what changed — every core, in slices so the bar advances (kept files cost nothing and fill it at once).
        let made = await FileRecords.make(analyzable, root: readRoot, store: store, reuse: !freshOnly,
                                          exactLOC: r.files.count <= RepoLoader.fastStatAboveFiles,
                                          minPerSlice: minFilesPerSlice,
                                          progress: { done, of, kept in await progress(beat(.analyzing, kept + done, max(1, kept + of))) })
        guard let made else { return .cancelled }
        await progress(beat(.analyzing, total, max(1, total)))

        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var callsByFile: [String: [[String]]] = [:]
        var recordByFile: [String: FileRecord] = [:]
        for (p, rec) in made.records {
            if !rec.functions.isEmpty { functionsByFile[p] = rec.functions; recordByFile[p] = rec }
            if !rec.imports.isEmpty { importsByFile[p] = rec.imports }
        }
        // The outside world each function touches, in a stable order: by file, then by function (as before).
        let fileOrder = skipCallGraph ? made.records.map(\.path) : functionsByFile.keys.sorted()
        var externalRefs: [ExternalRef] = []
        for p in fileOrder { if let rec = recordByFile[p] { externalRefs.append(contentsOf: rec.refs) } }

        var callEdges: [CallEdge] = []
        if !skipCallGraph {
            for (p, rec) in recordByFile { callsByFile[p] = rec.calls }
            let fileCount = functionsByFile.count
            await progress(beat(.linking, 0, max(1, fileCount)))
            let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
            if Task.isCancelled { return .cancelled }
            let fns = functionsByFile, calls = callsByFile
            let edgeKeys = fns.keys.sorted()
            guard let edgeSlices = await mapReporting(edgeKeys, report: { done in
                await progress(beat(.linking, done, max(1, edgeKeys.count)))
            }, { key -> [CallEdge] in
                var e = CallGraph.edges(symbols: fns[key] ?? [], calls: calls[key] ?? [], index: index)
                e.sort { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
                return e
            }) else { return .cancelled }
            callEdges = edgeSlices.flatMap { $0 }
            await progress(beat(.linking, fileCount, max(1, fileCount)))
        }
        await progress(beat(.composing, 1, 1))
        // Files the store knows that the listing no longer has: forgotten (a rename, a delete, a branch switch).
        if let store, !Task.isCancelled { store.forget(keeping: Set(r.files.map(\.path))) }
        if let store, r.files.count <= RepoLoader.fastStatAboveFiles { store.keepLineCounts(r.files) }
        return .full(AnalysisResult(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                    callEdges: callEdges, externalRefs: externalRefs, callsByFile: callsByFile,
                                    kept: made.kept, read: made.read))
    }
}
