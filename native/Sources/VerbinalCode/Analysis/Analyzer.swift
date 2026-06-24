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
                if let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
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
        for (i, f) in r.files.enumerated() {
            if Task.isCancelled { return .cancelled }   // a newer load superseded this analysis
            let full = readRoot + "/" + f.path
            if i % 16 == 0 {
                await progress(AppModel.BuildProgress(phase: .analyzing, done: i, total: total))
            }
            guard let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
                  let content = String(data: data, encoding: .utf8) else { continue }
            let syms = FunctionExtractor.extract(path: f.path, content: content)
            let imps = ImportExtractor.extract(path: f.path, content: content)
            if !syms.isEmpty { functionsByFile[f.path] = syms }
            if !imps.isEmpty { importsByFile[f.path] = imps }
            contentsByFile[f.path] = content.components(separatedBy: "\n")
        }

        // Strings/comments blanked, once per file with functions — the body scans below (call edges +
        // effects) run on THIS, not raw source, so a token inside a string or comment ("https://…",
        // `runTask()`, `# fetch(`) can't manufacture a false edge or effect. Imports stay raw (their
        // specifiers live in quotes); contentsByFile stays raw (retained for the watcher + display).
        var maskedByFile: [String: [String]] = [:]
        for (key, raw) in contentsByFile where functionsByFile[key] != nil {
            maskedByFile[key] = FunctionExtractor.maskedLines(raw, path: key)
        }

        // Call graph — the heaviest step (functions×matchers regex scan). Drive it per file so the
        // bar keeps *moving* through its band instead of freezing, as it used to under one flat 0.96.
        let fileCount = functionsByFile.count
        await progress(AppModel.BuildProgress(phase: .linking, done: 0, total: fileCount))
        let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
        var callEdges: [CallEdge] = []
        for (li, entry) in functionsByFile.enumerated() {
            if Task.isCancelled { return .cancelled }
            callEdges.append(contentsOf: CallGraph.edges(forFile: entry.key, symbols: entry.value,
                                                         contentsByFile: maskedByFile, index: index))
            if li % 16 == 0 {
                await progress(AppModel.BuildProgress(phase: .linking, done: li, total: fileCount))
            }
        }

        // I/O classification — also per file, its own (smaller) band.
        await progress(AppModel.BuildProgress(phase: .effects, done: 0, total: fileCount))
        var externalRefs: [ExternalRef] = []
        for (ei, entry) in functionsByFile.enumerated() {
            if Task.isCancelled { return .cancelled }
            let lines = maskedByFile[entry.key] ?? []
            for s in entry.value {
                let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                guard lo < hi else { continue }
                externalRefs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
            }
            if ei % 16 == 0 {
                await progress(AppModel.BuildProgress(phase: .effects, done: ei, total: fileCount))
            }
        }
        await progress(AppModel.BuildProgress(phase: .composing))

        let result = AnalysisResult(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                    callEdges: callEdges, externalRefs: externalRefs, contentsByFile: contentsByFile)
        // Persist the derived representation so the next reopen of this repo paints instantly (off-main,
        // gzipped). Skipped while time-travelling — a historical commit must not overwrite the live cache.
        if live, let projID {
            store.save(RepoSnapshot(files: r.files, functionsByFile: result.functionsByFile,
                                    importsByFile: result.importsByFile, callEdges: result.callEdges,
                                    externalRefs: result.externalRefs), .snapshot, project: projID)
        }
        return .full(result)
    }
}
