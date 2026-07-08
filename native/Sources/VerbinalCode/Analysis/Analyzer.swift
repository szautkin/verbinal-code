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
    /// Lines of `fullPath`, or nil if it's oversize (by `bytes` when known, else by the read) or won't decode.
    static func lines(fullPath: String, bytes: Int? = nil) -> [String]? {
        if let b = bytes, b >= maxAnalyzedBytes { return nil }
        guard let data = FileManager.default.contents(atPath: fullPath), data.count < maxAnalyzedBytes,
              let content = String(data: data, encoding: .utf8) else { return nil }
        return content.components(separatedBy: "\n")
    }
}

enum Analyzer {
    /// The analysis maps the caller commits into the `@Published` state on the main actor.
    struct AnalysisResult: Sendable {
        var functionsByFile: [String: [FunctionSymbol]]
        var importsByFile: [String: [ImportSpec]]
        var callEdges: [CallEdge]
        var externalRefs: [ExternalRef]
        var contentsByFile: [String: [String]]
    }

    /// What `run` computed off-main, for the caller to commit (or skip) on the main actor.
    enum Outcome: Sendable {
        /// A newer load superseded this analysis mid-flight (`Task.isCancelled`) — the caller commits nothing.
        case cancelled
        /// The warm fast-path painted the snapshot already (via `paintWarm`); these are the refilled source
        /// lines the live watcher needs (the caller assigns them into `contentsByFile`).
        case warm(contents: [String: [String]])
        /// A full analysis — the caller does the gen-gated commit of these maps + the rebuild trigger.
        case full(AnalysisResult)
    }

    /// Run the full-analysis pipeline off the main actor.
    /// - Parameters:
    ///   - repo: the loaded repo (files to analyze).
    ///   - readRoot: where to read file contents from (the extracted tree when time-travelling, else `repo.root`).
    ///   - live: only a live working-tree load reads/writes the persisted snapshot cache.
    ///   - freshOnly: `reanalyze()`'s one-shot — skip the warm cache and re-extract from source.
    ///   - projID / store: the MetaRepo project + file store the snapshot round-trips through (off-main).
    ///   - progress: fired (gen-gated, on the main actor by the caller) at each progress beat — `BuildProgress`
    ///     is constructed inside the caller's closure, exactly as before.
    ///   - paintWarm: fired once for the warm path's instant paint, BEFORE the source-line refill, with the
    ///     valid snapshot the caller assigns into the maps + bumps `sceneVersion` for.
    static func run(repo r: RepoModel, readRoot: String, live: Bool, freshOnly: Bool,
                    projID: String?, store: MetaRepoStore,
                    progress: @Sendable (AppModel.BuildProgress) async -> Void,
                    paintWarm: @Sendable (RepoSnapshot) async -> Void) async -> Outcome {
        // Warm fast-path: a valid persisted snapshot paints the board instantly, skipping the heavy
        // parse + call-graph + I/O scan. The source-line cache the live watcher needs is then refilled by
        // a plain read (no re-parse) — far cheaper than a full analyze.
        if live, !freshOnly, let projID, let snap = store.load(RepoSnapshot.self, .snapshot, project: projID),
           snap.isValid(for: r) {
            await paintWarm(snap)
            var warm: [String: [String]] = [:]
            for f in r.files {
                if Task.isCancelled { return .cancelled }
                let full = readRoot + "/" + f.path
                // Size-gate BEFORE reading (f.bytes was statted at load): the old order read a
                // 500MB blob into memory just to discard it — and force-downloaded dataless
                // iCloud files it was about to reject.
                if f.bytes < 1_500_000,
                   let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
                   let s = String(data: data, encoding: .utf8) {
                    warm[f.path] = s.components(separatedBy: "\n")
                }
            }
            return .warm(contents: warm)
        }

        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var contentsByFile: [String: [String]] = [:]
        let total = r.files.count
        // EXTRACT — embarrassingly parallel: each file's read + FunctionExtractor + ImportExtractor +
        // line-split is pure of the others. Fan out across cores, then merge in `r.files` order. The supersede
        // (`Task.isCancelled`) check brackets the region — `concurrentPerform` can't be cancelled mid-flight,
        // so a newer load is honoured immediately before and right after the parallel work, exactly where the
        // per-iteration check used to fire (the worst case is one wasted parallel pass, then we bail). Progress
        // brackets the band (0 → total): the region now finishes in a fraction of the old serial time, so the
        // intermediate every-16-files beats it used to emit would just flicker past.
        if Task.isCancelled { return .cancelled }
        await progress(AppModel.BuildProgress(phase: .analyzing, done: 0, total: total))
        struct FileExtract { let path: String; let syms: [FunctionSymbol]; let imps: [ImportSpec]; let lines: [String] }
        let extracted: [FileExtract?] = ParallelMerge.map(r.files) { f in
            guard let lines = SourceRead.lines(fullPath: readRoot + "/" + f.path, bytes: f.bytes) else { return nil }
            let content = lines.joined(separator: "\n")
            return FileExtract(path: f.path,
                               syms: FunctionExtractor.extract(path: f.path, content: content),
                               imps: ImportExtractor.extract(path: f.path, content: content),
                               lines: lines)
        }
        if Task.isCancelled { return .cancelled }   // a newer load superseded this analysis
        for fe in extracted {                        // merge in r.files order ⇒ identical to the serial pass
            guard let fe else { continue }
            if !fe.syms.isEmpty { functionsByFile[fe.path] = fe.syms }
            if !fe.imps.isEmpty { importsByFile[fe.path] = fe.imps }
            contentsByFile[fe.path] = fe.lines
        }
        await progress(AppModel.BuildProgress(phase: .analyzing, done: total, total: total))

        // Strings/comments blanked, once per file with functions — the body scans below (call edges +
        // effects) run on THIS, not raw source, so a token inside a string or comment ("https://…",
        // `runTask()`, `# fetch(`) can't manufacture a false edge or effect. Imports stay raw (their
        // specifiers live in quotes); contentsByFile stays raw (retained for the watcher + display).
        // Per-file pure (the tail of the extract band), so fanned out the same way and merged by key — the
        // resulting map is identical (keys disjoint, value depends only on that file's raw lines).
        if Task.isCancelled { return .cancelled }
        let maskKeys = functionsByFile.keys.sorted()
        let rawContents = contentsByFile          // immutable snapshot for the concurrent reads (CoW, O(1))
        let maskedSlices = ParallelMerge.map(maskKeys) { key in
            FunctionExtractor.maskedLines(rawContents[key] ?? [], path: key)
        }
        var maskedByFile: [String: [String]] = [:]
        maskedByFile.reserveCapacity(maskKeys.count)
        for (k, key) in maskKeys.enumerated() { maskedByFile[key] = maskedSlices[k] }

        // Call graph — the heaviest step (functions×matchers body scan), and the most parallel: the per-file
        // edge sets are independent (`fromID` is file-local, so unioning them is duplicate-free). Walk the
        // files in a STABLE (sorted) key order across cores, each file's edges into its own slot, then concat
        // in that key order — byte-identical run to run (`edges(forFile:)` returns a `Set`, so each slice is
        // also sorted by `(fromID,toID)`). Same multiset the serial dict-order loop produced (every consumer
        // treats edges as a set). Index is built once (a serial reduction, ~ms); cancellation + progress
        // bracket the parallel region since `concurrentPerform` can't be cancelled or report progress mid-flight.
        let fileCount = functionsByFile.count
        await progress(AppModel.BuildProgress(phase: .linking, done: 0, total: fileCount))
        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        if Task.isCancelled { return .cancelled }
        // Immutable snapshots so the concurrent closures capture stable `let`s (neither map is mutated past
        // here; CoW makes the bind O(1)). Shared by the edges and effects fan-outs below.
        let fns = functionsByFile, masked = maskedByFile
        let edgeKeys = fns.keys.sorted()
        let edgeSlices = ParallelMerge.map(edgeKeys) { key -> [CallEdge] in
            var e = CallGraph.edges(forFile: key, symbols: fns[key] ?? [],
                                    contentsByFile: masked, index: index)
            e.sort { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
            return e
        }
        if Task.isCancelled { return .cancelled }
        let callEdges: [CallEdge] = edgeSlices.flatMap { $0 }
        await progress(AppModel.BuildProgress(phase: .linking, done: fileCount, total: fileCount))

        // I/O classification — also per file, its own (smaller) band. Each function's classification depends
        // only on its own masked body, so the same stable-key fan-out + key-order concat applies; within a
        // file the refs stay in symbol order (as the serial inner loop emitted them), so the whole array is
        // deterministic and a multiset-match to serial.
        await progress(AppModel.BuildProgress(phase: .effects, done: 0, total: fileCount))
        if Task.isCancelled { return .cancelled }
        let effectKeys = fns.keys.sorted()
        let refSlices = ParallelMerge.map(effectKeys) { key -> [ExternalRef] in
            let lines = masked[key] ?? []
            var refs: [ExternalRef] = []
            for s in fns[key] ?? [] {
                let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                guard lo < hi else { continue }
                refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
            }
            return refs
        }
        if Task.isCancelled { return .cancelled }
        let externalRefs: [ExternalRef] = refSlices.flatMap { $0 }
        await progress(AppModel.BuildProgress(phase: .effects, done: fileCount, total: fileCount))
        await progress(AppModel.BuildProgress(phase: .composing))

        let result = AnalysisResult(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                    callEdges: callEdges, externalRefs: externalRefs, contentsByFile: contentsByFile)
        // Persist the derived representation so the next reopen of this repo paints instantly (off-main,
        // gzipped). Skipped while time-travelling — a historical commit must not overwrite the live cache.
        // Don't let a SUPERSEDED analysis clobber the warm-start cache (a newer load is in flight).
        if live, let projID, !Task.isCancelled {
            store.save(RepoSnapshot(files: r.files, functionsByFile: result.functionsByFile,
                                    importsByFile: result.importsByFile, callEdges: result.callEdges,
                                    externalRefs: result.externalRefs), .snapshot, project: projID)
        }
        return .full(result)
    }
}
