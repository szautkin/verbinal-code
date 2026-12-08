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
                    maxCallGraphFiles: Int = Analyzer.maxCallGraphFiles,
                    progress: @Sendable (AppModel.BuildProgress) async -> Void,
                    paintWarm: @Sendable (RepoSnapshot) async -> Void) async -> Outcome {
        // Warm fast-path: a valid persisted snapshot paints the board instantly, skipping the heavy
        // parse + call-graph + I/O scan. The source-line cache the live watcher needs is then refilled by
        // a plain read (no re-parse) — far cheaper than a full analyze.
        if live, !freshOnly, let projID, let snap = store.load(RepoSnapshot.self, .snapshot, project: projID),
           snap.isValid(for: r) {
            await paintWarm(snap)
            // Refill the watcher's source cache WITHIN the byte budget as we go, rather than reading the
            // whole repo and trimming afterwards: on a 506k-file checkout the untrimmed map is several GB of
            // `[String]` built only to be thrown away, read one file at a time. Once the budget is spent we
            // stop reading entirely — a cache miss re-reads from disk by contract
            // (`IncrementalAnalysis.maskedMap`). `r.files` is already in deterministic order from the loader,
            // so the retained prefix is stable across runs.
            var warm: [String: [String]] = [:]
            var warmBytes = 0
            for f in r.files {
                if Task.isCancelled { return .cancelled }
                if warmBytes >= AppModel.maxCachedTotalBytes { break }
                // Size-gate BEFORE reading (f.bytes was statted at load): the old order read a
                // 500MB blob into memory just to discard it — and force-downloaded dataless
                // iCloud files it was about to reject.
                guard f.bytes < SourceRead.maxAnalyzedBytes, f.bytes <= AppModel.maxCachedFileBytes else { continue }
                if let data = FileManager.default.contents(atPath: readRoot + "/" + f.path),
                   data.count < SourceRead.maxAnalyzedBytes,
                   let s = String(data: data, encoding: .utf8) {
                    warm[f.path] = s.components(separatedBy: "\n")
                    warmBytes += data.count
                }
            }
            return .warm(contents: warm)
        }

        var functionsByFile: [String: [FunctionSymbol]] = [:]
        var importsByFile: [String: [ImportSpec]] = [:]
        var contentsByFile: [String: [String]] = [:]
        // Only files SOME extractor handles are worth opening. Everything else — .md, .json, .java, .png,
        // .sha1, generated data — is read, UTF-8 decoded and thrown away for nothing: 63% of a Chromium
        // checkout, ~3 GB of text. Skipping them changes no output at all (both extractors return [] for
        // them, and `contentsByFile` only retains files WITH functions), it just stops the work.
        //
        // The predicate comes from each extractor's OWN dispatch (`handles(path:)`), never a list copied
        // here — a language added to either one widens this automatically, instead of its files silently
        // never being read again.
        let analyzable = r.files.filter { FunctionExtractor.handles(path: $0.path) || ImportExtractor.handles(path: $0.path) }
        // The bar counts the files actually being opened. Counting all of them would race through the
        // skipped 63% and then crawl — a dishonest bar in the other direction.
        let total = analyzable.count
        // Decided up front so EVERY progress beat carries it: with the call graph gated off, the bar must
        // spend the linking band on the work that replaces it rather than jumping over it.
        let skipCallGraph = skipsCallGraph(fileCount: r.files.count, limit: maxCallGraphFiles)
        func beat(_ phase: AppModel.BuildProgress.Phase, _ done: Int, _ of: Int) -> AppModel.BuildProgress {
            AppModel.BuildProgress(phase: phase, done: done, total: of, linkingSkipped: skipCallGraph)
        }
        // EXTRACT — embarrassingly parallel: each file's read + FunctionExtractor + ImportExtractor +
        // line-split is pure of the others. Fan out across cores, then merge in `r.files` order. The supersede
        // (`Task.isCancelled`) check brackets the region — `concurrentPerform` can't be cancelled mid-flight,
        // so a newer load is honoured immediately before and right after the parallel work, exactly where the
        // per-iteration check used to fire (the worst case is one wasted parallel pass, then we bail). Progress
        // brackets the band (0 → total): the region now finishes in a fraction of the old serial time, so the
        // intermediate every-16-files beats it used to emit would just flicker past.
        if Task.isCancelled { return .cancelled }
        await progress(beat(.analyzing, 0, total))

        var callEdges: [CallEdge] = []
        var externalRefs: [ExternalRef] = []

        if skipCallGraph {
            // FEDERATION LOW-MEMORY STREAMING PATH (> maxCallGraphFiles, e.g. 507k-file Chromium):
            // Fuse extract + mask + ExternalClassifier inside each per-file worker and merge slice-by-slice,
            // freeing raw & masked line arrays immediately per file instead of holding 8–12 GB in RAM.
            // `contentsByFile` retains at most a 32 MB prefix for watcher hot-hits (misses re-read from disk).
            let federationLineBudget = min(AppModel.maxCachedTotalBytes, 32 * 1_024 * 1_024)
            var cachedLineBytes = 0
            struct FedExtract: Sendable {
                let path: String
                let syms: [FunctionSymbol]
                let imps: [ImportSpec]
                let refs: [ExternalRef]
                let lines: [String]?
                let bytes: Int
            }
            let effectiveSlices = min(progressSlices, max(1, total / minItemsPerSlice))
            let sliceSize = max(1, (total + effectiveSlices - 1) / effectiveSlices)
            var start = 0
            while start < total {
                if Task.isCancelled { return .cancelled }
                let end = min(total, start + sliceSize)
                let stillCachingLines = cachedLineBytes < federationLineBudget
                let sliceResults: [FedExtract?] = ParallelMerge.map(Array(analyzable[start..<end])) { f in
                    guard let content = SourceRead.content(fullPath: readRoot + "/" + f.path, bytes: f.bytes) else { return nil }
                    let syms = FunctionExtractor.extract(path: f.path, content: content)
                    let imps = ImportExtractor.extract(path: f.path, content: content)
                    var refs: [ExternalRef] = []
                    var keptLines: [String]? = nil
                    if !syms.isEmpty {
                        let rawLines = content.components(separatedBy: "\n")
                        let masked = FunctionExtractor.maskedLines(rawLines, path: f.path)
                        for s in syms {
                            let lo = max(0, s.startLine - 1), hi = min(masked.count, s.endLine)
                            guard lo < hi else { continue }
                            refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(masked[lo..<hi])))
                        }
                        if stillCachingLines && f.bytes <= AppModel.maxCachedFileBytes {
                            keptLines = rawLines
                        }
                    }
                    return FedExtract(path: f.path, syms: syms, imps: imps, refs: refs, lines: keptLines, bytes: f.bytes)
                }
                for fe in sliceResults {
                    guard let fe else { continue }
                    if !fe.syms.isEmpty { functionsByFile[fe.path] = fe.syms }
                    if !fe.imps.isEmpty { importsByFile[fe.path] = fe.imps }
                    if !fe.refs.isEmpty { externalRefs.append(contentsOf: fe.refs) }
                    if let lines = fe.lines, cachedLineBytes + fe.bytes <= federationLineBudget {
                        contentsByFile[fe.path] = lines
                        cachedLineBytes += fe.bytes
                    }
                }
                start = end
                await progress(beat(.analyzing, start, total))
            }
            let fileCount = functionsByFile.count
            await progress(beat(.masking, max(1, fileCount), max(1, fileCount)))
            await progress(beat(.linking, fileCount, fileCount))
            await progress(beat(.effects, fileCount, fileCount))
            await progress(beat(.composing, 1, 1))
        } else {
            struct FileExtract { let path: String; let syms: [FunctionSymbol]; let imps: [ImportSpec]; let lines: [String]? }
            let extracted: [FileExtract?]? = await mapReporting(analyzable, report: { done in
                await progress(beat(.analyzing, done, total))
            }) { f in
                // Read ONCE as text. The old code split every file into `[String]` and then joined it back to
                // feed the extractors — two full copies of the whole repo, per file.
                guard let content = SourceRead.content(fullPath: readRoot + "/" + f.path, bytes: f.bytes) else { return nil }
                let syms = FunctionExtractor.extract(path: f.path, content: content)
                return FileExtract(path: f.path, syms: syms,
                                   imps: ImportExtractor.extract(path: f.path, content: content),
                                   lines: syms.isEmpty ? nil : content.components(separatedBy: "\n"))
            }
            guard let extracted else { return .cancelled }   // a newer load superseded this analysis
            for fe in extracted {                        // `filter` preserves r.files order ⇒ same merge as before
                guard let fe else { continue }
                if !fe.syms.isEmpty { functionsByFile[fe.path] = fe.syms }
                if !fe.imps.isEmpty { importsByFile[fe.path] = fe.imps }
                if let lines = fe.lines { contentsByFile[fe.path] = lines }
            }

            if Task.isCancelled { return .cancelled }
            let maskKeys = functionsByFile.keys.sorted()
            let rawContents = contentsByFile          // immutable snapshot for the concurrent reads (CoW, O(1))
            await progress(beat(.masking, 0, max(1, maskKeys.count)))
            guard let maskedSlices = await mapReporting(maskKeys, report: { done in
                await progress(beat(.masking, done, max(1, maskKeys.count)))
            }, { key in
                FunctionExtractor.maskedLines(rawContents[key] ?? [], path: key)
            }) else { return .cancelled }
            var maskedByFile: [String: [String]] = [:]
            maskedByFile.reserveCapacity(maskKeys.count)
            for (k, key) in maskKeys.enumerated() { maskedByFile[key] = maskedSlices[k] }

            let fileCount = functionsByFile.count
            await progress(beat(.linking, 0, fileCount))
            let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
            if Task.isCancelled { return .cancelled }
            let fns = functionsByFile, masked = maskedByFile
            let edgeKeys = fns.keys.sorted()
            guard let edgeSlices = await mapReporting(edgeKeys, report: { done in
                await progress(beat(.linking, done, max(1, edgeKeys.count)))
            }, { key -> [CallEdge] in
                var e = CallGraph.edges(forFile: key, symbols: fns[key] ?? [],
                                        contentsByFile: masked, index: index)
                e.sort { $0.fromID == $1.fromID ? $0.toID < $1.toID : $0.fromID < $1.fromID }
                return e
            }) else { return .cancelled }
            callEdges = edgeSlices.flatMap { $0 }
            await progress(beat(.linking, fileCount, fileCount))

            await progress(beat(.effects, 0, fileCount))
            if Task.isCancelled { return .cancelled }
            let effectKeys = fns.keys.sorted()
            let refSlicesOpt = await mapReporting(effectKeys, report: { done in
                await progress(beat(.effects, done, max(1, effectKeys.count)))
            }) { key -> [ExternalRef] in
                let lines = masked[key] ?? []
                var refs: [ExternalRef] = []
                for s in fns[key] ?? [] {
                    let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                    guard lo < hi else { continue }
                    refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
                }
                return refs
            }
            guard let refSlices = refSlicesOpt else { return .cancelled }
            externalRefs = refSlices.flatMap { $0 }
            await progress(beat(.effects, fileCount, fileCount))
            await progress(beat(.composing, 1, 1))
            contentsByFile = AppModel.trimmedContentsCache(contentsByFile)
        }

        let result = AnalysisResult(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                    callEdges: callEdges, externalRefs: externalRefs, contentsByFile: contentsByFile)
        // Persist the derived representation so the next reopen of this repo paints instantly (off-main,
        // gzipped). Skipped while time-travelling — a historical commit must not overwrite the live cache — and
        // skipped on federations past the scale gate (encoding millions of symbols spikes RAM by ~2-3 GB on 16 GB Macs).
        if live, let projID, !Task.isCancelled, !skipCallGraph {
            store.save(RepoSnapshot(files: r.files, functionsByFile: result.functionsByFile,
                                    importsByFile: result.importsByFile, callEdges: result.callEdges,
                                    externalRefs: result.externalRefs), .snapshot, project: projID)
        }
        return .full(result)
    }
}
