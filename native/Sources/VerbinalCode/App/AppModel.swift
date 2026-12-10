import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import simd
import os
import ParserKit   // Language.detect + tokenization for the semantically-scoped rename

/// A tiny version-keyed memo: holds one cached value tagged with the version it was computed at, and
/// recomputes only when the version moves. Collapses the hand-rolled `(version, x)?` caches AppModel kept
/// (graph / displayRepo / resolvedGroups / member offsets / elevations) — each repeated the identical
/// "matches? return : compute + store" dance — into one shape. Stored as a `var` and mutated from the
/// owning class's getters/methods (legal: a class getter may mutate its stored properties).
struct Memoized<Value> {
    private var cache: (version: Int, value: Value)?
    /// Return the cached value if it was computed at `version`; otherwise run `compute`, store, return it.
    mutating func value(at version: Int, _ compute: () -> Value) -> Value {
        if let c = cache, c.version == version { return c.value }
        let v = compute()
        cache = (version, v)
        return v
    }
    /// Install a value computed elsewhere (off the main actor) for `version`, so the next read is a hit.
    mutating func seed(at version: Int, _ value: Value) { cache = (version, value) }
}

/// `Memoized`, keyed by any `Equatable` value instead of a version counter — for caches whose real inputs are
/// narrower than a counter that bumps for unrelated reasons.
struct KeyedMemo<Key: Equatable, Value> {
    private var cache: (key: Key, value: Value)?
    mutating func value(for key: Key, _ compute: () -> Value) -> Value {
        if let c = cache, c.key == key { return c.value }
        let v = compute()
        cache = (key, v)
        return v
    }
    /// Install a value computed elsewhere (off the main actor) for `key`, so the next read is a hit.
    mutating func seed(_ key: Key, _ value: Value) { cache = (key, value) }
    /// The cached value if it was computed for `key` — never computes.
    func peek(_ key: Key) -> Value? { cache.flatMap { $0.key == key ? $0.value : nil } }
}

// Shared app state both the board and the tree read. A singleton so the menu (⌘O) and
// the empty-state button can reach the same instance the views observe.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var repo: RepoModel? { didSet { analysisVersion += 1; repoVersion += 1 } }   // feeds analysisRepo → codeGraph
    /// The FILE LIST's own version — bumped only when `repo` is set, never by the analysis maps arriving. Keys the
    /// caches that depend on which files exist but not on what is in them (`layoutInputs`).
    private(set) var repoVersion = 0
    /// One file's entry by its path, in O(1). Views asked by scanning the whole list — the pinned file card and the
    /// pin check, on every render (507k entries on Chromium; optimization plan F10). Built once per file list.
    func fileEntry(_ path: String) -> FileEntry? {
        guard let repo else { return nil }
        let index = fileIndexMemo.value(for: repoVersion) {
            Dictionary(repo.files.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { a, _ in a })
        }
        return index[path].flatMap { repo.files.indices.contains($0) ? repo.files[$0] : nil }
    }
    private var fileIndexMemo = KeyedMemo<Int, [String: Int]>()

    // MARK: languages whose functions aren't read (Files | Functions can't change their files)

    /// Of the source files in an island (or the whole repo: nil), how many are in a language whose functions aren't
    /// read, and which languages — most files first. Those files stand as buildings in both views.
    struct UnreadSource: Equatable {
        var unread = 0, source = 0
        var languages: [String] = []
        var isMostly: Bool { unread > 0 && unread * 4 >= source }   // a quarter or more: the toggle visibly can't change it
    }
    /// nil while a big repo's count is being made off the main actor (it walks every path: 263 ms of a toggle on
    /// Chromium there); the toolbar re-renders and a pending notice is shown when it lands.
    func unreadSource(island: String?) -> UnreadSource? {
        let key = "\(repoVersion)|\(assignmentKey)|\(island ?? "")"
        if let hit = unreadMemo.peek(key) { return hit }
        guard let repo else { return nil }
        let keyByFile = basesMode ? effectivePartition.keyByFile : [:]
        let files = repo.files
        let paths: () -> [String] = {
            guard let island else { return files.map(\.path) }
            return keyByFile.isEmpty ? files.map(\.path).filter { ParadigmClassifier.module(of: $0) == island }
                                     : keyByFile.compactMap { $0.value == island ? $0.key : nil }
        }
        if repo.files.count <= Self.aggregateAboveFiles { return unreadMemo.value(for: key) { Self.unreadSource(paths()) } }
        guard unreadTaskKey != key else { return nil }
        unreadTaskKey = key
        Task.detached(priority: .utility) { [weak self] in
            let model = self
            let u = Self.unreadSource(paths())
            await MainActor.run {
                guard let m = model, m.unreadTaskKey == key else { return }
                m.unreadTaskKey = nil
                m.unreadMemo.seed(key, u)
                m.unreadCountsLanded += 1   // the toolbar's tooltip reads it
                if m.pendingUnreadNote == key { m.pendingUnreadNote = nil; m.noteUnreadLanguages() }
            }
        }
        return nil
    }
    nonisolated static func unreadSource(_ paths: [String]) -> UnreadSource {
        var out = UnreadSource(), byLanguage: [String: Int] = [:]
        for p in paths {
            if let lang = FunctionExtractor.unreadLanguage(p) { out.unread += 1; out.source += 1; byLanguage[lang, default: 0] += 1 }
            else if FunctionExtractor.handles(path: p) { out.source += 1 }
        }
        out.languages = byLanguage.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        return out
    }
    private var unreadMemo = KeyedMemo<String, UnreadSource>()
    private var unreadTaskKey: String?
    private var pendingUnreadNote: String?
    /// Bumped when a big repo's unread count lands, so views that asked re-render.
    @Published private(set) var unreadCountsLanded = 0
    /// The island the board is about now: the dissected one, else the focused one; nil: the whole board.
    var languageScopeIsland: String? { dissectedIsland ?? focusPath.first?.island }
    /// Switching to Functions where a quarter or more of the source can't become functions: say so, once per place
    /// (Norman: feedback — a toggle that visibly does nothing reads as broken).
    private func noteUnreadLanguages() {
        guard viewMode == .function else { return }
        let scope = languageScopeIsland
        let key = "\(repoVersion)|\(scope ?? "")"
        guard !notedUnread.contains(key) else { return }
        guard let u = unreadSource(island: scope) else {   // being counted off the main actor: said when it lands
            pendingUnreadNote = "\(repoVersion)|\(assignmentKey)|\(scope ?? "")"; return
        }
        guard u.isMostly else { return }
        notedUnread.insert(key)
        let langs = u.languages.prefix(3).joined(separator: ", ")
        let place = scope.map { islandDisplayName($0) } ?? "this repository"
        flashInfo("\(langs) files stand as buildings in both views — their functions aren't read yet (\(u.unread.formatted()) of \(u.source.formatted()) source files in \(place))")
    }
    private var notedUnread: Set<String> = []
    @Published var tree: [FileTreeNode] = []
    @Published var selectedPath: String?
    @Published var selectedFunction: FunctionSymbol?
    @Published var selectedFocusID: String?   // file / function / "pkg:X" / "ch:Y" — drives link focus
    @Published var selection: Set<String> = []   // canonical NodeIDs of all selected elements (multi-glow / grouping)
    /// The drill-down — World › island › district (FocusPath.swift): what the breadcrumb shows, Esc steps out of, and
    /// get_current_view reports as `focus`. Empty: the world.
    @Published var focusPath: [FocusStep] = []
    /// The breadcrumb's frame on screen (labels keep clear of it).
    @Published var focusBreadcrumbFrame: CGRect?
    /// Dissect ▸ Explode: the dissected island's districts drawn apart, each on its own plate (D2: off until asked).
    /// The dissected island's footprint on the board as drawn (with its pieces, when apart) — whose names stay up.
    @Published var stageFootprint: Rect?
    @Published var explodeDissection = false   // set through setExplodeDissection (it re-frames) — or by dissect itself
    func setExplodeDissection(_ on: Bool) {
        guard on != explodeDissection else { return }
        explodeDissection = on
        if !on {   // together again: no district can stay apart, nor focused on a piece that is gone
            while focusPath.count > 1 { focusPath.removeLast() }
        }
        if let id = dissectedIsland { focusPlate(id, fit: true) }   // re-frame: the pieces take more room (and rebuilds)
    }
    /// An island's first files in path order and how many it has — the Slabs panel's file list. Kept per assignment: the
    /// panel's body runs on every model change, and listing a 254,893-file island sorted every time stalled the board.
    func islandFilePreview(_ island: String, cap: Int) -> (paths: [String], total: Int) {
        let key = assignmentKey, rv = repoVersion   // a federation's key leaves the file list out: the repo version covers it
        if islandPreviewCache?.key != key || islandPreviewCache?.repo != rv { islandPreviewCache = (key, rv, [:]) }
        if let hit = islandPreviewCache?.byIsland[island] { return hit }
        var first: [String] = []   // the `cap` smallest paths, kept sorted (no sort of the whole island)
        var total = 0
        for (path, k) in effectivePartition.keyByFile where k == island {
            total += 1
            if first.count < cap || path < first[first.count - 1] {
                let at = first.firstIndex { path < $0 } ?? first.count
                first.insert(path, at: at)
                if first.count > cap { first.removeLast() }
            }
        }
        islandPreviewCache?.byIsland[island] = (first, total)
        return (first, total)
    }
    private var islandPreviewCache: (key: PartitionKey, repo: Int, byIsland: [String: (paths: [String], total: Int)])?

    /// A district to fit once the board being built lands (its pieces move when it is taken apart).
    var pendingDistrictFrame: String? { didSet { pendingDistrictFrameVersion = sceneVersion } }
    /// The board version that frame waits for: one that landed earlier (a board on hold, the island before its stage
    /// opened) has the district elsewhere, and fitting it there left the stage small in a corner of the view.
    private(set) var pendingDistrictFrameVersion = 0
    /// Where the drill-down was when the same repository started reloading (Show all, a file limit): put back on the new
    /// map once it is in (FocusPath.swift, `restoreFocus`).
    var focusCarry: FocusCarry?
    /// The levels still to go back into once the island being read opens (`restoreFocus` behind a read-then-stage).
    var pendingRestore: (island: String, chain: [String], dissect: Bool, explode: Bool)?
    /// Districts whose files are being read on demand (an island too big to read whole is read district by district).
    @Published private(set) var districtsBeingRead: Set<String> = []
    /// Non-nil when the Metal board could NOT be brought up (no GPU / renderer init threw) — the single
    /// observable signal a headless or old-GPU host degrades through, instead of `fatalError` crashing the
    /// whole app. `BoardViewport` shows a placeholder error panel and sets this; the UI can surface it.
    @Published var boardSetupFailed: String?

    // Analysis (filled asynchronously after a repo loads). `sceneVersion` bumps whenever the
    // board needs rebuilding (new repo, or analysis finished).
    // `analysisVersion` is SEPARATE: it bumps ONLY when the analysis inputs change (these arrays + repo +
    // excludedDirs), and the expensive graph/clustering/classification memos key on IT — so an overlay edit
    // (slab colour/move/assign/rule, which bumps only sceneVersion) never re-runs the whole pipeline. This is
    // the fix for the per-edit ~1.5s stall (the graph was re-analysed on every sceneVersion bump).
    @Published private(set) var analysisVersion = 0 {
        didSet { if !enteredIslands.isEmpty { scheduleIslandRefresh() } }   // entered islands' graphs follow the analysis
    }
    @Published var functionsByFile: [String: [FunctionSymbol]] = [:] { didSet { analysisVersion += 1; scheduleGitRefresh() } }
    @Published var importsByFile: [String: [ImportSpec]] = [:] { didSet { analysisVersion += 1 } }
    @Published var callEdges: [CallEdge] = [] { didSet { analysisVersion += 1 } }
    @Published var externalRefs: [ExternalRef] = [] { didSet { analysisVersion += 1 } }
    /// Per-file source lines, retained after analysis so the live watcher can re-parse only the files
    /// that changed and rebuild the call graph from memory — never re-reading unchanged files from disk.
    var contentsByFile: [String: [String]] = [:]
    /// Per file, parallel to its functions: the names each calls (`FileRecord.calls`) — the call graph re-links from
    /// these on a change, reading no source (optimization plan B4). Empty past the call-graph gate.
    var callsByFile: [String: [[String]]] = [:]
    /// The last analysis: files the store answered, files read (the probe, `get_repo_summary`).
    private(set) var lastAnalysisCounts: (kept: Int, read: Int) = (0, 0)
    /// The open project's analysis store (optimization plan B1), and whose it is.
    private(set) var analysisStore: AnalysisStore?
    private(set) var analysisStoreProject: String?
    /// The store of the repo on screen — nil while time-travelling (a historical tree is never kept).
    func currentAnalysisStore() -> AnalysisStore? {
        guard contentRoot == nil, let id = projectStore.current?.id, id == analysisStoreProject else { return nil }
        return analysisStore
    }

    /// Memory cap for the retained line cache: files above ~512KB of source aren't kept (the
    /// incremental path re-reads misses from disk). Without this, 6000 near-cap files could pin
    /// multi-GB of Strings for the watcher's convenience.
    /// Largest single file kept in the watcher/display source cache.
    nonisolated static let maxCachedFileBytes = 524_288
    /// TOTAL budget for that cache. The per-file cap alone is no bound at all on a mega-repo — source files
    /// are individually small, so half a million of them were all "small enough" and the cache grew to tens
    /// of GB. A miss is free: `IncrementalAnalysis.maskedMap` re-reads from disk by contract.
    nonisolated static let maxCachedTotalBytes = 256 * 1_024 * 1_024

    /// The limits are parameters so tests can exercise the admission rules with small budgets instead of
    /// allocating a quarter of a gigabyte; production always uses the defaults.
    nonisolated static func trimmedContentsCache(_ c: [String: [String]],
                                                 maxFileBytes: Int = maxCachedFileBytes,
                                                 totalBudget: Int = maxCachedTotalBytes) -> [String: [String]] {
        var out: [String: [String]] = [:]
        var total = 0
        // Sorted admission order ⇒ the retained set is identical run to run (a dictionary's own order is not).
        for path in c.keys.sorted() {
            guard let lines = c[path] else { continue }
            var bytes = 0, oversize = false
            for l in lines {
                bytes += l.utf8.count + 1
                if bytes > maxFileBytes { oversize = true; break }
            }
            if oversize { continue }
            // Skip, don't stop: a later small file still fits the remaining budget.
            if total + bytes > totalBudget { continue }
            out[path] = lines
            total += bytes
        }
        return out
    }
    @Published var sceneVersion = 0 {
        didSet {
            if highlightCycles { recomputeCycleHighlight() }   // keep the cycle overlay in step with edits
            scheduleRender()                                   // coalesce the (re-)render off the mutation point
        }
    }
    // The board rebuilds on `renderTick`, not `sceneVersion`. `sceneVersion` still bumps IMMEDIATELY on
    // every mutation (so the data caches + synchronous readers stay correct); `renderTick` catches up on the
    // next runloop turn, coalesced. Effect: multiple scene mutations in one turn (e.g. a load's setup) →
    // one rebuild, and the expensive rebuild NEVER runs synchronously inside an MCP tool invoke (so it can't
    // delay the tool's reply). A later mutate-then-capture is safe: the pending rebuild is queued before the
    // next tool call's main-actor hop, so it has already run by the time capture_scene fires.
    @Published private(set) var renderTick = 0
    /// Bumped (on the main actor) when an OFF-MAIN board build finishes, so the view re-runs `updateNSView` and
    /// applies the freshly-built scene. Distinct from `renderTick` (which REQUESTS a build); this REPORTS one ready.
    @Published private(set) var boardReadyTick = 0
    func boardBuildFinished() { boardReadyTick &+= 1 }
    /// The scene version the board on screen was built from (the viewport sets it as it applies a board): the board
    /// is current when it equals `sceneVersion` — what a walk-through step waits for before it frames (X-4).
    var boardAppliedVersion = -1
    var boardIsCurrent: Bool { boardRenderProxy == nil || boardAppliedVersion == sceneVersion }
    private var renderPending = false
    private func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.renderPending = false
            if self.renderTick != self.sceneVersion { self.renderTick = self.sceneVersion }
        }
    }
    @Published var viewMode: ViewMode = .function

    // Graffiti "spray" tags the user paints on file boxes (path → tag), persisted per repo.
    @Published var sprays: [String: SprayTag] = [:]

    /// Build progress shown while a repo loads + analyzes; nil when idle. The board assembles in
    /// (the renderer's reveal) once the scene composes, so this clears as that animation starts.
    struct BuildProgress: Equatable {
        enum Phase: String {
            case reading   = "Reading repository"
            case analyzing = "Analyzing files"
            case linking   = "Resolving call graph"
            case composing = "Composing board"
            // A federation's load after reading (no eager analysis there): its layout, then its city. Without these the
            // bar sat at "Reading repository, 506,924 of 506,924" for the 5 s of layout and said nothing for the build.
            case laying    = "Laying out files"
            case building  = "Building the city"
            /// An island read on demand before it opens (dissect waits for it: drawn once, when it is ready).
            case islandRead = "Reading"
        }
        var phase: Phase
        /// What is being read, said with the phase ("Reading printing · 40%").
        var subject: String? = nil
        var done: Int = 0
        var total: Int = 0
        /// This run skips the call graph (the scale gate in `Analyzer.run`). The linking band is then handed
        /// to `effects`, so the bar advances through work that is actually happening instead of leaping 35%
        /// over a phase that never runs.
        var linkingSkipped: Bool = false

        // Each phase owns a fixed band of the overall bar, so the bar is *monotonic* (it never fills
        // then drops back) and the heavy call-graph / I/O work occupies real, *moving* bands instead
        // of freezing at ~96%. Within a phase, done/total interpolates inside that phase's band.
        private static func band(_ p: Phase, _ linkingSkipped: Bool) -> (lo: Double, hi: Double) {
            switch p {
            // The analysis reads each file once — extracting, masking, classifying and collecting its calls in the same
            // pass (`FileRecord.analyze`; the separate masking and I/O passes are gone), so that band is most of the
            // bar; the call graph then resolves from the records. Gated off, analyzing takes linking's band: no leap.
            case .reading:   return (0.00, 0.06)
            case .analyzing: return linkingSkipped ? (0.06, 0.97) : (0.06, 0.80)
            case .linking:   return (0.80, 0.97)
            case .composing: return (0.97, 1.00)
            case .laying:    return (0.06, 0.80)
            case .islandRead: return (0.00, 1.00)
            case .building:  return (0.80, 0.98)
            }
        }
        var fraction: Double {
            if phase == .composing { return 1.0 }            // momentary final beat — show a full bar
            let b = Self.band(phase, linkingSkipped)
            let within = total > 0 ? min(1, Double(done) / Double(total)) : 0
            return b.lo + (b.hi - b.lo) * within
        }
        // A determinate `reading` (the loader reports statted-file counts) drives the bar like any other
        // phase; only a load that cannot count its files yet falls back to the spinner.
        var isIndeterminate: Bool { phase == .reading && total == 0 }
    }
    @Published var buildProgress: BuildProgress?

    /// Publish a progress beat for load `gen`, never letting the bar move BACKWARDS. Beats reach the main
    /// actor from several places (the loader's worker threads hop per slice; the analyzer awaits per slice),
    /// so two can land out of order — and a bar that stutters backwards reads as broken even when the work
    /// behind it is fine. A superseded load's beats are dropped outright.
    /// Set while "Building the city" is up: the scene version the load landed at; a board applied past it is the city.
    var awaitingCityAfterVersion: Int?
    /// The viewport applied a board built for `version` — if it is the loaded city, the build bar goes.
    func cityLanded(version: Int) {
        guard let v = awaitingCityAfterVersion, version > v, buildProgress?.phase == .building else { return }
        awaitingCityAfterVersion = nil
        buildProgress = nil
    }

    func publishProgress(_ p: BuildProgress, gen: Int) {
        guard gen == loadGen else { return }
        if let current = buildProgress, p.fraction < current.fraction { return }
        buildProgress = p
    }
    /// Don't hide the build-progress bar before this time — a minimum-visibility floor so a FAST operation
    /// (e.g. ⌘R Re-analyze of a small repo) still shows a readable "working…" bar instead of an invisible
    /// flicker. Only the explicit re-analyze sets it; normal loads clear instantly.
    private var progressFloor: CFTimeInterval = 0
    /// Clear `buildProgress`, but not before `progressFloor` (held just long enough to be legible).
    private func hideBuildProgress(gen: Int) {
        let remaining = progressFloor - now()
        guard remaining > 0 else { if gen == loadGen { buildProgress = nil }; return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            if gen == self.loadGen { self.buildProgress = nil }
        }
    }

    // User-editable primitive→shape/color/material legend (+ per-instance overrides + promoted dirs),
    // persisted per repo like sprays. Mutating it bumps `sceneVersion` so the board rebuilds.
    @Published var legend: BoardLegend = .default
    @Published var shapeEditMode = false   // board click → edit the picked shape instead of focusing it

    // Editable logical overlay (groups now; layers / layout / link-visibility in later phases), persisted
    // per repo like the legend. Mutating it bumps sceneVersion.
    @Published var overlay: SceneOverlay = .default

    // Blueprint Mode: the architecture planned for this repository (`.verbinal-code/architecture.json`); nil when it has
    // none. Part of the authored work, so undo, an assistant's take-back and a batch's all-or-nothing all cover it.
    @Published var blueprint: BlueprintGraph? { didSet { if blueprint != oldValue { blueprintDidChange(from: oldValue) } } }
    /// What is wrong with the blueprint file on disk, when it can't be read (the board keeps the blueprint it had).
    @Published var blueprintProblem: String?
    /// Set while the blueprint is adopted from its file — a load never writes the file back.
    var blueprintLoading = false
    /// Once true (after disk load with placed slabs, any manual move/drag, Arrange, or UI blueprint edit),
    /// incremental adds/wires NEVER reset existing slab or foundation positions unless the user explicitly runs Arrange.
    var blueprintLayoutLocked = false
    var shapeCatalogCache: (root: String?, catalog: ShapeCatalog)?
    /// Wiring by hand (spec 06 §3.2): the part a wire is being drawn from — the next part clicked is its end.
    @Published var blueprintWiringFrom: String?
    /// The wire just drawn, waiting for what travels on it.
    @Published var blueprintLabelPrompt: String?
    /// The blueprint wire currently open in the inline edge popover on the board.
    @Published var blueprintEditingEdge: String?
    /// Active right-click customization popover target for a Blueprint foundation container or architecture piece.
    @Published var blueprintCustomizeTarget: BlueprintCustomizeTarget?
    /// Monotonic tick bumped by `clearAllInteraction()` / right-click cancel so overlays wipe local gesture state.
    @Published var interactionResetTick: Int = 0
    /// Live pointer position in board-view points (used to draw a live rubber-band curve while wiring).
    @Published var boardPointerPoint: CGPoint?
    /// True once the user (or MCP) explicitly picks Blueprint / Both / Code; prevents an async repo load finishing
    /// in the background from overwriting the user's chosen layer back to `.blueprint`.
    var userExplicitBlueprintLayer = false
    private var settingDefaultBlueprintLayer = false
    /// Internal default-layer setter used on initial repo load (does not set `userExplicitBlueprintLayer`).
    func setDefaultBlueprintLayer(_ layer: BlueprintLayer) {
        settingDefaultBlueprintLayer = true
        blueprintLayer = layer
        settingDefaultBlueprintLayer = false
    }
    /// Which layer the board shows: pure Architecture (`blueprint`, default — zero code clutter),
    /// pure `code` (zero blueprint contamination), or explicit opt-in convergence (`both`).
    @Published var blueprintLayer: BlueprintLayer = .blueprint {
        didSet {
            if !settingDefaultBlueprintLayer { userExplicitBlueprintLayer = true }
            if blueprintLayer != oldValue {
                sceneVersion += 1
                // Frame what the new layer shows — and from the Blueprint layer to Code too: the camera was framing the
                // blueprint's raised platforms, not the code (Chromium's code was a speck far below the view).
                if blueprintLayer != .code || oldValue == .blueprint { pendingBlueprintAutoFit = true }
            }
        }
    }
    /// A part whose card should open (the dock just added it; the list was clicked) — the board pins it.
    @Published var blueprintPinRequest: String?
    /// Armed when a blueprint first populates (0 → N), adds a batch, or re-arranges: `applyBuiltBoard` frames it once.
    var pendingBlueprintAutoFit = false
    /// Armed on every incremental blueprint addition/change: if any part or container extends outside the safe screen
    /// viewport, `applyBuiltBoard` smoothly eases the camera so the full picture always stays in view.
    var pendingBlueprintEnsureVisible = false
    /// Three independent Blueprint label switches (High-level ON by default; Parts & Wires show on hover/select when OFF):
    @Published var showBlueprintContainerLabels = true
    @Published var showBlueprintComponentLabels = false
    @Published var showBlueprintWireLabels = false

    /// Pure Architecture mode: renders only C4 containers, architectural archetypes (solid if built, ghost if planned),
    /// and blueprint wires — zero raw code files, functions, packages, sky channels, or code import webs.
    var isPureBlueprintMode: Bool { blueprint != nil && blueprintLayer == .blueprint }
    /// Pure Code mode: hides all blueprint containers, wires, ghosts, and blueprint slabs so the real repository
    /// renders completely uncontaminated.
    var isPureCodeMode: Bool { blueprint != nil && blueprintLayer == .code }
    @Published var blueprintDockFrame: CGRect?
    /// Every island the effective partition puts files on, once per board version. It was rebuilt from every file's
    /// key on each call — by the key, the hidden-island counts and `list_islands`, on every SwiftUI render — which on
    /// Show all Chromium (506,924 files) was 200–500 ms per render of the board (sampled live).
    var onBoardIslandKeys: Set<String> { Set(onBoardIslandFileCounts.keys) }
    struct IslandCountsKey: Equatable { let inputs: LayoutInputs; let assignment: PartitionKey }
    var onBoardIslandFileCountsMemo = KeyedMemo<IslandCountsKey, [String: Int]>()
    /// Files per island on the board, once per board version (the hidden-file counts summed every file on each render).
    var onBoardIslandFileCounts: [String: Int] {
        onBoardIslandFileCountsMemo.value(for: IslandCountsKey(inputs: layoutInputs, assignment: assignmentKey)) {
            var c: [String: Int] = [:]
            for k in effectivePartition.keyByFile.values { c[k, default: 0] += 1 }
            return c
        }
    }
    /// Files per top-level folder, once per file list (the View menu's skip list read every file on each render).
    var topFolderCountsMemo = Memoized<[String: Int]>()
    var blueprintStatesMemo = KeyedMemo<BlueprintStatesKey, [String: BlueprintVerifier.State]>()
    var blueprintTestCountsMemo = KeyedMemo<PartitionKey, [String: Int]>()
    var ruleBreaksMemo = KeyedMemo<RuleBreaksKey, [RuleBreak]>()
    /// Lightweight observable clock ticked ONLY while the 3D camera pose is moving, so overlays (`BoardLabelsOverlay`,
    /// `BlueprintConnectionsOverlay`) track orbit/zoom smoothly at 30 Hz and drop to 0 Hz when idle without re-rendering `AppModel`.
    final class CameraOverlayClock: ObservableObject {
        @Published var tick: Int = 0
        func bump() { tick &+= 1 }
    }
    let cameraClock = CameraOverlayClock()

    // Note-comments attached to code nodes (canonical NodeIDs), persisted in the project's MetaRepo. Purely
    // annotative — they don't change the scene geometry, so mutating them does NOT bump sceneVersion.
    @Published var notes: NoteBook = .default
    /// What assistants made in this project — entity key → who, when, why (agent transparency L2; `AuthoredWork`).
    @Published var madeBy: [String: MadeBy] = [:] { didSet { if madeBy != oldValue { projectStore.saveMadeBy(madeBy) } } }

    // Link declutter — a global on/off + which kinds are hidden (visibility-only; no scene rebuild needed,
    // the @Published change re-feeds the EdgePass). Transient view prefs.
    @Published var showLinks = true
    @Published var hiddenLinkKinds: Set<LinkKind> = []
    func setLinkKind(_ kind: LinkKind, visible: Bool) {
        if visible { hiddenLinkKinds.remove(kind) } else { hiddenLinkKinds.insert(kind) }
    }
    /// Islands/archipelago view: show ONLY the inter-island bundles, hiding the per-file links (imports/calls/
    /// external) that converge on a dense island and bloom into a white blob. Default on; render-side (no rebuild).
    @Persisted("VerbinalDeclutterBaseLinks") private(set) var declutterBaseLinks = true
    func setDeclutterBaseLinks(_ on: Bool) { declutterBaseLinks = on }

    // Tier visibility (sky / surface / underground). Hiding a tier rebuilds the board without it, so its
    // shapes vanish AND become unpickable.
    @Published var visibleTiers: Set<Tier> = Set(Tier.allCases)
    func setTierVisible(_ tier: Tier, _ visible: Bool) {
        if visible { visibleTiers.insert(tier) } else { visibleTiers.remove(tier) }
        sceneVersion += 1
    }

    /// Camera projection & viewing angle presets (Single Source of Truth shared by the bottom-right Projection Globe,
    /// View Options 3D toggle, keyboard `P`, Center & Fit, and MCP `camera_set_projection`).
    enum CameraProjectionPreset: String, CaseIterable, Identifiable {
        case topDown      // 2D Top-Down Plan (orthographic straight overhead)
        case isometric    // 3D Orthographic (CAD / architectural 3/4 drafting view)
        case perspective  // 3D Perspective (natural depth 3/4 view)
        case front        // Front Elevation (orthographic low side-on view of vertical tiers)

        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .topDown:     return "Top (2D)"
            case .isometric:   return "3D Ortho"
            case .perspective: return "3D Perspective"
            case .front:       return "Front Elevation"
            }
        }
        var shortBadge: String {
            switch self {
            case .topDown:     return "TOP"
            case .isometric:   return "ISO"
            case .perspective: return "3D"
            case .front:       return "FRT"
            }
        }
        var subtitle: String {
            switch self {
            case .topDown:     return "Overhead orthographic plan"
            case .isometric:   return "Parallel CAD drafting angle"
            case .perspective: return "Natural 3D depth view"
            case .front:       return "Side-on vertical tier heights"
            }
        }
        var icon: String {
            switch self {
            case .topDown:     return "square.grid.2x2"
            case .isometric:   return "cube"
            case .perspective: return "globe"
            case .front:       return "rectangle.split.1x2"
            }
        }
        var isOrthographic: Bool { self != .perspective }
        var isThreeD: Bool { self != .topDown }

        static func parse(_ raw: String) -> CameraProjectionPreset? {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "top", "topdown", "top_down", "2d", "plan": return .topDown
            case "iso", "isometric", "ortho", "orthographic", "3d_ortho": return .isometric
            case "persp", "perspective", "3d", "3d_perspective": return .perspective
            case "front", "elevation", "side": return .front
            default: return nil
            }
        }
    }

    @Published var cameraProjection: CameraProjectionPreset = .perspective
    private var syncingProjection = false

    /// Apply a camera projection preset (lens + viewing angle) and smoothly fit what is shown.
    func applyCameraProjection(_ preset: CameraProjectionPreset, fit: Bool = true) {
        cameraProjection = preset
        syncingProjection = true
        if is3D != preset.isThreeD { is3D = preset.isThreeD }
        syncingProjection = false
        guard let cam = boardCamera else { return }
        cam.isOrthographic = preset.isOrthographic
        if fit, boardRoom() != nil, shownBox() != nil {
            fitWhatIsShown()
        } else {
            let dir = fitDirection
            cam.flyTo(azimuth: dir.azimuth, elevation: dir.elevation, duration: 0.42, now: CACurrentMediaTime())
        }
    }

    /// Toggle only the projection lens (Orthographic ↔ Perspective) at the current camera angle.
    func setCameraOrthographic(_ ortho: Bool) {
        boardCamera?.isOrthographic = ortho
        if ortho {
            if cameraProjection == .perspective { cameraProjection = .isometric }
        } else {
            cameraProjection = .perspective
            syncingProjection = true
            if !is3D { is3D = true }
            syncingProjection = false
        }
    }

    /// Keeps `cameraProjection` synced when the user toggles projection directly on `Camera` (e.g. keyboard `P`).
    func syncCameraProjectionFromCamera() {
        guard let cam = boardCamera else { return }
        if cam.isOrthographic, cameraProjection == .perspective {
            cameraProjection = .isometric
        } else if !cam.isOrthographic, cameraProjection != .perspective {
            cameraProjection = .perspective
        }
    }

    /// Eased keyboard/button zoom step matching `=`/`-` on `BoardMTKView`.
    func zoomCamera(stepIn: Bool) {
        boardCamera?.zoom(stepIn ? 25 : -25)
    }

    // 3D ⇄ top-down (flat) view — snaps the camera straight down when off, back to the angled view when on.
    // Kept in lockstep with `cameraProjection` so top View Options menu, bottom-right Projection Globe, and MCP agree.
    @Persisted("Verbinal3D", onSet: { m in
        guard !m.syncingProjection else { return }
        let target: CameraProjectionPreset = m.is3D ? (m.cameraProjection == .isometric ? .isometric : .perspective) : .topDown
        m.cameraProjection = target
        guard let cam = m.boardCamera else { return }
        cam.isOrthographic = target.isOrthographic
        if m.boardRoom() != nil, m.shownBox() != nil {
            m.fitWhatIsShown()
        } else {
            cam.elevation = m.is3D ? 0.5 : (.pi / 2 - 0.05)
        }
    }) var is3D: Bool = true   // explicit type: the onSet reads `m.is3D`, so inferring Value from this decl would be circular
    func setThreeD(_ on: Bool) { is3D = on }

    // Move mode: drag a group across the board to rearrange it (instead of orbiting). `activeGroupID` is
    // the group a drag relocates — set when a group is created or selected.
    // MARK: the board TOOL (the IDE toolbar's fixed tool palette) — one enum over the four exclusive
    // mode flags below (kept as the stored truth so every existing call site & MCP tool is untouched).
    enum BoardTool: String, CaseIterable { case select, moveFiles, move, rotate, resize }
    var boardTool: BoardTool {
        get {
            if moveFilesMode { return .moveFiles }
            if moveMode { return .move }
            if rotateMode { return .rotate }
            if resizeMode { return .resize }
            return .select
        }
        set {
            switch newValue {   // each setter's didSet clears the siblings (exclusivity lives on the flags)
            case .select:    moveFilesMode = false; moveMode = false; rotateMode = false; resizeMode = false
            case .moveFiles: moveFilesMode = true
            case .move:      moveMode = true
            case .rotate:    rotateMode = true
            case .resize:    resizeMode = true
            }
        }
    }
    /// Whether a tool is APPLICABLE right now — the toolbar palette disables (never hides) segments.
    /// Pure state → unit-testable.
    func canUse(_ tool: BoardTool) -> Bool {
        switch tool {
        case .select:    return true
        case .moveFiles: return !selection.isEmpty
        case .move, .rotate: return activeGroupID != nil || activePlateModule != nil
        case .resize:    return activePlateModule?.isSlabKey == true
        }
    }

    @Published var moveMode = false { didSet { if moveMode { rotateMode = false; resizeMode = false; moveFilesMode = false } } }   // drag relocates the active plate
    @Published var rotateMode = false { didSet { if rotateMode { moveMode = false; resizeMode = false; moveFilesMode = false } } }  // drag SPINS the active plate
    @Published var resizeMode = false { didSet { if resizeMode { moveMode = false; rotateMode = false; moveFilesMode = false } } }  // drag a SLAB's edge → its zone radius
    @Published var moveFilesMode = false { didSet { if moveFilesMode { moveMode = false; rotateMode = false; resizeMode = false } } }  // "Move files": drag SELECTED FILES between islands (slab itself stays put)
    @Published var fileDragActive = false   // a file-drag is live (lifted glyphs gliding under the cursor) → the HUD shows "Moving N files"
    /// The LIVE 3-D centre of the plate/island currently being dragged (in-buffer preview), or nil when not
    /// dragging. The island's info card + tether anchor to this so they TRACK the island in real time during a
    /// move (focusPoint alone is the static build position → the card would lag behind). Set by livePlateDrag.
    @Published var livePlateDragCenter: SIMD3<Float>?
    /// Transient zone radius while the user drags a slab's edge — drives a live rebuild (no persist) until release.
    private(set) var liveSlabRadius: (id: String, radius: Float)?
    func setLiveSlabRadius(_ id: String, _ radius: Float) {
        let r = max(1, radius)
        liveSlabRadius = (id, r)
        // INCREMENTAL: scale the plate octagon in-buffer (smooth edge-drag / slider) — no ~1s rebuild per tick;
        // its files re-pack on commit (commitLiveSlabRadius → setSlabRadius → one rebuild). Fallback: rebuild.
        if boardRenderProxy?.setPlateRadius(id, r) != true { sceneVersion += 1 }
    }
    func commitLiveSlabRadius() { guard let l = liveSlabRadius else { return }; liveSlabRadius = nil; setSlabRadius(l.id, l.radius); sceneVersion += 1 }
    @Published var activeGroupID: String?
    func nudgeActiveGroup(dx: Float, dz: Float) { overlayController.nudgeActiveGroup(dx: dx, dz: dz) }

    /// The selected plate (top-level module) — armed by clicking a file/package/slab on the board while a
    /// plate/galaxy layout is showing. It's the plate a Move-drag relocates AND the focus: on change the
    /// board rebuilds (selected plate pops, others mute) and the camera re-centres its orbit on it (once).
    @Published var activePlateModule: String? {
        didSet {
            if activePlateModule == nil, !selectedIslands.isEmpty { selectedIslands = [] }   // nothing in focus: nothing in hand
            guard oldValue != activePlateModule, platesEnabled || galaxyMode || basesMode,
                  !suppressActivePlateRebuild else { return }
            // Rebuild for the focus VISUAL only (selected plate pops, the others mute). Do NOT move the
            // camera: a plain board selection must leave the viewport where the user is working — yanking it
            // to the plate centre on every click felt like a "jerk away" from the clicked element. Only an
            // EXPLICIT focusPlate() (context-menu "focus" / MCP focus_plate) re-centres.
            sceneVersion += 1
        }
    }
    /// Set while GRABBING a plate for a drag-move so the activePlateModule change does NOT bump sceneVersion:
    /// a rebuild mid-drag would replace the geometry the live preview is transforming and the plate would
    /// "snap back". The move's COMMIT (setSlabCenter / nudge) does the one intended rebuild.
    private var suppressActivePlateRebuild = false
    /// Make `id` the active plate for a live move WITHOUT the focus-rebuild (see above). No-op if already active.
    func grabActivePlateForMove(_ id: String) {
        guard activePlateModule != id else { return }
        suppressActivePlateRebuild = true; activePlateModule = id; suppressActivePlateRebuild = false
    }
    /// Clear ALL interaction state — selection, the active plate, and the move/rotate/resize tool modes — the
    /// Escape-key "reset everything" so a tangled drag/selection state is one keypress from clean.
    /// Force a board rebuild from the current committed state (used to restore after a cancelled live
    /// preview) — bumps sceneVersion, which coalesces into a renderTick.
    func requestBoardRebuild() { sceneVersion += 1 }

    func clearAllInteraction() {
        if !onStage { leaveFocus() }   // a reset cancels modes and selection; a stage is left by stepping out
        selection = []; selectedFunction = nil; selectedPath = nil; selectedFocusID = nil
        activePlateModule = nil
        moveMode = false; rotateMode = false; resizeMode = false
        fileDragActive = false   // Esc mid-drag → drop the "Moving N files" pill too
        blueprintWiringFrom = nil
        boardPointerPoint = nil
        blueprintEditingEdge = nil
        blueprintCustomizeTarget = nil
        blueprintLabelPrompt = nil
        interactionResetTick += 1
    }
    /// One-shot: an EXPLICIT focus asked the next rebuild to re-centre the camera. A plain selection never
    /// sets this; neither does a watcher rebuild while a plate stays selected — so the camera isn't yanked.
    var pendingPlateRecenter = false
    /// One-shot companion: the recenter should also FIT the island (fly the distance, not just the target).
    var pendingPlateRecenterFit = false
    /// Explicit focus: select a plate AND glide the camera to centre on it (context-menu "Select / focus",
    /// MCP focus_plate). Distinct from a board click, which only selects/arms the plate (selectPicked) and
    /// leaves the camera put. `nil` deselects + recentres on the whole scene.
    func focusPlate(_ module: String?, fit: Bool = false) {
        if let mod = module, streamingSelection != nil,
           !(streamingSelection?.activeIslands.contains(mod) ?? false),
           let entry = worldAtlasForBuild.byID[mod] {
            updateStreamingWindow(focusXZ: entry.center, cameraDistance: boardCamera?.distance ?? 60, force: true)
        }
        pendingPlateRecenter = true
        pendingPlateRecenterFit = fit   // fit=true (the MCP focus_base path) FLIES to frame the island —
                                        // an agent that focused an island wants it filling the shot; the
                                        // GUI click keeps the target-only glide (the user's zoom is theirs)
        if activePlateModule == module { sceneVersion += 1 }   // already selected → still rebuild + recentre
        else { activePlateModule = module }                     // change → didSet rebuilds; recenter flag set above
    }
    /// File-box pick IDs in a plate, for the live drag preview (the cages that shift with the cursor).
    func plateMembers(_ module: String) -> [String] {
        (displayRepo?.files ?? []).map(\.path).filter { ParadigmClassifier.module(of: $0) == module }
    }
    /// Commit a finished plate drag (ground XZ) → one persisted offset bump + rebuild.
    func nudgeActivePlate(dx: Float, dz: Float) {
        guard let mod = activePlateModule else { return }
        movePlate(mod, dx: dx, dy: 0, dz: dz)
    }

    // Cross-cutting hooks the MCP control surface drives (the board is free-running, so mutating the
    // camera is picked up next frame; no explicit redraw needed).
    enum RightTab: String { case files, code, search, legend, selection, history, bases, slabs, flows }
    @Published var rightTab: RightTab = .files
    weak var boardCamera: Camera? {        // set by BoardViewport; MCP camera tools drive it
        didSet {   // on (re)attach, apply the persisted 3D/top-down projection mode so it survives relaunch
            guard let cam = boardCamera, cam !== oldValue else { return }
            cam.elevation = is3D ? 0.5 : (.pi / 2 - 0.05)
            cam.isOrthographic = cameraProjection.isOrthographic
        }
    }
    weak var boardRenderProxy: BoardRenderProxy?   // set by BoardViewport; capture + camera_frame go through it
    weak var boardView: NSView?            // the live board viewport — its bounds are the SSOT for aspect
                                           // (the renderer's cached aspect is stale in an undrawn window and
                                           // overwritten by every off-size capture), read by the load-time
                                           // frustum fit and capture_scene's default dimensions
    @Published var minimapIslands: [MinimapIsland] = []   // current island footprints (set per applied build) — feeds the RTS minimap
    @Published var mcpInfo: String?        // info banner — persistent (MCP show_info) until hideInfo / the X, or auto-cleared by flashInfo
    private var mcpInfoClearWork: DispatchWorkItem?
    /// Show a TRANSIENT info banner (a GUI-action toast) that auto-dismisses after a few seconds. Used for
    /// "Moved N → island" / "Grouped N" confirmations. (show_info sets `mcpInfo` directly for a sticky banner.)
    func flashInfo(_ text: String) {
        mcpInfo = text
        mcpInfoClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in if self?.mcpInfo == text { self?.mcpInfo = nil } }  // only clear if still ours
        mcpInfoClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }


    /// Read-only structure graph (canonical NodeIDs) the MCP read tools query — the single source of
    /// truth aggregating files / functions / imported modules / call + external edges. Cached and
    /// rebuilt when `sceneVersion` changes (repo loaded / analysis finished).
    /// Built-in non-source dirs hidden by DEFAULT (so a fresh archipelago isn't littered with vendored / build /
    /// cache / tooling islands) — matched on a path's TOP-LEVEL component only, which is exactly where these
    /// become islands, so a legitimately-named nested dir (`src/components/build/…`) is never touched. This list
    /// holds the NON-dot names; every dot-directory (`.github`, `.husky`, `.venv`, …) is skipped by the rule in
    /// `isDefaultSkipName` without being enumerated. A repo can SHOW any of these via `overlay.includedDirs`.
    nonisolated static let defaultSkipDirs: Set<String> = [
        // vendored / dependencies
        "node_modules", "bower_components", "jspm_packages", "vendor", "Pods", "Carthage",
        // build / generated output
        "build", "dist", "out", "target", "obj", "DerivedData",
        // language caches / envs
        "__pycache__", "venv",
        // coverage / misc generated
        "coverage",
    ]
    /// Whether a TOP-LEVEL directory NAME is hidden by the built-in default policy: any dot-directory, or a name
    /// in `defaultSkipDirs`. (Pure policy — the per-repo `includedDirs` override is applied by the callers.)
    nonisolated static func isDefaultSkipName(_ dir: String) -> Bool {
        guard !dir.isEmpty else { return false }
        return dir.hasPrefix(".") || defaultSkipDirs.contains(dir)
    }
    /// True if `path` is dropped from the board / code graph / clustering — either it lives under a directory the
    /// user explicitly skipped (`overlay.excludedDirs`, self + everything beneath), or its top-level dir is a
    /// built-in default-skip (dot-dir / vendored / build, see `defaultSkipDirs`) the repo hasn't un-hidden. The
    /// raw `repo` (Files tree) is unaffected.
    func isFileExcluded(_ path: String) -> Bool {
        Self.isExcluded(path, excludedDirs: overlay.excludedDirs, includedDirs: overlay.includedDirs)
    }
    /// The exclusion rule as a pure function of the repo's two override sets — so work OFF the main actor (the
    /// Tier 0 skeleton) skips exactly what the board skips. An explicit user skip wins; otherwise a path
    /// inside a default-skipped top-level dir is hidden unless the repo un-hid that dir.
    nonisolated static func isExcluded(_ path: String, excludedDirs: Set<String>, includedDirs: Set<String>) -> Bool {
        if !excludedDirs.isEmpty, excludedDirs.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
        guard let slash = path.firstIndex(of: "/") else { return false }
        let top = String(path[..<slash])
        return isDefaultSkipName(top) && !includedDirs.contains(top)
    }
    /// True if the given TOP-LEVEL directory is currently hidden from the archipelago — by an explicit user skip
    /// OR by the default policy (unless the repo un-hid it). Drives the panel's hidden/visible state.
    func isEffectivelySkipped(_ dir: String) -> Bool {
        if overlay.excludedDirs.contains(dir) { return true }
        return Self.isDefaultSkipName(dir) && !overlay.includedDirs.contains(dir)
    }
    /// The repo with skipped directories removed (REAL loc — no noiseDisplay shrink). Feeds the code graph /
    /// clustering so they honour the exclusions (user + default) without coupling to the lock/generated display
    /// mode. Returns the repo unchanged when nothing is excluded (the common case once a repo has no junk dirs).
    var analysisRepo: RepoModel? {
        repo.map { Self.analysisRepo(of: $0, excludedDirs: overlay.excludedDirs, includedDirs: overlay.includedDirs) }
    }
    /// `analysisRepo` as a pure function of the repo and its skip overrides — so the load task can derive it
    /// off the main actor (`LayoutSeed`) with exactly the board's rule.
    nonisolated static func analysisRepo(of repo: RepoModel, excludedDirs: Set<String>, includedDirs: Set<String>) -> RepoModel {
        let kept = repo.files.filter { !isExcluded($0.path, excludedDirs: excludedDirs, includedDirs: includedDirs) }
        return kept.count == repo.files.count ? repo : RepoModel(root: repo.root, files: kept)
    }
    /// `displayRepo` as a pure function of the analysis repo and the noise display (see `displayRepo`).
    nonisolated static func displayRepo(of base: RepoModel, noise: NoiseDisplay) -> RepoModel {
        switch noise {
        case .real:   return base
        case .shrunk: return RepoModel(root: base.root, files: FileSignal.dampened(base.files, true))
        case .hidden: return RepoModel(root: base.root, files: base.files.filter { !FileSignal.isLowSignal(path: $0.path, loc: $0.loc) })
        }
    }

    private var graphMemo = Memoized<CodeGraph>()
    var codeGraph: CodeGraph {
        graphMemo.value(at: analysisVersion) {   // analysis-only — NOT invalidated by overlay/slab/layout edits
            CodeGraph.build(repo: analysisRepo, functionsByFile: functionsByFile, importsByFile: importsByFile,
                            callEdges: callEdges, externalRefs: externalRefs)
        }
    }

    /// The repo split into **isolated bases** (octagon islands) + their bundled inter-base links —
    /// deterministic Tier-1 clustering over `codeGraph` (adaptive-depth directories + hub extraction).
    /// Cached + rebuilt with analysis; consumed by the archipelago layout and the `*_bases` MCP tools.
    private var basesMemo = KeyedMemo<[Int], BasePartition>()
    var basePartition: BasePartition {
        // Clustering is analysis-only (the slab OVERLAY is applied in effectivePartition) — plus, for a federation,
        // which folders the user opened.
        basesMemo.value(for: [analysisVersion, openedFoldersVersion]) {
            guard usesStructuralPartition, analysisRepo != nil else { return BaseClustering.cluster(codeGraph) }
            // The islands depend on the file list (and the opened folders) alone, so analysis only re-bundles links.
            let p = federationPartition
            return BasePartition(bases: p.bases, links: BaseClustering.bundleLinks(directedFileEdges, assignment: p.baseByFile),
                                 baseByFile: p.baseByFile)
        }
    }
    private var structuralMemo = KeyedMemo<LayoutInputs, BasePartition>()

    // MARK: large repos — folder → island, recursively
    //
    // A federation's islands are its folders (`BaseClustering.structural`). An island too large to enter (past the
    // call-graph limit itself — Chromium's `chrome`, `third_party`) can be OPENED: it becomes islands of its own
    // sub-folders, exactly as the repo's top level is laid out, and a sub-folder island can be opened in turn. Only
    // federations: smaller repos infer their islands from coupling (`cluster`) and keep doing so.

    /// Folders the user opened into islands of their sub-folders (dir paths). Per repo session.
    @Published private(set) var openedFolders: Set<String> = [] { didSet { openedFoldersVersion &+= 1 } }
    private var openedFoldersVersion = 0
    /// Folders being opened / closed right now (the split is computed off the main actor).
    @Published private(set) var foldersChanging: Set<String> = []
    struct FederationKey: Equatable { let inputs: LayoutInputs; let opened: Set<String> }
    var federationKey: FederationKey { FederationKey(inputs: layoutInputs, opened: openedFolders) }
    private var federationPartitionMemo = KeyedMemo<FederationKey, BasePartition>()
    /// A federation's islands, no links: the folder partition with the opened folders opened.
    private var federationPartition: BasePartition {
        federationPartitionMemo.value(for: federationKey) {
            let base = structuralMemo.value(for: layoutInputs) {
                BaseClustering.structural(files: (analysisRepo?.files ?? []).map { (path: $0.path, weight: $0.loc) })
            }
            guard !openedFolders.isEmpty, let r = analysisRepo else { return base }
            return BaseClustering.openFolders(base, opened: openedFolders, weight: Self.locByPath(r))
        }
    }
    nonisolated static func locByPath(_ r: RepoModel) -> [String: Int] {
        Dictionary(r.files.map { ($0.path, $0.loc) }, uniquingKeysWith: { a, _ in a })
    }

    /// The folder a federation island stands for, if it is a folder island (not the root catch-all, not a slab).
    func folder(ofIsland id: String) -> String? {
        guard usesStructuralPartition, id.hasPrefix("base:"), id != BaseClustering.rootBaseID else { return nil }
        return basePartition.bases.first { $0.id == id }?.rootPath
    }
    /// The folder a too-large island can be OPENED into — only when it has sub-folders to become islands. A flat
    /// folder (all its files directly in it) has nothing to split into, so expanding it simply shows its files.
    func openableFolder(ofIsland id: String) -> String? {
        guard let dir = folder(ofIsland: id), let island = basePartition.bases.first(where: { $0.id == id }) else { return nil }
        let depth = dir.count + 1
        return island.files.contains { $0.dropFirst(depth).contains("/") } ? dir : nil
    }
    /// Open a folder island into islands of its sub-folders. Off the main actor (opening Chromium's `third_party`
    /// partitions 254,893 files); the new islands, their links and their layout are adopted together.
    func openFolder(_ dir: String) { changeOpenedFolders(to: openedFolders.union([dir]), changing: dir) }
    /// Close an opened folder — and every folder opened inside it — back into one island.
    func closeFolder(_ dir: String) {
        changeOpenedFolders(to: openedFolders.filter { $0 != dir && !$0.hasPrefix(dir + "/") }, changing: dir)
    }
    private func changeOpenedFolders(to next: Set<String>, changing dir: String) {
        guard usesStructuralPartition, next != openedFolders, let r = analysisRepo, let display = displayRepo else { return }
        let base = structuralMemo.value(for: layoutInputs) {
            BaseClustering.structural(files: r.files.map { (path: $0.path, weight: $0.loc) })
        }
        let edges = directedFileEdges, centers = globalTreemap?.centers
        let islandsOnly = basesMode && !galaxyMode && overlay.slabs.isEmpty && overlay.basePins.isEmpty
        let startKey = federationKey, startAnalysis = analysisVersion
        foldersChanging.insert(dir)
        Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            let partition = BaseClustering.openFolders(base, opened: next, weight: Self.locByPath(r))
            let links = BaseClustering.bundleLinks(edges, assignment: partition.baseByFile)
            let offsets = islandsOnly ? BoardLayout.baseFileOffsets(repo: display, baseByFile: partition.baseByFile,
                                                                     slabZones: [:], centers: centers) : nil
            await MainActor.run {
                model?.installOpenedFolders(next, partition: partition, links: links, offsets: offsets,
                                            startedAt: startKey, analysis: startAnalysis, changing: dir)
            }
        }
    }
    private func installOpenedFolders(_ next: Set<String>, partition: BasePartition, links: [BaseLink],
                                      offsets: [String: SIMD2<Float>]?, startedAt key: FederationKey,
                                      analysis: Int, changing dir: String) {
        foldersChanging.remove(dir)
        guard federationKey == key, analysisVersion == analysis else { return }   // something moved under it — drop
        openedFolders = next
        federationPartitionMemo.seed(federationKey, partition)
        basesMemo.seed([analysisVersion, openedFoldersVersion],
                       BasePartition(bases: partition.bases, links: links, baseByFile: partition.baseByFile))
        if let offsets, basesMode, !galaxyMode, overlay.slabs.isEmpty, overlay.basePins.isEmpty {
            modeOffsetsMemo.seed(modeOffsetsKey, offsets)
        }
        sceneVersion += 1
    }
    /// Whether the open repo is a FEDERATION (past `aggregateAboveFiles`), whose islands come from its directory
    /// structure alone (`BaseClustering.structural`) rather than coupling-aware `cluster`. Measured on a
    /// 506,894-file Chromium checkout: identical partition (every file on the same island — the top-level
    /// folders alone fill the island cap, so imports never get to move one), for 1.9 s instead of 3.7 s of
    /// `CodeGraph.build` + 11.2 s of clustering — work this model does on the MAIN actor, after every analysis
    /// change. Imports still matter there: they become the links between islands (`directedFileEdges`).
    var usesStructuralPartition: Bool { (repo?.files.count ?? 0) > Self.aggregateAboveFiles }
    private var fileEdgesMemo = Memoized<[(from: String, to: String, w: Int)]>()
    /// Directed file→file dependency edges — ANALYSIS-only (graph + base file set), so cached on
    /// analysisVersion. `effectivePartition` reuses this instead of recomputing the graph-wide edges on every
    /// overlay edit (it was ~150 ms/edit on a big repo). A federation resolves its imports directly (no
    /// `CodeGraph` — its call graph is gated off, so imports are the only edges it has); its known files come
    /// from `analysisRepo`, which is exactly the structural partition's file set.
    var directedFileEdges: [(from: String, to: String, w: Int)] {
        fileEdgesMemo.value(at: analysisVersion) {
            if usesStructuralPartition {
                guard !importsByFile.isEmpty else { return [] }   // no imports yet — skip hashing every path to learn that
                return BaseClustering.importEdges(importsByFile, knownFiles: Set(analysisRepo?.files.map(\.path) ?? []))
            }
            return BaseClustering.fileEdges(codeGraph, knownFiles: Set(basePartition.baseByFile.keys)).links   // the island links (per-file evidence)
        }
    }

    /// The EFFECTIVE archipelago partition once user **slabs** are applied: slab manual members + rules
    /// override the auto-base assignment for the files they claim (manual members win, then rules — both by
    /// slab `order`); unclaimed files keep their auto-base (HYBRID). Identical to `basePartition` when there
    /// are no slabs. Memoized on `sceneVersion`. Drives the bases-mode build (file→key, links, slab colours).
    struct EffectivePartition: Equatable {
        var keyByFile: [String: String]
        var links: [BaseLink]
        var slabColors: [String: SIMD3<Float>]
        var slabFileCount: [String: Int]
    }
    /// Key capturing ONLY inputs that actually affect file→island partitioning (never slab positions, colors, shapes,
    /// container collapse state, or blueprint wires — so spatial/style edits hit the cache in O(1)).
    struct PartitionSlabKey: Equatable {
        var id: String
        var order: Int
        var enabled: Bool
        var rule: GroupRule?
        var members: Set<String>
        var excluded: Set<String>
        var isBlueprint: Bool
    }
    struct PartitionKey: Equatable {
        var analysisVersion: Int
        var openedFoldersVersion: Int
        var includeBlueprintSlabs: Bool
        var slabs: [PartitionSlabKey]
        var basePins: [String: String]
    }
    struct RuleBreaksKey: Equatable {
        var basesMode: Bool
        var partition: PartitionKey
        var rules: DependencyRuleSet
        var islandTags: [String: [String]]
        var baseNames: [String: String]
        var slabNames: [String: String]
    }
    struct BlueprintStatesKey: Equatable {
        var blueprint: BlueprintGraph?
        var basesMode: Bool
        var partition: PartitionKey
        var ruleBreaks: RuleBreaksKey
        var analysisVersion: Int
    }

    func partitionKey(includeBlueprintSlabs: Bool) -> PartitionKey {
        PartitionKey(
            analysisVersion: analysisVersion,
            openedFoldersVersion: openedFoldersVersion,
            includeBlueprintSlabs: includeBlueprintSlabs,
            slabs: overlay.slabs.compactMap { s in
                guard s.enabled && (includeBlueprintSlabs || s.blueprintNode == nil) else { return nil }
                return PartitionSlabKey(id: s.id, order: s.order, enabled: s.enabled, rule: s.rule,
                                        members: s.members, excluded: s.excluded, isBlueprint: s.blueprintNode != nil)
            },
            basePins: overlay.basePins
        )
    }

    /// The key for what depends only on WHICH island each file stands on. On a federation that is the folder structure
    /// plus slabs and pins — the analysis changes it only through rule slabs (matched against the graph). Reading one
    /// island of Chromium bumped `analysisVersion` and re-walked 500k files for offsets, heights and counts that hadn't moved.
    var assignmentKey: PartitionKey {
        var k = partitionKey(includeBlueprintSlabs: !isPureCodeMode)
        if usesStructuralPartition, !k.slabs.contains(where: { !($0.rule?.isEmpty ?? true) }) { k.analysisVersion = 0 }
        return k
    }

    func ruleBreaksKey() -> RuleBreaksKey {
        var names: [String: String] = [:]
        for s in overlay.slabs where s.enabled { names[s.id] = s.name }
        return RuleBreaksKey(
            basesMode: basesMode,
            partition: partitionKey(includeBlueprintSlabs: !isPureCodeMode),
            rules: overlay.dependencyRules,
            islandTags: overlay.islandTags,
            baseNames: overlay.baseNames,
            slabNames: names
        )
    }

    private var effectiveMemo = KeyedMemo<PartitionKey, EffectivePartition>()
    private var blueprintPartitionMemo = KeyedMemo<PartitionKey, EffectivePartition>()

    private func computePartition(includeBlueprintSlabs: Bool) -> EffectivePartition {
        let base = basePartition
        let slabs = overlay.slabs
            .filter { $0.enabled && (includeBlueprintSlabs || $0.blueprintNode == nil) }
            .sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let pins = overlay.basePins
        guard !slabs.isEmpty || !pins.isEmpty else {
            return EffectivePartition(keyByFile: base.baseByFile, links: base.links, slabColors: [:], slabFileCount: [:])
        }
        var keyByFile = base.baseByFile
        var counts: [String: Int] = [:]
        var claimed = Set<String>()
        func claim(_ f: String, _ id: String, countsAsSlab: Bool) {
            guard keyByFile[f] != nil, !claimed.contains(f) else { return }
            claimed.insert(f); keyByFile[f] = id
            if countsAsSlab { counts[id, default: 0] += 1 }
        }
        for s in slabs {
            for m in s.members where m.hasPrefix("file:") && !s.excluded.contains(m) {
                claim(String(m.dropFirst("file:".count)), s.id, countsAsSlab: true)
            }
        }
        if !pins.isEmpty {
            let liveBases = Set(base.baseByFile.values)
            for (f, b) in pins where liveBases.contains(b) { claim(f, b, countsAsSlab: false) }
        }
        // Fast path: folder-only rules (100% of blueprint slabs!) match directly over `base.baseByFile.keys` without
        // forcing a full `CodeGraph.build` over 6,000+ files/functions/packages on the main thread.
        let allFilePaths = Array(base.baseByFile.keys)
        var cachedGraph: CodeGraph?
        for s in slabs {
            guard let rule = s.rule, !rule.isEmpty else { continue }
            let isFolderOnly = rule.kind == nil && rule.query == nil && rule.importsModule == nil && !rule.folders.isEmpty
            if isFolderOnly {
                let folders = rule.folders
                for p in allFilePaths {
                    guard !claimed.contains(p), !s.excluded.contains("file:" + p) else { continue }
                    if folders.contains(where: { p.hasPrefix($0) }) {
                        claim(p, s.id, countsAsSlab: true)
                    }
                }
            } else {
                let g = cachedGraph ?? codeGraph
                cachedGraph = g
                for f in overlay.slabFiles(of: s, in: g) { claim(f, s.id, countsAsSlab: true) }
            }
        }
        let directed = directedFileEdges
        var colors: [String: SIMD3<Float>] = [:]
        for s in slabs { colors[s.id] = BoardLayout.groupColor(s.colorHex, s.id) }
        return EffectivePartition(keyByFile: keyByFile,
                                  links: BaseClustering.bundleLinks(directed, assignment: keyByFile),
                                  slabColors: colors, slabFileCount: counts)
    }

    /// Live board partition: excludes blueprint slabs in pure `Code` mode so real files return cleanly to their
    /// natural code islands with zero blueprint contamination. Shares one cached computation with
    /// `blueprintFilePartition` whenever `!isPureCodeMode` (Blueprint & Both modes).
    var effectivePartition: EffectivePartition {
        if !isPureCodeMode { return blueprintFilePartition }
        let key = partitionKey(includeBlueprintSlabs: false)
        return effectiveMemo.value(for: key) {
            computePartition(includeBlueprintSlabs: false)
        }
    }

    /// Blueprint-aware partition used by Blueprint/Both modes and `blueprintStates` / `verify_blueprint`.
    /// Keyed on `PartitionKey` so moving pieces, styling shapes, adding wires, or toggling Overview/Detailed is O(1).
    var blueprintFilePartition: EffectivePartition {
        let key = partitionKey(includeBlueprintSlabs: true)
        return blueprintPartitionMemo.value(for: key) {
            computePartition(includeBlueprintSlabs: true)
        }
    }

    /// Every function's recovered architectural construct (the shape grammar, arc-dec/repo-to-3d-shape-
    /// grammar.md §3–4) — computed once per analysis and cached, like `codeGraph` / `basePartition`. The
    /// `classify_node` / `list_paradigms` MCP tools read this instead of re-running the full classification
    /// over every function on EACH call (measured ~320 ms/call on an 855-file repo, recomputed identically
    /// every time). Keyed on `sceneVersion`, so it rebuilds with the analysis and stays correct after edits.
    private var classMemo = Memoized<[String: Classification]>()
    var classifications: [String: Classification] {
        classMemo.value(at: analysisVersion) {   // analysis-only (functions/edges/refs) — overlay edits don't touch it
            ConstructClassifier.classifyAll(functionsByFile: functionsByFile,
                                            callEdges: callEdges, externalRefs: externalRefs)
        }
    }

    // MCP control surface — opt-in (private until you turn it on), persisted. Server lives here so the
    // Settings UI + AppDelegate can start/stop it.
    @Persisted("VerbinalMCPEnabled", onSet: { m in if m.mcpEnabled { m.ensureMCP() } else { m.mcpService?.stop() } })
    var mcpEnabled: Bool = false   // explicit type: onSet reads `m.mcpEnabled` (would be circular if inferred here)
    private(set) var mcpService: MCPServerService?
    var mcpRunning: Bool { mcpService?.isRunning ?? false }
    var mcpSocketPath: String? { mcpService?.socketPath }
    var mcpError: String? { mcpService?.lastError }

    func startMCPIfEnabled() {
        // Persisted opt-in, or VERBINAL_MCP=1 for headless/automation (no Settings UI needed).
        if mcpEnabled || ProcessInfo.processInfo.environment["VERBINAL_MCP"] != nil { ensureMCP() }
    }
    func setMCPEnabled(_ on: Bool) { mcpEnabled = on }
    private func ensureMCP() {
        if mcpService == nil {
            mcpService = makeMCPService(VerbinalTools.all(model: self))
            mcpService?.attach(work: self)   // assistant changes: who made what, and the way back
            mcpService?.attach(follower: { [weak self] keys in if let self { AgentFollow.shared.follow(keys, model: self) } })
        }
        mcpService?.start()
    }

    // Live repo watcher (FSEvents) — rebuilds the board when files change on disk from ANY app (the
    // user's editor, git, a formatter), not just our own writes. On by default, toggleable + persisted.
    // The incremental apply patches only the changed files, so cost scales with the change, not the repo.
    @Persisted("VerbinalWatchEnabled", onSet: { m in if m.watchEnabled { m.startWatching() } else { m.stopWatching() } })
    var watchEnabled: Bool = true   // explicit type: onSet reads `m.watchEnabled` (would be circular if inferred here)
    /// The FSEvents watcher MECHANISM (queue + RepoWatcher + ChangeBatcher). Owned here; `watchEnabled`
    /// stays an `@Persisted` on AppModel (Persisted is AppModel-bound). Constructed in `init` (IUO so the
    /// child can take a `weak` back-reference to a `self` that's only usable once all stored props exist).
    private var watch: WatchController!
    /// Gated off for watch-triggered rebuilds so the board doesn't replay its "assemble-in" rise on every
    /// save; a real load / manual reopen sets it true. Read by BoardViewport when the scene rebuilds.
    var animateNextReveal = true
    var watchRunning: Bool { watch.isRunning }

    // "Little developer" minifigs that pop in at the changed files on a watcher rebuild. On by default,
    // toggleable + persisted. `lastChangedFiles` is set on each watch rebuild and consumed once by
    // BoardViewport to spawn the figures (empty on the initial load → no figures).
    // No onSet: the wrapper's set already fires objectWillChange (exactly what setShowPeople did) and
    // persists — no sceneVersion bump (a watcher-rebuild detail, consumed on the next rebuild).
    @Persisted("VerbinalShowPeople") var showPeople = true
    /// Names on the board — sky channels, packages and the most connected files, named without hovering once they
    /// are big enough on screen (QA-06). On by default; View ▸ Overlays ▸ Names on the Board.
    @Persisted("VerbinalBoardKeyOpen") var boardKeyOpen = true   // the board's key, open or folded to its chip (E4)
    @Persisted("VerbinalBoardNames") var showBoardNames = true
    func setShowBoardNames(_ on: Bool) { showBoardNames = on }
    /// Island names also lettered on the water in front of each island (the map look). Off by default since the name
    /// pills (B1) name every island crisply at any angle and height; never printed in the air (B2, QA3-02).
    @Persisted("VerbinalWaterNames", onSet: { m in m.sceneVersion += 1 }) var waterNames = false
    func setWaterNames(_ on: Bool) { waterNames = on }
    /// What the board can name, from the last applied board (BoardLabels.anchors).
    @Published var boardLabelAnchors: [BoardLabelAnchor] = []
    /// A temporary view (CF-01): while set, nothing is saved, and ending it without Keep puts everything back.
    @Published var lens: ViewLens?
    /// The board's undo history (C1) — see BoardHistory.swift. Published: the Edit menu's titles read it.
    @Published var boardHistory = BoardHistory()
    var historyBaseline = AuthoredState(overlay: .default, legend: .default, notes: .default, sprays: [:])
    var historyFlushPending = false
    var historyWatch: AnyCancellable?
    var islandGeometryMemo = Memoized<[String: IslandGeometry]>()   // list_islands: positions per board version (C3)
    /// The islands of the board the viewport last drew, and the scene version it was built for (`islandGeometry`).
    /// Plain storage — no SwiftUI update rides on it.
    var drawnBoardGeometry: (version: Int, bounds: [String: Rect], centers: [String: SIMD3<Float>])?
    var islandSummaryMemo = KeyedMemo<IslandSummaryKey, IslandSummary?>()   // the island card, re-drawn every frame it follows the camera (D2)
    /// The card asks every frame (QA4-04); keyed on what the reaches read (files, islands, imports), not every look change.
    struct IslandReachesKey: Equatable { let inputs: LayoutInputs; let partition: PartitionKey; let bases: Bool; let tiers: Set<Tier>; let imports: Int }
    var islandReachesMemo = KeyedMemo<IslandReachesKey, [String: IslandSeparation.Reach]>()
    var historyLensDepth = 0   // where a temporary view's steps start: Exit drops them, Keep makes them one
    /// Where the walk-through bar is on screen (window coordinates), while it shows — names on the board keep clear of it.
    @Published var walkThroughBarFrame: CGRect?
    /// The board's bottom-centre notices (first-run hints, progress) as laid out — chrome a floating card keeps off.
    @Published var bottomNoticesFrame: CGRect?
    @Published var boardKeyFrame: CGRect?   // the key's real frame, so names on the board keep clear of it (E4)
    // The board's other chrome at its real frames (global), so a floating card keeps off it (QA4-04, A1).
    @Published var boardFrame: CGRect?          // the board's own frame (global)
    @Published var fitButtonFrame: CGRect?
    @Published var statusColumnFrame: CGRect?
    @Published var minimapFrame: CGRect?
    @Published var activityBarFrame: CGRect?
    /// Islands added to the one in focus by ⇧-click (C6): a hand-move carries them together, as one structure.
    @Published var selectedIslands: Set<String> = []
    /// What a live island drag says while it moves — "x 12.0 · y 4.0 · z -3.0 · lined up with “Core”" (C6).
    @Published var liveDragReadout: String?
    /// The guided walk-through shown in the lens (CF-03/04), if any.
    @Published var codeFlow: CodeFlowState?
    /// What is in flight in the working tree (GIT-01) — what the git glow shows. Refreshed off the main actor.
    @Published var gitWorking: GitWorkingState = .empty
    /// The git glow's look (Settings ▸ Board ▸ Git glow) — saved in the app's settings as it changes.
    @Published var gitGlow: GitGlowStyle = .default { didSet { if gitGlow != oldValue { gitGlow.save(defaults) } } }
    var gitRefreshWork: DispatchWorkItem?
    var gitRefreshGeneration = 0
    /// Single flight: `git status` over a 500k-file checkout takes seconds — a refresh asked for while one runs waits for
    /// it and runs once after (three ran at once on Chromium's load, contending for the same index).
    var gitRefreshInFlight = false, gitRefreshAgain = false
    var gitSpeedUpOffered: Set<String> = []   // repositories already told git could be faster (once each)
    /// What travels along the shown step's hops, named at each arc's top (BoardLabelsOverlay).
    @Published var flowLabelAnchors: [BoardLabelAnchor] = []
    @Published var boardLabelPlates: [BoardLabels.Plate] = []   // the plates that can hide an underground name
    var lastChangedFiles: [String] = []
    func setShowPeople(_ on: Bool) { showPeople = on }

    // Spatial plates: when on, files are grouped into per-module "plates" placed in a packed grid — the 3D
    // scene becomes many separated regions instead of one board. Layout-only (the offsets seam) — no files
    // are touched. Persisted (a view pref) so it survives reopen.
    @Persisted("VerbinalPlates", onSet: { $0.sceneVersion += 1 })   // re-layout (memberFileOffsets memoizes by sceneVersion)
    private(set) var platesEnabled = false
    func setPlatesEnabled(_ on: Bool) { platesEnabled = on }

    // Paradigm hue: when on, each function is tinted by its MODULE's detected paradigm (onion/mvu/otp/
    // realtime/dataflow/neutral) — the grammar's "hue = paradigm" channel — instead of its kind color.
    @Persisted("VerbinalParadigmHue", onSet: { $0.sceneVersion += 1 })   // recolor
    private(set) var paradigmHue = false
    func setParadigmHue(_ on: Bool) { paradigmHue = on }

    // Volatility Galaxy: arrange the per-module plates on concentric rings by volatility band (pure/stable
    // core inner → I/O-heavy edge outer) instead of the packed grid. Its own layout mode (wins over plates).
    @Persisted("VerbinalGalaxy", onSet: { $0.sceneVersion += 1 })
    private(set) var galaxyMode = false
    func setGalaxyMode(_ on: Bool) { galaxyMode = on }

    // Bases / archipelago layout: split the repo into ISOLATED BASES (the clustering's cohesive clusters) and
    // render each as its own octagon island, spatially separated, instead of one shared board. Re-layout on
    // toggle (memberFileOffsets memoizes by sceneVersion). The default foundational base is the octagon (Phase A).
    // Defaults ON: the archipelago IS the headline view, so a fresh launch shows islands (not one whole-repo
    // plate), and creating a slab is then a no-op for this flag — no jarring single-board→archipelago switch.
    @Persisted("VerbinalBases", onSet: { $0.sceneVersion += 1 })
    private(set) var basesMode = true
    func setBasesMode(_ on: Bool) { basesMode = on }
    /// File → plate KEY for bases mode (empty unless `basesMode`): the clustering's base id per file, fed to
    /// BoardScene so it draws one octagon island slab per base. Matches `baseFileOffsets`' grouping exactly.
    var baseKeyByFile: [String: String] { basesMode ? effectivePartition.keyByFile : [:] }
    /// Inter-island dependency ribbons for the bases build — the EFFECTIVE links (re-bundled when slabs move files).
    var baseLinksForBuild: [BaseLink] { basesMode ? effectivePartition.links : [] }
    /// Per-key island tint overrides for the bases build: user slabs (their own colour), PLUS any DEFAULT
    /// island the user recoloured (`overlay.baseColors`). Everything else falls back to the hashed district colour.
    var slabColorsForBuild: [String: SIMD3<Float>] {
        guard basesMode else { return [:] }
        let includeBP = !isPureCodeMode
        var m: [String: SIMD3<Float>] = [:]
        for s in overlay.slabs where s.enabled && (includeBP || s.blueprintNode == nil) {
            m[s.id] = BoardLayout.groupColor(s.colorHex, s.id)
        }
        for (key, hex) in overlay.baseColors { m[key] = BoardLayout.groupColor(hex, key) }
        return m
    }
    /// On-board island NAMES, sprayed BIG on each floor: every enabled user slab (its name), plus any
    /// DEFAULT island the user renamed (`overlay.baseNames`) — un-renamed auto-bases stay anonymous, so a
    /// named island reads as "one of mine".
    var plateCaptionsForBuild: [String: String] {
        guard basesMode else { return [:] }
        var m: [String: String] = [:]
        for (key, text) in overlay.baseNames where !text.isEmpty { m[key] = text }
        for s in overlay.slabs where s.enabled { m[s.id] = s.name }   // every enabled slab renders a zone now → caption it even when empty
        return m
    }
    /// Clustering-flagged HUB islands — the code heart gets quiet visual primacy (slightly lifted plate +
    /// a whisper of emissive), so `src` never reads as just one of eight equal octagons.
    var hubBasesForBuild: Set<String> {
        guard basesMode else { return [] }
        return Set(basePartition.bases.filter(\.isHub).map(\.id))
    }
    /// NON-CODE islands (docs, static content): less than 20% of the base's LOC lives in files with any
    /// extracted function. Their plates desaturate toward grey so behavior-bearing terrain stays the star —
    /// tests/examples ARE code and keep full color. (Before analysis lands this dims everything briefly;
    /// the world "waking up" in color when functions arrive is the honest render of what we know.)
    /// A federation's islands whose files have not been parsed yet (`analyzeIslandOnDemand` reads one when entered).
    var unreadIslandsForBuild: Set<String> {
        guard usesStructuralPartition else { return [] }
        return onBoardIslandKeys.subtracting(analyzedIslands)
    }

    struct DimmedKey: Equatable { let partition: PartitionKey; let inputs: LayoutInputs; let read: Set<String> }
    private var dimmedMemo = KeyedMemo<DimmedKey, Set<String>>()
    /// Asked on every build request: memoized per analysis and per set of read islands (it walks every file).
    var dimmedBasesForBuild: Set<String> {
        guard basesMode else { return [] }
        let key = DimmedKey(partition: partitionKey(includeBlueprintSlabs: !isPureCodeMode), inputs: layoutInputs, read: analyzedIslands)
        if let hit = dimmedMemo.peek(key) { dimmedLast = hit; return hit }
        // A big repo walks hundreds of thousands of files for this: off the main actor (it was 140 ms of a Chromium
        // dissect), the last known set meanwhile, and the board rebuilds if the answer changed. A small one asks here.
        guard (repo?.files.count ?? 0) > Self.aggregateAboveFiles else {
            let v = dimmedMemo.value(for: key) { Self.dimmedBases(readBases(), functions: functionsByFile, loc: { self.fileEntry($0)?.loc ?? 0 }) }
            dimmedLast = v
            return v
        }
        startDimmedBases(key)
        return dimmedLast
    }
    private var dimmedLast: Set<String> = []
    private var dimmedTaskKey: DimmedKey?
    /// An island nobody has read is not "non-code" — its functions are unknown; only a read island can be dimmed.
    private func readBases() -> [(id: String, files: [String], loc: Int)] {
        let unread = unreadIslandsForBuild
        return basePartition.bases.filter { !unread.contains($0.id) }.map { ($0.id, $0.files, $0.loc) }
    }
    private func startDimmedBases(_ key: DimmedKey) {
        guard dimmedTaskKey != key else { return }
        dimmedTaskKey = key
        let bases = readBases(), fns = functionsByFile, files = repo?.files ?? []
        Task.detached(priority: .utility) { [weak self] in
            let model = self
            let locOf = Dictionary(files.map { ($0.path, $0.loc) }, uniquingKeysWith: { a, _ in a })
            let set = Self.dimmedBases(bases, functions: fns, loc: { locOf[$0] ?? 0 })
            await MainActor.run {
                guard let m = model, m.dimmedTaskKey == key else { return }
                m.dimmedTaskKey = nil
                m.dimmedMemo.seed(key, set)
                if set != m.dimmedLast { m.dimmedLast = set; m.sceneVersion += 1 }
            }
        }
    }
    /// NON-CODE islands: under 20% of their lines in files with functions (or in source the extractor can't read — C++
    /// is code, not docs). Pure: the main actor asks it for a small repo, a detached task for a big one.
    nonisolated static func dimmedBases(_ bases: [(id: String, files: [String], loc: Int)],
                                        functions: [String: [FunctionSymbol]], loc: (String) -> Int) -> Set<String> {
        var out = Set<String>()
        for b in bases {
            let codeLOC = b.files.reduce(0) {
                $0 + ((functions[$1]?.isEmpty == false || FunctionExtractor.isUnreadSource($1)) ? loc($1) : 0)
            }
            if Float(codeLOC) < 0.2 * Float(max(b.loc, 1)) { out.insert(b.id) }
        }
        return out
    }
    /// DEFAULT island names for the floor: every auto-base that the user hasn't renamed, keyed by base id.
    /// Painted MUTED (vs the bright user captions above) so the archipelago is readable on first load —
    /// eight anonymous islands can't say "this is your repo" — while a named island still reads as "mine".
    var plateAutoCaptionsForBuild: [String: String] {
        guard basesMode else { return [:] }
        var m: [String: String] = [:]
        for b in basePartition.bases where (overlay.baseNames[b.id]?.isEmpty ?? true) && !b.name.isEmpty {
            m[b.id] = b.name
        }
        return m
    }
    /// Island floor CAPTIONS — the smaller second line sprayed UNDER the name (any island, slabs included).
    var plateSubcaptionsForBuild: [String: String] {
        guard basesMode else { return [:] }
        return overlay.baseCaptions.filter { !$0.value.isEmpty }
    }
    /// Style ANY island: a user slab routes to its own colour; a default island records a per-base
    /// override in the overlay. Empty/nil clears back to the hashed district colour. Persisted.
    func setIslandColor(_ key: String, _ hex: String?) {
        if key.isSlabKey { setSlabColor(key, hex ?? "") ; return }
        let v = (hex?.isEmpty == false) ? hex : nil
        guard overlay.baseColors[key] != v else { return }
        overlay.baseColors[key] = v
        scheduleOverlaySave()   // persist (debounced); any later rebuild reflects the override
        // INCREMENTAL (mirrors setSlabColor): recolour the plate in-buffer so a ColorPicker DRAG is smooth —
        // the old overlayChanged() here scheduled a FULL ~1s rebuild per picker tick. Clearing back to the
        // hashed default (v == nil) and the focused island (different tint + emissive) still rebuild.
        if let v, activePlateModule != key,
           boardRenderProxy?.setPlateColor(key, BoardLayout.groupColor(v, key)) == true { return }
        sceneVersion += 1
    }
    /// Rename ANY island: a user slab's name is its own field; a DEFAULT island records a display-name
    /// override (panel, cards, badges + sprayed big on its floor). Empty/nil restores the directory name.
    func setIslandName(_ key: String, _ name: String?) {
        if key.isSlabKey { renameSlab(key, name ?? "") ; return }
        let v = (name?.isEmpty == false) ? name : nil
        guard overlay.baseNames[key] != v else { return }
        overlay.baseNames[key] = v
        overlayChanged()
    }
    /// Caption ANY island's floor (slabs included): the smaller line under its name. Empty/nil clears.
    func setIslandCaption(_ key: String, _ text: String?) {
        let v = (text?.isEmpty == false) ? text : nil
        guard overlay.baseCaptions[key] != v else { return }
        overlay.baseCaptions[key] = v
        overlayChanged()
    }
    /// Default zone radius for a slab with no explicit size yet (RTS free-zone footprint).
    static let defaultSlabRadius: Float = 4.0
    /// Auto-fit zone radius for a slab with no explicit size — grows with the file count so a fresh
    /// filter-slab isn't cramped; an empty slab gets the default. One source for this formula.
    static func autoFitRadius(forFileCount n: Int) -> Float { max(defaultSlabRadius, sqrt(Float(max(0, n))) * 1.2) }
    /// Free-zone GEOMETRY per slab key for the build: the island renders at THIS centre+radius (not the file
    /// bbox), so an empty slab is still visible and its files pack inside. An unplaced/legacy slab (no centre)
    /// falls on a deterministic golden-angle ring so it's visible and not stacked until the user moves it.
    var slabZonesForBuild: [String: SlabZone] {
        guard basesMode, overlay.slabs.contains(where: \.enabled) else { return [:] }   // no slabs → no zones (and no partition work to find that out)
        var z: [String: SlabZone] = [:]
        let pureBP = isPureBlueprintMode
        let pureCode = isPureCodeMode
        let counts = pureBP ? [:] : effectivePartition.slabFileCount
        for (i, s) in slabsOrdered.enumerated() where s.enabled {
            if pureCode, s.blueprintNode != nil { continue }
            if pureBP, s.blueprintNode == nil { continue }
            let center: SIMD2<Float>
            if let cx = s.centerX, let cz = s.centerZ { center = SIMD2<Float>(cx, cz) }
            else {
                let ang = Float(i) * 2.399963267   // golden angle → spread legacy/unplaced slabs apart
                let rad = Glossary.boardSize * 0.85
                center = SIMD2<Float>(cos(ang) * rad, sin(ang) * rad)
            }
            // In pure Blueprint mode every part renders at clean architectural archetype scale (never inflated by raw code LOC).
            let radius: Float
            if pureBP { radius = s.radius ?? BlueprintProjection.partRadius }
            else if let live = liveSlabRadius, live.id == s.id { radius = live.radius }
            else { radius = s.radius ?? Self.autoFitRadius(forFileCount: counts[s.id] ?? 0) }
            z[s.id] = SlabZone(center: center, radius: radius, square: plateShape(for: s.id) == .rect, lift: islandLift(s.id))
        }
        return pureBP ? z : settledSlabZones(z)
    }

    /// Slabs never overlap each other (QA-03): in CREATION order each keeps its centre unless it overlaps one before
    /// it at its RENDERED size — a slab placed small and grown since by the files it claims — and then sits at the
    /// nearest clear spot. Not persisted: the person's centre stays theirs, and moving the slab starts from where it
    /// is drawn. (Auto islands make room for slabs in the layout itself — `BoardLayout.baseFileOffsets`.)
    private func settledSlabZones(_ zones: [String: SlabZone]) -> [String: SlabZone] {
        guard zones.count > 1, let repo = displayRepo else { return zones }
        let unit = BoardScene.unitArea(totalLoc: repo.files.reduce(0) { $0 + $1.loc })
        let keyByFile = effectivePartition.keyByFile
        var filesOf: [String: [(path: String, loc: Int)]] = [:]
        for f in repo.files { if let k = keyByFile[f.path], zones[k] != nil { filesOf[k, default: []].append((f.path, f.loc)) } }
        return IslandSeparation.settleSlabs(zones, order: overlay.slabs.map(\.id), filesOf: filesOf, unitArea: unit,
                                            placed: Set(overlay.slabs.filter(\.placed).map(\.id)),
                                            heights: overlay.plateOffsets.mapValues(\.y),
                                            packages: islandsWithPackages(filesOf))
    }

    /// The islands with packages hanging under them (C4): the underground tier is shown and a file of theirs imports.
    func islandsWithPackages(_ filesOf: [String: [(path: String, loc: Int)]]) -> Set<String> {
        guard visibleTiers.contains(.underground) else { return [] }
        return Set(filesOf.filter { $0.value.contains { !(importsByFile[$0.path] ?? []).isEmpty } }.keys)
    }

    /// Every island's reach below and above its plate (C4) — what list_islands reports and stacking must clear.
    /// Kept per board version (tier visibility bumps it too).
    func islandReaches() -> [String: IslandSeparation.Reach] {
        // Islands by `assignmentKey`; the analysis only through the imports, and only while packages are shown.
        islandReachesMemo.value(for: IslandReachesKey(inputs: layoutInputs, partition: assignmentKey, bases: basesMode, tiers: visibleTiers,
                                                      imports: visibleTiers.contains(.underground) ? analysisVersion : 0)) { computeIslandReaches() }
    }
    /// One pass: an island's reach needs only its tallest file and whether any of its files imports (shown packages).
    /// (Grouping every file into per-island arrays first cost 0.7 s of main actor on a 500k-file load.)
    private func computeIslandReaches() -> [String: IslandSeparation.Reach] {
        guard let repo = displayRepo else { return [:] }
        let bases = basesMode   // @Persisted: one UserDefaults read, not one per file (500k of them on Chromium)
        let byFile = bases ? effectivePartition.keyByFile : [:]
        let checkImports = visibleTiers.contains(.underground) && !importsByFile.isEmpty
        var tallest: [String: Int] = [:], withPackages = Set<String>()
        for f in repo.files {
            guard let k = bases ? byFile[f.path] : ParadigmClassifier.module(of: f.path) else { continue }
            tallest[k] = max(tallest[k] ?? 0, f.loc)
            if checkImports, !(importsByFile[f.path] ?? []).isEmpty { withPackages.insert(k) }
        }
        var out: [String: IslandSeparation.Reach] = [:]
        for (k, loc) in tallest { out[k] = IslandSeparation.reach(fileLOCs: [loc], packages: withPackages.contains(k)) }
        return out
    }

    /// Placed slabs that collide at their drawn size and height (C2) — allowed, but never silent: tool answers name
    /// them and the board rings them.
    func placedCollisions() -> [IslandSeparation.Collision] {
        if isPureBlueprintMode { return [] }   // pure architecture mode positions archetypes cleanly on C4 platforms
        let zones = slabZonesForBuild
        let hidden = hiddenIslandsForBuild
        let placed = overlay.slabs.filter { $0.placed && !hidden.contains($0.id) && zones[$0.id] != nil }
        guard placed.count > 1, let repo = displayRepo else { return [] }
        let unit = BoardScene.unitArea(totalLoc: repo.files.reduce(0) { $0 + $1.loc })
        let keyByFile = effectivePartition.keyByFile
        var filesOf: [String: [(path: String, loc: Int)]] = [:]
        for f in repo.files { if let k = keyByFile[f.path] { filesOf[k, default: []].append((f.path, f.loc)) } }
        let pk = islandsWithPackages(filesOf)
        return IslandSeparation.collisions(placed.map { s in
            (s.id, IslandSeparation.slabDisc(zones[s.id]!, files: filesOf[s.id] ?? [], unitArea: unit), overlay.plateOffsets[s.id]?.y ?? 0,
             IslandSeparation.reach(fileLOCs: (filesOf[s.id] ?? []).map(\.loc), packages: pk.contains(s.id)))
        })
    }

    /// A collision in words (C4): which island reaches into which, and how far — "“Application”'s packages reach into
    /// “Domain”'s buildings by 2.3"; or two on one floor, by how much their footprints overlap.
    func collisionText(_ c: IslandSeparation.Collision) -> String {
        guard let up = c.upper else {
            return String(format: "“%@” and “%@” overlap on one floor by %.1f", islandDisplayName(c.a), islandDisplayName(c.b), c.depth)
        }
        let low = up == c.a ? c.b : c.a
        let part = islandReaches()[up]?.packages == true ? "packages reach" : "plate reaches"
        return String(format: "“%@”'s %@ into “%@”'s buildings by %.1f", islandDisplayName(up), part, islandDisplayName(low), c.into)
    }
    // LOD: bases collapsed to a bare octagon slab (member glyphs hidden). Transient view state keyed by base
    // id; sceneVersion-bumping so the board rebuilds. Only honored in bases mode.
    @Published private(set) var collapsedBases: Set<String> = []
    func setBaseCollapsed(_ base: String, _ collapsed: Bool) {
        // Opening an island in the simplified world makes it the stage (dissect): in detail, alone — the rest of the
        // world leaves instead of staying simplified around it. One too large to open still splits into its folders.
        if !collapsed, worldIsSimplified, dissectedIsland != base, BlueprintProjection.nodeID(ofSlab: base) == nil {
            if autoAggregating, case .tooLarge = callScope(forIsland: base), let dir = openableFolder(ofIsland: base) {
                openFolder(dir); sceneVersion += 1; return
            }
            _ = dissectIsland(base); return
        }
        if autoAggregating {
            // Everything is collapsed by default here, so the state worth keeping is the set of islands the
            // user opened — otherwise expanding one would be silently undone by the next rebuild.
            if collapsed { expandedBases.remove(base) }
            else if case .tooLarge = callScope(forIsland: base), let dir = openableFolder(ofIsland: base) {
                openFolder(dir)   // too large to enter → open it into its sub-folder islands instead
            } else { expandedBases.insert(base); enterIsland(base) }
        } else if collapsed {
            collapsedBases.insert(base)
        } else {
            collapsedBases.remove(base)
        }
        sceneVersion += 1
    }
    /// Dissect opens its island IN PLACE for as long as it is the stage — never into folder islands, which re-lays out
    /// the whole world — and puts it back as it was afterwards. true: it was closed (a super-shape, a bare slab) and is
    /// open now, so stepping out closes it again.
    func openIslandForDissect(_ id: String) -> Bool {
        if autoAggregating {
            guard !expandedBases.contains(id) else { return false }
            expandedBases.insert(id)
        } else {
            guard collapsedBases.contains(id) else { return false }
            collapsedBases.remove(id)
        }
        sceneVersion += 1
        return true
    }
    func closeIslandAfterDissect(_ id: String) {
        if autoAggregating { expandedBases.remove(id) } else { collapsedBases.insert(id) }
        sceneVersion += 1
    }
    func collapseAllBases(_ on: Bool) {
        collapsedBases = on ? Set(basePartition.bases.map { $0.id }) : []
        expandedBases = []
        sceneVersion += 1
    }

    // MARK: auto-aggregation for whole-repo loads
    //
    // Past this many files the archipelago builds as bare slabs — ONE instance per island instead of one per
    // file. A whole-repo Chromium load is ~507k files ≈ 700k glyphs, each far below a pixel at any camera
    // distance that fits the repo, so the per-file detail costs GBs and shows nothing. Aggregating first and
    // expanding the island you care about is the legible order.
    //
    // It is a DEFAULT, not a clamp: turn `aggregateHugeRepos` off to render every glyph and see where the
    // machine actually gives out. `RepoScaleProbeTests` is the measured ladder behind the threshold.
    // Federation/call-graph scale gate (kept at 60k — mirrors `Analyzer.maxCallGraphFiles`).
    static let aggregateAboveFiles = 60_000
    /// Visual district-LOD threshold: past ~2,500 files, rendering every file + function + underground package
    /// simultaneously puts 10k–30k sub-pixel glyphs across 4 GPU passes per frame. Starting in District Overview
    /// (sculpted Semantic Cluster Super-Shapes + inter-island dependency ribbons) keeps large repos like Chromium
    /// at 60 FPS; double-click or right-click any Super-Shape to ungroup it on demand.
    static let aggregateVisualAboveFiles = 2_500
    /// Minimum repo size to render Semantic Cluster Super-Shapes on collapsed islands (keeps small repos & golden
    /// layout tests on classic individual file/function glyphs).
    static let clusterAboveFiles = 1_500
    /// How CodeWorld draws the repository — the bottom-right cathedral (Detailed) / house (Optimized), `set_render_detail`.
    /// Detailed puts every file on the board at any size; Optimized maps large islands by folder (super-shapes), streams
    /// only nearby districts and lightens the light. The renderer reads it through `BoardViewport` each rebuild.
    @Persisted("VerbinalRenderDetail", onSet: { m in
        m.animateNextReveal = false   // a mode switch is not a fresh load: no assemble-in replay
        m.streamingSelection = nil
        m.sceneVersion += 1
    }) var renderDetail: RenderDetail = .detailed
    /// Settings ▸ "Map huge repositories by folder" and MCP `set_folder_map`: the Optimized half of `renderDetail`
    /// (it was its own switch; the two meant the same thing).
    var aggregateHugeRepos: Bool {
        get { renderDetail == .optimized }
        set { renderDetail = newValue ? .optimized : .detailed }
    }
    /// Nearby-district streaming runs only in Optimized: Detailed keeps the whole world resident and lets the GPU cull.
    var streamsWorld: Bool { renderDetail == .optimized && worldStreamingEnabled }

    /// An island is the stage: the cathedral / house pair is fixed on Detailed until the person steps out. On a stage the
    /// island is built file by file in either mode and the rest of the world is put away, so the choice could only dim
    /// the light on one island — a switch that changes nothing you can see (the user, 2026-12-10: "if there is none,
    /// why we cannot fix the toggle"). The choice itself is kept: the map comes back in it.
    var renderDetailFixedByStage: Bool { dissectedIsland != nil }
    /// What the renderer draws with: the person's choice, except on a stage — full light there, for one island.
    var drawnRenderDetail: RenderDetail { renderDetailFixedByStage ? .detailed : renderDetail }

    /// Repositories already told that Optimized would draw them lighter (the hint is said once per repository).
    private var heavyHintShown: Set<String> = []
    /// The renderer's frames stay heavy in Detailed: say once, plainly, where the lighter mode is (NN/g #10 — help where
    /// it is needed, at the moment it is). Never switches by itself: the choice stays the person's.
    func suggestOptimized(gpuMs: Double) {
        // Not on a stage: the pair is fixed there (Detailed), so pointing at the house would point at nothing to press.
        guard renderDetail == .detailed, !renderDetailFixedByStage, let root = repo?.root, !heavyHintShown.contains(root)
        else { return }
        heavyHintShown.insert(root)
        flashInfo("This board takes \(Int(gpuMs.rounded())) ms a frame to draw — the house under the projection globe (Optimized) draws big islands as folder shapes, lighter and faster")
    }

    /// Switch render detail (the bottom-right cathedral / house, `set_render_detail`) and say what changed — on a big
    /// repository the board visibly changes shape, so the person hears why (NN/g #1, visibility of system status).
    @discardableResult
    func setRenderDetail(_ d: RenderDetail) -> String {
        // One rule for every way in — the board's pair, Settings, `set_render_detail`, `set_folder_map`: a stage keeps it.
        if renderDetailFixedByStage, let island = dissectedIsland {
            let note = "Not switched — \(islandName(island)) is on the stage, and a stage is always drawn in full detail. "
                + "Step out (Esc) to choose how the map is drawn"
            flashInfo(note)
            return note
        }
        let files = repo?.files.count ?? 0
        let note: String
        switch d {
        case .detailed:
            note = files > Self.aggregateVisualAboveFiles
                ? "Detailed — every one of \(files.formatted()) files is its own building"
                : "Detailed — full light, shadows and reflections"
        case .optimized:
            note = files > Self.aggregateVisualAboveFiles
                ? "Optimized — large islands show their folders as shapes (double-click one to open it); lighter effects"
                : "Optimized — lighter effects and a lower render resolution"
        }
        guard renderDetail != d else { return note }
        renderDetail = d
        flashInfo(note)
        return note
    }
    /// Open-world game streaming: on large archipelagos (> 16 islands), only build & render the closest slabs
    /// around the camera focus (14 full active + 20 bare horizon proxies) and stream smoothly as you pan/jump.
    @Persisted("VerbinalWorldStreaming", onSet: {
        $0.animateNextReveal = false
        $0.streamingSelection = nil
        $0.sceneVersion += 1
    }) var worldStreamingEnabled = true

    /// Live 3-ring spatial streaming state (Zone 0 active / Zone 1 horizon / Zone 2 culled), nil on small repos.
    @Published var streamingSelection: StreamingSelection? = nil
    private var worldAtlasMemo = KeyedMemo<IslandsKey, WorldAtlas>()
    private var filesByIslandMemo = KeyedMemo<IslandsKey, [String: [FileEntry]]>()
    /// For what reads only WHICH island each file stands on (and where islands sit): the file list and `assignmentKey` —
    /// so reading an island of a federation (an analysis bump) doesn't re-walk 507k files for buckets, centres and the
    /// atlas that haven't moved, right as its stage opens (the brutal pass, 2026-12-09).
    struct IslandsKey: Equatable { let inputs: LayoutInputs; let partition: PartitionKey; var hidden: Set<String> = [] }
    var islandsKey: IslandsKey { IslandsKey(inputs: layoutInputs, partition: assignmentKey) }
    private struct IslandClusterCacheKey: Hashable {
        let islandID: String
        let ungrouped: Set<String>
    }
    private var islandClusterCache: [IslandClusterCacheKey: (clusters: [CodeCluster], looseFiles: [FileEntry])] = [:]
    private var islandClusterCachePartition: PartitionKey?

    /// Pre-bucketed files per island, built ONCE per repo/partition (memoized) so streaming swaps never re-scan 507k files.
    private var filesByIslandForBuild: [String: [FileEntry]] {
        guard let r = displayRepo, !r.files.isEmpty else { return [:] }
        return filesByIslandMemo.value(for: islandsKey) {
            let byFile = effectivePartition.keyByFile
            var map: [String: [FileEntry]] = [:]
            for f in r.files {
                let mod = byFile[f.path] ?? ParadigmClassifier.module(of: f.path)
                map[mod, default: []].append(f)
            }
            return map
        }
    }

    /// Lazily partitions and caches Super-Shapes strictly for the active Zone 0 islands (~14 lookups → < 0.05 ms!).
    func precomputedClustersForBuild(activeIslands: Set<String>) -> [String: (clusters: [CodeCluster], looseFiles: [FileEntry])] {
        guard let cfg = codeClusterConfigForBuild, !activeIslands.isEmpty else { return [:] }
        let pKey = partitionKey(includeBlueprintSlabs: !isPureCodeMode)
        if islandClusterCachePartition != pKey {
            islandClusterCache.removeAll()
            islandClusterCachePartition = pKey
        }
        let byIsland = filesByIslandForBuild
        var out: [String: (clusters: [CodeCluster], looseFiles: [FileEntry])] = [:]
        out.reserveCapacity(activeIslands.count)
        for mod in activeIslands {
            let prefix = CodeClusterLayout.islandRootPrefix(for: mod)
            let localUngrouped: Set<String> = ungroupedClusters.isEmpty ? [] : ungroupedClusters.filter {
                prefix.isEmpty || $0 == prefix || $0.hasPrefix(prefix + "/")
            }
            let cKey = IslandClusterCacheKey(islandID: mod, ungrouped: localUngrouped)
            if let hit = islandClusterCache[cKey] {
                out[mod] = hit
            } else if let files = byIsland[mod], !files.isEmpty {
                let built = CodeClusterLayout.partitionIsland(islandKey: mod, files: files, config: cfg)
                islandClusterCache[cKey] = built
                out[mod] = built
            }
        }
        return out
    }

    /// Per-plate Y elevation overrides (`overlay.plateOffsets[key].y`) — O(moved plates) instead of 500k per-file scan.
    var plateElevationsForBuild: [String: Float] {
        guard !overlay.plateOffsets.isEmpty else { return [:] }
        var out: [String: Float] = [:]
        for (k, v) in overlay.plateOffsets where v.y != 0 { out[k] = v.y }
        return out
    }

    /// O(islands) macro atlas of every island in the repo — always complete so the Minimap, Search, and
    /// focus jumps work across the whole archipelago even while distant slabs are culled in 3D.
    var worldAtlasForBuild: WorldAtlas {
        guard !isPureBlueprintMode, basesMode, let r = displayRepo, !r.files.isEmpty else { return .empty }
        var key = islandsKey; key.hidden = hiddenIslandsForBuild
        let baseAtlas = worldAtlasMemo.value(for: key) {
            let centers = BoardLayout.baseIslandCenters(repo: r, baseByFile: effectivePartition.keyByFile)
            return WorldAtlas.build(repo: r, baseByFile: effectivePartition.keyByFile,
                                    centers: centers, hiddenIslands: hiddenIslandsForBuild)
        }
        if overlay.plateOffsets.isEmpty { return baseAtlas }
        return WorldAtlas(entries: baseAtlas.entries.map { e in
            guard let off = overlay.plateOffsets[e.id] else { return e }
            return WorldAtlasEntry(id: e.id, center: e.center + SIMD2<Float>(off.x, off.z),
                                   radius: e.radius, fileCount: e.fileCount, loc: e.loc)
        })
    }

    /// Islands that must NEVER be evicted from Zone 0 (currently focused, expanded, ungrouped, or Blueprint slabs).
    var streamingPinnedIslands: Set<String> {
        var pinned = expandedBases
        if let active = activePlateModule { pinned.insert(active) }
        for path in ungroupedClusters {
            let head = path.split(separator: "/").first.map(String.init) ?? ""
            if !head.isEmpty, head != "·root", head != "·other" { pinned.insert("base:" + head) }
        }
        for key in slabZonesForBuild.keys { pinned.insert(key) }
        return pinned
    }

    /// Streaming selection fed into `BoardBuildRequest` (nil when disabled, small repo, or Pure Blueprint mode).
    func streamingSelectionForBuild() -> StreamingSelection? {
        guard !isPureBlueprintMode, basesMode, streamsWorld,
              (repo?.files.count ?? 0) > Self.clusterAboveFiles else { return nil }
        let atlas = worldAtlasForBuild
        guard atlas.totalIslands > StreamingConfig.default.activateAboveIslands else { return nil }
        let pinned = streamingPinnedIslands
        if let cur = streamingSelection, cur.totalIslands == atlas.totalIslands {
            let missingPinned = pinned.filter { atlas.byID[$0] != nil && !cur.activeIslands.contains($0) }
            if missingPinned.isEmpty { return cur }
        }
        let cam = boardCamera
        let focus = cam.map { SIMD2<Float>($0.target.x, $0.target.z) } ?? .zero
        let dist = cam?.distance ?? 80
        let next = WorldStreaming.select(atlas: atlas, focusXZ: focus, cameraDistance: dist,
                                         previous: streamingSelection, pinned: pinned)
        streamingSelection = next
        return next
    }

    /// Called when the camera pans/zooms or jumps via Minimap: re-evaluates the 3-ring streaming window only when
    /// the camera has moved past the hysteresis step (or `force == true`), swapping smoothly with no reveal replay.
    func updateStreamingWindow(focusXZ: SIMD2<Float>, cameraDistance: Float, eye: SIMD3<Float>? = nil,
                               forward: SIMD3<Float>? = nil, viewProjection: simd_float4x4? = nil, force: Bool = false) {
        // An island is the stage: the rest of the world is folded away and not drawn — re-streaming it as the camera
        // moves round the stage would rebuild a world nobody sees.
        if dissectedIsland != nil, !force { return }
        guard !isPureBlueprintMode, basesMode, streamsWorld,
              (repo?.files.count ?? 0) > Self.clusterAboveFiles else {
            if streamingSelection != nil { streamingSelection = nil }
            return
        }
        let atlas = worldAtlasForBuild
        guard atlas.totalIslands > StreamingConfig.default.activateAboveIslands else {
            if streamingSelection != nil { streamingSelection = nil }
            return
        }
        if !force, !WorldStreaming.shouldRestream(focusXZ: focusXZ, cameraDistance: cameraDistance, eye: eye, forward: forward,
                                                  previous: streamingSelection) {
            return
        }
        let next = WorldStreaming.select(atlas: atlas, focusXZ: focusXZ, cameraDistance: cameraDistance, eye: eye, forward: forward,
                                         viewProjection: viewProjection, previous: streamingSelection, pinned: streamingPinnedIslands)
        let changed = next?.activeIslands != streamingSelection?.activeIslands
            || next?.horizonIslands != streamingSelection?.horizonIslands
            || next?.macroOverviewOnly != streamingSelection?.macroOverviewOnly
        if changed || streamingSelection == nil {
            streamingSelection = next
            animateNextReveal = false   // game-world streaming swaps cleanly without replaying assemble-in
            sceneVersion += 1
        }
    }

    /// Folder cluster paths the user has explicitly ungrouped (double-click or right-click → Ungroup).
    @Published var ungroupedClusters: Set<String> = []
    /// Cluster prefixes whose files have already been lazily parsed on demand in federation mode.
    private var analyzedClusterPrefixes: Set<String> = []
    private var clusterAnalysisTask: Task<Void, Never>?

    /// The world is drawn simplified (Optimized: islands as bare slabs and folder shapes). Detail then exists only on
    /// the stage: going into an island — opening it, opening one of its shapes — dissects it.
    var worldIsSimplified: Bool { basesMode && (autoAggregating || codeClusterConfigForBuild != nil) }

    /// Semantic Cluster Super-Shape config for the current build, or nil for small repos / Pure Blueprint mode.
    var codeClusterConfigForBuild: CodeClusterConfig? {
        guard !isPureBlueprintMode, basesMode, aggregateHugeRepos,
              (repo?.files.count ?? 0) > Self.clusterAboveFiles else { return nil }
        return CodeClusterConfig(ungroupedPaths: ungroupedClusters)
    }

    /// True if any cluster inside `islandID` is currently ungrouped.
    func hasUngroupedClusters(inIsland islandID: String) -> Bool {
        guard !ungroupedClusters.isEmpty else { return false }
        let prefix = CodeClusterLayout.islandRootPrefix(for: islandID)
        if prefix.isEmpty { return true }
        return ungroupedClusters.contains { $0 == prefix || $0.hasPrefix(prefix + "/") }
    }

    /// Ungroup a Semantic Cluster Super-Shape (double-click or right-click → Ungroup):
    /// - Large clusters (> 250 files with subfolders) subdivide one folder level deeper into sub-clusters.
    /// - Leaf clusters (≤ 250 files) reveal individual files & functions, triggering lazy on-demand analysis
    ///   for ONLY those files when in federation mode (keeping RAM flat on 16 GB Macs).
    func ungroupCluster(path: String, island: String? = nil) {
        // In the simplified world, opening an island's shape IS going into that island: it becomes the stage — the
        // whole island in detail, the rest of the world gone (never one detailed island among simplified ones).
        if let island, worldIsSimplified, dissectedIsland != island { _ = dissectIsland(island); return }
        ungroupedClusters.insert(path)
        if let island { activePlateModule = island }
        sceneVersion += 1
        let shortName = path.hasSuffix("/·other") || path == "·other"
            ? "other folders"
            : (path as NSString).lastPathComponent
        // Check whether this cluster is a leaf (reveals real files) so we lazily analyze only its files.
        if usesStructuralPartition, !path.hasSuffix("/·other"), path != "·other" {
            let matching = filesMatchingCluster(prefix: path)
            let isLeaf = matching.count <= 250 || !matching.contains { f in
                let clean = path.hasSuffix("/·files") ? String(path.dropLast("/·files".count)) : (path == "·root" ? "" : path)
                let drop = clean.isEmpty ? 0 : (clean.count + 1)
                return f.path.count > drop && f.path.dropFirst(drop).contains("/")
            }
            if isLeaf {
                analyzeClusterOnDemand(prefix: path, files: matching)
                flashInfo("Ungrouped “\(shortName)” (\(matching.count.formatted()) files) — right-click to regroup")
                return
            }
        }
        flashInfo("Subdivided “\(shortName)” — double-click a sub-cluster to drill deeper or right-click to regroup")
    }

    /// Regroup a single cluster (and any deeper ungrouped descendants) back into one Super-Shape.
    func regroupCluster(path: String) {
        let before = ungroupedClusters.count
        ungroupedClusters = ungroupedClusters.filter { $0 != path && !$0.hasPrefix(path + "/") }
        if ungroupedClusters.count != before {
            sceneVersion += 1
            flashInfo("Regrouped “\((path as NSString).lastPathComponent)”")
        }
    }

    /// Regroup every ungrouped cluster (optionally scoped to one island) back into clean Super-Shapes.
    func regroupAllClusters(inIsland islandID: String? = nil) {
        guard !ungroupedClusters.isEmpty else { return }
        if let islandID {
            let prefix = CodeClusterLayout.islandRootPrefix(for: islandID)
            if prefix.isEmpty {
                ungroupedClusters.removeAll()
            } else {
                ungroupedClusters = ungroupedClusters.filter { $0 != prefix && !$0.hasPrefix(prefix + "/") }
            }
            flashInfo("Regrouped clusters on “\(islandDisplayName(islandID))”")
        } else {
            ungroupedClusters.removeAll()
            flashInfo("Regrouped all clusters")
        }
        sceneVersion += 1
    }

    private func filesMatchingCluster(prefix: String) -> [FileEntry] {
        guard let files = displayRepo?.files ?? repo?.files else { return [] }
        if prefix == "·root" { return files.filter { !$0.path.contains("/") } }
        if prefix.hasSuffix("/·files") {
            let dir = String(prefix.dropLast("/·files".count))
            let head = dir + "/"
            return files.filter { $0.path.hasPrefix(head) && !$0.path.dropFirst(head.count).contains("/") }
        }
        let head = prefix + "/"
        return files.filter { $0.path.hasPrefix(head) || $0.path == prefix }
    }

    /// Demand-driven M5 16 GB RAM analyzer: parses ONLY the files inside a newly ungrouped leaf cluster (capped to
    /// 400 files) off the main actor, and evicts stale federation entries if the active cache exceeds 2,000 files.
    private func analyzeClusterOnDemand(prefix: String, files: [FileEntry]) {
        guard let r = repo, !analyzedClusterPrefixes.contains(prefix) else { return }
        let subset = Array(files.prefix(400))
        guard !subset.isEmpty else { return }
        analyzedClusterPrefixes.insert(prefix)
        let readRoot = contentRoot ?? r.root
        let gen = loadGen
        clusterAnalysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            var fns: [String: [FunctionSymbol]] = [:]
            var imps: [String: [ImportSpec]] = [:]
            var refs: [ExternalRef] = []
            for f in subset {
                if Task.isCancelled { return }
                guard let content = SourceRead.content(fullPath: readRoot + "/" + f.path, bytes: f.bytes) else { continue }
                let syms = FunctionExtractor.extract(path: f.path, content: content)
                let im = ImportExtractor.extract(path: f.path, content: content)
                if !syms.isEmpty {
                    fns[f.path] = syms
                    let masked = FunctionExtractor.maskedLines(content.components(separatedBy: "\n"), path: f.path)
                    for s in syms {
                        let lo = max(0, s.startLine - 1), hi = min(masked.count, s.endLine)
                        if lo < hi { refs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(masked[lo..<hi]))) }
                    }
                }
                if !im.isEmpty { imps[f.path] = im }
            }
            let outFns = fns, outImps = imps, outRefs = refs
            await MainActor.run {
                guard let model, gen == model.loadGen else { return }
                // Bounded memory budget on federations: evict closed-cluster entries if cache exceeds 2,000 files.
                if model.usesStructuralPartition, model.functionsByFile.count + outFns.count > 2_000 {
                    let activePrefixes = model.ungroupedClusters
                    let keep: (String) -> Bool = { p in
                        activePrefixes.contains { pre in
                            let clean = pre.hasSuffix("/·files") ? String(pre.dropLast("/·files".count)) : (pre == "·root" ? "" : pre)
                            return clean.isEmpty ? !p.contains("/") : (p == clean || p.hasPrefix(clean + "/"))
                        }
                    }
                    model.functionsByFile = model.functionsByFile.filter { keep($0.key) }
                    model.importsByFile = model.importsByFile.filter { keep($0.key) }
                    model.analyzedClusterPrefixes = model.analyzedClusterPrefixes.intersection(activePrefixes)
                }
                for (k, v) in outFns { model.functionsByFile[k] = v }
                for (k, v) in outImps { model.importsByFile[k] = v }
                if !outRefs.isEmpty { model.externalRefs.append(contentsOf: outRefs) }
                model.sceneVersion += 1
            }
        }
    }

    /// Whether the board is currently aggregating islands into District Overview because the repo is large.
    var autoAggregating: Bool {
        basesMode && aggregateHugeRepos && (repo?.files.count ?? 0) > Self.aggregateVisualAboveFiles
    }
    /// Islands explicitly opened while auto-aggregation is on (it inverts the meaning of the collapse verb:
    /// everything starts collapsed, so what the user records is what they EXPANDED).
    @Published private(set) var expandedBases: Set<String> = []

    /// True when Code/Both mode is in aggregated District Overview with every code island collapsed and no group
    /// offsets active — allows `ContentView` / `BoardViewport` / `BoardScene` to bypass 500k-file treemap and
    /// per-file offset dictionaries completely (even in `Both` mode when Blueprint slabs exist in `slabZonesForBuild`).
    var isAllCodeIslandsCollapsed: Bool {
        guard !isPureBlueprintMode, overlay.groups.allSatisfy({ $0.dx == 0 && $0.dz == 0 && $0.scatter == 0 }) else { return false }
        if !perFileLayoutReady { return true }   // a huge repo whose files are still being placed shows its islands meanwhile
        return autoAggregating && expandedBases.isEmpty
    }

    private var collapsedCentersMemo = KeyedMemo<IslandsKey, [String: SIMD2<Float>]>()
    /// O(islands)-memory district centers for aggregated District Overview, memoized on `PartitionKey`.
    var collapsedBaseCentersForBuild: [String: SIMD2<Float>] {
        guard isAllCodeIslandsCollapsed else { return [:] }
        var centers = collapsedCentersMemo.value(for: islandsKey) {
            BoardLayout.baseIslandCenters(repo: displayRepo, baseByFile: effectivePartition.keyByFile)
        }
        if !overlay.plateOffsets.isEmpty {
            for (id, off) in overlay.plateOffsets where centers[id] != nil {
                centers[id]! += SIMD2<Float>(off.x, off.z)
            }
        }
        return centers
    }

    /// The collapsed set fed to the build (empty unless basesMode, so it's inert in every other layout).
    var collapsedBasesForBuild: Set<String> {
        guard basesMode else { return [] }
        let ready = perFileLayoutReady
        guard autoAggregating || !ready else { return collapsedBases }
        // O(islands) instead of scanning 500k `effectivePartition.keyByFile.values` on the main thread every rebuild!
        var all = Set(basePartition.bases.map(\.id))
        for s in overlay.slabs where s.enabled { all.insert(s.id) }
        return ready ? all.subtracting(expandedBases) : all   // an island opens once its files have places
    }

    // Skip directories: drop a dir's files from the board / graph / clustering (e.g. non-code dirs that would
    // otherwise become islands). Persisted per-repo in the overlay; the raw Files tree still shows them.
    // Hide/show is unified across BOTH layers — an explicit user skip and the built-in default skip-list — so
    // the one verb works on either: showing a default-skipped dir records an `includedDirs` override; hiding a
    // shown default re-skips it by dropping that override (no redundant explicit entry).
    func setDirExcluded(_ dir: String, _ excluded: Bool) {
        var changed = false
        if excluded {
            changed = overlay.excludedDirs.insert(dir).inserted || changed
            changed = (overlay.includedDirs.remove(dir) != nil) || changed       // drop any "show anyway" override
        } else {
            changed = (overlay.excludedDirs.remove(dir) != nil) || changed
            if Self.isDefaultSkipName(dir) {                                      // un-hide a built-in default skip
                changed = overlay.includedDirs.insert(dir).inserted || changed
            }
        }
        if changed { analysisVersion += 1; overlayChanged() }   // excludedDirs/includedDirs feed analysisRepo → re-graph
    }
    func isDirExcluded(_ dir: String) -> Bool { isEffectivelySkipped(dir) }
    /// Directories the "Skip directories" UI offers: every top-level dir of the open repo PLUS any already-
    /// excluded dir (possibly deeper, skipped from a base row) so it can be toggled back on — each with its
    /// file count from the RAW repo, and whether it's currently skipped (user OR default). Sorted by size desc,
    /// name asc.
    func skippableDirs() -> [(dir: String, files: Int, excluded: Bool)] {
        guard let repo else { return overlay.excludedDirs.sorted().map { (dir: $0, files: 0, excluded: true) } }
        var counts = topFolderCountsMemo.value(at: repoVersion) {
            var c: [String: Int] = [:]
            for f in repo.files where f.path.contains("/") { c[String(f.path.prefix(while: { $0 != "/" })), default: 0] += 1 }
            return c
        }
        for ex in overlay.excludedDirs where counts[ex] == nil {   // a deeper dir skipped from a base row
            counts[ex] = repo.files.filter { $0.path == ex || $0.path.hasPrefix(ex + "/") }.count
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { (dir: $0.key, files: $0.value, excluded: isEffectivelySkipped($0.key)) }
    }

    // How low-signal files (lockfiles / generated / minified / sourcemaps) are sized in CodeWorld: shrunk by
    // default so a 20k-line package-lock.json doesn't dwarf real code, with options for real size or hidden.
    @Persisted("VerbinalNoiseDisplay", onSet: { $0.sceneVersion += 1 })
    private(set) var noiseDisplay: NoiseDisplay = .shrunk
    func setNoiseDisplay(_ mode: NoiseDisplay) { noiseDisplay = mode }

    // Plate base shape (octagon / rect / circle) — the foundation slab under each module's cluster. The
    // DEFAULT foundational base is the OCTAGON (the app always passes this into BoardScene.build, see
    // BoardViewport); rect / circle remain selectable. This is the default for plates without an explicit
    // per-module override (see `overlay.plateShapes`).
    @Persisted("VerbinalPlateShape", onSet: { $0.sceneVersion += 1 })
    private(set) var plateShape: PlateShape = .octagon
    func setPlateShape(_ s: PlateShape) { plateShape = s }
    /// Set ONE plate's foundation shape (right-click a plate → Foundation shape). `module == nil` sets the
    /// global default instead. Picking the shape that equals the current default drops the override, so the
    /// plate tracks the default again — the natural "back to default" path (PlateShape has no `.default`).
    func setPlateShape(_ s: PlateShape, for module: String?) {
        guard let module else { setPlateShape(s); return }
        let newVal: PlateShape? = (s == plateShape) ? nil : s
        guard overlay.plateShapes[module] != newVal else { return }   // no-op (e.g. a Picker's sync-set during a view update) → don't publish
        overlay.plateShapes[module] = newVal
        overlayChanged()
    }
    /// Per-module shape overrides the build consumes (over the default). Empty unless a plate layout shows.
    var plateShapes: [String: PlateShape] { (platesEnabled || galaxyMode || basesMode) ? overlay.plateShapes : [:] }
    /// The effective foundation shape for a module: its override, else the global default.
    func plateShape(for module: String) -> PlateShape { overlay.plateShapes[module] ?? plateShape }
    // CodeWorld appearance — the backdrop the board floats in + how glossy surfaces are. User-settable
    // (View menu + MCP), persisted; the board viewport pushes them to the renderer each update.
    @Persisted("VerbinalBackground")   // appearance-only → applied via renderer.apply(), no rebuild   // re-push to the renderer + redraw
    private(set) var backgroundStyle: BackgroundStyle = .studio
    func setBackgroundStyle(_ s: BackgroundStyle) { backgroundStyle = s }
    @Persisted("VerbinalMaterial")   // appearance-only → applied via renderer.apply(), no rebuild
    private(set) var materialFinish: MaterialFinish = .matte
    func setMaterialFinish(_ f: MaterialFinish) { materialFinish = f }
    // Scene lighting: headlight (follows the camera — the lit face is always toward you), studio (fixed key),
    // or flat (directional light OFF — even, shadowless, everything visible).
    @Persisted("VerbinalLight")   // appearance-only → applied via renderer.apply(), no rebuild
    private(set) var lightMode: LightMode = .headlight
    func setLightMode(_ m: LightMode) { lightMode = m }
    // User light controls (Lighting panel) — live + persisted. `glowLevel` 0 kills all emissive bloom. The
    // Float wrapper init encodes the old `f()` helper's "unset key keeps the coded default" read.
    @Persisted("VerbinalKeyI") private(set) var keyIntensity: Float = 3.4   // appearance-only → renderer.apply(), no rebuild
    @Persisted("VerbinalAmbI") private(set) var ambientLevel: Float = 1.0   // appearance-only → renderer.apply(), no rebuild
    @Persisted("VerbinalGlow") private(set) var glowLevel: Float = 0.5   // appearance-only → renderer.apply(), no rebuild
    @Persisted("VerbinalKeyAz") private(set) var keyAzimuthDeg: Float = 215   // appearance-only → renderer.apply(), no rebuild
    @Persisted("VerbinalKeyEl") private(set) var keyElevationDeg: Float = 42   // appearance-only → renderer.apply(), no rebuild
    func setKeyIntensity(_ v: Float)  { keyIntensity = v }
    func setAmbientLevel(_ v: Float)  { ambientLevel = v }
    func setGlowLevel(_ v: Float)     { glowLevel = v }
    func setKeyAzimuth(_ v: Float)    { keyAzimuthDeg = v }
    func setKeyElevation(_ v: Float)  { keyElevationDeg = v }
    // Library-label font size (multiplier on the fixed base size). Persisted; a rebuild re-sizes the decals.
    @Persisted("VerbinalLabel", onSet: { $0.sceneVersion += 1 }) private(set) var labelScale: Float = 1.0
    func setLabelScale(_ v: Float) { labelScale = v }
    /// The persisted lighting keys — ONE list, shared by resetLights (a key rename here can't silently
    /// half-break the reset).
    static let lightKeys = ["VerbinalKeyI", "VerbinalAmbI", "VerbinalGlow", "VerbinalKeyAz", "VerbinalKeyEl"]
    func resetLights() {
        // Forget the keys so the next read returns the coded default (UD-as-truth). Lighting is
        // appearance-only now, so objectWillChange (→ updateNSView → renderer.apply) is enough — no
        // board rebuild.
        for k in Self.lightKeys { defaults.removeObject(forKey: k) }
        objectWillChange.send()
    }
    /// All renderer-bound look settings as one value — pushed to the renderer via `apply(_:)` (no per-field mirror).
    var appearance: Appearance {
        Appearance(background: backgroundStyle, material: materialFinish, lightMode: lightMode,
                   keyIntensity: keyIntensity, ambientLevel: ambientLevel, glowLevel: glowLevel,
                   keyAzimuthDeg: keyAzimuthDeg, keyElevationDeg: keyElevationDeg)
    }

    /// Make EVERY plate this shape: set the default and clear all per-module overrides (so none differ).
    func setAllPlateShapes(_ s: PlateShape) {
        overlay.plateShapes.removeAll()
        plateShape = s                 // wrapper persists "VerbinalPlateShape" (+ bumps sceneVersion)
        overlayChanged()   // persists the cleared overrides + rebuilds the board
    }

    // Manual plate moves (module → world nudge: x/z on the ground + y elevation), layered on the auto
    // plate/galaxy layout. Persisted in the overlay (authored). Reset clears them.
    /// Moves an island — by a drag, `move_plate`, an arrow key. A slab's ground position IS its centre (authored), so
    /// it shifts that and becomes placed: the layout never moves it again (C2). A base is nudged from its own spot.
    /// Height is the island's own lift for both (`plateOffsets[key].y`): in island mode the plate and its files rise
    /// together (QA2-07: `dy` was dropped for slabs, and no island rose in island mode). Returns where the island
    /// is now — its centre for a slab, its nudge for anything else — or nil when `module` names no island here.
    @discardableResult
    func movePlate(_ module: String, dx: Float, dy: Float, dz: Float) -> SIMD3<Float>? {
        if let cid = BlueprintProjection.containerID(ofKey: module),
           let container = blueprint?.container(cid) {
            blueprintLayoutLocked = true
            overlay.plateOffsets[module, default: .zero] += SIMD3<Float>(dx, dy, dz)
            // When expanded (or when carrying child parts), move every member slab atomically with its container
            // so the entire district structure relocates as one undoable step.
            for n in (blueprint?.nodes ?? []) where n.container == cid {
                let sid = BlueprintProjection.slabID(n.id)
                if let i = overlay.slabs.firstIndex(where: { $0.id == sid }) {
                    let cur = slabZonesForBuild[sid]?.center ?? SIMD2<Float>(overlay.slabs[i].centerX ?? 0, overlay.slabs[i].centerZ ?? 0)
                    overlay.slabs[i].centerX = cur.x + dx
                    overlay.slabs[i].centerZ = cur.y + dz
                    overlay.slabs[i].placed = true
                    if dy != 0 { overlay.plateOffsets[sid, default: .zero].y += dy }
                }
            }
            overlayChanged()
            let off = overlay.plateOffsets[module] ?? .zero
            return SIMD3<Float>(off.x, container.elevation + off.y, off.z)
        }
        if module.isSlabKey {
            guard let i = overlay.slabs.firstIndex(where: { $0.id == module }) else { return nil }
            let cur = slabZonesForBuild[module]?.center ?? SIMD2<Float>(overlay.slabs[i].centerX ?? 0, overlay.slabs[i].centerZ ?? 0)
            let newX = cur.x + dx, newZ = cur.y + dz
            let prePlatforms = BlueprintProjection.nodeID(ofSlab: module) != nil ? blueprintPlatformsForBuild : []
            if BlueprintProjection.nodeID(ofSlab: module) != nil { blueprintLayoutLocked = true }
            overlay.slabs[i].centerX = newX
            overlay.slabs[i].centerZ = newZ
            overlay.slabs[i].placed = true
            if dy != 0 { overlay.plateOffsets[module, default: .zero].y += dy }
            if let nid = BlueprintProjection.nodeID(ofSlab: module),
               let node = blueprint?.node(nid),
               let hit = Self.dropTargetContainer(at: SIMD2<Float>(newX, newZ), currentContainer: node.container, platforms: prePlatforms) {
                assignBlueprintNode(nid, toContainer: hit.id, moveIntoContainer: false)
                flashInfo("\(node.container == nil ? "Attached" : "Moved") “\(node.name)” → \(hit.name)")
            } else {
                overlayChanged()
            }
            return SIMD3<Float>(newX, overlay.plateOffsets[module]?.y ?? 0, newZ)
        }
        guard isIslandKey(module) else { return nil }
        overlay.plateOffsets[module, default: .zero] += SIMD3<Float>(dx, dy, dz)
        overlayChanged()
        return overlay.plateOffsets[module]
    }

    /// Whether `key` names an island on this board: a slab, a blueprint container, a base in island mode, or a top-level folder.
    func isIslandKey(_ key: String) -> Bool {
        if let cid = BlueprintProjection.containerID(ofKey: key) { return blueprint?.container(cid) != nil }
        if key.isSlabKey { return overlay.slabs.contains { $0.id == key } }
        if basesMode, key.hasPrefix("base:") { return basePartition.bases.contains { $0.id == key } || onBoardIslandKeys.contains(key) }
        return (displayRepo ?? repo)?.files.contains { ParadigmClassifier.module(of: $0.path) == key } ?? false
    }
    /// Whether any island was moved or turned — a base nudged, a slab placed, a plate tumbled. What Reset Plates undoes,
    /// so also what enables it (A6: the menu read only the base nudges and stayed grey after a slab move).
    var hasPlateMoves: Bool {
        !overlay.plateOffsets.isEmpty || !overlay.plateRotations.isEmpty
            || overlay.slabs.contains { $0.centerX != nil || $0.centerZ != nil }
    }
    func resetPlateOffsets() {
        // Bases nudge plateOffsets; slabs author their own centre — clear BOTH so "Reset plate moves" returns
        // every island (auto-base AND user slab) to its computed home, not just the bases.
        guard hasPlateMoves else { return }
        overlay.plateOffsets = [:]; overlay.plateRotations = [:]
        for i in overlay.slabs.indices { overlay.slabs[i].centerX = nil; overlay.slabs[i].centerZ = nil; overlay.slabs[i].placed = false }
        overlayChanged()
    }
    /// Tumble a plate by a world-space quaternion `delta`, composed onto its existing rotation (`delta·old`)
    /// — full 3-axis, layered on the auto layout. Persisted. Matches the live-drag preview exactly, so the
    /// rebuild on commit lands where the drag previewed.
    func rotatePlate(_ module: String, byQuat delta: simd_quatf) {
        guard delta.isMeaningfulRotation else { return }
        let current = simd_quatf(stored: overlay.plateRotations[module] ?? simd_quatf.identityRotation.stored)
        overlay.plateRotations[module] = simd_normalize(delta * current).stored
        overlayChanged()
    }
    /// Convenience: spin a plate about its vertical (yaw) axis by `dTheta` radians — used by the MCP
    /// `rotate_plate` tool and any yaw-only caller.
    func rotatePlate(_ module: String, by dTheta: Float) {
        rotatePlate(module, byQuat: simd_quatf(angle: dTheta, axis: SIMD3<Float>(0, 1, 0)))
    }
    /// Per-module plate rotation (world-space quaternion) the board build consumes. Only meaningful while a
    /// plate layout shows.
    var plateRotations: [String: simd_quatf] {
        (platesEnabled || galaxyMode || basesMode) ? overlay.plateRotations.mapValues { simd_quatf(stored: $0) } : [:]
    }
    /// Everything the board's FILE LIST depends on — and nothing else: the repo (`repoVersion`), the two
    /// skip-override sets, and the noise display. `displayRepo`, `globalTreemap` and the structural partition are
    /// memoized on this rather than on `sceneVersion` (bumped by selection, overlay and collapse edits) or
    /// `analysisVersion` (bumped when functions/imports arrive) — neither changes which files are on the board,
    /// and on a 506,894-file checkout each recompute re-filtered every file and re-ran the whole-board treemap.
    struct LayoutInputs: Equatable {
        let repoVersion: Int
        let excludedDirs: Set<String>
        let includedDirs: Set<String>
        let noiseDisplay: NoiseDisplay
    }
    var layoutInputs: LayoutInputs {
        LayoutInputs(repoVersion: repoVersion, excludedDirs: overlay.excludedDirs,
                     includedDirs: overlay.includedDirs, noiseDisplay: noiseDisplay)
    }
    private var displayRepoMemo = KeyedMemo<LayoutInputs, RepoModel?>()
    /// The repo as the BOARD lays it out: low-signal files shrunk or hidden per `noiseDisplay`. ALL layout
    /// (BoardScene's treemap + plate / galaxy / onion offsets) reads this, so positions stay consistent; the
    /// Files panel / tree / LOC readouts use the real `repo`. Memoized on `layoutInputs` (a no-op vs `repo`
    /// when the mode is `.real`).
    var displayRepo: RepoModel? {
        displayRepoMemo.value(for: layoutInputs) {
            analysisRepo.map { Self.displayRepo(of: $0, noise: noiseDisplay) }   // skipped dirs removed; noise shrinks/hides on top
        }
    }
    /// Install a federation's import links resolved off the main actor — the values `directedFileEdges` and
    /// `basePartition` would compute for the CURRENT analysis — provided the file list (and so the structural
    /// partition they were bundled over) is still the one they were resolved for. Call after the analysis maps.
    func seedFederationLinks(_ links: FederationLinks, resolvedFor key: FederationKey) {
        guard usesStructuralPartition, federationKey == key else { return }
        // The links are bundled over the federation's islands: they must BE the board's. If the board has them, they
        // must match (O(1) when it is the same seeded value); if not yet, the ones they were resolved over — computed
        // from these same inputs off the main actor — become them.
        let core = links.partition.structuralCore
        if let cached = federationPartitionMemo.peek(key) { guard cached == core else { return } }
        else { federationPartitionMemo.seed(key, core) }
        fileEdgesMemo.seed(at: analysisVersion, links.edges)
        basesMemo.seed([analysisVersion, openedFoldersVersion], links.partition)
    }

    /// Adopt a load task's `LayoutSeed` into the layout memos — only if it was built from this exact file array
    /// with the repo's actual skip overrides and noise display (read after its overlay loaded). Anything else and
    /// nothing is adopted: the memos compute as they always did.
    /// Whether the last `setRepo` adopted its `LayoutSeed` (diagnostics + tests: a seed that silently failed to
    /// match would still draw correctly — just slowly — so its adoption is worth being able to see).
    private(set) var lastSeedAdopted = false
    @discardableResult
    private func adoptLayoutSeed(_ seed: LayoutSeed, for r: RepoModel) -> Bool {
        guard seed.files == r.files, seed.excludedDirs == overlay.excludedDirs,
              seed.includedDirs == overlay.includedDirs, seed.noiseDisplay == noiseDisplay else { return false }
        let key = layoutInputs
        displayRepoMemo.seed(key, seed.displayRepo)
        if let gt = seed.globalTreemap { globalTreemapMemo.seed(key, gt) }
        if usesStructuralPartition { structuralMemo.seed(key, seed.structural) }
        guard seed.opened == openedFolders else { return true }   // the folder partition is adopted; the opened one recomputes
        if usesStructuralPartition { federationPartitionMemo.seed(federationKey, seed.partition) }
        // The island offsets assume islands mode with no slabs / pins / zones IN FORCE — read from the key itself, so a
        // blueprint's slabs, inactive in the Code layer, no longer throw away a valid layout (Chromium: the whole repo
        // was laid out a second time after every load, the city waiting behind a placeholder board).
        let offsetsKey = modeOffsetsKey
        if let offsets = seed.islandOffsets, basesMode, !galaxyMode, usesStructuralPartition,
           offsetsKey.slabs.isEmpty, offsetsKey.slabZones.isEmpty, offsetsKey.basePins.isEmpty {
            modeOffsetsMemo.seed(offsetsKey, offsets)
        }
        return true
    }
    private var globalTreemapMemo = KeyedMemo<LayoutInputs, GlobalTreemap?>()
    /// The whole-board treemap of `displayRepo`, computed once per file list and shared by the offsets below
    /// and the off-main scene build (`BoardBuildRequest.globalTreemap`).
    var globalTreemap: GlobalTreemap? {
        globalTreemapMemo.value(for: layoutInputs) { displayRepo.map(GlobalTreemap.init(repo:)) }
    }

    // CodeWorld History — the commit timeline (right-panel tab). Selecting a commit shows its affected
    // files and outlines the ones present on the board; "view repo at this commit" reconstructs the scene.
    @Published var commits: [Commit] = []
    @Published var selectedCommit: Commit?
    @Published var commitAffectedFiles: [String] = []   // every path the selected commit touched
    @Published var highlightedFiles: Set<String> = []   // affected files on the board → they glow amber (the git glow, code 5)
    // Dependency-cycle diagnostic overlay: when on, files in a call-graph cycle are outlined (magenta).
    // Recomputed whenever the analysis changes (sceneVersion didSet) so it tracks live edits.
    @Published var cycleFiles: Set<String> = []
    @Published private(set) var highlightCycles = false
    @Published var viewingCommit: Commit?               // non-nil = board reconstructed at this commit
    private var contentRoot: String?                    // non-nil = read file contents from an extracted tree (History time-travel)
    var isTimeTravelling: Bool { viewingCommit != nil }

    /// CodeWorld History orchestration (commit list / select / time-travel reconstruct + temp-dir cleanup).
    /// Owned here; all history @Published state stays ON AppModel (read by HistoryPanel). Built in `init`.
    private var history: HistoryController!
    /// The group-overlay mutation controller — the cleanly-separable overlay slice (see OverlayController
    /// for why slabs/island-style stay here: they're interaction-entangled). Owned like `history`/`watch`.
    private var overlayController: OverlayController!

    // History public surface — 1-line delegations to the owned HistoryController. The @Published history
    // vars above stay on AppModel (HistoryPanel binds them; a test writes selectedCommit directly), so every
    // notification still fires on AppModel exactly as before.
    func selectCommit(_ commit: Commit) { history.selectCommit(commit) }
    func clearCommitSelection() { history.clearCommitSelection() }
    func viewRepoAtCommit(_ commit: Commit) { history.viewRepoAtCommit(commit) }
    func returnToLive() { history.returnToLive() }

    func setWatchEnabled(_ on: Bool) { watchEnabled = on }   // wrapper persists + onSet starts/stops the watcher

    /// (Re)start the FSEvents watcher for the current repo. Delegates to the owned `WatchController`
    /// (the FSEvents + debounce mechanism); each flushed batch hops back to `applyRepoChanges` here.
    func startWatching() { watch.start(root: repo?.root, watchEnabled: watchEnabled) }
    func stopWatching() { watch.stop() }

    // Hold the security-scoped resource for the current repo for the WHOLE time it's open — started in
    // `load` (before git reads the folder) and kept until the next load. In the sandboxed .app this is
    // what lets the `git` subprocess + FSEvents reach a user-picked folder; in the dev binary it's a
    // harmless no-op. Mirrors MCPIntegrationService's resolve-or-plain bookmark fallback.
    private var repoScopeURL: URL?
    private func holdRepoScope(_ root: String) {
        releaseRepoScope()
        guard let data = RepoAccess.bookmark(for: root) else { return }   // only after a user pick / prior grant
        var stale = false
        let url = (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale))
        if let url, url.startAccessingSecurityScopedResource() { repoScopeURL = url }
    }
    private func releaseRepoScope() {
        repoScopeURL?.stopAccessingSecurityScopedResource()
        repoScopeURL = nil
    }

    // The Code panel's editing buffer (load/dirty/save). Owned here so ⌘S (a menu action) reaches it.
    let document = EditorDocument()
    /// Wire the editor's save/autosave to the re-analysis choke (set once in init).
    private func wireDocumentReanalysis() {
        document.onWroteToDisk = { [weak self] p in
            self?.scheduleReanalysis(p)
            // The person's save — an assistant's (save_file, edits) is already in its own log (K6).
            guard !AppEvents.shared.assistantIsActing else { return }
            let root = self?.repo?.root ?? ""
            let shown = !root.isEmpty && p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : (p as NSString).lastPathComponent
            AppEvents.shared.post("You saved \(shown)", tag: "personSaved", who: .person)
        }
    }

    // The per-repo MetaRepo: opening a folder creates/activates a project under the app's managed
    // container, the analyzed representation persists there (instant warm reopen), and the authored
    // overlay / legend / sprays live there too (migrated once from the legacy per-repo UserDefaults keys).
    let projectStore: ProjectStore

    /// The UserDefaults the persisted prefs read/write through (the `@Persisted` wrapper resolves it via
    /// this). Injected — `.standard` in production; a test can pass an isolated suite.
    let defaults: UserDefaults
    /// The monotonic clock the progress-floor logic samples (was `CACurrentMediaTime()` inline). Injected so
    /// a test can pin time; production default reads the real media clock.
    let now: () -> CFTimeInterval

    // Injected collaborator factories — production defaults build the real services; a test can substitute
    // spies so toggling MCP / watch (or constructing the model) never starts a real socket / FSEvents stream.
    typealias MCPServiceFactory = @MainActor ([VerbinalTool]) -> MCPServerService
    typealias WatcherFactory = @MainActor () -> RepoWatcher
    private let makeMCPService: MCPServiceFactory
    /// Whether to auto-load a repo at construction (was gated on `isRunningTests`). Default = not-under-tests.
    private let autoLoadOnInit: Bool
    // `makeWatcher` / `liveWatcher` are passed straight into the `WatchController` (which owns the watch
    // mechanism) — no longer stored on AppModel. The init params + the `WatcherFactory` typealias stay.

    private let lastRepoKey = "VerbinalLastRepo"

    // MARK: file limit — "Show all" for huge repos
    //
    // Opening a folder shows its first `fileLimit` files (lexicographically, so the slice is stable across
    // relaunches). The cap exists because the load stat-reads every file to count lines; it is a DEFAULT,
    // not a ceiling, and `showAllFiles()` lifts it for the open repo. Measured on a 506,894-file Chromium
    // checkout: the whole-repo load is minutes and multiple GB resident, so the cap stays on by default and
    // the user opts in — see `RepoScaleProbeTests` for the ladder these numbers come from.
    nonisolated static let defaultFileLimit = 6000
    @Persisted("VerbinalFileLimit") private(set) var fileLimit = AppModel.defaultFileLimit

    // MARK: call-graph scale gate — say it, don't just show nothing
    //
    // Past `Analyzer.maxCallGraphFiles` the whole-repo call graph is not built (see the SCALE GATE note in
    // `Analyzer.run`). An empty graph is then NOT a finding — "no callers", "no cycles" and a board without
    // arcs would all read as facts about the code. Every call-derived surface checks `callGraphOff` and
    // states the gate instead: the board banner, Find Callers, and the MCP callers / cycles / summary tools.

    /// The gate threshold this model analyses with. Production never changes it; it is a stored property only
    /// so tests can drive the gated state end-to-end on a handful of files.
    var callGraphFileLimit = Analyzer.maxCallGraphFiles
    /// Whether the open repo is past the call-graph scale gate. Derived from the loaded file count with the
    /// SAME predicate the analyzer and the watcher use, so it is true from the moment the repo loads — the
    /// decision is made up front, not discovered when the analysis finishes.
    var callGraphOff: Bool { Analyzer.skipsCallGraph(fileCount: repo?.files.count ?? 0, limit: callGraphFileLimit) }
    /// The one sentence every surface uses to state the gate (toast, MCP replies).
    var callGraphOffNote: String {
        "Call graph is off for the whole repo: \((repo?.files.count ?? 0).formatted()) files is over the "
            + "\(callGraphFileLimit.formatted())-file limit, where matching calls by name mostly links unrelated "
            + "code. Islands are linked by imports instead. Open an island to see the calls inside it, or limit "
            + "the board to \(Self.defaultFileLimit.formatted()) files."
    }

    // MARK: Tier 0 — the shape before the load
    //
    // A load that will put a FEDERATION on the board (past `aggregateAboveFiles`) first paints its islands from
    // git's index (`RepoSkeleton`), then carries on with the full load; `setRepo` replaces the preview with the
    // real board. Nothing else reads the preview: it is a picture of what is coming, not a repo.
    @Published private(set) var skeleton: RepoSkeleton?

    /// A load draws ONCE, when its analysis is in (the user, 2026-12-09: "do not render at the same time, show loading
    /// state, analysis state and when its ready render"). The load whose board waits; it is that load's only while it is
    /// the current one (`loadGen`), so a newer load or a close can never leave the board waiting.
    @Published private(set) var boardWaitsForLoad: Int?
    var boardWaitsForAnalysis: Bool { boardWaitsForLoad == loadGen }

    /// Show a load's Tier 0 preview — unless a newer load already superseded it.
    func showSkeleton(_ sk: RepoSkeleton, gen: Int) {
        guard gen == loadGen else { return }
        skeleton = sk
        animateNextReveal = true   // the preview rises in like a fresh board
        sceneVersion += 1
    }

    /// Whether a load with this cap and this many indexed files paints a Tier 0 preview first: only when the
    /// board it ends in is a federation. Below that the full load is quick and the preview would only flash.
    nonisolated static func paintsSkeleton(indexedFiles: Int, fileCap: Int, threshold: Int) -> Bool {
        min(indexedFiles, fileCap) > threshold
    }

    // MARK: Tier 2 — entering an island
    //
    // With the whole-repo call graph gated off (`callGraphOff`), an island the user ENTERS gets a call graph of its
    // own (`IslandCallGraph`), built off the main actor and kept per island. These live apart from `callEdges` (the
    // analyzer's whole-repo graph): writing them there would bump `analysisVersion` and re-run the analysis-keyed
    // work — 1.17M import resolutions on Chromium — for edges that move no island and no link. Everything that
    // READS calls — the board's arcs, Find Callers, cycles — reads `effectiveCallEdges`.

    /// Island id → the call edges among that island's own functions (entered islands only).
    @Published private(set) var islandCallEdges: [String: [CallEdge]] = [:] { didSet { islandEdgesVersion &+= 1 } }
    private var islandEdgesVersion = 0
    private var effectiveEdgesMemo = KeyedMemo<[Int], [CallEdge]>()
    /// Entered islands whose graph is being built right now.
    @Published private(set) var islandGraphsBuilding: Set<String> = []
    /// Islands the user entered — kept across analysis changes, which rebuild them (`refreshIslandGraphs`).
    private(set) var enteredIslands: Set<String> = []
    private var islandGraphTasks: [String: Task<Void, Never>] = [:]
    private var islandRefreshPending = false

    /// The calls the app knows: the whole-repo graph — or, when that is gated off, the union of the entered
    /// islands' own graphs (in island order, so it is deterministic).
    var effectiveCallEdges: [CallEdge] {
        guard callGraphOff, !islandCallEdges.isEmpty else { return callEdges }
        // Memoized: `ContentView.body` reads this on every render, and an entered Chromium island alone is ~93k
        // edges — concatenated once per change of the island graphs, not once per frame of SwiftUI updates.
        return effectiveEdgesMemo.value(for: [analysisVersion, islandEdgesVersion]) {
            islandCallEdges.keys.sorted().flatMap { islandCallEdges[$0] ?? [] }
        }
    }

    /// Where a file's call links come from — what every call-derived answer has to say when the graph is per island.
    enum CallScope: Equatable {
        case wholeRepo                                  // the whole-repo graph covers it
        case island(id: String)                         // its entered island's graph covers it
        case building(id: String)                       // its island is entered; the graph is being built
        case notEntered(id: String)                     // its island has no graph until it is entered
        case tooLarge(id: String, files: Int)           // its island is itself past the call-graph limit
    }
    func callScope(forFile path: String) -> CallScope {
        callScope(forIsland: effectivePartition.keyByFile[path] ?? BaseClustering.rootBaseID)
    }
    func callScope(forIsland id: String) -> CallScope {
        guard callGraphOff else { return .wholeRepo }
        if islandCallEdges[id] != nil { return .island(id: id) }
        let files = islandFiles(id).count
        if Analyzer.skipsCallGraph(fileCount: files, limit: callGraphFileLimit) { return .tooLarge(id: id, files: files) }
        return islandGraphsBuilding.contains(id) ? .building(id: id) : .notEntered(id: id)
    }
    /// What a callers query about a function in `path` may say: answer — from which island's graph, if per island
    /// — or why it cannot. Past the whole-repo gate, "no callers" is only ever said about a graph that exists.
    func callersQueryScope(forFile path: String) -> (scope: String?, refusal: String?) {
        switch callScope(forFile: path) {
        case .wholeRepo: return (nil, nil)
        case .island(let id): return (islandName(id), nil)
        case .building(let id): return (nil, "Building the call graph of “\(islandName(id))” — try again in a moment.")
        case .notEntered(let id):
            return (nil, "Call links are per island in a repo this size: open the island “\(islandName(id))” to see the calls inside it.")
        case .tooLarge(let id, let files):
            return (nil, "“\(islandName(id))” is itself past the \(callGraphFileLimit.formatted())-file call-graph limit "
                    + "(\(files.formatted()) files)"
                    + (openableFolder(ofIsland: id) != nil ? " — open it to split it into its sub-folder islands, then open one of those."
                                                           : ", so it has no call links of its own."))
        }
    }

    /// The island's display name (its renamed caption, else its clustering name, else the id).
    func islandName(_ id: String) -> String {
        if let n = overlay.baseNames[id], !n.isEmpty { return n }
        if let s = overlay.slabs.first(where: { $0.id == id }) { return s.name }
        return basePartition.bases.first(where: { $0.id == id })?.name ?? id
    }
    private func islandFiles(_ id: String) -> [String] {
        // No slabs or pins → the effective islands ARE the auto-bases, whose member lists are already at hand.
        if overlay.slabs.isEmpty, overlay.basePins.isEmpty, let b = basePartition.bases.first(where: { $0.id == id }) {
            return b.files
        }
        // Kept per assignment: entering, reading and refreshing an island each asked, and sorting 254k paths is 0.13 s.
        let key = assignmentKey, rv = repoVersion   // a federation's key leaves the file list out: the repo version covers it
        if islandFilesCache?.key != key || islandFilesCache?.repo != rv { islandFilesCache = (key, rv, [:]) }
        if let hit = islandFilesCache?.byIsland[id] { return hit }
        let files = effectivePartition.keyByFile.compactMap { $0.value == id ? $0.key : nil }.sorted()
        islandFilesCache?.byIsland[id] = files
        return files
    }
    private var islandFilesCache: (key: PartitionKey, repo: Int, byIsland: [String: [String]])?
    /// An island's members if they are at hand without work (the auto-bases' own lists, or the cache) — else nil, and the
    /// caller makes them off the main actor (`seedIslandFiles`).
    private func peekIslandFiles(_ id: String) -> [String]? {
        if overlay.slabs.isEmpty, overlay.basePins.isEmpty, let b = basePartition.bases.first(where: { $0.id == id }) {
            return b.files
        }
        guard islandFilesCache?.key == assignmentKey, islandFilesCache?.repo == repoVersion else { return nil }
        return islandFilesCache?.byIsland[id]
    }
    /// Keep members made off the main actor — if the assignment they were made for is still the one in force.
    private func seedIslandFiles(_ id: String, _ files: [String], key: PartitionKey, repo rv: Int) {
        guard key == assignmentKey, rv == repoVersion else { return }
        if islandFilesCache?.key != key || islandFilesCache?.repo != rv { islandFilesCache = (key, rv, [:]) }
        islandFilesCache?.byIsland[id] = files
    }

    /// Enter an island: when the whole-repo call graph is gated off, build this island's own (off the main actor).
    /// Idempotent. An island that is itself past the limit is recorded but gets no graph — its scope says so.
    func enterIsland(_ id: String) {
        guard callGraphOff else { return }
        enteredIslands.insert(id)
        // A federation skipped the eager whole-repo parse: parse this island's own files first, then build its graph.
        if usesStructuralPartition, !analyzedIslands.contains(id) { analyzeIslandOnDemand(id); return }
        buildIslandGraph(id)
    }

    /// Islands of a federation whose files were parsed on demand (`analyze` skips a federation's eager whole-repo parse).
    private(set) var analyzedIslands: Set<String> = []
    /// A dissect waiting for its island's files to be read: it opens the stage when the read lands (`finishPendingDissect`).
    @Published var pendingDissect: (island: String, explode: Bool?)?
    /// The read landed (or was not needed): open the stage it was waiting for — once, with everything ready.
    private func finishPendingDissect(_ id: String) {
        if buildProgress?.phase == .islandRead { buildProgress = nil }
        guard let p = pendingDissect, p.island == id else { return }
        pendingDissect = nil
        _ = dissectIsland(id, explode: p.explode)
        if let r = pendingRestore, r.island == id { pendingRestore = nil; continueRestore(r) }   // …and the levels inside
    }
    private var islandAnalysisTasks: [String: Task<Void, Never>] = [:]
    /// Islands whose files are being parsed right now (the Bases panel and MCP can say "reading…").
    @Published private(set) var islandsBeingRead: Set<String> = []

    /// Parse the entered island's files — functions, imports, outside-world calls — in parallel OFF the main actor, merge
    /// them in one assignment per map (each assignment bumps `analysisVersion`), then build the island's call graph. An
    /// island past the call-graph gate opens into its folders instead (`setBaseCollapsed`), so this stays bounded.
    private func analyzeIslandOnDemand(_ id: String) {
        guard islandAnalysisTasks[id] == nil, let r = repo else { return }
        // Its members, and which of them are still unread, are worked out OFF the main actor: sorting an island's 254k
        // paths (129 ms), a set of them and a filter over 507k files (133 ms) ran there on every dissect of Chromium's
        // third_party (optimization plan F17). The members made here are kept for everyone else when they land.
        let atHand = peekIslandFiles(id)
        let keyByFile = atHand == nil ? effectivePartition.keyByFile : [:]
        let assignment = assignmentKey, rv = repoVersion
        let all = (displayRepo ?? r).files, known = functionsByFile, limit = callGraphFileLimit
        let root = contentRoot ?? r.root, gen = loadGen, store = currentAnalysisStore()
        islandsBeingRead.insert(id)
        islandAnalysisTasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            let members = atHand ?? keyByFile.compactMap { $0.value == id ? $0.key : nil }.sorted()
            if atHand == nil { await MainActor.run { model?.seedIslandFiles(id, members, key: assignment, repo: rv) } }
            let paths = Set(members)
            let files = all.filter { paths.contains($0.path) && known[$0.path] == nil }
            if files.isEmpty || Analyzer.skipsCallGraph(fileCount: files.count, limit: limit) {
                await MainActor.run {   // nothing to read (or too much at once): its members are at hand, don't list 254k again
                    guard let m = model else { return }
                    m.islandAnalysisTasks[id] = nil
                    m.islandsBeingRead.remove(id)
                    guard gen == m.loadGen else { return }
                    m.analyzedIslands.insert(id); m.buildIslandGraph(id, knownFiles: members)
                    m.finishPendingDissect(id)
                }
                return
            }
            // Read in slices through the store, its progress on screen ("Reading printing · 40%") — nothing is drawn of
            // the island until it is all read (a dissect waits for it).
            let name = await MainActor.run { model?.islandDisplayName(id) ?? id }
            guard let made = await FileRecords.make(files, root: root, store: store, progress: { done, of, kept in
                await MainActor.run {
                    guard let m = model, m.pendingDissect?.island == id || m.buildProgress == nil || m.buildProgress?.phase == .islandRead
                    else { return }
                    m.buildProgress = BuildProgress(phase: .islandRead, subject: name, done: kept + done, total: max(1, kept + of))
                }
            }) else { return }
            let parsed = Self.onDemandParse(made)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let m = model else { return }
                m.islandAnalysisTasks[id] = nil
                m.islandsBeingRead.remove(id)
                guard gen == m.loadGen else { return }
                m.analyzedIslands.insert(id)
                if !parsed.functions.isEmpty { m.functionsByFile.merge(parsed.functions) { _, new in new } }
                if !parsed.imports.isEmpty { m.importsByFile.merge(parsed.imports) { _, new in new } }
                if !parsed.refs.isEmpty { m.externalRefs.append(contentsOf: parsed.refs) }
                m.sceneVersion += 1
                if m.enteredIslands.contains(id) { m.buildIslandGraph(id, knownFiles: members) }
                m.finishPendingDissect(id)   // the read and the stage land in the same rebuild
            }
        }
    }

    /// A district of an island too big to read whole (past the call-graph limit) is read when it is focused: its own
    /// files, in parallel off the main actor, merged in one assignment per map — then the island's graph over what is read.
    func readDistrictOnDemand(island: String, path: String) {
        // Once per district — and not under one already read or being read (focusing blink, then blink/web_tests, parsed
        // the same files twice and the second merge missed the off-main classification).
        guard usesStructuralPartition, !readDistricts.contains(where: { path == $0 || path.hasPrefix($0 + "/") }),
              let r = repo else { return }
        let keyOf = baseKeyByFile
        let files = (displayRepo ?? r).files.filter {
            $0.path.hasPrefix(path + "/") && keyOf[$0.path] == island && functionsByFile[$0.path] == nil
                && FunctionExtractor.handles(path: $0.path)
        }
        readDistricts.insert(path)   // once per district: a file with no functions stays unread-looking, not re-read
        guard !files.isEmpty, !Analyzer.skipsCallGraph(fileCount: files.count, limit: callGraphFileLimit) else { return }
        let root = contentRoot ?? r.root, gen = loadGen, store = currentAnalysisStore()
        // The analysis as it stands, so the merge AND the re-classification of every function (0.9 s of main actor on
        // Chromium when the next build asked for it) happen off the main actor; installed together if nothing else
        // changed the analysis meanwhile, else merged the ordinary way.
        let before = (fns: functionsByFile, edges: callEdges, refs: externalRefs, version: analysisVersion)
        districtsBeingRead.insert(path)
        let name = (path as NSString).lastPathComponent
        districtAnalysisTasks[path] = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self
            // Read with its progress on screen ("Reading renderer · 40%"); the stage is redrawn once, when it is all in.
            guard let made = await FileRecords.make(files, root: root, store: store, progress: { done, of, kept in
                await MainActor.run {
                    guard let m = model, m.buildProgress == nil || m.buildProgress?.phase == .islandRead else { return }
                    m.buildProgress = BuildProgress(phase: .islandRead, subject: name, done: kept + done, total: max(1, kept + of))
                }
            }) else { return }
            let parsed = Self.onDemandParse(made)
            if Task.isCancelled { return }
            let fns = before.fns.merging(parsed.functions) { _, new in new }
            let refs = before.refs + parsed.refs
            let classes = parsed.functions.isEmpty ? nil
                : ConstructClassifier.classifyAll(functionsByFile: fns, callEdges: before.edges, externalRefs: refs)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let m = model else { return }
                m.districtAnalysisTasks[path] = nil
                m.districtsBeingRead.remove(path)
                if m.buildProgress?.phase == .islandRead, m.pendingDissect == nil { m.buildProgress = nil }
                guard gen == m.loadGen else { return }
                if let classes, m.analysisVersion == before.version {
                    m.functionsByFile = fns
                    if !parsed.imports.isEmpty { m.importsByFile.merge(parsed.imports) { _, new in new } }
                    if !parsed.refs.isEmpty { m.externalRefs = refs }
                    m.classMemo.seed(at: m.analysisVersion, classes)   // imports don't feed it; functions and refs did, above
                } else {
                    if !parsed.functions.isEmpty { m.functionsByFile.merge(parsed.functions) { _, new in new } }
                    if !parsed.imports.isEmpty { m.importsByFile.merge(parsed.imports) { _, new in new } }
                    if !parsed.refs.isEmpty { m.externalRefs.append(contentsOf: parsed.refs) }
                }
                m.sceneVersion += 1
            }
        }
    }
    private var districtAnalysisTasks: [String: Task<Void, Never>] = [:]
    private var readDistricts: Set<String> = []

    /// What one on-demand parse yields: each file's functions and imports, and the outside-world calls inside them.
    struct OnDemandParse: Sendable {
        var functions: [String: [FunctionSymbol]] = [:]
        var calls: [String: [[String]]] = [:]
        var kept = 0, read = 0
        var imports: [String: [ImportSpec]] = [:]
        var refs: [ExternalRef] = []
    }
    /// Parse `files` (in parallel) the way the analyzer does, for the demand-driven paths of a federation.
    /// One on-demand read (an island, a district): its files' records from the analysis store where they are current,
    /// the rest read and kept — entering third_party again parses nothing (optimization plan B2).
    nonisolated static func parseOnDemand(_ files: [FileEntry], root: String, store: AnalysisStore? = nil) -> OnDemandParse {
        onDemandParse(FileRecords.makeNow(files, root: root, store: store))
    }
    nonisolated static func onDemandParse(_ made: FileRecords.Result) -> OnDemandParse {
        var out = OnDemandParse()
        for (p, rec) in made.records {
            if !rec.functions.isEmpty { out.functions[p] = rec.functions; out.calls[p] = rec.calls }
            if !rec.imports.isEmpty { out.imports[p] = rec.imports }
            out.refs.append(contentsOf: rec.refs)
        }
        out.kept = made.kept; out.read = made.read
        return out
    }

    /// `knownFiles`: the island's files when the caller already has them (an on-demand read) — asking the partition again
    /// right after a read recomputed it on the main actor (the read's imports bump the analysis it is keyed on).
    private func buildIslandGraph(_ id: String, knownFiles: [String]? = nil) {
        guard islandCallEdges[id] == nil, islandGraphTasks[id] == nil, let r = repo else { return }
        // Too big for a call graph? Its count says so without listing (and sorting) its files — 254k on Chromium.
        if knownFiles == nil, let n = onBoardIslandFileCounts[id], Analyzer.skipsCallGraph(fileCount: n, limit: callGraphFileLimit) { return }
        let files = knownFiles ?? islandFiles(id)
        guard !files.isEmpty, !Analyzer.skipsCallGraph(fileCount: files.count, limit: callGraphFileLimit) else { return }
        let fbf = functionsByFile, root = contentRoot ?? r.root, all = (displayRepo ?? r).files
        let version = analysisVersion, store = currentAnalysisStore()
        islandGraphsBuilding.insert(id)
        islandGraphTasks[id] = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self   // a `let`, so the main-actor hop below captures a constant
            // The island's called names through the analysis store: kept ones decoded, the rest read once and kept.
            let members = Set(files)
            let withFunctions = all.filter { members.contains($0.path) && fbf[$0.path] != nil }
            let made = FileRecords.makeNow(withFunctions, root: root, store: store)
            // Functions and called names from the same records, so a file that changed meanwhile stays consistent.
            let fns = Dictionary(made.records.map { ($0.path, $0.record.functions) }, uniquingKeysWith: { a, _ in a })
            let calls = Dictionary(made.records.map { ($0.path, $0.record.calls) }, uniquingKeysWith: { a, _ in a })
            let edges = IslandCallGraph.build(islandFiles: files, functionsByFile: fns, calls: calls)
            if Task.isCancelled { return }
            await MainActor.run { model?.installIslandGraph(id, edges, builtAt: version) }
        }
    }

    private func installIslandGraph(_ id: String, _ edges: [CallEdge], builtAt version: Int) {
        islandGraphTasks[id] = nil
        islandGraphsBuilding.remove(id)
        // Built against the analysis as it was: if that changed meanwhile, the refresh already re-queued it.
        guard analysisVersion == version, enteredIslands.contains(id) else { return }
        islandCallEdges[id] = edges
        if highlightCycles { recomputeCycleHighlight() }
        sceneVersion += 1
    }

    /// Coalesce: an analysis landing assigns several maps in a row — rebuild the entered islands once, after.
    private func scheduleIslandRefresh() {
        guard !islandRefreshPending else { return }
        islandRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.islandRefreshPending = false
            self.refreshIslandGraphs()
        }
    }
    /// The analysis (or the file list) changed under the entered islands: drop their graphs and rebuild each.
    func refreshIslandGraphs() {
        for t in islandGraphTasks.values { t.cancel() }
        islandGraphTasks = [:]
        islandGraphsBuilding = []
        let had = !islandCallEdges.isEmpty
        islandCallEdges = [:]
        if callGraphOff { for id in enteredIslands.sorted() { buildIslandGraph(id) } } else { enteredIslands = [] }
        if had { sceneVersion += 1 }
    }
    /// A different repo (or a close): entered islands belong to the one that is gone.
    private func leaveAllIslands() {
        for t in islandGraphTasks.values { t.cancel() }
        islandGraphTasks = [:]; islandGraphsBuilding = []; islandCallEdges = [:]; enteredIslands = []
    }

    /// Files the open repo actually contains — `> repo.files.count` exactly when the load was truncated.
    @Published private(set) var repoTotalFiles = 0
    /// How many files the cap left off the board (0 when everything is shown).
    var omittedFileCount: Int { max(0, repoTotalFiles - (repo?.files.count ?? 0)) }
    /// Drives the persistent "showing N of M" banner + its Show-all button.
    var isRepoTruncated: Bool { omittedFileCount > 0 }

    /// The cap to hand `RepoLoader` — `fileLimit` 0 means "no cap".
    var effectiveFileLimit: Int { fileLimit <= 0 ? RepoLoader.noFileLimit : fileLimit }

    /// Lift the cap for good and reload the open repo, so the board shows every file. Heavy by design on a
    /// giant checkout; `BoardLayout` collapses islands to slabs past `collapseAllThreshold` so the result is
    /// still navigable (aggregate first, expand what you care about).
    func showAllFiles() {
        guard fileLimit != 0 else { return }
        fileLimit = 0
        guard let root = repo?.root else { return }
        load(root: root)
    }

    /// Restore the default cap and reload (the way back from a whole-repo load).
    func limitFiles(to n: Int = AppModel.defaultFileLimit) {
        guard fileLimit != n else { return }
        fileLimit = n
        guard let root = repo?.root else { return }
        load(root: root)
    }
    // `loadGen` is the single cross-cluster supersede counter (load / history time-travel / analyze /
    // applyRepoChanges); kept ON AppModel, but `internal` so HistoryController can bump/read it through
    // `model` without changing the supersede semantics. `analysisTask` / `setRepo` are likewise reachable.
    var loadGen = 0                              // bumps per load; discriminates analysis results
    var analysisTask: Task<Void, Never>?          // in-flight analysis/apply; awaited in tests, cancelled on a new load

    /// True when the XCTest framework is linked — reliable under both Xcode and SwiftPM `swift test`
    /// (unlike the `XCTestConfigurationFilePath` env var, which SwiftPM doesn't set). Used only to DEFAULT
    /// the injected `autoLoadOnInit` / `liveWatcher` seams so `shared` behaves identically under tests.
    /// `nonisolated` (a pure class-presence check, no actor state) so it's legal in default-argument position.
    nonisolated static let isRunningTests = NSClassFromString("XCTestCase") != nil

    /// Designated init. Every parameter has a production default, so `static let shared = AppModel()` is
    /// unchanged; the `isRunningTests`-equivalent defaults on `autoLoadOnInit` / `liveWatcher` keep the
    /// singleton's behaviour identical under tests (no launch auto-load, no live FSEvents).
    init(defaults: UserDefaults = AppDefaults.store,
         projectStore: ProjectStore? = nil,   // nil → `.makeDefault()` (resolved in this @MainActor body,
                                              //        where the main-actor-isolated factory is callable)
         now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() },
         makeMCPService: @escaping MCPServiceFactory = { MCPServerService(tools: $0) },
         makeWatcher: @escaping WatcherFactory = { RepoWatcher() },
         autoLoadOnInit: Bool = !AppModel.isRunningTests,
         liveWatcher: Bool = !AppModel.isRunningTests) {
        self.defaults = defaults
        self.cameraProjection = defaults.object(forKey: "Verbinal3D") as? Bool == false ? .topDown : .perspective
        self.gitGlow = GitGlowStyle.load(defaults)   // the person's glow settings (didSet doesn't run in init)
        self.projectStore = projectStore ?? .makeDefault()
        self.now = now
        self.makeMCPService = makeMCPService
        self.autoLoadOnInit = autoLoadOnInit
        // `self` is now usable (all stored props except the IUO `watch` have values) — hand the child a weak
        // back-reference + the watcher seams. Must precede the `guard` so `watch` is set on every init path.
        self.watch = WatchController(model: self, makeWatcher: makeWatcher, liveWatcher: liveWatcher)
        self.history = HistoryController(model: self)
        self.overlayController = OverlayController(model: self)
        startBoardHistory()   // every change to the authored work from here on is an undoable step (C1)
        document.autosaveEnabled = autosaveCodeEdits   // apply the persisted pref (the onSet hook only fires on writes)
        wireDocumentReanalysis()   // editor save/autosave → re-analysis (same-process writes emit no FSEvent)
        // Tests seed AppModel state explicitly; skip the launch-time auto-load so its async analysis
        // can't race and clobber a test's seeded state mid-await (and no watcher spins up under tests).
        guard autoLoadOnInit else { return }
        if let root = RepoLoader.resolveRepoRoot() ?? lastSavedRoot() {
            load(root: root)
        }
    }

    /// Load a repo off-main (so the progress bar paints), then analyze. Drives `buildProgress`
    /// through reading → analyzing → composing.
    /// One-shot: the next `analyze` skips the warm snapshot cache and re-extracts from source. Set by
    /// `reanalyze()`; consumed (reset) at the start of `analyze`.
    private var forceFreshAnalysis = false

    /// Force a fresh analysis of the current repo — re-extract functions/imports/edges from source, ignoring
    /// the persisted snapshot. The escape hatch when the cache is stale (e.g. the analyzer logic changed but
    /// a still-"valid" snapshot kept serving old results). Wired to the ↻ Re-analyze action + MCP.
    func reanalyze() {
        guard let root = repo?.root else { return }
        forceFreshAnalysis = true
        progressFloor = now() + 0.7   // keep the progress bar on screen long enough to read
        load(root: root)
    }

    /// `interactive: false` = agent/MCP-initiated: a failure must NEVER park the main thread in
    /// a modal alert nobody at the keyboard can dismiss — it flashes instead.
    func load(root: String, interactive: Bool = true) {
        let switchingRepo = (repo?.root != root)
        // The same repository again (Show all, a file limit): its islands are about to change under the drill-down.
        // Note the place by its folder, show the map while it loads, and go back there on the new map (`restoreFocus`)
        // — the old path's island may not exist on it (the user, 2026-12-10: dissected app_list › views, then Show all:
        // "nothing is here").
        focusCarry = switchingRepo ? nil : (focusCarry ?? carryFocus())
        if !switchingRepo { leaveFocus() }
        stopWatching()            // a new load supersedes the old repo entirely — stop watching it first
        // Leaving any History time-travel view: drop the extracted tree + the "viewing" state. The commit
        // SELECTION/highlight is kept only when we're reloading the SAME repo (that's `returnToLive`);
        // opening a different repo drops the now-stale highlight.
        history.cleanupHistoryTemp(); contentRoot = nil; viewingCommit = nil
        if switchingRepo { clearCommitSelection() }
        analysisTask?.cancel()
        holdRepoScope(root)       // hold the security scope BEFORE git reads it (sandboxed .app build)
        // "Show all" belongs to the repo it was asked for: opening a DIFFERENT repo (or relaunching) starts capped
        // again, so a whole-repo load never silently carries over to the next folder.
        if switchingRepo, fileLimit <= 0 { fileLimit = Self.defaultFileLimit }
        loadGen += 1; let gen = loadGen   // join the supersede protocol so a stale load can't win
        AppEvents.shared.post("Opening \((root as NSString).lastPathComponent)…", tag: "repoLoading", subject: root)
        buildProgress = BuildProgress(phase: .reading)
        let cap = effectiveFileLimit   // read on the main actor; the detached load must not touch the model
        let threshold = Self.aggregateAboveFiles
        let shape = plateShape
        // Switching repos (or the first load at launch): the target's overlay is not loaded yet, so peek at its
        // saved overrides without activating it — a launch straight into a huge repo with skipped dirs then still
        // gets its preview and its layout seed right.
        let skips = switchingRepo ? projectStore.peekSkipSets(repoRoot: root) : (overlay.excludedDirs, overlay.includedDirs)
        let excluded = skips?.excluded ?? []
        let included = skips?.included ?? []
        let noise = noiseDisplay
        let islands = basesMode && !galaxyMode
        let skipPerFile = aggregateHugeRepos && islands
        let opened = switchingRepo ? [] : openedFolders   // a different repo starts with no folder opened
        // The project's analysis store (optimization plan B1): the one open if it is this repo's, else opened in the task
        // below — reading its index is real work on a big repo, and the listing asks it for line counts.
        let storeProject = projectStore.fileStore.project(forRepoRoot: root)?.id
        let openStore = (storeProject != nil && storeProject == analysisStoreProject) ? analysisStore : nil
        let storeURL = storeProject.flatMap { projectStore.fileStore.analysisStoreURL(project: $0) }
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self   // captured once as a `let`, so the progress closure stays @Sendable
            let store = openStore ?? storeURL.flatMap(AnalysisStore.init(url:))
            // Tier 0, BESIDE the full load (not before it — in series it delayed the real board by its own ~2 s):
            // one cheap git call decides whether this load ends in a federation, and if so its islands are painted
            // now instead of after the multi-second load. A preview that lands after the real repo is dropped by
            // `showSkeleton`'s gen check (`setRepo` bumps `loadGen`), and one still building is cancelled below.
            let preview: Task<Void, Never>? = cap <= threshold ? nil : Task.detached(priority: .userInitiated) {
                guard let entries = RepoLoader.indexEntries(root: root),
                      Self.paintsSkeleton(indexedFiles: entries.count, fileCap: cap, threshold: threshold) else { return }
                let sk = RepoSkeleton.build(root: root, entries: Array(entries.prefix(cap)), plateShape: shape,
                                            isExcluded: { Self.isExcluded($0, excludedDirs: excluded, includedDirs: included) })
                if Task.isCancelled { return }
                await model?.showSkeleton(sk, gen: gen)
            }
            let r = RepoLoader.loadOutcome(root: root, maxFiles: cap, onProgress: { done, fileTotal in
                // Fire-and-forget hops from the loader's worker threads; `publishProgress` drops any beat
                // that would move the bar backwards, so an out-of-order arrival can't make it stutter.
                Task { @MainActor in
                    model?.publishProgress(BuildProgress(phase: .reading, done: done, total: fileTotal), gen: gen)
                }
            }, knownLOC: store.map { s -> @Sendable (String, FileStamp) -> Int? in { path, stamp in s.loc(path, at: stamp) } })   // counted before: not read again
            preview?.cancel()   // the real repo is here (or the load failed) — a preview landing now would only flash
            // A federation's layout, computed HERE rather than on the main actor once the repo lands (6.1 s there on
            // Chromium). `setRepo` adopts it only if the repo's settings match the ones captured above.
            var seed: LayoutSeed?
            if let loaded = r?.model, loaded.files.count > threshold, !Task.isCancelled {
                let beat: @Sendable (Int, Int) -> Void = { done, of in
                    Task { @MainActor in model?.publishProgress(BuildProgress(phase: .laying, done: done, total: of), gen: gen) }
                }
                beat(0, LayoutSeed.steps)
                seed = LayoutSeed.build(repo: loaded, excludedDirs: excluded, includedDirs: included,
                                        noiseDisplay: noise, islands: islands, opened: opened,
                                        skipPerFileLayout: skipPerFile, onStep: beat)
            }
            await self?.finishLoading(r, root: root, gen: gen, interactive: interactive, seed: seed,
                                      store: store, storeProject: storeProject)
        }
    }

    /// A big repo was opened from git's index (plan C1): its untracked, not-ignored files are found now, off the main
    /// actor, and join the board through the ordinary change path — or nothing happens when there are none.
    private func findUntrackedFiles(root: String) {
        let known = repo?.files ?? []
        Task.detached(priority: .utility) { [weak self] in
            let model = self
            guard let others = RepoLoader.untrackedPaths(root: root), !others.isEmpty else { return }
            let have = Set(known.map(\.path))
            let fresh = Set(others.filter { !have.contains($0) })
            guard !fresh.isEmpty else { return }
            await MainActor.run {
                guard let m = model, m.repo?.root == root else { return }
                m.applyRepoChanges(fresh, structural: false)
            }
        }
    }

    /// Apply an off-main load result on the main actor. On failure, surface WHY (instead of silently
    /// leaving the previous repo on screen). A separate method so the detached task hops via `self?.…`
    /// instead of capturing `self` inside a nested closure — the latter is a Swift 6 concurrency error.
    private func finishLoading(_ r: RepoLoader.LoadOutcome?, root: String, gen: Int, interactive: Bool = true,
                               seed: LayoutSeed? = nil, store: AnalysisStore? = nil, storeProject: String? = nil) {
        guard gen == loadGen else { return }   // a newer load (or applyRepoChanges) superseded this one
        if let store { analysisStore = store; analysisStoreProject = storeProject }
        if let r, r.untrackedPending { findUntrackedFiles(root: root) }   // the walk the index listing skipped: after
        buildProgress = nil
        if skeleton != nil, r == nil { skeleton = nil; sceneVersion += 1 }   // a failed load drops its preview too
        if r == nil { focusCarry = nil }
        if let r {
            Logger(subsystem: "com.codebg.Verbinal.apps.code", category: "load").notice(
                "opened \((root as NSString).lastPathComponent, privacy: .private): \(r.model.files.count) files via \(r.viaWalk ? "walk" : "git", privacy: .public)")
            let landedAt = sceneVersion
            setRepo(r.model, seed: seed)
            if let c = focusCarry { focusCarry = nil; restoreFocus(c) }   // back to where the drill-down was, on the new map
            // A federation drawn in Detailed still has its whole city to build (off the main actor, seconds on Chromium):
            // say so until the board that holds it lands (`cityLanded`), instead of an empty bar over the preview.
            if seed != nil, r.model.files.count > Self.aggregateAboveFiles, renderDetail == .detailed {
                buildProgress = BuildProgress(phase: .building, done: 0, total: 1)
                awaitingCityAfterVersion = landedAt
            }
            AppEvents.shared.post("Opened \((root as NSString).lastPathComponent): \(r.model.files.count) files", tag: "repoOpened")
            // Be straight about what's on screen: a git-less walk shows the folder (no history/
            // change-tracking), and a truncated load shows only the first slice of a huge folder.
            var notes: [String] = []
            if r.viaWalk {
                notes.append(SystemGitRunner.isAvailable
                             ? "Opened as a plain folder (not a git repository) — the History timeline is unavailable."
                             : "Opened without git — the History timeline needs the Xcode Command Line Tools (xcode-select --install).")
            }
            repoTotalFiles = max(r.totalFiles, r.model.files.count)
            if r.truncated {
                notes.append("Large folder: showing \(r.model.files.count.formatted()) of \(repoTotalFiles.formatted()) files — use Show all to load every file.")
            }
            if r.unreadableDirs > 0 {
                notes.append("\(r.unreadableDirs) folder(s) couldn't be read (permissions) and aren't shown.")
            }
            if !notes.isEmpty { flashInfo(notes.joined(separator: " ")) }
            return
        }
        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] load FAILED root=\(root) (no files via git OR walk)\n".utf8))
        #endif
        let title: String, message: String
        if FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) {
            // It IS a git repo — it just has no tracked files (fresh `git init`, or everything is gitignored).
            // Blaming the folder ("not a git repository") would be misleading.
            title = "Nothing to show yet"
            message = "“\((root as NSString).lastPathComponent)” is a git repository, but it has no tracked files yet — commit some files (or check your .gitignore), then open it again."
        } else {
            title = "Couldn’t open that folder"
            message = "“\((root as NSString).lastPathComponent)” has no readable files to show — pick a folder that contains source code."
        }
        AppEvents.shared.post("\(title) — \(message)", tag: "repoFailed")
        if interactive, NSApp?.isRunning == true {   // `NSApp` is nil in a headless process (tests): never trap on it
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            a.runModal()
        } else {
            // Agent-initiated (MCP) or headless: a modal would park the main thread with nobody at
            // the keyboard to dismiss it — the flash strip carries the same explanation instead.
            flashInfo("\(title) — \(message)")
        }
    }

    /// Paint (or clear, when `tag` is nil) a graffiti spray on a file box. Persisted in the project.
    func setSpray(_ path: String, _ tag: SprayTag?) {
        if let tag { sprays[path] = tag } else { sprays[path] = nil }
        projectStore.saveSprays(sprays)
        scheduleRepoMarksSave()
    }

    // MARK: committable MARKS (sprays + per-file colour/shape) — the marks.json shard beside overlay.json

    /// The repo-shareable slice of the mark state: all sprays + the legend's FILE/DIR instance overrides
    /// (function overrides — ids with a `#` — and pkg:/ch: glyph tweaks stay private; marks are about files).
    var currentRepoMarks: RepoMarks {
        RepoMarks(sprays: sprays,
                  fileStyles: legend.instanceOverrides.filter { !$0.key.contains("#") && !$0.key.hasPrefix("pkg:") && !$0.key.hasPrefix("ch:") })
    }
    private var marksSaveWork: DispatchWorkItem?
    /// Debounced dual-write of marks.json (mirrors the overlay's schedule — spray typing / colour drags
    /// never write per keystroke). No-op unless repo storage is on.
    /// Debounce for the two committable-copy writers (marks + overlay). Named once so the marks and overlay
    /// schedules can't silently drift apart (a comment used to be the only thing keeping them equal).
    static let overlaySaveDebounce: TimeInterval = 0.4

    func scheduleRepoMarksSave() {
        guard repoStorageEnabled, repo != nil else { return }
        marksSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // Re-check the toggle at FIRE time: a mark scheduled this save, then the user turned repo
            // storage OFF inside the debounce window — writing now would recreate the file they removed.
            guard let self, self.repoStorageEnabled, let root = self.repo?.root else { return }
            self.marksSaveWork = nil
            self.projectStore.repoStore.saveMarksAsync(self.currentRepoMarks, root: root)
        }
        marksSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlaySaveDebounce, execute: work)
    }
    /// Adopt in-repo marks (fresh load or a pulled change): sprays wholesale (pruned to live files), and
    /// the legend's file/dir overrides replaced by the repo's — FUNCTION overrides stay local.
    private func adoptRepoMarks(_ m: RepoMarks, validPaths: Set<String>) {
        sprays = m.sprays.filter { validPaths.contains($0.key) }
        var ov = legend.instanceOverrides.filter { $0.key.contains("#") || $0.key.hasPrefix("pkg:") || $0.key.hasPrefix("ch:") }
        for (k, v) in m.fileStyles { ov[k] = v }
        legend.instanceOverrides = ov
        projectStore.saveSprays(sprays)     // refresh the private caches from the adopted truth
        projectStore.saveLegend(legend)
        sceneVersion += 1
    }

    /// Load the project's authored state (overlay / legend / sprays), migrating once from the legacy
    /// per-repo UserDefaults keys. Spray tags for files renamed/deleted since are pruned so the shard
    /// can't accumulate dead keys.
    private func loadAuthoredState(files: [FileEntry]) {
        AppEvents.shared.appChanges { loadAuthoredStateNow(files: files) }   // a load is the app's, never the person's change
    }
    private func loadAuthoredStateNow(files: [FileEntry]) {
        // The path set is only needed to prune sprays / marks — built on first use, so a repo with neither never
        // pays for hashing every path on the main actor (0.2 s+ on a half-million-file checkout).
        var built: Set<String>?
        func validPaths() -> Set<String> {
            if let built { return built }
            let v = Set(files.map(\.path)); built = v; return v
        }
        overlay = projectStore.loadOverlay(legacy: AppDefaults.store) ?? .default
        repoStorageEnabled = projectStore.repoStorageEnabled
        legend = projectStore.loadLegend(legacy: AppDefaults.store) ?? .default
        notes = projectStore.loadNotes() ?? .default   // not pruned — a note survives its target's absence
        madeBy = projectStore.loadMadeBy() ?? [:]
        let loaded = projectStore.loadSprays(legacy: AppDefaults.store) ?? [:]
        let pruned = loaded.isEmpty ? loaded : loaded.filter { validPaths().contains($0.key) }
        sprays = pruned
        if pruned.count != loaded.count { projectStore.saveSprays(pruned) }
        // The committable in-repo MARKS win when present (a teammate's sprays/colours arrive by git pull) —
        // adopt them over the private shards, exactly like the overlay's repo-wins rule.
        if repoStorageEnabled, let root = repo?.root,
           let marks = projectStore.repoStore.loadMarks(root: root) {
            adoptRepoMarks(marks, validPaths: validPaths())
        }
        loadBlueprintFromRepo()   // after the overlay: its parts are projected onto the layout just loaded
    }

    // MARK: legend (shape/material editing)

    private func legendChanged() {
        projectStore.saveLegend(legend)
        scheduleRepoMarksSave()   // file colour/shape marks dual-write to the committable marks.json
        sceneVersion += 1   // rebuild the board with the new mapping
    }
    func setCategoryStyle(_ category: PrimitiveCategory, _ style: PrimitiveStyle) { legend.categories[category] = style; legendChanged() }
    func clearCategoryStyle(_ category: PrimitiveCategory) { legend.categories[category] = nil; legendChanged() }
    /// Per function-TYPE styles (a tier under the `.function` category): by kind and by construct role. A nil
    /// or fully-inheriting style drops the entry, so the legend stays clean.
    func setFunctionKindStyle(_ kind: FunctionKind, _ style: PrimitiveStyle?) {
        legend.functionKindStyles[kind] = (style?.isEmpty ?? true) ? nil : style; legendChanged()
    }
    func setConstructStyle(_ construct: Construct, _ style: PrimitiveStyle?) {
        legend.constructStyles[construct] = (style?.isEmpty ?? true) ? nil : style; legendChanged()
    }
    /// Persist + rebuild after a live edit (e.g. a slider drag) mutated `legend` directly.
    func commitLegend() { legendChanged() }
    func setInstanceOverride(_ id: String, _ style: PrimitiveStyle) { legend.instanceOverrides[id] = style; legendChanged() }
    func clearInstanceOverride(_ id: String) { legend.instanceOverrides[id] = nil; legendChanged() }
    func setDirectoryPromoted(_ dir: String, _ promoted: Bool) {
        if promoted { legend.promotedDirs.insert(dir) } else { legend.promotedDirs.remove(dir) }
        legendChanged()
    }
    func resetLegend() { legend = .default; legendChanged() }

    // MARK: bulk file MARKS — the Selection tab's "Mark" menu verbs (files only; ONE rebuild per batch,
    // vs setInstanceOverride's rebuild-per-call). ids are `file:`-prefixed or plain paths.

    /// Spray every file (initials auto-derived from its filename); nil colorIndex clears the sprays.
    func sprayFiles(_ fileIDs: Set<String>, colorIndex: Int?) {
        guard !fileIDs.isEmpty else { return }
        for id in fileIDs {
            let p = Self.plainPath(id)
            if let ci = colorIndex {
                let name = (p as NSString).lastPathComponent
                sprays[p] = SprayTag(text: String(name.prefix(2)).uppercased(), colorIndex: ci)
            } else {
                sprays[p] = nil
            }
        }
        projectStore.saveSprays(sprays)
        scheduleRepoMarksSave()
    }
    /// Colour-mark every file (nil clears the colour, keeping any shape mark).
    func setFilesColor(_ fileIDs: Set<String>, _ color: SIMD3<Float>?) {
        mutateFileStyles(fileIDs) { $0.color = color }
    }
    /// Shape-mark every file (nil restores the default box, keeping any colour mark).
    func setFilesShape(_ fileIDs: Set<String>, _ shape: ShapeClass?) {
        mutateFileStyles(fileIDs) { $0.shape = shape }
    }
    private func mutateFileStyles(_ fileIDs: Set<String>, _ body: (inout PrimitiveStyle) -> Void) {
        guard !fileIDs.isEmpty else { return }
        for id in fileIDs {
            let p = Self.plainPath(id)
            var s = legend.instanceOverrides[p] ?? PrimitiveStyle()
            body(&s)
            legend.instanceOverrides[p] = s.isEmpty ? nil : s
        }
        commitLegend()
    }

    /// The repo's top-level directories (the only ones promotable to a 3D module container). Sorted-unique,
    /// first-component-of-path; empty when no repo. Lifted out of LegendPanel so it's testable.
    var topDirs: [String] {
        guard let repo = repo else { return [] }
        var seen = Set<String>(); var out: [String] = []
        for f in repo.files where f.path.contains("/") {
            let d = String(f.path.prefix(while: { $0 != "/" }))
            if seen.insert(d).inserted { out.append(d) }
        }
        return out.sorted()
    }

    /// Enable a category with its built-in material (the legend toggle's "on" branch).
    func enableCategoryStyle(_ c: PrimitiveCategory) { setCategoryStyle(c, BoardLegend.enabledCategoryStyle(c)) }

    /// Toggle a category's colour override on (seed hue) / off (inherit), preserving its other fields.
    func setCategoryColorEnabled(_ c: PrimitiveCategory, _ on: Bool) {
        var s = legend.categories[c] ?? PrimitiveStyle()
        s.color = on ? BoardLegend.categorySeedColor : nil
        setCategoryStyle(c, s)
    }

    // MARK: groups (scene overlay) — persisted per repo like the legend; mutating bumps sceneVersion

    /// Frame the selection (or fly home when it's empty) — the F key, the toolbar's Frame button, and
    /// Navigate ▸ Frame Selection all land here.
    func frameSelectionOrHome() {
        guard let cam = boardCamera else { return }
        let now = CACurrentMediaTime()
        if !selection.isEmpty, let bb = boardRenderProxy?.boundingBox(ofIDs: selection) {
            let s = bb.max - bb.min
            cam.flyTo(target: (bb.min + bb.max) * 0.5,
                      distance: Camera.fitDistance(forHalfExtent: max(s.x, max(s.y, s.z)) * 0.5), now: now)
        } else {
            fitWhatIsShown()   // QA4-05: nothing selected → Center & Fit
        }
    }
    /// Fly back through the camera history — B, the toolbar's Back button, Navigate ▸ Back.
    /// B / the toolbar's back / Go ▸ Back: inside a focus it steps out one level (so the breadcrumb never says you're
    /// somewhere the camera has left); at the world it flies the camera back to its spot before the last jump.
    @discardableResult
    func navigateBack() -> Bool {
        if !focusPath.isEmpty { stepOut(); return true }
        return boardCamera?.goBack(now: CACurrentMediaTime()) ?? false
    }

    /// Select a file and fan out to EVERY surface — editor path, board glow, focus, selection set — so a
    /// Files-tree click and the MCP `select_file` tool behave identically (they both route here). Without
    /// this the tree click set only `selectedPath`, opening the editor but never glowing the board box.
    func selectFile(_ path: String) {
        selectedFunction = nil
        selectedPath = path
        selectedFocusID = path
        selection = [NodeID.file(path)]
    }

    /// Clear selection AND focus (function/path/focusID) together — the one method behind both the
    /// Selection panel's Clear button and the MCP `clear_selection` tool (they previously diverged: the
    /// button cleared only the selection set, stranding the focused item and its Notes).
    func clearSelection() {
        selectedFunction = nil
        selectedPath = nil
        selectedFocusID = nil
        selection = []
    }

    /// Whether the right-hand inspector panel is shown (the IDE toolbar's inspector toggle). Persisted.
    @Persisted("VerbinalInspectorVisible") var inspectorVisible: Bool = true

    /// One-shot: the first-run control-hints chip has been dismissed (X, or it timed out after being
    /// read). Nothing else in the app tells a stranger that drag orbits and ⇧drag selects.
    @Persisted("VerbinalHintsSeen") var controlHintsSeen: Bool = false

    /// Auto-save code edits after a typing pause (File ▸ Auto-Save Code Edits). Mirrored onto the
    /// document (which owns the timer) so the pref survives relaunch while EditorDocument stays
    /// defaults-free. Raw writes only — ⌘S remains the format-and-save.
    @Persisted("VerbinalAutosave", onSet: { $0.document.autosaveEnabled = $0.autosaveCodeEdits })
    var autosaveCodeEdits: Bool = true

    /// Recent projects for the toolbar switcher + File ▸ Open Recent: newest first, only folders that still exist,
    /// at most ten (`RecentProjects`). Name them with `RecentProjects.titles` so two of the same name read apart.
    var recentProjects: [ProjectMeta] {
        RecentProjects.visible(projectStore.projects)
    }

    // MARK: project-wide text search (the Search tab / ⇧⌘F / search_text)

    @Published var searchQuery = ""                                   // the panel's field (persists across tab switches)
    @Published private(set) var searchResults: ProjectSearch.Result = .empty
    @Published private(set) var searchBusy = false
    @Published private(set) var searchLabel: String?                  // nil = text search; else a references header ("Callers of run")
    @Published private(set) var searchFocusRequest = 0                // bump → the panel focuses its field
    private var searchGeneration = 0

    /// ⇧⌘F / Edit ▸ Find in Project…: show the Search tab with the field focused.
    func openProjectSearch() { rightTab = .search; searchFocusRequest += 1 }

    /// Run the project-wide text search off-main; stale results (superseded queries) are dropped.
    func runProjectSearch(_ query: String) {
        searchQuery = query
        searchLabel = nil
        searchGeneration += 1
        let gen = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2, let repo else { searchResults = .empty; searchBusy = false; return }
        searchBusy = true
        let root = repo.root, paths = repo.files.map(\.path)
        Task.detached(priority: .userInitiated) {
            let result = ProjectSearch.run(root: root, paths: paths, query: trimmed,
                                           isCancelled: { Task.isCancelled })
            await MainActor.run { [weak self] in
                guard let self, gen == self.searchGeneration else { return }
                self.searchResults = result
                self.searchBusy = false
            }
        }
    }

    /// Show a precomputed hit list (find-callers etc.) in the Search tab under a header label.
    func showSearchResults(_ result: ProjectSearch.Result, label: String) {
        searchGeneration += 1   // supersede any in-flight text search
        searchLabel = label
        searchResults = result
        searchBusy = false
        rightTab = .search
    }

    /// A search-hit click: open the file in Code and select the match on its line.
    func openSearchHit(path: String, hit: ProjectSearch.Hit) {
        revealInCode(path: path, line: hit.line, match: searchLabel == nil ? searchQuery : nil)
    }

    /// Open `path` in the Code tab and scroll to `line` once the buffer lands (`match` selects the
    /// first occurrence ON that line — a search hit / a definition's name — else the caret parks at
    /// the line start). The one landing strip for search, references, and definition jumps.
    func revealInCode(path: String, line: Int, match: String? = nil) {
        selectFile(path)                     // same fan-out as a Files-tree click (board glow included)
        rightTab = .code
        document.requestReveal(line: line, match: match, path: path)   // held until this file's text is in
    }

    // MARK: rename symbol (⇧F6 / rename_symbol) — preview-then-apply, buffer-aware

    @Published private(set) var pendingRename: RenameSymbol.Plan?

    /// The buffer-aware file reader every refactor shares: the open file's (possibly unsaved) text,
    /// disk for the rest. Paths are CONFINED to the repo, and a placeholder buffer (oversize /
    /// non-UTF-8) is never mistaken for content — disk is read instead.
    func refactorText(of path: String) -> String? {
        guard let root = repo?.root, let url = RepoPaths.confined(root: root, path: path) else { return nil }
        if path == document.path, !document.isPlaceholder { return document.text }
        return try? String(contentsOf: url, encoding: .utf8)
    }
    /// …and the matching writer — the ONE blessed refactor write path: the open buffer transforms in
    /// place, others write atomically (directories created for brand-new files), everything CONFINED
    /// to the repo (an MCP/prompt path can't escape it).
    @discardableResult
    func refactorWrite(_ path: String, _ newText: String) -> Bool {
        guard let root = repo?.root, RepoPaths.confined(root: root, path: path) != nil else { return false }
        if path == document.path, !document.isPlaceholder {
            document.replaceEntireText(newText)
            scheduleReanalysis(path)
            return true
        }
        let ok = (try? RepoPaths.write(Data(newText.utf8), to: path, root: root)) != nil
        if ok { scheduleReanalysis(path) }
        return ok
    }

    /// In-app edits (editor save/autosave, refactor writes) don't emit FSEvents to our own process
    /// (IgnoreSelf), so the watcher never sees them. Coalesce the touched paths and run ONE
    /// incremental re-analysis on the next tick — a 50-file rename becomes one analysis pass, not 50.
    private var pendingReanalysis: Set<String> = []
    private var reanalysisScheduled = false
    func scheduleReanalysis(_ path: String) {
        guard repo != nil else { return }
        pendingReanalysis.insert(path)
        guard !reanalysisScheduled else { return }
        reanalysisScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let _ = self.repo else { return }
            self.reanalysisScheduled = false
            let paths = self.pendingReanalysis
            self.pendingReanalysis = []
            guard !paths.isEmpty else { return }
            self.applyRepoChanges(paths, structural: false)
        }
    }

    /// Rename `name` → `to` across the repo. ⇧F6 semantics (`dryRun: false`): same-file-only hits
    /// and scope-safe locals apply IMMEDIATELY (the user consented in the dialog); cross-file plans
    /// PREVIEW in the Search tab — unless `force`. MCP-preview semantics (`dryRun: true`): NOTHING
    /// writes — every flavor becomes a pendingRename the Apply bar (or apply=true) confirms.
    @discardableResult
    func renameSymbol(_ name: String, to: String, force: Bool = false,
                      context: (path: String, line: Int)? = nil, dryRun: Bool = false) -> String {
        guard let repo else { return "no repo open" }
        // Bindings slice #1: a Python local/param renames ONLY inside its enclosing function.
        if let scoped = semanticallyScopedRename(name, to: to, context: context, dryRun: dryRun) { return scoped }
        let openPath = document.path
        // Only plan over files that are (a) not huge and (b) actually contain the name (cheap byte
        // prefilter in plan()) — the reader used to pull EVERY repo file into memory on the main actor.
        let sizeByPath = Dictionary(repo.files.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        let result = RenameSymbol.plan(name: name, to: to, paths: repo.files.map(\.path)) { path in
            if (sizeByPath[path] ?? 0) >= EditorDocument.maxEditableBytes, path != self.document.path { return nil }
            return self.refactorText(of: path)
        }
        switch result {
        case .failure(let why):
            flashInfo("Rename: \(why.message).")
            return "rename \(dryRun ? "would fail" : "failed"): \(why.message)"
        case .success(let plan):
            let localOnly = plan.files.count == 1 && plan.files[0].path == openPath
            if (localOnly || force) && !dryRun {
                return applyRename(plan)
            }
            return previewRename(plan)
        }
    }

    /// Park a plan as the pendingRename and surface it in the Search tab.
    private func previewRename(_ plan: RenameSymbol.Plan) -> String {
        pendingRename = plan
        if let root = repo?.root {
            showSearchResults(renamePreviewHits(plan, root: root),
                              label: "Rename \(plan.name) → \(plan.to) · \(plan.totalOccurrences) in \(plan.files.count) file(s)")
        }
        return "preview shown — \(plan.totalOccurrences) occurrence(s) in \(plan.files.count) file(s); apply to proceed"
    }

    /// Bindings slice #1: when the caret sits inside a Python function and `name` is BOUND LOCALLY
    /// there (parameter / assignment / for/with/except target — and not global/nonlocal), the rename
    /// is scope-safe: it touches ONLY that function's occurrences and applies immediately. nil ⇒ not
    /// applicable; fall through to the textual repo-wide flow.
    private func semanticallyScopedRename(_ name: String, to: String,
                                          context: (path: String, line: Int)?, dryRun: Bool) -> String? {
        guard let ctx = context, Language.detect(path: ctx.path) == .python,
              RenameSymbol.isValidIdentifier(to), RenameSymbol.isValidIdentifier(name), name != to,
              let fn = functionsByFile[ctx.path]?
                  .filter({ $0.startLine <= ctx.line && ctx.line <= $0.endLine })
                  .max(by: { $0.startLine < $1.startLine }),   // the INNERMOST enclosing function
              let text = refactorText(of: ctx.path),
              let body = IndentEngine.rangeOfLines(fn.startLine...max(fn.startLine, fn.endLine), in: text),
              // Stale-analysis guard (mirrors MoveFunction/ExtractFunction): the analyzer's line range can
              // lag the live buffer — verify the def's name is still on its claimed first line before
              // trusting the range, else fall through to the textual repo-wide flow.
              !IndentEngine.occurrences(of: fn.name, in: (text as NSString).substring(with:
                  IndentEngine.rangeOfLines(fn.startLine...fn.startLine, in: text) ?? NSRange(location: 0, length: 0)),
                  excluded: [], cap: 1).isEmpty,
              PyBindings.isLocal(name, inFunction: (text as NSString).substring(with: body))
        else { return nil }
        let occ = RenameSymbol.protectedOccurrences(of: name, in: text, path: ctx.path)
            .filter { NSLocationInRange($0.location, body) }
        guard !occ.isEmpty else { return nil }
        let file = RenameSymbol.FilePlan(path: ctx.path, occurrences: occ,
                                         newText: RenameSymbol.apply(occ, to: to, in: text),
                                         sourceStamp: RenameSymbol.stamp(text))
        if dryRun {   // an agent's preview must not write, no matter how safe the scope is
            let note = previewRename(RenameSymbol.Plan(name: name, to: to, files: [file]))
            return note + " — scope-safe (local to \(fn.name)())"
        }
        guard refactorWrite(ctx.path, file.newText) else {
            return "rename failed: could not write \(ctx.path)"
        }
        let summary = "renamed local \(name) → \(to) inside \(fn.name)() — \(occ.count) occurrence(s), scope-safe (Python bindings)"
        flashInfo("Renamed local \(name) → \(to) inside \(fn.name)() — scope-safe.")
        return summary
    }

    /// Confirm the previewed rename (the Search tab's Apply bar).
    @discardableResult
    func applyPendingRename() -> String {
        guard let plan = pendingRename else { return "no pending rename" }
        return applyRename(plan)
    }
    func cancelPendingRename() {
        pendingRename = nil
        searchLabel = nil
        searchResults = .empty
    }

    private func applyRename(_ plan: RenameSymbol.Plan) -> String {
        guard repo != nil else { return "no repo open" }
        // The plan's newText is a FULL-FILE snapshot from plan time. If anything changed since —
        // typing between preview and Apply, an agent edit, a git checkout — writing it would
        // silently REVERT those changes. Verify every file first; abort wholesale on drift.
        for f in plan.files {
            guard let current = refactorText(of: f.path), RenameSymbol.stamp(current) == f.sourceStamp else {
                pendingRename = nil
                flashInfo("Rename aborted: \(f.path) changed since the preview — run it again.")
                return "rename aborted: files changed since the preview (\(f.path)) — plan it again"
            }
        }
        var failed: [String] = []
        for f in plan.files where !refactorWrite(f.path, f.newText) {
            failed.append(f.path)
        }
        pendingRename = nil
        if searchLabel?.hasPrefix("Rename ") == true { searchLabel = nil; searchResults = .empty }
        var summary = "renamed \(plan.name) → \(plan.to): \(plan.totalOccurrences) occurrence(s) in \(plan.files.count) file(s)"
        if !failed.isEmpty { summary += " — FAILED to write: \(failed.joined(separator: ", "))" }
        flashInfo(summary.prefix(1).uppercased() + summary.dropFirst() + ".")
        return summary
    }

    /// The preview's Search-tab rows: each occurrence with its line text (from the SAME text the
    /// plan was computed against, buffer included).
    private func renamePreviewHits(_ plan: RenameSymbol.Plan, root: String) -> ProjectSearch.Result {
        var files: [ProjectSearch.FileHits] = []
        for f in plan.files {
            let text = refactorText(of: f.path) ?? ""   // one reader — confinement + placeholder-aware
            let ns = text as NSString
            var hits: [ProjectSearch.Hit] = []
            var seenLines = Set<Int>()
            for r in f.occurrences where r.location < ns.length {
                let pos = IndentEngine.lineCol(text: text, caret: r.location)
                guard seenLines.insert(pos.line).inserted else { continue }
                let lineRange = ns.lineRange(for: NSRange(location: r.location, length: 0))
                let lineText = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                hits.append(.init(line: pos.line, column: pos.col, lineText: String(lineText.prefix(200))))
            }
            files.append(.init(path: f.path, hits: hits))
        }
        return .init(files: files, totalHits: plan.totalOccurrences, truncated: false)
    }

    // MARK: extract function — dataflow-driven, Python (bindings slice #2)

    /// One message shape for every refactor guard failure — the plan seams return it so the MCP
    /// previews and the apply paths CANNOT drift apart (they used to re-implement each other's
    /// guards with diverging wordings).
    struct RefactorProblem: Error { let message: String }

    /// The shared guard-and-plan seam BOTH extract paths ride (apply and MCP preview).
    func extractFunctionPlan(path: String, lines: ClosedRange<Int>,
                             newName: String) -> Result<(fn: FunctionSymbol, plan: ExtractFunction.Plan), RefactorProblem> {
        guard repo != nil else { return .failure(.init(message: "no repo open")) }
        guard Language.detect(path: path) == .python else {
            return .failure(.init(message: "extract function is Python-only for now (the dataflow scanner is per-language)"))
        }
        guard let fn = functionsByFile[path]?
            .filter({ $0.startLine < lines.lowerBound && lines.upperBound <= $0.endLine })
            .max(by: { $0.startLine < $1.startLine })   // the INNERMOST containing function
        else { return .failure(.init(message: "the selection isn't inside a single function's body — select body lines of one function")) }
        guard let text = refactorText(of: path) else { return .failure(.init(message: "cannot read \(path)")) }
        switch ExtractFunction.plan(newName: newName, fileText: text,
                                    fn: (fn.name, fn.startLine, fn.endLine), selection: lines) {
        case .failure(let why):  return .failure(.init(message: why.message))
        case .success(let plan): return .success((fn, plan))
        }
    }

    /// Extract `lines` (inside a single Python function of `path`) into a new function named
    /// `newName`, placed directly above the enclosing one; the selection becomes the call. Inputs/
    /// returns come from PyBindings dataflow. Applies buffer-aware and reveals the new definition.
    @discardableResult
    func extractFunction(path: String, lines: ClosedRange<Int>, newName: String) -> String {
        switch extractFunctionPlan(path: path, lines: lines, newName: newName) {
        case .failure(let why):
            flashInfo("Extract: \(why.message).")
            return "extract failed: \(why.message)"
        case .success(let (fn, plan)):
            guard refactorWrite(path, plan.newFileText) else { return "extract failed: could not write \(path)" }
            revealInCode(path: path, line: plan.newDefLine, match: newName)
            let sig = "\(newName)(\(plan.params.joined(separator: ", ")))"
                + (plan.returns.isEmpty ? "" : " → \(plan.returns.joined(separator: ", "))")
            flashInfo("Extracted \(sig) out of \(fn.name)().")
            return "extracted \(sig) from \(fn.name)() in \(path)"
        }
    }

    // MARK: move function (file → file) — the CodeWorld-native refactor

    /// The shared guard-and-plan seam BOTH move paths ride (apply and MCP preview) — a preview that
    /// skipped these guards used to happy-preview moves that would fail on apply.
    func moveFunctionPlan(named name: String, from: String? = nil, to toPath: String,
                          afterLine: Int? = nil,
                          nearLine: Int? = nil) -> Result<(fn: FunctionSymbol, plan: MoveFunction.Plan), RefactorProblem> {
        guard let root = repo?.root else { return .failure(.init(message: "no repo open")) }
        guard RepoPaths.confined(root: root, path: toPath) != nil else {
            return .failure(.init(message: "path escapes the repository: \(toPath)"))
        }
        let defs = definitions(named: name)
        let inFile = from.map { f in defs.filter { $0.filePath == f } } ?? defs
        // Same-named defs in one file (two classes' __init__): the CLICK LINE disambiguates.
        guard let fn = nearLine.flatMap({ l in inFile.first(where: { $0.startLine <= l && l <= $0.endLine }) })
                ?? inFile.first else {
            return .failure(.init(message: "no definition of \(name)\(from.map { " in \($0)" } ?? "") in the analyzed repo — see find_definitions"))
        }
        guard let sourceText = refactorText(of: fn.filePath) else {
            return .failure(.init(message: "cannot read \(fn.filePath)"))
        }
        // An INDENTED def is a method (or nested fn) — moved verbatim to module level it would be an
        // IndentationError. Refuse honestly rather than emit broken code.
        let srcLines = sourceText.components(separatedBy: "\n")
        let firstLine = fn.startLine >= 1 && fn.startLine <= srcLines.count ? srcLines[fn.startLine - 1] : ""
        if firstLine.first == " " || firstLine.first == "\t" {
            return .failure(.init(message: "\(name) is a method/nested function (indented) — move its whole class, or dedent it first"))
        }
        // refactorText returns nil for BOTH a missing file AND an existing non-UTF-8 file — writing the
        // new content to the latter would clobber it. Only treat a genuinely-absent file as "new".
        let targetText: String
        if let t = refactorText(of: toPath) {
            targetText = t
        } else if let root = repo?.root, let url = RepoPaths.confined(root: root, path: toPath),
                  FileManager.default.fileExists(atPath: url.path) {
            return .failure(.init(message: "cannot read \(toPath) (not valid UTF-8) — refusing to overwrite it"))
        } else {
            targetText = ""   // genuinely absent → a new file is born with the function
        }
        let position: MoveFunction.Position = afterLine.map { .afterLine($0) } ?? .end
        switch MoveFunction.plan(name: name, lines: fn.startLine...max(fn.startLine, fn.endLine),
                                 sourcePath: fn.filePath, sourceText: sourceText,
                                 targetPath: toPath, targetText: targetText, at: position) {
        case .failure(let why):  return .failure(.init(message: why.message))
        case .success(let plan): return .success((fn, plan))
        }
    }

    /// Move `name`'s definition block from its file into `toPath` (created if new; `afterLine` 0 =
    /// top, nil = end). Buffer-aware like rename: open files transform in their buffers, others on
    /// disk; the watcher re-analyzes so the function's glyph re-homes on the board.
    @discardableResult
    func moveFunction(named name: String, from: String? = nil, to toPath: String,
                      afterLine: Int? = nil, nearLine: Int? = nil) -> String {
        switch moveFunctionPlan(named: name, from: from, to: toPath, afterLine: afterLine, nearLine: nearLine) {
        case .failure(let why):
            flashInfo("Move \(name): \(why.message).")
            return "move failed: \(why.message)"
        case .success(let (_, plan)):
            // Target (insertion) FIRST: if it fails, the source is still intact — the old order
            // excised the function from the source before writing the target, so a target-write
            // failure LOST the function text from disk entirely.
            guard refactorWrite(plan.targetPath, plan.newTargetText) else {
                flashInfo("Move \(name): couldn't write \(plan.targetPath) — nothing moved.")
                return "move failed: couldn't write \(plan.targetPath) (source left intact)"
            }
            var failed: [String] = []
            if !refactorWrite(plan.sourcePath, plan.newSourceText) { failed.append(plan.sourcePath) }
            var summary = "moved \(plan.functionName): \(plan.sourcePath) → \(plan.targetPath) at line \(plan.targetInsertLine)"
            if !failed.isEmpty { summary += " — FAILED to write: \(failed.joined(separator: ", "))" }
            flashInfo(summary.prefix(1).uppercased() + summary.dropFirst()
                      + ". Imports/references are yours to reconcile.")
            return summary
        }
    }

    // MARK: definitions & references — the analyzer's own graph answering editor questions

    /// Every analyzed function named `name` (exact match — identifiers), deterministic order.
    func definitions(named name: String) -> [FunctionSymbol] {
        functionsByFile.values.flatMap { $0 }.filter { $0.name == name }
            .sorted { ($0.filePath, $0.startLine) < ($1.filePath, $1.startLine) }
    }

    /// Jump to `name`'s definition: a same-file candidate wins; with several elsewhere the full list
    /// also opens in the Search tab (the jump still goes to the first) — and no match explains itself.
    @discardableResult
    func jumpToDefinition(named name: String, from path: String?) -> Bool {
        let defs = definitions(named: name)
        guard !defs.isEmpty else {
            flashInfo("No definition of “\(name)” in the analyzed repo.")
            return false
        }
        let pick = defs.first(where: { $0.filePath == path }) ?? defs[0]
        if defs.count > 1, pick.filePath != path {
            showSearchResults(Self.symbolHits(defs), label: "Definitions of \(name) (\(defs.count))")
        }
        revealInCode(path: pick.filePath, line: pick.startLine, match: name)
        selectedFunction = pick          // AFTER revealInCode — selectFile clears it; this re-arms the spotlight
        selectedFocusID = pick.id
        return true
    }

    /// Everything that CALLS `name` (via the analyzed call graph), listed in the Search tab.
    /// The call graph's inbound edges for `name` — the ONE walk ⌃⌘K and the find_callers tool share
    /// (same-file-preferred target pick included). nil ⇒ no definition to trace.
    func callers(of name: String, from path: String?) -> (target: FunctionSymbol, callers: [FunctionSymbol])? {
        let defs = definitions(named: name)
        guard let target = defs.first(where: { $0.filePath == path }) ?? defs.first else { return nil }
        var byID: [String: FunctionSymbol] = [:]
        for fns in functionsByFile.values { for f in fns { byID[f.id] = f } }
        let callers = Set(effectiveCallEdges.filter { $0.toID == target.id }.map(\.fromID))
            .compactMap { byID[$0] }
            .sorted { ($0.filePath, $0.startLine) < ($1.filePath, $1.startLine) }
        return (target, callers)
    }

    func findCallers(named name: String, from path: String?) {
        guard let r = callers(of: name, from: path) else {
            flashInfo("No definition of “\(name)” found to trace callers.")
            return
        }
        // Past the whole-repo gate the answer is per island: from the definition's island's own graph, or a
        // statement of why there is none — never "no callers" about a graph that was not built.
        let gate = callersQueryScope(forFile: r.target.filePath)
        if let refusal = gate.refusal { flashInfo(refusal); return }
        let within = gate.scope.map { " within \($0)" } ?? ""
        guard !r.callers.isEmpty else {
            flashInfo("No callers of “\(name)”\(within) in the call graph.")
            return
        }
        showSearchResults(Self.symbolHits(r.callers), label: "Callers of \(name)\(within) (\(r.callers.count))")
    }

    /// Function symbols → the Search tab's result shape (grouped by file, one row per symbol).
    private static func symbolHits(_ symbols: [FunctionSymbol]) -> ProjectSearch.Result {
        var files: [ProjectSearch.FileHits] = []
        for s in symbols {
            let hit = ProjectSearch.Hit(line: s.startLine, column: 1,
                                        lineText: "ƒ \(s.name) · L\(s.startLine)–\(s.endLine)")
            if let i = files.firstIndex(where: { $0.path == s.filePath }) {
                files[i] = ProjectSearch.FileHits(path: s.filePath, hits: files[i].hits + [hit])
            } else {
                files.append(ProjectSearch.FileHits(path: s.filePath, hits: [hit]))
            }
        }
        return ProjectSearch.Result(files: files, totalHits: symbols.count, truncated: false)
    }

    /// Open a folder DROPPED on the window (Finder drag → CodeWorld): its git toplevel when it has
    /// one, the folder itself otherwise (walk mode) — ANY folder of code is a valid drop.
    func openDroppedFolder(_ url: URL) {
        openRepoFromUI(root: RepoLoader.gitToplevel(of: url.path) ?? url.path)
    }

    /// Guard for anything that tears down the editing session (Close Repository, UI repo switches):
    /// if the Code panel holds unsaved edits, offer Save / Discard / Cancel. Returns false on Cancel
    /// (or a failed save) — the caller must abort. Without this, a reflexive ⌘W silently wiped edits.
    func confirmDiscardEditorForSessionChange() -> Bool {
        guard document.isDirty, let p = document.path else { return true }
        let alert = NSAlert()
        alert.messageText = "Unsaved changes in \(p.pathFileName)"
        alert.informativeText = "Save your edits before closing this repository session?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:  return document.save() == .saved
        case .alertSecondButtonReturn: return true
        default:                       return false
        }
    }

    /// UI entry point for switching repositories (toolbar project switcher, File ▸ Open Recent):
    /// the unsaved-edits guard, then load. MCP's open_project stays direct (no modal in agent paths).
    func openRepoFromUI(root: String) {
        guard confirmDiscardEditorForSessionChange() else { return }
        load(root: root)
    }

    /// Close the current repository back to the empty state (File ▸ Close Repository). The project and
    /// its authored state persist untouched — this only clears the SESSION.
    func closeRepository() {
        guard confirmDiscardEditorForSessionChange() else { return }
        closeRepositoryTeardown()
    }

    /// Agent-safe close (MCP `close_repository`): no modal (an agent can't answer a Save/Discard prompt),
    /// so auto-SAVE any dirty editor buffer first, then tear down — never silently lose the human's edits.
    func closeRepositoryForAgent() -> String {
        if document.isDirty {
            let outcome = document.save()
            // An agent can't answer a Save/Discard prompt, so we auto-SAVE — but if that fails
            // (external conflict / write error) we must NOT tear down and silently lose the edits.
            guard outcome == .saved || outcome == .noChange else {
                return "not closed — the open file \(document.path ?? "") has unsaved changes that couldn't be auto-saved (\(outcome)); save or discard them first"
            }
        }
        closeRepositoryTeardown()
        return "repository closed"
    }

    private func closeRepositoryTeardown() {
        if let root = repo?.root { AppEvents.shared.post("Closed \((root as NSString).lastPathComponent)", tag: "repoClosed") }
        stopWatching()
        analysisTask?.cancel()
        clusterAnalysisTask?.cancel()
        loadGen += 1            // supersede EVERY in-flight load/analysis/incremental-apply: task cancel is
        buildProgress = nil    // cooperative and finishLoading runs regardless, so a late commit would reopen
        cancelPendingRename()   // a preview from THIS repo must never be applicable in the next one
        releaseRepoScope()   // stop accessing the security-scoped folder — an explicit close must not leak the grant
        history.cleanupHistoryTemp(); contentRoot = nil; viewingCommit = nil
        repo = nil
        blueprintLoading = true; blueprint = nil; blueprintLoading = false; blueprintLayoutLocked = false; blueprintProblem = nil; shapeCatalogCache = nil
        tree = []
        selection = []; selectedPath = nil; selectedFunction = nil; selectedFocusID = nil
        activePlateModule = nil; activeGroupID = nil
        functionsByFile = [:]; importsByFile = [:]; callEdges = []; externalRefs = []; contentsByFile = [:]
        leaveFocus()
        commits = []; clearCommitSelection(); collapsedBases = []; expandedBases = []; ungroupedClusters = []; analyzedClusterPrefixes = []; analyzedIslands = []; for t in islandAnalysisTasks.values { t.cancel() }; islandAnalysisTasks = [:]; islandsBeingRead = []; for t in districtAnalysisTasks.values { t.cancel() }; districtAnalysisTasks = [:]; districtsBeingRead = []; readDistricts = []; streamingSelection = nil; islandClusterCache.removeAll(); islandClusterCachePartition = nil; userExplicitBlueprintLayer = false; repoTotalFiles = 0   // history + collapse state belong to the CLOSED repo
        skeleton = nil
        leaveAllIslands()
        openedFolders = []
        defaults.removeObject(forKey: lastRepoKey)   // an explicit close shouldn't auto-reopen on relaunch
        sceneVersion += 1
    }

    /// Mirrors "does `.verbinal-code/overlay.json` exist in the current repo" for SwiftUI (refreshed on
    /// load + toggle — a stored flag so panel renders never stat the disk).
    @Published private(set) var repoStorageEnabled = false

    /// Turn the committable in-repo overlay copy on (write it now) / off (delete it; the private
    /// app-container shard keeps the state either way, so this never loses the layout).
    func setRepoStorage(_ on: Bool) {
        guard let root = repo?.root else { return }
        if on {
            let wrote = projectStore.repoStore.save(overlay, root: root)
            projectStore.repoStore.saveMarks(currentRepoMarks, root: root)   // marks ride along with the layout
            if !wrote {
                // Read-only checkout / newer-schema file: the toggle will snap back below — SAY WHY,
                // or the user believes their layout is committed when nothing was written.
                flashInfo("Couldn’t write .verbinal-code/ in the repo (read-only volume, or the file was written by a newer version) — layout stays in the app only.")
            }
        } else {
            projectStore.repoStore.remove(root: root)   // removes overlay.json + marks.json (+ the empty dir)
        }
        repoStorageEnabled = projectStore.repoStore.isEnabled(root: root)
    }

    /// A watcher batch touched `.verbinal-code/marks.json` — same echo-guard-then-adopt as the overlay.
    private func repoMarksFileChanged() {
        guard let root = repo?.root,
              let fresh = projectStore.repoStore.loadMarksIfExternallyChanged(root: root),
              fresh != currentRepoMarks else { return }
        AppEvents.shared.appChanges("The marks file (\(RepoOverlayStore.marksRelPath)) changed on disk — adopted", tag: "marksFileChanged") {
            adoptRepoMarks(fresh, validPaths: Set(repo?.files.map { $0.path } ?? []))
        }
    }

    /// A watcher batch touched `.verbinal-code/overlay.json`. Our own debounced saves echo back through
    /// FSEvents — the store's byte guard returns nil for those; a genuinely external write (git pull /
    /// checkout / a teammate) decodes here and is adopted as if edited in-app.
    private func repoOverlayFileChanged() {
        guard let root = repo?.root else { return }
        repoStorageEnabled = projectStore.repoStore.isEnabled(root: root)
        guard let fresh = projectStore.repoStore.loadIfExternallyChanged(root: root),
              fresh != overlay else { return }
        let dirsChanged = fresh.excludedDirs != overlay.excludedDirs || fresh.includedDirs != overlay.includedDirs
        AppEvents.shared.appChanges("The layout file (\(RepoOverlayStore.relPath)) changed on disk — adopted", tag: "overlayFileChanged") {
            overlay = fresh
            if dirsChanged { analysisVersion += 1 }   // excludedDirs/includedDirs feed analysisRepo → re-graph
            overlayChanged()   // rebuild + persist to the shard (the repo re-write is byte-identical → skipped)
        }
    }

    private var overlaySaveWork: DispatchWorkItem?
    func overlayChanged() {   // internal: the owned OverlayController calls it after mutating model.overlay
        sceneVersion += 1       // immediate: the in-memory overlay drives the rebuild (no wait on disk)
        scheduleOverlaySave()   // disk persist is DEBOUNCED + off-main, so rapid edits (drag/type/assign) never stall
    }
    /// Coalesce rapid overlay edits into a single off-main disk write a short beat after the last change.
    private func scheduleOverlaySave() {
        overlaySaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.overlaySaveWork = nil
            self.projectStore.saveOverlayAsync(self.overlay)   // snapshot on main; encode+write off-main
        }
        overlaySaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.overlaySaveDebounce, execute: work)
    }
    /// Force any pending overlay/marks write to disk now (synchronously) — call on quit so a just-made
    /// edit isn't lost.
    func flushOverlaySave() {
        if overlaySaveWork != nil {
            overlaySaveWork?.cancel(); overlaySaveWork = nil
            projectStore.saveOverlay(overlay)
        }
        if marksSaveWork != nil, repoStorageEnabled, let root = repo?.root {
            marksSaveWork?.cancel(); marksSaveWork = nil
            projectStore.repoStore.saveMarks(currentRepoMarks, root: root)
        }
    }

    /// The concrete NodeIDs a group covers right now (explicit ∪ rule matches against the current graph).
    // MARK: groups — 1-line delegations to the owned OverlayController (see OverlayController.swift).
    func groupMembers(_ id: String) -> Set<String> { overlayController.groupMembers(id) }
    @discardableResult
    func createGroup(name: String, members: Set<String> = [], rule: GroupRule? = nil, colorHex: String? = nil) -> String {
        overlayController.createGroup(name: name, members: members, rule: rule, colorHex: colorHex)
    }
    @discardableResult
    func createGroupFromSelection(name: String, colorHex: String? = nil) -> String {
        overlayController.createGroupFromSelection(name: name, colorHex: colorHex)
    }
    func deleteGroup(_ id: String) { overlayController.deleteGroup(id) }
    func renameGroup(_ id: String, _ name: String) { overlayController.renameGroup(id, name) }
    func addToGroup(_ id: String, _ ids: Set<String>) { overlayController.addToGroup(id, ids) }
    func removeFromGroup(_ id: String, _ ids: Set<String>) { overlayController.removeFromGroup(id, ids) }
    func setGroupRule(_ id: String, _ rule: GroupRule?) { overlayController.setGroupRule(id, rule) }
    func setGroupColor(_ id: String, _ colorHex: String?) { overlayController.setGroupColor(id, colorHex) }
    func setGroupOffset(_ id: String, dx: Float, dz: Float) { overlayController.setGroupOffset(id, dx: dx, dz: dz) }
    func applyOnionLayout(spacing: Float = 6) { overlayController.applyOnionLayout(spacing: spacing) }
    func resetLayout() { overlayController.resetLayout() }
    func setGroupScatter(_ id: String, _ amount: Float) { overlayController.setGroupScatter(id, amount) }
    func groupScatter(_ id: String) -> Float { overlayController.groupScatter(id) }
    func scatterActiveGroup(by delta: Float = 0.35) { overlayController.scatterActiveGroup(by: delta) }

    // MARK: user slabs — place files on islands by filter rule and/or by hand (see `effectivePartition`)
    /// Slabs in priority order (lowest `order` first) — the order a file is claimed in.
    var slabsOrdered: [Slab] { overlay.slabs.sorted { ($0.order, $0.id) < ($1.order, $1.id) } }
    @discardableResult
    func createSlab(name: String, rule: GroupRule? = nil, members: Set<String> = [], colorHex: String? = nil) -> String {
        let id = Slab.keyPrefix + UUID().uuidString
        let nextOrder = (overlay.slabs.map(\.order).max() ?? -1) + 1
        var slab = Slab(id: id, name: name, rule: rule, members: members, colorHex: colorHex, order: nextOrder)
        // RTS placement: drop the zone at the viewport centre, nudged so it doesn't overlap an existing island — at
        // the size it WILL have: the files its rule claims count too, not only hand-picked members (QA-03: rule slabs
        // were placed at the empty-slab size, then grew into their neighbours).
        if let proxy = boardRenderProxy {
            let claimed = max(members.count, rule.map { overlay.slabFiles(of: Slab(id: id, name: name, rule: $0), in: codeGraph).count } ?? 0)
            let r = Self.autoFitRadius(forFileCount: claimed)
            var occupied = proxy.occupiedFootprints().map { IslandSeparation.Disc(center: $0.center, radius: $0.radius) }
            // …plus slabs already placed this session the board may not have rebuilt with yet, so rapid Adds don't stack.
            for zone in slabZonesForBuild.values where !occupied.contains(where: { $0.center == zone.center }) {
                occupied.append(IslandSeparation.Disc(center: zone.center, radius: zone.radius))
            }
            let c = IslandSeparation.clearCenter(start: proxy.viewportCenterOnBoard(), radius: r, occupied: occupied)
            slab.centerX = c.x; slab.centerZ = c.y
        }
        overlay.slabs.append(slab)
        if !basesMode { basesMode = true }   // slabs render in the archipelago layout — turn it on
        overlayChanged()
        return id
    }
    func deleteSlab(_ id: String) {
        overlay.slabs.removeAll { $0.id == id }
        overlay.plateOffsets[id] = nil; overlay.plateShapes[id] = nil; overlay.plateRotations[id] = nil
        if activePlateModule == id { activePlateModule = nil }   // don't strand the Move/Resize tools on a deleted slab
        overlayChanged()
    }
    func renameSlab(_ id: String, _ name: String) { mutateSlab(id) { $0.name = name } }
    func setSlabRule(_ id: String, _ rule: GroupRule?) { mutateSlab(id) { $0.rule = rule } }
    func setSlabColor(_ id: String, _ colorHex: String?) {
        guard let i = overlay.slabs.firstIndex(where: { $0.id == id }), overlay.slabs[i].colorHex != colorHex else { return }
        overlay.slabs[i].colorHex = colorHex
        scheduleOverlaySave()   // persist (debounced) — the colour lives in the overlay, so any later rebuild reflects it
        // INCREMENTAL: recolour the plate in-buffer (instant — no ~1s rebuild), so a ColorPicker DRAG is smooth.
        // A focused slab (different tint + emissive) or a missing plate falls back to a full rebuild.
        if activePlateModule != id, boardRenderProxy?.setPlateColor(id, BoardLayout.groupColor(colorHex, id)) == true { return }
        sceneVersion += 1
    }
    func setSlabEnabled(_ id: String, _ on: Bool) { mutateSlab(id) { $0.enabled = on } }
    func setSlabOrder(_ id: String, _ order: Int) { mutateSlab(id) { $0.order = order } }
    /// Free-zone geometry (RTS): the slab's own footprint, independent of its content.
    func setSlabRadius(_ id: String, _ radius: Float) { mutateSlab(id) { $0.radius = max(1.0, radius) } }
    func setSlabCenter(_ id: String, x: Float, z: Float) {
        if BlueprintProjection.nodeID(ofSlab: id) != nil { blueprintLayoutLocked = true }
        mutateSlab(id) { $0.centerX = x; $0.centerZ = z; $0.placed = true }
    }
    /// Place files onto a slab by hand — also drops them from every OTHER slab's manual members so a file is
    /// on exactly one slab. Manual placement wins over rules (see `effectivePartition` pass 1).
    func assignToSlab(_ id: String, _ fileIDs: Set<String>) {
        // Defense in depth: an unknown slab id must be a NO-OP. Without this guard the loop below matched
        // nothing and its else-branch stripped `fileIDs` from every REAL slab — a typo'd id (pre-resolver
        // MCP move_to_island) silently destroyed authored membership.
        guard overlay.slabs.contains(where: { $0.id == id }) else { return }
        for i in overlay.slabs.indices {
            if overlay.slabs[i].id == id { overlay.slabs[i].members.formUnion(fileIDs); overlay.slabs[i].excluded.subtract(fileIDs) }
            else { overlay.slabs[i].members.subtract(fileIDs) }
        }
        for f in fileIDs { overlay.basePins[Self.plainPath(f)] = nil }   // a slab move clears any base pin → one island per file
        if !basesMode { basesMode = true }
        overlayChanged()
    }
    /// Strip a `file:` NodeID prefix to the plain repo path (the key `keyByFile` / `basePins` use). Idempotent.
    nonisolated static func plainPath(_ id: String) -> String { NodeID.plainPath(id) }   // one decode impl — see NodeID
    /// RTS "move to island": drop files (`file:`-prefixed ids) onto island `key`. A custom SLAB records them as
    /// manual members; a default BASE records a per-file pin. Either way a file ends up on exactly ONE island
    /// (the other override is cleared). The drag-and-drop drop commit. No-op for an empty set.
    func moveFilesToIsland(_ key: String, _ fileIDs: Set<String>) {
        guard !fileIDs.isEmpty else { return }
        if key.isSlabKey { assignToSlab(key, fileIDs) } else { pinFilesToBase(key, fileIDs) }
    }
    /// Pin files (`file:`-prefixed ids) onto a default BASE, overriding their auto-cluster, and drop them from
    /// every slab's manual members (one island per file). Overlay-only → bumps sceneVersion, not analysis.
    func pinFilesToBase(_ baseKey: String, _ fileIDs: Set<String>) {
        guard !fileIDs.isEmpty else { return }
        for f in fileIDs { overlay.basePins[Self.plainPath(f)] = baseKey }
        for i in overlay.slabs.indices { overlay.slabs[i].members.subtract(fileIDs) }
        if !basesMode { basesMode = true }
        overlayChanged()
    }
    /// Move the current SELECTION onto an island (slab or base) — the drag-drop / context-menu commit. Skips
    /// files already on `key` (so a drop on their own island is a no-op, not a needless pin + rebuild). Count moved.
    @discardableResult
    func moveSelectionToIsland(_ key: String) -> Int {
        let eff = effectivePartition.keyByFile
        let files = selectionFileIDs().filter { eff[Self.plainPath($0)] != key }
        guard !files.isEmpty else { return 0 }
        moveFilesToIsland(key, files)
        boardRenderProxy?.flashIsland(key)   // GREEN pulse on the destination island — "the files landed here"
        return files.count
    }
    /// Display name for an island key — a user slab's name, a base's (user-renamed, else directory) name,
    /// or the key as a last resort.
    func islandDisplayName(_ key: String) -> String {
        if let cid = BlueprintProjection.containerID(ofKey: key), let c = blueprint?.container(cid) { return c.name }
        if key.isSlabKey { return overlay.slabs.first(where: { $0.id == key })?.name ?? key }
        if let renamed = overlay.baseNames[key], !renamed.isEmpty { return renamed }
        return basePartition.bases.first(where: { $0.id == key })?.name ?? key
    }
    /// Where a FILE (plain repo path) lives right now: its island key + display name, and whether that
    /// placement is a user OVERRIDE (a base pin, or claimed by a user slab) vs its auto-cluster. nil off
    /// bases mode / for an unknown path. Drives the Selection rows' "island · pin" badge.
    func fileIsland(_ path: String) -> (key: String, name: String, overridden: Bool)? {
        guard basesMode, let key = effectivePartition.keyByFile[path] else { return nil }
        return (key, islandDisplayName(key), key.isSlabKey || overlay.basePins[path] != nil)
    }
    /// Whether a board pick belongs to the current selection — compared via the CANONICAL id (`NodeID.of`),
    /// the SAME vocabulary the marquee (`idsInScreenRect`), `setSelection`, and `selection` all use. NOTE:
    /// `HoverTarget.hoverID` is a DIFFERENT, legacy form (it drops the `fn:` prefix for functions), so it must
    /// not be used for selection identity — doing so silently broke the drag-arm on function glyphs.
    func isSelectedTarget(_ target: HoverTarget) -> Bool { selection.contains(NodeID.of(target)) }
    /// Whether a press lands on a SELECTED FILE glyph — the only thing a file-drag arms on. NEVER a function
    /// (no function moves yet — that's a later feature) and never the bare plate (a plate press relocates the
    /// island). `pressIntent` gates the actual drag behind MOVE-FILES mode; this just answers "is a selected
    /// file under the cursor". Bases-mode only.
    func pickArmsFileDrag(_ target: HoverTarget) -> Bool {
        guard basesMode, !selection.isEmpty else { return false }
        if case .file = target { return isSelectedTarget(target) }        // files only — functions/plates never drag
        return false
    }
    /// The selected FILE ids a press may grab with the forgiving near-miss test (a tiny selected glyph on
    /// a huge plate is nearly impossible to hit exactly). Empty off bases mode — the drag never arms there.
    func fileDragGrabIDs() -> Set<String> {
        guard basesMode else { return [] }
        return selection.filter { $0.hasPrefix("file:") }
    }
    /// Whether the current selection is exactly island `key`'s whole (non-empty) file set — the state an
    /// island CLICK leaves behind. A plate press then means "move the ISLAND", not "drag all its files".
    func selectionCoversIsland(_ key: String) -> Bool {
        let sel = selectionFileIDs()
        guard !sel.isEmpty else { return false }
        let island = Set(effectivePartition.keyByFile.compactMap { $0.value == key ? NodeID.file($0.key) : nil })
        return !island.isEmpty && sel == island
    }
    /// The ISLAND id whose octagon plate a pick lands on — a user SLAB or an auto-BASE (e.g. "public"). Both are
    /// relocatable by dragging their plate (RTS "grab the island and move it"): a slab moves its free-zone
    /// centre, a base nudges plateOffsets — both carry the island's file glyphs. nil if the pick isn't an island
    /// plate; distinct from dragging a file GLYPH (which moves files between islands).
    func islandPlateUnder(_ target: HoverTarget?) -> String? {
        guard basesMode, let target else { return nil }
        let id: String
        switch target {
        case .base(let bid):                     id = bid
        case .cluster(let island, _, _, _, _, _): id = island   // dragging a Super-Shape building grabs its host island slab!
        default:                                 return nil
        }
        if let cid = BlueprintProjection.containerID(ofKey: id), blueprint?.container(cid) != nil { return id }
        if id.isSlabKey { return overlay.slabs.contains(where: { $0.id == id }) ? id : nil }   // a user slab
        if worldAtlasForBuild.byID[id] != nil { return id }                                    // O(1) streamed atlas hit
        return basePartition.bases.contains(where: { $0.id == id }) ? id : nil                 // an auto-base island
    }
    /// The island key a pick lands on (a base id or a slab id), for the drag-drop drop target. nil for non-island
    /// picks (sky channel / underground package) or outside bases mode → the drop is cancelled.
    func islandKey(forPick target: HoverTarget?) -> String? {
        guard basesMode, let target else { return nil }
        switch target {
        case .base(let id):     return id                                    // an island slab (base OR user slab)
        case .file(let p):      return effectivePartition.keyByFile[p]        // the island that file sits on
        case .function(let f):  return effectivePartition.keyByFile[f.filePath]
        case .cluster(let island, _, _, _, _, _): return island
        case .district(let island, _, _): return island                       // a piece / neighbourhood of an island
        case .package, .channel: return nil
        }
    }
    /// The files implied by the current selection — file ids kept as-is, and a function (or any node) mapped
    /// up its parent chain to the FILE it lives in (slabs are file-granular). Drives "move selection to slab".
    func selectionFileIDs() -> Set<String> {
        let g = codeGraph
        var out = Set<String>()
        for id in selection {
            var cur: String? = id, hops = 0
            while let c = cur, hops < 8 {            // walk file ← function ← … (capped against cycles)
                if c.hasPrefix("file:") { out.insert(c); break }
                cur = g.node(c)?.parent; hops += 1
            }
        }
        return out
    }
    /// Move the current selection (files + functions) onto a slab by hand. Returns the count moved.
    @discardableResult
    func assignSelectionToSlab(_ id: String) -> Int {
        let files = selectionFileIDs()
        guard !files.isEmpty else { return 0 }
        assignToSlab(id, files)
        return files.count
    }
    /// Whether the current selection holds at least one file with an island OVERRIDE — on a user slab (manual
    /// member OR rule match) or pinned to a base. Drives the "Send to auto-base" context item's visibility.
    var selectionHasIslandOverride: Bool {
        let eff = effectivePartition.keyByFile
        return selectionFileIDs().contains { f in
            let plain = Self.plainPath(f)
            return (eff[plain]?.isSlabKey ?? false) || overlay.basePins[plain] != nil
        }
    }
    /// Undo the island override on the selected files so each reverts to its AUTO-cluster: drop it off whatever
    /// slab currently holds it (and EXCLUDE it so the slab's rule can't immediately re-claim it) and clear any
    /// base pin. The inverse of move-to-island. Batched into one overlay change. Returns the count reverted.
    @discardableResult
    func sendSelectionToAutoBase() -> Int { sendToAutoBase(selectionFileIDs()) }
    /// The explicit-files form (the MCP `send_to_auto_base` tool passes ids directly; the GUI passes the
    /// selection via the wrapper above).
    @discardableResult func sendToAutoBase(_ fileIDs: Set<String>) -> Int {
        let eff = effectivePartition.keyByFile
        var bySlab: [String: Set<String>] = [:]   // slab id → file: ids currently on it
        var reverted = Set<String>()              // plain paths actually overridden
        for f in fileIDs {
            let plain = Self.plainPath(f)
            if let cur = eff[plain], cur.isSlabKey { bySlab[cur, default: []].insert(f); reverted.insert(plain) }
            if overlay.basePins[plain] != nil { reverted.insert(plain) }
        }
        guard !reverted.isEmpty else { return 0 }
        for plain in reverted { overlay.basePins[plain] = nil }                     // clear base pins
        for (slabID, fids) in bySlab {                                              // drop off the slab + exclude (rule can't re-claim)
            guard let i = overlay.slabs.firstIndex(where: { $0.id == slabID }) else { continue }
            overlay.slabs[i].members.subtract(fids); overlay.slabs[i].excluded.formUnion(fids)
        }
        overlayChanged()
        flashInfo("Sent \(reverted.count) file\(reverted.count == 1 ? "" : "s") back to auto-base")
        return reverted.count
    }
    /// Kick files off a slab — they return to the next claiming slab or their auto-base.
    func unassignFromSlab(_ id: String, _ fileIDs: Set<String>) {
        mutateSlab(id) { $0.members.subtract(fileIDs); $0.excluded.formUnion(fileIDs) }
    }
    private func mutateSlab(_ id: String, _ body: (inout Slab) -> Void) {
        guard let i = overlay.slabs.firstIndex(where: { $0.id == id }) else { return }
        let before = overlay.slabs[i]
        body(&overlay.slabs[i])
        guard overlay.slabs[i] != before else { return }   // skip no-op writes — a ColorPicker/Picker can fire its set during a view update; publishing then is the "changes from within view updates" warning
        overlayChanged()
    }

    /// A group resolved for rendering: its concrete member NodeIDs + a color (from its hex, or a stable
    /// default derived from the id). Cached per sceneVersion (which bumps on any overlay change).
    struct ResolvedGroup: Equatable { let id: String; let memberIDs: Set<String>; let color: SIMD3<Float> }
    private var resolvedGroupsMemo = Memoized<[ResolvedGroup]>()
    func resolvedGroups() -> [ResolvedGroup] {
        resolvedGroupsMemo.value(at: sceneVersion) {
            overlay.groups.map { g in
                ResolvedGroup(id: g.id, memberIDs: groupMembers(g.id), color: Self.groupColor(g.colorHex, g.id))
            }
        }
    }
    /// File-path → XZ rearrange offset, combining each group's whole-group translation `(dx,dz)` with its
    /// per-member `scatter` (a spread-about-centroid push, so a dense cluster fans out). Functions map to
    /// their file; a file in several offset groups takes the last.
    /// What every file's offset (and height) actually depends on. Keyed on this — not `sceneVersion`, which bumps on
    /// every look change (focus, collapse, colour) — so a 500k-file board doesn't re-walk every file on each of them.
    private struct FileOffsetsKey: Equatable {
        let mode: ModeOffsetsKey
        let groups: [BoardGroup]
        let plateOffsets: [String: SIMD3<Float>]
        let partition: PartitionKey
    }
    private var fileOffsetsKey: FileOffsetsKey {
        FileOffsetsKey(mode: modeOffsetsKey, groups: overlay.groups, plateOffsets: overlay.plateOffsets,
                       partition: assignmentKey)
    }
    private var memberOffsetsMemo = KeyedMemo<FileOffsetsKey, [String: SIMD2<Float>]>()

    /// What the layout MODE's offsets depend on: the file list (`layoutInputs`), which mode is on, and — for
    /// islands — the user's slabs, base pins and slab zones that re-home files. Nothing else: a selection, a
    /// collapse / expand, a colour or a camera move changes none of it.
    private struct ModeOffsetsKey: Equatable {
        let inputs: LayoutInputs
        let opened: Set<String>   // a federation's opened folders (its islands), else empty
        let analysis: Int   // `analysisVersion` where the offsets read analysis (see `modeOffsets`), else 0
        let galaxy: Bool, bases: Bool, plates: Bool
        let slabs: [Slab]
        let basePins: [String: String]
        let slabZones: [String: SlabZone]
    }
    private var modeOffsetsMemo = KeyedMemo<ModeOffsetsKey, [String: SIMD2<Float>]?>()
    /// The galaxy / island / plate offsets, memoized on `ModeOffsetsKey` rather than recomputed per scene change:
    /// re-packing every file was 459 ms of main-actor work per scene change on a 506,894-file checkout, for a
    /// result that only changes when the file list, the mode, or the user's slabs/pins change.
    private var modeOffsetsKey: ModeOffsetsKey {
        // The analysis feeds the offsets only through: the galaxy placement (functions + I/O refs), coupling-aware
        // islands (`cluster` over the graph — a federation's structural islands do not read it), and slab RULES
        // (matched against the graph). Elsewhere a new analysis leaves every offset where it was.
        let activeSlabs = basesMode
            ? (isPureCodeMode ? overlay.slabs.filter { $0.blueprintNode == nil } : overlay.slabs)
            : []
        let readsAnalysis = galaxyMode || (basesMode && (!usesStructuralPartition
            || activeSlabs.contains { $0.enabled && !($0.rule?.isEmpty ?? true) }))
        return ModeOffsetsKey(inputs: layoutInputs, opened: usesStructuralPartition ? openedFolders : [],
                              analysis: readsAnalysis ? analysisVersion : 0,
                              galaxy: galaxyMode, bases: basesMode, plates: platesEnabled,
                              slabs: activeSlabs, basePins: basesMode ? overlay.basePins : [:],
                              slabZones: basesMode ? slabZonesForBuild : [:])
    }
    private var modeOffsets: [String: SIMD2<Float>]? {
        modeOffsetsMemo.value(for: modeOffsetsKey) {
            let treeCenters = globalTreemap?.centers   // computed once per file list, not per scene change
            return galaxyMode
                ? BoardLayout.galaxyFileOffsets(repo: displayRepo, functionsByFile: functionsByFile, externalRefs: externalRefs, centers: treeCenters)
                : basesMode
                    ? BoardLayout.baseFileOffsets(repo: displayRepo, baseByFile: effectivePartition.keyByFile, slabZones: slabZonesForBuild, centers: treeCenters)   // EFFECTIVE: slab files pack into the slab's free zone (centre/radius), auto-bases cluster by content
                    : (platesEnabled ? BoardLayout.plateFileOffsets(repo: displayRepo, centers: treeCenters) : nil)
        }
    }
    // The per-file layout of an aggregated huge repo (Show all on Chromium: 506,924 files). Opening an island needs every
    // file's place — the repo-wide treemap and the island offsets — and computed on the main actor, inside SwiftUI's
    // body, that was a ~1.2 s freeze on the first open (sampled live: GlobalTreemap.init 0.5 s + baseFileOffsets
    // 0.43 s). It is computed OFF the main actor instead, as soon as the board is aggregated; an island opened before
    // it lands opens the moment it does. Ordinary repos never wait: their layout comes with the load.
    private var perFileLayoutWarmKey: ModeOffsetsKey?
    private var perFileLayoutWarmTask: Task<Void, Never>?
    /// Whether islands can open without the main actor laying out the whole repo.
    /// Above this many files the per-file layout is made off the main actor (it costs ~1.8 µs a file: 0.93 s on Show all
    /// Chromium, ~0.18 s here); below it an island opens synchronously, as it always did.
    nonisolated static let asyncLayoutAboveFiles = 100_000
    var perFileLayoutReady: Bool {
        guard basesMode, !galaxyMode, (displayRepo?.files.count ?? 0) > Self.asyncLayoutAboveFiles else { return true }
        if modeOffsetsMemo.peek(modeOffsetsKey) != nil, globalTreemapMemo.peek(layoutInputs) != nil { return true }
        warmPerFileLayout()
        return false
    }
    /// Starts (once per layout) the off-main computation of the treemap and the island offsets.
    func warmPerFileLayout() {
        guard basesMode, !galaxyMode, let repo = displayRepo else { return }
        let key = modeOffsetsKey
        guard perFileLayoutWarmKey != key else { return }   // this layout is already being made
        perFileLayoutWarmTask?.cancel()
        perFileLayoutWarmKey = key
        let inputs = layoutInputs, byFile = effectivePartition.keyByFile, zones = slabZonesForBuild
        let haveTree = globalTreemapMemo.peek(inputs).flatMap { $0 }
        perFileLayoutWarmTask = Task.detached(priority: .userInitiated) { [weak self] in
            let model = self   // captured once as a `let` (Swift 6: no captured var in concurrent code)
            let tree = haveTree ?? GlobalTreemap(repo: repo)
            if Task.isCancelled { return }
            let offsets = BoardLayout.baseFileOffsets(repo: repo, baseByFile: byFile, slabZones: zones, centers: tree.centers)
            if Task.isCancelled { return }
            await MainActor.run {
                guard let m = model, let k = m.perFileLayoutWarmKey else { return }
                m.perFileLayoutWarmKey = nil
                guard m.modeOffsetsKey == k, m.layoutInputs == inputs else { m.warmPerFileLayout(); return }   // moved on: warm the new one
                m.globalTreemapMemo.seed(inputs, tree)
                m.modeOffsetsMemo.seed(k, offsets)
                // The islands waiting to open, open — in Detailed, the whole city that was waiting for its places.
                if !m.expandedBases.isEmpty || !m.autoAggregating { m.sceneVersion += 1 }
            }
        }
    }

    func memberFileOffsets() -> [String: SIMD2<Float>] {
        // Memoize by sceneVersion (offsets only change when the overlay bumps it) — `ContentView.body`
        // re-runs on many unrelated @Published changes, and the scatter path rebuilds the whole treemap.
        memberOffsetsMemo.value(for: fileOffsetsKey) {
            var groupOffs: [String: SIMD2<Float>] = [:]
            // Scatter needs each member's base (un-offset) treemap centre; compute once iff any group scatters.
            let centers: [String: SIMD2<Float>] = overlay.groups.contains { $0.scatter != 0 }
                ? (globalTreemap?.centers ?? [:]) : [:]
            for g in overlay.groups where g.dx != 0 || g.dz != 0 || g.scatter != 0 {
                let translate = SIMD2<Float>(g.dx, g.dz)
                let files = Set(groupMembers(g.id).compactMap { Self.fileOfNode($0) })
                guard g.scatter != 0 else {                       // rigid move only
                    for f in files { groupOffs[f] = translate }
                    continue
                }
                let pts = files.compactMap { centers[$0] }        // base centres of members we can place
                guard !pts.isEmpty else { for f in files { groupOffs[f] = translate }; continue }
                var cx: Float = 0, cz: Float = 0
                for p in pts { cx += p.x; cz += p.y }
                let centroid = SIMD2<Float>(cx / Float(pts.count), cz / Float(pts.count))
                for f in files {
                    // push each member radially out from the centroid by scatter× its distance (centroid fixed).
                    groupOffs[f] = translate + (centers[f].map { ($0 - centroid) * g.scatter } ?? .zero)
                }
            }
            // Spatial layout modes (galaxy wins over grid plates): relocate every file into its module's plate;
            // composes additively with the group nudges above (same sum, group + mode, as always). Layout-only —
            // boxes / links / picks / highlights / walkers all follow the offset, no renderer change. The mode's
            // offsets are the memoized dictionary itself, copied only if a nudge below touches it.
            var offs = modeOffsets ?? [:]
            for (f, g) in groupOffs { offs[f] = offs[f].map { g + $0 } ?? g }
            // Manual per-plate moves (user drag / move_plate) layered on top of the auto layout. The plate KEY
            // is the base/slab id in archipelago mode (so move_plate repositions a base OR a user slab island),
            // else the top-level module (plates/galaxy).
            // Only the moved plates' files are visited (`filesByPlate`): walking all 507k of Chromium's on every move
            // was 130 ms of main actor, twice (here and the elevations) — the brutal pass, 2026-12-09. Same sums.
            if (galaxyMode || platesEnabled || basesMode), !overlay.plateOffsets.isEmpty {
                let byPlate = filesByPlate()
                for (key, po) in overlay.plateOffsets.sorted(by: { $0.key < $1.key }) {
                    for path in byPlate[key] ?? [] { offs[path, default: .zero] += SIMD2<Float>(po.x, po.z) }
                }
            }
            return offs
        }
    }

    private var elevationMemo = KeyedMemo<FileOffsetsKey, [String: Float]>()

    /// Every shown file under the key its plate is moved by (`overlay.plateOffsets`): its island in island mode, else its
    /// top-level module — the same key the per-file walk used. Built once per file list and partition, so a move visits
    /// only the moved plate's files.
    private func filesByPlate() -> [String: [String]] {
        // Keyed exactly as `effectivePartition` is memoized (code mode: no blueprint slabs; otherwise with them).
        let partition = basesMode ? assignmentKey : nil
        return filesByPlateMemo.value(for: FilesByPlateKey(inputs: layoutInputs, partition: partition)) {
            guard let dr = displayRepo else { return [:] }
            let eff = basesMode ? effectivePartition.keyByFile : [:]
            var out: [String: [String]] = [:]
            for f in dr.files { out[eff[f.path] ?? ParadigmClassifier.module(of: f.path), default: []].append(f.path) }
            return out
        }
    }
    private struct FilesByPlateKey: Equatable { let inputs: LayoutInputs; let partition: PartitionKey? }
    private var filesByPlateMemo = KeyedMemo<FilesByPlateKey, [String: [String]]>()
    /// File-path → Y lift so the per-module plates float in 3D (galaxy = by volatility band, pure/stable
    /// core grounded and I/O edge high; grid plates = terraced by index). Read alongside memberFileOffsets
    /// and fed to BoardScene. Layout-only, memoized by sceneVersion; empty unless plates/galaxy is on.
    func memberFileElevations() -> [String: Float] {
        // Fast aggregated / streamed path uses `plateElevationsForBuild` (O(moved plates)) instead of scanning 500k files.
        if isAllCodeIslandsCollapsed { return [:] }
        return elevationMemo.value(for: fileOffsetsKey) {
            var elev: [String: Float] = [:]
            // Island mode (C2, QA2-07): each island — base or slab — at its own height; its plate rises with its files
            // (BoardScene takes a plate's height from its files). No island rose here before.
            if basesMode {
                guard !overlay.plateOffsets.isEmpty else { return elev }
                let byPlate = filesByPlate()   // only the raised plates' files (see memberFileOffsets)
                for (key, po) in overlay.plateOffsets where po.y != 0 {
                    for path in byPlate[key] ?? [] { elev[path] = po.y }
                }
                return elev
            }
            if let dr = displayRepo, dr.files.count > 1, galaxyMode || platesEnabled {
                var byModule: [String: [FileEntry]] = [:]
                for f in dr.files {
                    let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
                    byModule[top, default: []].append(f)
                }
                if byModule.count > 1 {
                    let modules = byModule.keys.sorted()
                    if galaxyMode {
                        // Same smooth-spiral placement as the XZ offsets → elevation rises continuously with rank.
                        let placement = Self.galaxyPlacement(repo: dr, functionsByFile: functionsByFile, externalRefs: externalRefs)
                        for (mod, files) in byModule {
                            let e = placement[mod]?.elevation ?? 0
                            for f in files { elev[f.path] = e }
                        }
                    } else {                                   // grid plates: terraced by index
                        for (i, mod) in modules.enumerated() {
                            let e = Float(i % 3) * 5
                            for f in byModule[mod]! { elev[f.path] = e }
                        }
                    }
                }
                // Manual per-plate elevation nudges (move_plate / drag).
                if !overlay.plateOffsets.isEmpty {
                    for f in dr.files {
                        if let po = overlay.plateOffsets[ParadigmClassifier.module(of: f.path)], po.y != 0 {
                            elev[f.path, default: 0] += po.y
                        }
                    }
                }
            }
            return elev
        }
    }
    // Board-layout math now lives in the pure `BoardLayout` namespace (Core/BoardLayout.swift). These thin
    // `nonisolated static` forwarders keep the existing `AppModel.xxx` surface byte-identical — the tests
    // (PlateLayoutTests / BoardSceneTests / RenderSnapshotTests / PlateControlTests) and the internal
    // `Self.xxx` callers (memberFileOffsets / memberFileElevations / resolvedGroups / applyOnionLayout)
    // compile and behave exactly as before. (Optional later cleanup: repoint callers to `BoardLayout.` and
    // drop these.)
    nonisolated static func treemapCenters(repo: RepoModel) -> [String: SIMD2<Float>] {
        BoardLayout.treemapCenters(repo: repo)
    }
    nonisolated static func plateFileOffsets(repo: RepoModel?) -> [String: SIMD2<Float>]? {
        BoardLayout.plateFileOffsets(repo: repo)
    }
    nonisolated static func galaxyPlacement(repo: RepoModel, functionsByFile: [String: [FunctionSymbol]],
                                            externalRefs: [ExternalRef]) -> [String: (center: SIMD2<Float>, side: Float, elevation: Float)] {
        BoardLayout.galaxyPlacement(repo: repo, functionsByFile: functionsByFile, externalRefs: externalRefs)
    }
    nonisolated static func galaxyFileOffsets(repo: RepoModel?, functionsByFile: [String: [FunctionSymbol]],
                                              externalRefs: [ExternalRef]) -> [String: SIMD2<Float>]? {
        BoardLayout.galaxyFileOffsets(repo: repo, functionsByFile: functionsByFile, externalRefs: externalRefs)
    }
    nonisolated static func fileOfNode(_ id: String) -> String? { BoardLayout.fileOfNode(id) }
    nonisolated static func groupColor(_ hex: String?, _ id: String) -> SIMD3<Float> { BoardLayout.groupColor(hex, id) }

    // MARK: notes (note-comments on code nodes) — persisted in the project's MetaRepo; never touch source

    /// The canonical NodeID of the primary focus (last-clicked node), for features keyed on canonical ids
    /// (notes now; grammar overrides later). Bridges the raw focus state to NodeID space.
    var focusedNodeID: String? {
        if let f = selectedFunction { return NodeID.function(f.id) }
        if let p = selectedPath { return NodeID.file(p) }
        if let id = selectedFocusID, id.hasPrefix("pkg:") || id.hasPrefix("ch:") { return id }
        return nil
    }

    /// Notes on one node (oldest first).
    func notes(for target: String) -> [Note] { notes.notes(for: target) }

    @discardableResult
    func addNote(target: String, body: String, author: String = "user") -> Note {
        let note = Note(target: target, body: body, author: author)
        notes.notes.append(note)
        notesChanged()
        return note
    }
    @discardableResult
    func updateNote(_ id: String, body: String) -> Bool {
        guard let i = notes.notes.firstIndex(where: { $0.id == id }) else { return false }
        notes.notes[i].body = body
        notes.notes[i].updatedAt = Date()
        notesChanged()
        return true
    }
    @discardableResult
    func deleteNote(_ id: String) -> Bool {
        let before = notes.notes.count
        notes.notes.removeAll { $0.id == id }
        guard notes.notes.count != before else { return false }
        notesChanged()
        return true
    }
    private func notesChanged() { projectStore.saveNotes(notes) }   // the @Published mutation already notified

    /// Puts the authored work back as it was (an assistant undoing its own change) — through the same save paths a
    /// person's edit takes, so the board, the files on disk and the committable copies all follow.
    func restoreAuthored(_ s: AuthoredState) {
        if overlay != s.overlay { overlay = s.overlay; overlayChanged() }
        if legend != s.legend { legend = s.legend; legendChanged() }
        if notes != s.notes { notes = s.notes; notesChanged() }
        if sprays != s.sprays { sprays = s.sprays; projectStore.saveSprays(sprays); scheduleRepoMarksSave() }
        if blueprint != s.blueprint { blueprint = s.blueprint }
    }

    // MARK: cycle diagnostic overlay

    /// Toggle the dependency-cycle overlay. When on, files in a call-graph cycle are outlined on the board;
    /// recomputed on each analysis change (sceneVersion didSet) so it tracks live edits.
    func setHighlightCycles(_ on: Bool) { highlightCycles = on; recomputeCycleHighlight() }
    private func recomputeCycleHighlight() {
        cycleFiles = highlightCycles ? Set(CycleDetection.fileCycles(callEdges: effectiveCallEdges).flatMap { $0 }) : []
    }

    /// Switch between function-level and file-level board granularity.
    /// The selection carries across the switch (QA-08: it used to be cleared — five chosen files gone on a view
    /// change the person didn't mean as "deselect"). Going to Files, a selected function becomes its file; going to
    /// Functions, files stay files (they're on that board too).
    func toggleViewMode() {
        viewMode = viewMode.toggled
        if viewMode == .function { noteUnreadLanguages() }   // say why some buildings won't turn into functions
        selection = Self.selection(selection, carriedTo: viewMode)
        if viewMode == .file, let fn = selectedFunction {   // the focused function isn't on the file board: focus its file
            selectedFunction = nil; selectedPath = fn.filePath; selectedFocusID = fn.filePath
        }
        sceneVersion += 1       // rebuild the board at the new granularity
    }
    /// What a selection becomes on the other board. Pure, so it's tested without a board.
    nonisolated static func selection(_ ids: Set<String>, carriedTo mode: ViewMode) -> Set<String> {
        guard mode == .file else { return ids }
        return Set(ids.map { id in NodeID.functionID(id) != nil ? (NodeID.fileOf(id).map(NodeID.file) ?? id) : id })
    }

    // MARK: selection (board click / marquee / MCP all funnel here)

    /// Apply a marquee box-select. A plain drag REPLACES the selection (the RTS default — drag empties the old
    /// and selects what the box covers); ⇧/⌘-drag ADDS. On replace, the primary focus is reset to a member (or
    /// cleared) so the editor + Move controls don't keep pointing at a now-deselected element. `ids` are the
    /// canonical NodeIDs the box covered (file/function glyphs — island plates are excluded upstream so the box
    /// never picks up an inert island key that glows but holds no files).
    func setMarqueeSelection(_ ids: Set<String>, additive: Bool) {
        if additive { selection.formUnion(ids); return }
        selection = ids
        selectedFunction = nil; selectedPath = nil; selectedFocusID = ids.first; activePlateModule = nil
    }

    /// Apply a board pick to the selection set + the primary focus (which drives the editor + link
    /// highlight). `additive` (shift/cmd-click) toggles membership; otherwise it replaces. Clicking empty
    /// space clears — unless additive.
    func selectPicked(_ target: HoverTarget?, additive: Bool) {
        guard let target else {
            if !additive {
                // The water leaves a focus — but on a stage it only deselects (`onStage`); a double-click on the water
                // steps out. Leaving always puts a dissected island back together (`leaveFocus`).
                if !onStage { leaveFocus() }
                selection = []; selectedFunction = nil; selectedPath = nil; selectedFocusID = nil; activePlateModule = nil
                moveMode = false; rotateMode = false; resizeMode = false   // clicking empty water cancels tool modes too — no stuck/invisible mode
            }
            return
        }
        // Clicking a whole base ISLAND (its bare octagon slab): focus it — pop the plate, glide the camera to
        // frame it, and select its member files (mirrors AppActions.focusBase). Distinct from per-element
        // selection below, so it returns early.
        if case .base(let id) = target {                        // a base OR a user slab island (same plate-key vocabulary)
            if additive {
                // ⇧/⌘ quietly ADDS the island's files — no camera yank, keep the primary focus
                selection.formUnion(effectivePartition.keyByFile.compactMap { $0.value == id ? NodeID.file($0.key) : nil })
            } else {
                focusIsland(id)                                  // plain click FOCUSES: the camera fits it — no mass selection (D4)
            }
            return
        }
        // A district of the dissected island: a click focuses it (⇧/⌘ adds its files, as an island's).
        if case .district(let island, let path, _) = target {
            if additive {
                let keyOf = effectivePartition.keyByFile
                selection.formUnion(((displayRepo ?? repo)?.files ?? []).compactMap {
                    $0.path.hasPrefix(path + "/") && keyOf[$0.path] == island ? NodeID.file($0.path) : nil
                })
            } else {
                focusDistrict(island: island, path: path)
            }
            return
        }
        // Arm the plate under this pick for a Move-drag (only while a plate/galaxy layout is showing).
        if platesEnabled || galaxyMode {
            switch target {
            case .file(let p):          activePlateModule = ParadigmClassifier.module(of: p)
            case .function(let f):      activePlateModule = ParadigmClassifier.module(of: f.filePath)
            case .package(let m, _, _): activePlateModule = m
            case .cluster(let island, _, _, _, _, _): activePlateModule = island
            case .channel, .base, .district: break
            }
        } else { activePlateModule = nil }
        let id = NodeID.of(target)
        if additive {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        // Primary focus (last-clicked) — the editor + link highlight use the existing raw keys.
        switch target {
        case .function(let f):       selectedPath = f.filePath; selectedFunction = f; selectedFocusID = f.id
        case .file(let p):           selectedPath = p; selectedFunction = nil; selectedFocusID = p
        case .package(let m, _, _):  selectedFocusID = "pkg:\(m)"
        case .channel(let c):        selectedFocusID = "ch:\(c.rawValue)"
        case .base(let id):          selectedFocusID = id     // unreachable (handled above); keeps the switch exhaustive
        case .cluster(let i, let p, _, _, _, _): selectedFocusID = NodeID.cluster(island: i, path: p)
        case .district(_, let p, _): selectedFocusID = NodeID.dir(p)   // unreachable (handled above)
        }
    }

    /// Focus a node in the Code panel (from the Selection tab / a double-click) — sets the editor target
    /// + switches to the Code tab, WITHOUT changing the selection set.
    func openNodeInCode(_ id: String) {
        if let raw = NodeID.functionID(id) {
            for fns in functionsByFile.values where !fns.isEmpty {
                if let f = fns.first(where: { $0.id == raw }) {
                    selectedFunction = f; selectedPath = f.filePath; selectedFocusID = f.id; rightTab = .code; return
                }
            }
        } else if let p = NodeID.filePath(id) {
            selectedPath = p; selectedFunction = nil; selectedFocusID = p; rightTab = .code
        }
    }
    /// Open a board pick in Code (double-click) — or, on a Semantic Cluster Super-Shape, ungroup/subdivide it in place.
    func openInCode(_ target: HoverTarget?) {
        guard let target else { return }
        if case .cluster(let island, let path, _, _, _, _) = target {
            ungroupCluster(path: path, island: island)
            return
        }
        selectPicked(target, additive: false)
        switch target { case .function, .file: rightTab = .code; default: break }
    }

    // MARK: editor file-switch (decision; SourceView owns the alert PRESENTATION)

    /// The user's answer when the Code editor is about to switch away from a file with unsaved edits.
    enum EditorUnsavedChoice { case save, discard, cancel }

    /// Repo-relative path of the file the Code editor should show — the current `selectedPath`, but only
    /// when it names a real file in the open repo (else nil → the editor closes). Pure model state, lifted
    /// out of SourceView so the switch decision below can be tested without a view.
    var editorFilePath: String? {
        guard let sel = selectedPath, let repo,
              repo.files.contains(where: { $0.path == sel }) else { return nil }
        return sel
    }

    /// Sync the Code editor's open document to the current selection, guarding unsaved edits to the file
    /// it's leaving. This is the DECISION the View used to make inline: nothing selected → close; already
    /// on it → no-op; dirty → ask (and save / discard / revert-the-selection per the answer); then load.
    /// The View passes `confirmUnsaved`, which presents the modal and returns the choice — called ONLY on
    /// the dirty-switch path, so a clean switch never blocks. Behaviour matches the old syncSelection.
    func syncEditor(confirmUnsaved: () -> EditorUnsavedChoice) {
        guard let sel = editorFilePath, let repo else {
            if document.path != nil { document.close() }
            return
        }
        if document.path == sel { return }
        if document.isDirty {
            switch confirmUnsaved() {
            case .save:    _ = document.save()
            case .discard: break
            case .cancel:  selectedPath = document.path; return   // revert the selection
            }
        }
        // History time-travel: read the file from the EXTRACTED commit tree (contentRoot), not the
        // live working tree, and mark the document read-only so a save can't target either tree.
        if let root = contentRoot {
            document.load(path: sel, root: root, readOnly: true)
        } else {
            document.load(path: sel, root: repo.root)
        }
    }

    /// Show the folder chooser and load the picked repository.
    func promptAndLoad() {
        guard confirmDiscardEditorForSessionChange() else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let root = promptForRepoRoot() { load(root: root) }
    }

    /// Capture the 3D board to a high-res PNG and save it where the user picks (File ▸ Export Board
    /// Image…, ⇧⌘E) — the same render the MCP `capture_scene` tool produces. Friendly no-op when the
    /// board hasn't rendered yet.
    func exportBoardImage() {
        guard let png = boardRenderProxy?.snapshotPNG(width: 2560, height: 1600) else {
            let a = NSAlert()
            a.messageText = "Nothing to export"
            a.informativeText = repo == nil ? "Open a repository first." : "The board isn't ready yet — try again in a moment."
            a.runModal(); return
        }
        let name = (repo?.root as NSString?)?.lastPathComponent ?? "verbinal"
        let panel = NSSavePanel()
        panel.title = "Export Board Image"
        panel.nameFieldStringValue = "\(name)-board.png"
        panel.allowedContentTypes = [.png]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try png.write(to: url, options: .atomic) }
        catch {
            let a = NSAlert(); a.messageText = "Couldn't save image"; a.informativeText = error.localizedDescription; a.runModal()
        }
    }

    private func lastSavedRoot() -> String? {
        guard let p = self.defaults.string(forKey: lastRepoKey) else { return nil }
        // SANDBOX ORDER MATTERS: hold the persisted security-scoped bookmark BEFORE the git
        // re-verification below — `gitToplevel` shells to git against the raw path, which the sandbox
        // denies until the scope is active, so the last repo silently never reopened on relaunch.
        // (`load(root:)` re-holds the same scope afterwards; holding here first is idempotent.)
        holdRepoScope(p)
        // Walk-mode roots (plain folders / no-CLT Macs) have no git toplevel — reopen the saved
        // directory itself when it still exists.
        if let top = RepoLoader.gitToplevel(of: p) { return top }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue ? p : nil
    }

    /// `contentRoot` non-nil = read file contents from an extracted commit tree (History time-travel);
    /// `watch` false in that mode (you're viewing the past). Default = a normal live load of the working tree.
    /// `internal` (not private) so HistoryController.viewRepoAtCommit can reconstruct the board through it.
    func setRepo(_ r: RepoModel, contentRoot: String? = nil, watch: Bool = true, seed: LayoutSeed? = nil) {
        self.contentRoot = contentRoot
        cancelPendingRename()   // a stale preview must not survive into a different repo/commit view
        buildProgress = BuildProgress(phase: .analyzing, done: 0, total: r.files.count)
        animateNextReveal = true   // a real load animates the assemble-in (watch updates won't)
        skeleton = nil   // the real board replaces the Tier 0 preview
        leaveAllIslands()   // entered islands belong to the repo being replaced
        if repo?.root != r.root { openedFolders = []; ungroupedClusters = []; analyzedClusterPrefixes = []; analyzedIslands = []; for t in islandAnalysisTasks.values { t.cancel() }; islandAnalysisTasks = [:]; islandsBeingRead = []; streamingSelection = nil; islandClusterCache.removeAll(); islandClusterCachePartition = nil; clusterAnalysisTask?.cancel() }   // opened folders & clusters are per repo
        repo = r
        tree = seed.flatMap { $0.files == r.files ? $0.tree : nil } ?? FileTree.buildForUI(from: r.files)
        selectedPath = nil
        selectedFunction = nil
        selectedFocusID = nil
        functionsByFile = [:]
        importsByFile = [:]
        callEdges = []
        externalRefs = []
        contentsByFile = [:]
        // Activate (or create) this repo's project, then load its authored state — overlay / legend /
        // sprays live in the project now (migrated once from the legacy per-repo UserDefaults keys).
        projectStore.activate(repoRoot: r.root, name: (r.root as NSString).lastPathComponent)
        loadAuthoredState(files: r.files)
        lastSeedAdopted = seed.map { adoptLayoutSeed($0, for: r) } ?? false   // the load task's off-main layout — only on an exact match
        if watch { history.loadCommits(root: r.root) }   // refresh the timeline on a live load
        Task { await GitMeta.shared.invalidate() }        // new repo → drop stale hover last-commit cache
        sceneVersion += 1
        self.defaults.set(r.root, forKey: lastRepoKey)
        analysisTask?.cancel()   // supersede any in-flight analysis (even of the same root)
        loadGen += 1
        analyze(r, gen: loadGen, contentRoot: contentRoot, holdBoard: true)
        if watch { startWatching() } else { stopWatching() }
    }

    /// `holdBoard`: a load's analysis — the board waits for it and is drawn once (a watcher's reload keeps the board).
    private func analyze(_ r: RepoModel, gen: Int, contentRoot: String? = nil, holdBoard: Bool = false) {
        let readRoot = contentRoot ?? r.root   // History time-travel reads contents from the extracted tree
        let live = (contentRoot == nil)        // only a live working-tree load reads/writes the snapshot cache
        let freshOnly = forceFreshAnalysis; forceFreshAnalysis = false   // reanalyze() one-shot: skip the warm cache
        let callGraphLimit = callGraphFileLimit   // read on the main actor — the detached run must not touch the model
        // This project's store; a first open has none yet (its project was made by `setRepo`): opened in the task.
        let openStore = currentAnalysisStore()
        let storeProject = live ? projectStore.current?.id : nil
        let storeURL = openStore == nil ? storeProject.flatMap { projectStore.fileStore.analysisStoreURL(project: $0) } : nil
        // A federation's import links are resolved in the background too (2.4 s on Chromium): against the
        // structural partition the board already has (a PEEK — never computed here), installed only if the file
        // list is still the one they were resolved for (`seedFederationLinks`).
        let linkKey = federationKey
        let federation = usesStructuralPartition
        // M5 16 GB RAM budget: on federations (> 60k files, e.g. 507k-file Chromium), in either render mode (drawing every
        // file needs only the listing and sizes), skip eager whole-repo parsing at startup (which would parse 3M+ functions and spike RAM
        // by 2–5 GB). Files and functions are analyzed lazily on demand the moment the user ungroups a leaf cluster
        // or an island is entered (`analyzeIslandOnDemand`), or the user explicitly triggers Reanalyze.
        if federation, !freshOnly {
            buildProgress = nil
            if live { clearLandedBlueprintBuilding() }
            return   // nothing analysed at the open: the board draws straight away (islands are read when opened)
        }
        if holdBoard { boardWaitsForLoad = gen }
        let islands = federation ? federationPartitionMemo.peek(linkKey) : nil
        let linkExcluded = overlay.excludedDirs, linkIncluded = overlay.includedDirs, linkOpened = openedFolders
        /// Off the main actor: the links for `imports`, over the cached islands — or, when none are cached (a load
        /// whose seed was not adopted), ones computed here from the same inputs. nil if superseded.
        @Sendable func federationLinks(_ imports: [String: [ImportSpec]]) -> FederationLinks? {
            guard federation, !Task.isCancelled else { return nil }
            let s = islands ?? {
                let a = Self.analysisRepo(of: r, excludedDirs: linkExcluded, includedDirs: linkIncluded)
                let plain = BaseClustering.structural(files: a.files.map { (path: $0.path, weight: $0.loc) })
                return BaseClustering.openFolders(plain, opened: linkOpened, weight: Self.locByPath(a))
            }()
            return Task.isCancelled ? nil : FederationLinks.resolve(imports: imports, structural: s)
        }
        // The heavy computation (parse loop, masked build, call graph, I/O scan, warm-snapshot fast path,
        // snapshot read/write) now lives in the non-@MainActor `Analyzer`, returning a value. This model
        // keeps the supersede gate (`loadGen`), the @Published maps, and the @MainActor commit. The
        // progress-bar hops and the warm path's instant paint stay byte-equivalent: `Analyzer.run` fires
        // these AppModel closures at exactly the points they ran before, so every objectWillChange /
        // sceneVersion trigger and the off-main → @MainActor ordering are unchanged.
        analysisTask = Task.detached(priority: .userInitiated) {
            let analysisStore = openStore ?? storeURL.flatMap(AnalysisStore.init(url:))
            if openStore == nil, let analysisStore {
                await MainActor.run { if self.projectStore.current?.id == storeProject { self.analysisStore = analysisStore; self.analysisStoreProject = storeProject } }
            }
            let outcome = await Analyzer.run(
                repo: r, readRoot: readRoot, live: live, freshOnly: freshOnly, analysisStore: analysisStore,
                maxCallGraphFiles: callGraphLimit,
                progress: { p in
                    await MainActor.run { if gen == self.loadGen { self.buildProgress = p } }
                })
            switch outcome {
            case .cancelled:   // a newer load superseded this analysis mid-flight — commit nothing (and never leave a board waiting)
                await MainActor.run { if self.boardWaitsForLoad == gen { self.boardWaitsForLoad = nil; self.sceneVersion += 1 } }
                return
            case .full(let result):
                let links = federationLinks(result.importsByFile)
                await MainActor.run {
                    guard gen == self.loadGen else { return }   // a newer load (even same root) superseded this
                    self.functionsByFile = result.functionsByFile
                    self.importsByFile = result.importsByFile
                    self.callEdges = result.callEdges
                    self.externalRefs = result.externalRefs
                    if let links { self.seedFederationLinks(links, resolvedFor: linkKey) }
                    self.callsByFile = result.callsByFile   // the call graph re-links from these on a change: no source re-read
                    self.contentsByFile = [:]
                    self.lastAnalysisCounts = (kept: result.kept, read: result.read)
                    if self.boardWaitsForLoad == gen { self.boardWaitsForLoad = nil }   // ready: drawn once, now
                    self.sceneVersion += 1
                    if live { self.clearLandedBlueprintBuilding() }
                    self.hideBuildProgress(gen: gen)   // scene composes → board assembles in (held to a min-visible floor)
                }
            }
        }
    }

    // MARK: - Live incremental update (file watcher)

    /// Apply a debounced batch of on-disk changes to the scene. Re-parses ONLY the changed files and
    /// patches the maps + call graph from the in-memory cache (no disk re-read of unchanged files); a
    /// large burst or a structural change (branch switch / ignore edit) falls back to a full reload.
    /// Runs off-main and supersedes any in-flight load/apply via `loadGen`. No reveal-replay.
    func applyRepoChanges(_ changed: Set<String>, structural: Bool) {
        guard let r = repo else { return }
        var changed = changed
        // The in-repo metadata lives INSIDE the watched tree: route its changes to the overlay/marks
        // pipelines (echo-guarded), and drop the paths from the file batch — they're metadata, not code,
        // and a dot-dir top-level so they could never appear on the board anyway.
        if changed.contains(RepoOverlayStore.relPath) || changed.contains(RepoOverlayStore.dirName) {
            repoOverlayFileChanged()
        }
        if changed.contains(RepoOverlayStore.marksRelPath) || changed.contains(RepoOverlayStore.dirName) {
            repoMarksFileChanged()
        }
        if changed.contains(where: { $0.hasPrefix(ShapeCatalog.projectFolder) }) { reloadShapeCatalog() }
        if changed.contains(BlueprintStore.path) || changed.contains(RepoOverlayStore.dirName)
            || changed.contains(where: { $0.hasPrefix(ShapeCatalog.projectFolder) }) {
            loadBlueprintFromRepo(announce: true)   // a teammate's pull, an editor: adopted; our own write reads back equal
        }
        // Drop EVERYTHING under .verbinal-code/ — not just our two shard paths: an external writer's
        // merge artifact (overlay.json.orig) or editor temp would otherwise ride the code-file pipeline
        // (git ls-files + a gratuitous rebuild) for metadata that can never appear on the board.
        changed = changed.filter { $0 != RepoOverlayStore.dirName && !$0.hasPrefix(RepoOverlayStore.dirName + "/") }
        if structural { Task { await GitMeta.shared.invalidate(root: r.root) } }   // a commit/checkout can change last-commit info
        scheduleGitRefresh()   // an edit, a stage or a commit changes what the git glow shows
        if changed.isEmpty && !structural { return }
        if !changed.isEmpty {
            let shown = changed.sorted()
            AppEvents.shared.post("Files changed on disk: " + shown.prefix(3).joined(separator: ", ")
                                  + (shown.count > 3 ? " (+\(shown.count - 3) more)" : ""), tag: "filesChanged")
        }
        let root = r.root
        let oldFiles = r.files
        // Read on the main actor — the detached batch must not touch the model. The watcher has to list the
        // repo with the SAME cap the load used: listing at the 6000 default after "Show all" made every save
        // look like ~500k deletions, which tripped the full-reload fallback and shrank the board back.
        let fileCap = effectiveFileLimit
        let callGraphLimit = callGraphFileLimit
        // A federation's layout and import links are rebuilt OFF the main actor for each batch too — a save in a
        // half-million-file repo otherwise re-ran the whole cold layout (5 s) and link resolution (2.4 s) there.
        let seedThreshold = Self.aggregateAboveFiles
        let seedExcluded = overlay.excludedDirs, seedIncluded = overlay.includedDirs
        let seedNoise = noiseDisplay, seedIslands = basesMode && !galaxyMode, seedOpened = openedFolders
        // Optimized maps a federation by folder: no per-file places needed. Detailed draws every file, so the watcher's
        // seed lays them out too — else each batch would drop the city back to bare islands while it re-placed them.
        let seedSkipsPerFile = seedIslands && renderDetail == .optimized
        let base = IncrementalAnalysis.Result(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                              contentsByFile: contentsByFile, callEdges: callEdges, externalRefs: externalRefs,
                                              callsByFile: callsByFile)
        let analysisStore = currentAnalysisStore()
        analysisTask?.cancel()
        loadGen += 1
        let gen = loadGen
        analysisTask = Task.detached(priority: .utility) {
            // Cheap membership (git ls-files only) + reuse cached FileEntry for unchanged files — re-stat /
            // re-read LOC ONLY for the changed + added files (was re-reading the whole working tree per save).
            // A big repo: its membership from the index + what changed — the full listing walks the whole tree for
            // untracked files (3.3 s on Chromium) on every save (plan C1). A small one lists in full, as ever.
            let paths = RepoLoader.watcherPaths(root: root, maxFiles: fileCap, known: oldFiles.map(\.path), changed: changed)
                ?? RepoLoader.trackedPaths(root: root, maxFiles: fileCap)
            if Task.isCancelled || paths.isEmpty { return }
            let oldByPath = Dictionary(oldFiles.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            let current: [FileEntry] = paths.compactMap { path in
                if !changed.contains(path), let old = oldByPath[path] { return old }   // unchanged → reuse
                return RepoLoader.statFile(root: root, path: path)                      // changed/new → re-stat + LOC
            }
            if current.isEmpty { return }
            let currentPaths = Set(current.map { $0.path })
            let oldPaths = Set(oldFiles.map { $0.path })
            let removed = oldPaths.subtracting(currentPaths)
            let added = currentPaths.subtracting(oldPaths)
            let modified = changed.intersection(currentPaths).subtracting(added)
            let newRepo = RepoModel(root: root, files: current)
            let seed: LayoutSeed? = current.count > seedThreshold && !Task.isCancelled
                ? LayoutSeed.build(repo: newRepo, excludedDirs: seedExcluded, includedDirs: seedIncluded,
                                   noiseDisplay: seedNoise, islands: seedIslands, opened: seedOpened,
                                   skipPerFileLayout: seedSkipsPerFile)
                : nil

            // Fallback: branch switch / ignore change, a burst too large to patch cheaply, or a batch that
            // moves the repo across the call-graph gate → full reload.
            if Self.watcherNeedsFullReload(structural: structural,
                                           changedCount: added.count + removed.count + modified.count,
                                           oldFileCount: oldFiles.count, newFileCount: current.count,
                                           callGraphLimit: callGraphLimit) {
                await MainActor.run {
                    guard gen == self.loadGen else { return }
                    let fresh = newRepo
                    self.repo = fresh
                    self.tree = seed?.tree ?? FileTree.buildForUI(from: fresh.files)
                    if let seed { self.adoptLayoutSeed(seed, for: fresh) }
                    self.pruneSelection(toFiles: currentPaths)
                    self.lastChangedFiles = Array(added.union(modified))   // little devs visit the changed files
                    self.animateNextReveal = false
                    self.sceneVersion += 1
                    self.loadGen += 1
                    self.analyze(fresh, gen: self.loadGen)   // re-analyze fully (keeps groups/overlay/legend)
                }
                return
            }

            let touched = added.union(modified)
            let buildCallGraph = !Analyzer.skipsCallGraph(fileCount: current.count, limit: callGraphLimit)
            // The touched files' records through the store (read, derived and kept — the next open finds them); the
            // removed ones forgotten. The call graph re-links from called names: no other file is read.
            let made = FileRecords.makeNow(current.filter { touched.contains($0.path) }, root: root, store: analysisStore)
            analysisStore?.remove(Array(removed))
            var records = Dictionary(made.records.map { ($0.path, $0.record) }, uniquingKeysWith: { a, _ in a })
            for f in touched where records[f] == nil { records[f] = FileRecord() }   // unreadable / no extractor: nothing
            let result = IncrementalAnalysis.patch(records: records, removed: removed, base: base,
                                                   buildCallGraph: buildCallGraph) { rel in
                // An analysis made before the store kept called names: derive this file's from its source, once.
                guard let syms = base.functionsByFile[rel], let raw = SourceRead.lines(fullPath: root + "/" + rel, bytes: nil) else { return nil }
                let masked = FunctionExtractor.maskedLines(raw, path: rel)
                return syms.map { CallGraph.body(of: $0, in: masked).map(CallGraph.rawCalledNames) ?? [] }
            }
            if Task.isCancelled { return }
            let links = seed.map { FederationLinks.resolve(imports: result.importsByFile, structural: $0.partition) }
            if Task.isCancelled { return }   // superseded while resolving — a newer batch owns the board
            await MainActor.run {
                guard gen == self.loadGen else { return }
                self.repo = newRepo
                self.tree = seed?.tree ?? FileTree.buildForUI(from: current)
                self.functionsByFile = result.functionsByFile
                self.importsByFile = result.importsByFile
                self.contentsByFile = result.contentsByFile
                self.callsByFile = result.callsByFile
                self.callEdges = result.callEdges
                self.externalRefs = result.externalRefs
                if let seed, self.adoptLayoutSeed(seed, for: newRepo), let links {
                    self.seedFederationLinks(links, resolvedFor: self.federationKey)
                }
                self.pruneSelection(toFiles: currentPaths)
                self.lastChangedFiles = Array(touched)   // little devs visit the changed files
                self.animateNextReveal = false
                self.sceneVersion += 1
                self.clearLandedBlueprintBuilding()
            }
        }
    }

    /// Whether a watcher batch must fall back to a full reload instead of being patched in place. Besides the
    /// structural / too-big cases, a batch that carries the repo ACROSS the call-graph gate must reload: the
    /// patch can only splice edges for the touched files, so going under the gate would leave every
    /// untouched file without edges (a partial graph), and going over it would keep a graph the full
    /// analysis would not build. Pure, so the decision is unit-tested without a watcher.
    nonisolated static func watcherNeedsFullReload(structural: Bool, changedCount: Int,
                                                   oldFileCount: Int, newFileCount: Int,
                                                   callGraphLimit: Int) -> Bool {
        if structural || changedCount > 200 { return true }
        return Analyzer.skipsCallGraph(fileCount: oldFileCount, limit: callGraphLimit)
            != Analyzer.skipsCallGraph(fileCount: newFileCount, limit: callGraphLimit)
    }

    /// Drop selection / focus that pointed at files no longer present (e.g. deleted on disk). File-less
    /// nodes (packages, channels, directories) are kept.
    private func pruneSelection(toFiles files: Set<String>) {
        selection = selection.filter { Self.fileOfNode($0).map(files.contains) ?? true }
        if let p = selectedPath, !files.contains(p) {
            selectedPath = nil; selectedFunction = nil; selectedFocusID = nil
        }
    }
}
