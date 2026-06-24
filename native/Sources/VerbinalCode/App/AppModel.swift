import SwiftUI
import AppKit
import UniformTypeIdentifiers
import simd

// Shared app state both the board and the tree read. A singleton so the menu (⌘O) and
// the empty-state button can reach the same instance the views observe.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var repo: RepoModel?
    @Published var tree: [FileTreeNode] = []
    @Published var selectedPath: String?
    @Published var selectedFunction: FunctionSymbol?
    @Published var selectedFocusID: String?   // file / function / "pkg:X" / "ch:Y" — drives link focus
    @Published var selection: Set<String> = []   // canonical NodeIDs of all selected elements (multi-glow / grouping)

    // Analysis (filled asynchronously after a repo loads). `sceneVersion` bumps whenever the
    // board needs rebuilding (new repo, or analysis finished).
    @Published var functionsByFile: [String: [FunctionSymbol]] = [:]
    @Published var importsByFile: [String: [ImportSpec]] = [:]
    @Published var callEdges: [CallEdge] = []
    @Published var externalRefs: [ExternalRef] = []
    /// Per-file source lines, retained after analysis so the live watcher can re-parse only the files
    /// that changed and rebuild the call graph from memory — never re-reading unchanged files from disk.
    var contentsByFile: [String: [String]] = [:]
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
            case effects   = "Classifying I/O"
            case composing = "Composing board"
        }
        var phase: Phase
        var done: Int = 0
        var total: Int = 0

        // Each phase owns a fixed band of the overall bar, so the bar is *monotonic* (it never fills
        // then drops back) and the heavy call-graph / I/O work occupies real, *moving* bands instead
        // of freezing at ~96%. Within a phase, done/total interpolates inside that phase's band.
        private static func band(_ p: Phase) -> (lo: Double, hi: Double) {
            switch p {
            case .reading:   return (0.00, 0.06)
            case .analyzing: return (0.06, 0.50)
            case .linking:   return (0.50, 0.85)
            case .effects:   return (0.85, 0.97)
            case .composing: return (0.97, 1.00)
            }
        }
        var fraction: Double {
            if phase == .composing { return 1.0 }            // momentary final beat — show a full bar
            let b = Self.band(phase)
            let within = total > 0 ? min(1, Double(done) / Double(total)) : 0
            return b.lo + (b.hi - b.lo) * within
        }
        // Only the repo file-walk is genuinely uncountable (no total without pre-walking) → spinner.
        // Every other phase is determinate and drives the linear bar.
        var isIndeterminate: Bool { phase == .reading }
    }
    @Published var buildProgress: BuildProgress?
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

    // Note-comments attached to code nodes (canonical NodeIDs), persisted in the project's MetaRepo. Purely
    // annotative — they don't change the scene geometry, so mutating them does NOT bump sceneVersion.
    @Published var notes: NoteBook = .default

    // Link declutter — a global on/off + which kinds are hidden (visibility-only; no scene rebuild needed,
    // the @Published change re-feeds the EdgePass). Transient view prefs.
    @Published var showLinks = true
    @Published var hiddenLinkKinds: Set<LinkKind> = []
    func setLinkKind(_ kind: LinkKind, visible: Bool) {
        if visible { hiddenLinkKinds.remove(kind) } else { hiddenLinkKinds.insert(kind) }
    }

    // Tier visibility (sky / surface / underground). Hiding a tier rebuilds the board without it, so its
    // shapes vanish AND become unpickable.
    @Published var visibleTiers: Set<Tier> = Set(Tier.allCases)
    func setTierVisible(_ tier: Tier, _ visible: Bool) {
        if visible { visibleTiers.insert(tier) } else { visibleTiers.remove(tier) }
        sceneVersion += 1
    }

    // 3D ⇄ top-down (flat) view — snaps the camera straight down when off, back to the angled view when on.
    // onSet reapplies the camera elevation/projection (3D ⇒ perspective, top-down ⇒ ortho — with the ortho
    // RESET so toggling to top-down then back doesn't leave the camera stuck ortho).
    @Persisted("Verbinal3D", onSet: { m in
        guard let cam = m.boardCamera else { return }
        cam.elevation = m.is3D ? 0.5 : (.pi / 2 - 0.05)
        cam.isOrthographic = !m.is3D
    }) var is3D: Bool = true   // explicit type: the onSet reads `m.is3D`, so inferring Value from this decl would be circular
    func setThreeD(_ on: Bool) { is3D = on }

    // Move mode: drag a group across the board to rearrange it (instead of orbiting). `activeGroupID` is
    // the group a drag relocates — set when a group is created or selected.
    @Published var moveMode = false { didSet { if moveMode { rotateMode = false } } }   // drag relocates the active plate
    @Published var rotateMode = false { didSet { if rotateMode { moveMode = false } } }  // drag SPINS the active plate
    @Published var activeGroupID: String?
    /// Add a finished drag's total delta to the active group's offset (one rebuild + persist on release).
    func nudgeActiveGroup(dx: Float, dz: Float) {
        guard let id = activeGroupID else { return }
        mutateGroup(id) { $0.dx += dx; $0.dz += dz }
    }

    /// The selected plate (top-level module) — armed by clicking a file/package/slab on the board while a
    /// plate/galaxy layout is showing. It's the plate a Move-drag relocates AND the focus: on change the
    /// board rebuilds (selected plate pops, others mute) and the camera re-centres its orbit on it (once).
    @Published var activePlateModule: String? {
        didSet {
            guard oldValue != activePlateModule, platesEnabled || galaxyMode else { return }
            // Rebuild for the focus VISUAL only (selected plate pops, the others mute). Do NOT move the
            // camera: a plain board selection must leave the viewport where the user is working — yanking it
            // to the plate centre on every click felt like a "jerk away" from the clicked element. Only an
            // EXPLICIT focusPlate() (context-menu "focus" / MCP focus_plate) re-centres.
            sceneVersion += 1
        }
    }
    /// One-shot: an EXPLICIT focus asked the next rebuild to re-centre the camera. A plain selection never
    /// sets this; neither does a watcher rebuild while a plate stays selected — so the camera isn't yanked.
    var pendingPlateRecenter = false
    /// Explicit focus: select a plate AND glide the camera to centre on it (context-menu "Select / focus",
    /// MCP focus_plate). Distinct from a board click, which only selects/arms the plate (selectPicked) and
    /// leaves the camera put. `nil` deselects + recentres on the whole scene.
    func focusPlate(_ module: String?) {
        pendingPlateRecenter = true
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
    enum RightTab: String { case files, code, legend, selection, history }
    @Published var rightTab: RightTab = .files
    weak var boardCamera: Camera? {        // set by BoardViewport; MCP camera tools drive it
        didSet {   // on (re)attach, apply the persisted 3D/top-down mode so `is3D` survives relaunch
            guard let cam = boardCamera, cam !== oldValue else { return }
            cam.elevation = is3D ? 0.5 : (.pi / 2 - 0.05)
            cam.isOrthographic = !is3D
        }
    }
    weak var boardRenderProxy: BoardRenderProxy?   // set by BoardViewport; capture + camera_frame go through it
    @Published var mcpInfo: String?        // transient info banner (MCP show_info tool)

    /// Read-only structure graph (canonical NodeIDs) the MCP read tools query — the single source of
    /// truth aggregating files / functions / imported modules / call + external edges. Cached and
    /// rebuilt when `sceneVersion` changes (repo loaded / analysis finished).
    private var graphCache: (version: Int, graph: CodeGraph)?
    var codeGraph: CodeGraph {
        if let c = graphCache, c.version == sceneVersion { return c.graph }
        let g = CodeGraph.build(repo: repo, functionsByFile: functionsByFile, importsByFile: importsByFile,
                                callEdges: callEdges, externalRefs: externalRefs)
        graphCache = (sceneVersion, g)
        return g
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
        if mcpService == nil { mcpService = makeMCPService(VerbinalTools.all()) }
        mcpService?.start()
    }

    // Live repo watcher (FSEvents) — rebuilds the board when files change on disk from ANY app (the
    // user's editor, git, a formatter), not just our own writes. On by default, toggleable + persisted.
    // The incremental apply patches only the changed files, so cost scales with the change, not the repo.
    @Persisted("VerbinalWatchEnabled", onSet: { m in if m.watchEnabled { m.startWatching() } else { m.stopWatching() } })
    var watchEnabled: Bool = true   // explicit type: onSet reads `m.watchEnabled` (would be circular if inferred here)
    private var repoWatcher: RepoWatcher?
    private let watchQueue = DispatchQueue(label: "com.codebg.verbinal.watch")
    /// Gated off for watch-triggered rebuilds so the board doesn't replay its "assemble-in" rise on every
    /// save; a real load / manual reopen sets it true. Read by BoardViewport when the scene rebuilds.
    var animateNextReveal = true
    var watchRunning: Bool { repoWatcher?.isRunning ?? false }

    // "Little developer" minifigs that pop in at the changed files on a watcher rebuild. On by default,
    // toggleable + persisted. `lastChangedFiles` is set on each watch rebuild and consumed once by
    // BoardViewport to spawn the figures (empty on the initial load → no figures).
    // No onSet: the wrapper's set already fires objectWillChange (exactly what setShowPeople did) and
    // persists — no sceneVersion bump (a watcher-rebuild detail, consumed on the next rebuild).
    @Persisted("VerbinalShowPeople") var showPeople = true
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

    // How low-signal files (lockfiles / generated / minified / sourcemaps) are sized in CodeWorld: shrunk by
    // default so a 20k-line package-lock.json doesn't dwarf real code, with options for real size or hidden.
    @Persisted("VerbinalNoiseDisplay", onSet: { $0.sceneVersion += 1 })
    private(set) var noiseDisplay: NoiseDisplay = .shrunk
    func setNoiseDisplay(_ mode: NoiseDisplay) { noiseDisplay = mode }

    // Plate base shape (rect / circle / octagon) — the foundation slab under each module's cluster. This is
    // the DEFAULT for plates without an explicit per-module override (see `overlay.plateShapes`).
    @Persisted("VerbinalPlateShape", onSet: { $0.sceneVersion += 1 })
    private(set) var plateShape: PlateShape = .rect
    func setPlateShape(_ s: PlateShape) { plateShape = s }
    /// Set ONE plate's foundation shape (right-click a plate → Foundation shape). `module == nil` sets the
    /// global default instead. Picking the shape that equals the current default drops the override, so the
    /// plate tracks the default again — the natural "back to default" path (PlateShape has no `.default`).
    func setPlateShape(_ s: PlateShape, for module: String?) {
        guard let module else { setPlateShape(s); return }
        if s == plateShape { overlay.plateShapes[module] = nil } else { overlay.plateShapes[module] = s }
        overlayChanged()
    }
    /// Per-module shape overrides the build consumes (over the default). Empty unless a plate layout shows.
    var plateShapes: [String: PlateShape] { (platesEnabled || galaxyMode) ? overlay.plateShapes : [:] }
    /// The effective foundation shape for a module: its override, else the global default.
    func plateShape(for module: String) -> PlateShape { overlay.plateShapes[module] ?? plateShape }
    // CodeWorld appearance — the backdrop the board floats in + how glossy surfaces are. User-settable
    // (View menu + MCP), persisted; the board viewport pushes them to the renderer each update.
    @Persisted("VerbinalBackground", onSet: { $0.sceneVersion += 1 })   // re-push to the renderer + redraw
    private(set) var backgroundStyle: BackgroundStyle = .studio
    func setBackgroundStyle(_ s: BackgroundStyle) { backgroundStyle = s }
    @Persisted("VerbinalMaterial", onSet: { $0.sceneVersion += 1 })
    private(set) var materialFinish: MaterialFinish = .matte
    func setMaterialFinish(_ f: MaterialFinish) { materialFinish = f }
    // Scene lighting: headlight (follows the camera — the lit face is always toward you), studio (fixed key),
    // or flat (directional light OFF — even, shadowless, everything visible).
    @Persisted("VerbinalLight", onSet: { $0.sceneVersion += 1 })
    private(set) var lightMode: LightMode = .headlight
    func setLightMode(_ m: LightMode) { lightMode = m }
    // User light controls (Lighting panel) — live + persisted. `glowLevel` 0 kills all emissive bloom. The
    // Float wrapper init encodes the old `f()` helper's "unset key keeps the coded default" read.
    @Persisted("VerbinalKeyI", onSet: { $0.sceneVersion += 1 }) private(set) var keyIntensity: Float = 3.4
    @Persisted("VerbinalAmbI", onSet: { $0.sceneVersion += 1 }) private(set) var ambientLevel: Float = 1.0
    @Persisted("VerbinalGlow", onSet: { $0.sceneVersion += 1 }) private(set) var glowLevel: Float = 0.5
    @Persisted("VerbinalKeyAz", onSet: { $0.sceneVersion += 1 }) private(set) var keyAzimuthDeg: Float = 215
    @Persisted("VerbinalKeyEl", onSet: { $0.sceneVersion += 1 }) private(set) var keyElevationDeg: Float = 42
    func setKeyIntensity(_ v: Float)  { keyIntensity = v }
    func setAmbientLevel(_ v: Float)  { ambientLevel = v }
    func setGlowLevel(_ v: Float)     { glowLevel = v }
    func setKeyAzimuth(_ v: Float)    { keyAzimuthDeg = v }
    func setKeyElevation(_ v: Float)  { keyElevationDeg = v }
    // Library-label font size (multiplier on the fixed base size). Persisted; a rebuild re-sizes the decals.
    @Persisted("VerbinalLabel", onSet: { $0.sceneVersion += 1 }) private(set) var labelScale: Float = 1.0
    func setLabelScale(_ v: Float) { labelScale = v }
    func resetLights() {
        // Forget the keys so the next read returns the coded default (UD-as-truth); fire the same signals
        // the old reset did (objectWillChange for the @Published role + a board rebuild via sceneVersion).
        for k in ["VerbinalKeyI","VerbinalAmbI","VerbinalGlow","VerbinalKeyAz","VerbinalKeyEl"] { defaults.removeObject(forKey: k) }
        objectWillChange.send(); sceneVersion += 1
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
    func movePlate(_ module: String, dx: Float, dy: Float, dz: Float) {
        overlay.plateOffsets[module, default: .zero] += SIMD3<Float>(dx, dy, dz)
        overlayChanged()
    }
    func resetPlateOffsets() {
        guard !overlay.plateOffsets.isEmpty || !overlay.plateRotations.isEmpty else { return }
        overlay.plateOffsets = [:]; overlay.plateRotations = [:]; overlayChanged()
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
        (platesEnabled || galaxyMode) ? overlay.plateRotations.mapValues { simd_quatf(stored: $0) } : [:]
    }
    private var displayRepoCache: (version: Int, repo: RepoModel?)?
    /// The repo as the BOARD lays it out: low-signal files shrunk or hidden per `noiseDisplay`. ALL layout
    /// (BoardScene's treemap + plate / galaxy / onion offsets) reads this, so positions stay consistent; the
    /// Files panel / tree / LOC readouts use the real `repo`. Memoized by sceneVersion (a no-op vs `repo`
    /// when the mode is `.real`).
    var displayRepo: RepoModel? {
        if let c = displayRepoCache, c.version == sceneVersion { return c.repo }
        let r: RepoModel? = repo.map { base in
            switch noiseDisplay {
            case .real:   return base
            case .shrunk: return RepoModel(root: base.root, files: FileSignal.dampened(base.files, true))
            case .hidden: return RepoModel(root: base.root, files: base.files.filter { !FileSignal.isLowSignal(path: $0.path, loc: $0.loc) })
            }
        }
        displayRepoCache = (sceneVersion, r)
        return r
    }

    // CodeWorld History — the commit timeline (right-panel tab). Selecting a commit shows its affected
    // files and outlines the ones present on the board; "view repo at this commit" reconstructs the scene.
    @Published var commits: [Commit] = []
    @Published var selectedCommit: Commit?
    @Published var commitAffectedFiles: [String] = []   // every path the selected commit touched
    @Published var highlightedFiles: Set<String> = []   // affected files on the board → amber-outlined
    // Dependency-cycle diagnostic overlay: when on, files in a call-graph cycle are outlined (magenta).
    // Recomputed whenever the analysis changes (sceneVersion didSet) so it tracks live edits.
    @Published var cycleFiles: Set<String> = []
    @Published private(set) var highlightCycles = false
    @Published var viewingCommit: Commit?               // non-nil = board reconstructed at this commit
    private var contentRoot: String?                    // non-nil = read file contents from an extracted tree
    private var historyTempDir: URL?
    var isTimeTravelling: Bool { viewingCommit != nil }

    private func loadCommits(root: String) {
        Task.detached(priority: .utility) {
            let cs = GitTimeline.commits(root: root)
            await MainActor.run { if self.repo?.root == root { self.commits = cs } }
        }
    }

    /// Select a commit: list its affected files + outline the ones on the board. Does NOT rebuild the scene.
    func selectCommit(_ commit: Commit) {
        selectedCommit = commit
        guard let root = repo?.root else { return }
        let boardFiles = Set(repo?.files.map { $0.path } ?? [])
        Task.detached(priority: .utility) {
            let affected = GitTimeline.affectedFiles(root: root, sha: commit.sha)
            await MainActor.run {
                guard self.selectedCommit == commit else { return }   // superseded by another click
                self.commitAffectedFiles = affected
                self.highlightedFiles = Set(affected).intersection(boardFiles)
            }
        }
    }

    func clearCommitSelection() { selectedCommit = nil; commitAffectedFiles = []; highlightedFiles = [] }

    /// Reconstruct the board as the repo was at `commit` (extract the tree → analyze with the extracted
    /// contents). Pauses the watcher; `returnToLive` restores the working tree. Spinner via buildProgress.
    func viewRepoAtCommit(_ commit: Commit) {
        guard let root = repo?.root else { return }
        selectedCommit = commit; viewingCommit = commit
        stopWatching()
        buildProgress = BuildProgress(phase: .reading)
        analysisTask?.cancel(); loadGen += 1; let gen = loadGen
        cleanupHistoryTemp()
        Task.detached(priority: .userInitiated) {
            guard let dir = GitTimeline.extractCommit(root: root, sha: commit.sha) else {
                await MainActor.run { if gen == self.loadGen { self.buildProgress = nil; self.viewingCommit = nil } }
                return
            }
            let files = RepoLoader.filesInDirectory(dir.path)
            await MainActor.run {
                guard gen == self.loadGen else { try? FileManager.default.removeItem(at: dir); return }
                self.historyTempDir = dir
                self.setRepo(RepoModel(root: root, files: files), contentRoot: dir.path, watch: false)
            }
        }
    }

    func returnToLive() {
        guard isTimeTravelling, let root = repo?.root else { clearCommitSelection(); return }
        load(root: root)   // same root → load() drops the time-travel state but keeps the commit highlight
    }

    private func cleanupHistoryTemp() {
        if let d = historyTempDir { try? FileManager.default.removeItem(at: d); historyTempDir = nil }
    }

    func setWatchEnabled(_ on: Bool) { watchEnabled = on }   // wrapper persists + onSet starts/stops the watcher

    /// (Re)start the FSEvents watcher for the current repo. A `ChangeBatcher` debounces raw events on
    /// `watchQueue`; each flushed batch hops to the main actor and applies incrementally.
    func startWatching() {
        guard watchEnabled, let root = repo?.root else { return }
        // Never run a live FSEvents stream under tests — the build churn in .build/ would trigger
        // constant spurious activity. Tests drive `applyRepoChanges` directly instead (liveWatcher = false).
        guard liveWatcher else { return }
        stopWatching()
        let q = watchQueue
        let batcher = ChangeBatcher(
            root: root,
            now: { ProcessInfo.processInfo.systemUptime },
            schedule: { delay, work in q.asyncAfter(deadline: .now() + delay, execute: work) },
            onBatch: { [weak self] batch in
                Task { @MainActor in self?.applyRepoChanges(batch.paths, structural: batch.structural) }
            })
        let watcher = makeWatcher()
        // bookmark: nil — AppModel already holds the repo's security scope process-wide (see holdRepoScope),
        // so FSEvents can reach the folder without the watcher taking a second, separate scope hold.
        let ok = watcher.start(root: root, bookmark: nil) { paths in
            q.async { batcher.ingest(paths) }
        }
        if ok { repoWatcher = watcher }
    }
    func stopWatching() { repoWatcher?.stop(); repoWatcher = nil }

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
    private let makeWatcher: WatcherFactory
    /// Whether to auto-load a repo at construction (was gated on `isRunningTests`). Default = not-under-tests.
    private let autoLoadOnInit: Bool
    /// Whether `startWatching` opens a real FSEvents stream (was gated on `isRunningTests`). Default = not-under-tests.
    private let liveWatcher: Bool

    private let lastRepoKey = "VerbinalLastRepo"
    private var loadGen = 0                       // bumps per load; discriminates analysis results
    var analysisTask: Task<Void, Never>?          // in-flight analysis/apply; awaited in tests, cancelled on a new load

    /// True when the XCTest framework is linked — reliable under both Xcode and SwiftPM `swift test`
    /// (unlike the `XCTestConfigurationFilePath` env var, which SwiftPM doesn't set). Used only to DEFAULT
    /// the injected `autoLoadOnInit` / `liveWatcher` seams so `shared` behaves identically under tests.
    /// `nonisolated` (a pure class-presence check, no actor state) so it's legal in default-argument position.
    nonisolated static let isRunningTests = NSClassFromString("XCTestCase") != nil

    /// Designated init. Every parameter has a production default, so `static let shared = AppModel()` is
    /// unchanged; the `isRunningTests`-equivalent defaults on `autoLoadOnInit` / `liveWatcher` keep the
    /// singleton's behaviour identical under tests (no launch auto-load, no live FSEvents).
    init(defaults: UserDefaults = .standard,
         projectStore: ProjectStore? = nil,   // nil → `.makeDefault()` (resolved in this @MainActor body,
                                              //        where the main-actor-isolated factory is callable)
         now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() },
         makeMCPService: @escaping MCPServiceFactory = { MCPServerService(tools: $0) },
         makeWatcher: @escaping WatcherFactory = { RepoWatcher() },
         autoLoadOnInit: Bool = !AppModel.isRunningTests,
         liveWatcher: Bool = !AppModel.isRunningTests) {
        self.defaults = defaults
        self.projectStore = projectStore ?? .makeDefault()
        self.now = now
        self.makeMCPService = makeMCPService
        self.makeWatcher = makeWatcher
        self.autoLoadOnInit = autoLoadOnInit
        self.liveWatcher = liveWatcher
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

    func load(root: String) {
        let switchingRepo = (repo?.root != root)
        stopWatching()            // a new load supersedes the old repo entirely — stop watching it first
        // Leaving any History time-travel view: drop the extracted tree + the "viewing" state. The commit
        // SELECTION/highlight is kept only when we're reloading the SAME repo (that's `returnToLive`);
        // opening a different repo drops the now-stale highlight.
        cleanupHistoryTemp(); contentRoot = nil; viewingCommit = nil
        if switchingRepo { clearCommitSelection() }
        analysisTask?.cancel()
        holdRepoScope(root)       // hold the security scope BEFORE git reads it (sandboxed .app build)
        loadGen += 1; let gen = loadGen   // join the supersede protocol so a stale load can't win
        buildProgress = BuildProgress(phase: .reading)
        analysisTask = Task.detached(priority: .userInitiated) { [weak self] in
            let r = RepoLoader.load(root: root)
            await self?.finishLoading(r, root: root, gen: gen)
        }
    }

    /// Apply an off-main load result on the main actor. On failure, surface WHY (instead of silently
    /// leaving the previous repo on screen). A separate method so the detached task hops via `self?.…`
    /// instead of capturing `self` inside a nested closure — the latter is a Swift 6 concurrency error.
    private func finishLoading(_ r: RepoModel?, root: String, gen: Int) {
        guard gen == loadGen else { return }   // a newer load (or applyRepoChanges) superseded this one
        buildProgress = nil
        if let r { setRepo(r); return }
        #if DEBUG
        FileHandle.standardError.write(Data("[verbinal] load FAILED root=\(root) (git returned no files)\n".utf8))
        #endif
        let a = NSAlert()
        a.messageText = "Couldn’t open that folder"
        a.informativeText = "“\((root as NSString).lastPathComponent)” doesn’t look like a readable git repository — git reported no files. Open the repository’s root folder (the one containing .git)."
        a.runModal()
    }

    /// Paint (or clear, when `tag` is nil) a graffiti spray on a file box. Persisted in the project.
    func setSpray(_ path: String, _ tag: SprayTag?) {
        if let tag { sprays[path] = tag } else { sprays[path] = nil }
        projectStore.saveSprays(sprays)
    }

    /// Load the project's authored state (overlay / legend / sprays), migrating once from the legacy
    /// per-repo UserDefaults keys. Spray tags for files renamed/deleted since are pruned so the shard
    /// can't accumulate dead keys.
    private func loadAuthoredState(validPaths: Set<String>) {
        overlay = projectStore.loadOverlay(legacy: .standard) ?? .default
        legend = projectStore.loadLegend(legacy: .standard) ?? .default
        notes = projectStore.loadNotes() ?? .default   // not pruned — a note survives its target's absence
        let loaded = projectStore.loadSprays(legacy: .standard) ?? [:]
        let pruned = loaded.filter { validPaths.contains($0.key) }
        sprays = pruned
        if pruned.count != loaded.count { projectStore.saveSprays(pruned) }
    }

    // MARK: legend (shape/material editing)

    private func legendChanged() {
        projectStore.saveLegend(legend)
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

    private func overlayChanged() {
        projectStore.saveOverlay(overlay)
        sceneVersion += 1   // groups can affect the scene (containers — later phases)
    }

    /// The concrete NodeIDs a group covers right now (explicit ∪ rule matches against the current graph).
    func groupMembers(_ id: String) -> Set<String> {
        guard let g = overlay.groups.first(where: { $0.id == id }) else { return [] }
        return overlay.effectiveMembers(of: g, in: codeGraph)
    }

    @discardableResult
    func createGroup(name: String, members: Set<String> = [], rule: GroupRule? = nil, colorHex: String? = nil) -> String {
        let id = "group:\(UUID().uuidString)"
        overlay.groups.append(BoardGroup(id: id, name: name, members: members, rule: rule, colorHex: colorHex))
        activeGroupID = id        // newly-created group is the one Move-drag relocates
        overlayChanged()
        return id
    }
    @discardableResult
    func createGroupFromSelection(name: String, colorHex: String? = nil) -> String {
        createGroup(name: name, members: selection, colorHex: colorHex)
    }
    func deleteGroup(_ id: String) { overlay.groups.removeAll { $0.id == id }; overlayChanged() }
    func renameGroup(_ id: String, _ name: String) { mutateGroup(id) { $0.name = name } }
    func addToGroup(_ id: String, _ ids: Set<String>) { mutateGroup(id) { $0.members.formUnion(ids) } }
    func removeFromGroup(_ id: String, _ ids: Set<String>) { mutateGroup(id) { $0.members.subtract(ids) } }
    func setGroupRule(_ id: String, _ rule: GroupRule?) { mutateGroup(id) { $0.rule = rule } }
    func setGroupColor(_ id: String, _ colorHex: String?) { mutateGroup(id) { $0.colorHex = colorHex } }
    func setGroupOffset(_ id: String, dx: Float, dz: Float) { mutateGroup(id) { $0.dx = dx; $0.dz = dz } }

    /// Arrange the groups as concentric "onion" rings by their order (group 0 innermost → outermost),
    /// offsetting each group's files so its centroid lands on its ring. Files on disk are untouched.
    /// Idempotent — offsets are computed from the un-offset treemap, not the current arrangement.
    func applyOnionLayout(spacing: Float = 6) {
        guard let repo else { return }
        let centers = Self.treemapCenters(repo: displayRepo ?? repo)
        let golden = 2.39996323   // ~137.5° — spreads same-radius rings so clusters don't stack
        for (i, g) in overlay.groups.enumerated() {
            let pts = groupMembers(g.id).compactMap { Self.fileOfNode($0).flatMap { centers[$0] } }
            guard !pts.isEmpty else { continue }
            let cx = pts.reduce(Float(0)) { $0 + $1.x } / Float(pts.count)
            let cz = pts.reduce(Float(0)) { $0 + $1.y } / Float(pts.count)
            let radius = Double(i) * Double(spacing), angle = Double(i) * golden
            overlay.groups[i].dx = Float(radius * cos(angle)) - cx
            overlay.groups[i].dz = Float(radius * sin(angle)) - cz
        }
        overlayChanged()
    }
    /// Clear all group rearrange offsets AND scatter (back to the packed treemap layout).
    func resetLayout() {
        for i in overlay.groups.indices { overlay.groups[i].dx = 0; overlay.groups[i].dz = 0; overlay.groups[i].scatter = 0 }
        overlayChanged()
    }

    /// Spread a group's members apart, fanning them out about the group's centre without touching disk
    /// (and without moving non-members). `setGroupScatter` is absolute; `scatterActiveGroup` is the
    /// incremental UI gesture — press repeatedly to spread more, negative to gather back. Reset Layout
    /// (or scatter back to 0) un-spreads. Clamped so members don't fly off the board.
    func setGroupScatter(_ id: String, _ amount: Float) { mutateGroup(id) { $0.scatter = max(0, min(3, amount)) } }
    func groupScatter(_ id: String) -> Float { overlay.groups.first { $0.id == id }?.scatter ?? 0 }
    func scatterActiveGroup(by delta: Float = 0.35) {
        guard let id = activeGroupID else { return }
        setGroupScatter(id, groupScatter(id) + delta)
    }
    private func mutateGroup(_ id: String, _ body: (inout BoardGroup) -> Void) {
        guard let i = overlay.groups.firstIndex(where: { $0.id == id }) else { return }
        body(&overlay.groups[i])
        overlayChanged()
    }

    /// A group resolved for rendering: its concrete member NodeIDs + a color (from its hex, or a stable
    /// default derived from the id). Cached per sceneVersion (which bumps on any overlay change).
    struct ResolvedGroup: Equatable { let id: String; let memberIDs: Set<String>; let color: SIMD3<Float> }
    private var resolvedGroupsCache: (version: Int, groups: [ResolvedGroup])?
    func resolvedGroups() -> [ResolvedGroup] {
        if let c = resolvedGroupsCache, c.version == sceneVersion { return c.groups }
        let result = overlay.groups.map { g in
            ResolvedGroup(id: g.id, memberIDs: groupMembers(g.id), color: Self.groupColor(g.colorHex, g.id))
        }
        resolvedGroupsCache = (sceneVersion, result)
        return result
    }
    /// File-path → XZ rearrange offset, combining each group's whole-group translation `(dx,dz)` with its
    /// per-member `scatter` (a spread-about-centroid push, so a dense cluster fans out). Functions map to
    /// their file; a file in several offset groups takes the last.
    private var memberOffsetsCache: (version: Int, offsets: [String: SIMD2<Float>])?
    func memberFileOffsets() -> [String: SIMD2<Float>] {
        // Memoize by sceneVersion (offsets only change when the overlay bumps it) — `ContentView.body`
        // re-runs on many unrelated @Published changes, and the scatter path rebuilds the whole treemap.
        if let c = memberOffsetsCache, c.version == sceneVersion { return c.offsets }
        var offs: [String: SIMD2<Float>] = [:]
        // Scatter needs each member's base (un-offset) treemap centre; compute once iff any group scatters.
        let centers: [String: SIMD2<Float>] = (overlay.groups.contains { $0.scatter != 0 } && displayRepo != nil)
            ? Self.treemapCenters(repo: displayRepo!) : [:]
        for g in overlay.groups where g.dx != 0 || g.dz != 0 || g.scatter != 0 {
            let translate = SIMD2<Float>(g.dx, g.dz)
            let files = Set(groupMembers(g.id).compactMap { Self.fileOfNode($0) })
            guard g.scatter != 0 else {                       // rigid move only
                for f in files { offs[f] = translate }
                continue
            }
            let pts = files.compactMap { centers[$0] }        // base centres of members we can place
            guard !pts.isEmpty else { for f in files { offs[f] = translate }; continue }
            var cx: Float = 0, cz: Float = 0
            for p in pts { cx += p.x; cz += p.y }
            let centroid = SIMD2<Float>(cx / Float(pts.count), cz / Float(pts.count))
            for f in files {
                // push each member radially out from the centroid by scatter× its distance (centroid fixed).
                offs[f] = translate + (centers[f].map { ($0 - centroid) * g.scatter } ?? .zero)
            }
        }
        // Spatial layout modes (galaxy wins over grid plates): relocate every file into its module's plate;
        // composes additively with any group nudges above. Layout-only — boxes / links / picks / highlights /
        // walkers all follow the offset, no renderer change.
        let plates = galaxyMode
            ? Self.galaxyFileOffsets(repo: displayRepo, functionsByFile: functionsByFile, externalRefs: externalRefs)
            : (platesEnabled ? Self.plateFileOffsets(repo: displayRepo) : nil)
        if let plates {
            for (f, o) in plates { offs[f, default: .zero] += o }
        }
        // Manual per-plate moves (user drag / move_plate) layered on top of the auto layout.
        if (galaxyMode || platesEnabled), !overlay.plateOffsets.isEmpty, let dr = displayRepo {
            for f in dr.files {
                if let po = overlay.plateOffsets[ParadigmClassifier.module(of: f.path)] {
                    offs[f.path, default: .zero] += SIMD2<Float>(po.x, po.z)
                }
            }
        }
        memberOffsetsCache = (sceneVersion, offs)
        return offs
    }

    private var elevationCache: (version: Int, elev: [String: Float])?
    /// File-path → Y lift so the per-module plates float in 3D (galaxy = by volatility band, pure/stable
    /// core grounded and I/O edge high; grid plates = terraced by index). Read alongside memberFileOffsets
    /// and fed to BoardScene. Layout-only, memoized by sceneVersion; empty unless plates/galaxy is on.
    func memberFileElevations() -> [String: Float] {
        if let c = elevationCache, c.version == sceneVersion { return c.elev }
        var elev: [String: Float] = [:]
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
        elevationCache = (sceneVersion, elev)
        return elev
    }
    /// File path → its (un-offset) treemap centre on the board — the deterministic base layout the onion
    /// arranger computes ring offsets against.
    nonisolated static func treemapCenters(repo: RepoModel) -> [String: SIMD2<Float>] {
        let b = Glossary.boardSize
        let (cells, _) = TreemapLayout.compute(files: repo.files, rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var out: [String: SIMD2<Float>] = [:]
        for (file, r) in cells { out[file.path] = SIMD2<Float>(r.centerX, r.centerZ) }
        return out
    }

    /// File-path → XZ offset that relocates each file from its global treemap spot into its MODULE's plate.
    /// A nested squarified layout: the top-level directories are laid out as weighted plates (area ∝ total
    /// LOC) over a larger board, each inset by a gap; a file is then treemapped WITHIN its plate. The result
    /// is "spatial separation, not one plate but many" carried entirely by the offsets seam — so the
    /// renderer, picks, highlights and walkers all follow with no scene/renderer change. Deterministic
    /// (modules sorted). Returns nil when there's nothing to separate (≤1 module).
    nonisolated static func plateFileOffsets(repo: RepoModel?) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        guard byModule.count > 1 else { return nil }   // one module → no separation to do

        let global = treemapCenters(repo: repo)
        let b = Glossary.boardSize * 1.6   // give the separated plates more total room than a single board
        // 1) lay out the MODULES as weighted pseudo-cells (area ∝ total LOC), sorted for determinism.
        let modulePseudo = byModule.keys.sorted().map { mod in
            FileEntry(path: mod, loc: max(1, byModule[mod]!.reduce(0) { $0 + $1.loc }), bytes: 0)
        }
        let (moduleCells, _) = TreemapLayout.compute(files: modulePseudo,
                                                     rect: Rect(x: -b / 2, z: -b / 2, w: b, d: b))
        var offs: [String: SIMD2<Float>] = [:]
        for (pseudo, rect) in moduleCells {
            guard let files = byModule[pseudo.path] else { continue }
            // 2) inset the module rect to leave a gap between plates, then treemap its files inside.
            let gap = min(rect.w, rect.d) * 0.12
            let plate = Rect(x: rect.x + gap, z: rect.z + gap,
                             w: max(rect.w - 2 * gap, 0.5), d: max(rect.d - 2 * gap, 0.5))
            let (cells, _) = TreemapLayout.compute(files: files, rect: plate)
            for (file, r) in cells {
                offs[file.path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[file.path] ?? .zero)
            }
        }
        return offs
    }

    /// Per-module 3D placement for the Volatility Galaxy: ONE smooth spiral. Modules are sorted by a
    /// continuous volatility score (pure/stable → I/O-heavy) and laid on a golden-angle spiral whose radius
    /// and elevation both rise smoothly with rank — no discrete bands. The single source of truth for both
    /// the XZ offsets and the Y lift, so they stay coherent. Returns center XZ + footprint side + Y per module.
    nonisolated static func galaxyPlacement(repo: RepoModel, functionsByFile: [String: [FunctionSymbol]],
                                            externalRefs: [ExternalRef]) -> [String: (center: SIMD2<Float>, side: Float, elevation: Float)] {
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        let ioFns = Set(externalRefs.filter { $0.channel != .console }.map { $0.functionID })
        // Continuous volatility = fraction of a module's functions that do I/O (0 = pure/stable core).
        func score(_ files: [FileEntry]) -> Double {
            var total = 0, io = 0
            for f in files { for fn in functionsByFile[f.path] ?? [] { total += 1; if ioFns.contains(fn.id) { io += 1 } } }
            return total > 0 ? Double(io) / Double(total) : 0.35
        }
        let modules = byModule.keys.sorted { a, b in
            let sa = score(byModule[a]!), sb = score(byModule[b]!)
            return sa != sb ? sa < sb : a < b   // core (low I/O) first; deterministic tie-break by name
        }
        let n = modules.count
        let b = Glossary.boardSize, golden = Float(2.39996323)
        var out: [String: (center: SIMD2<Float>, side: Float, elevation: Float)] = [:]
        for (i, mod) in modules.enumerated() {
            let rank = n > 1 ? Float(i) / Float(n - 1) : 0          // 0 (core) … 1 (edge) — smooth
            let radius = b * (0.35 + 1.75 * sqrt(rank))             // continuous; small base so the core doesn't pile up
            let angle = Float(i) * golden
            let center = SIMD2<Float>(cos(angle) * radius, sin(angle) * radius)
            let elevation = 16 * rank                               // smooth rise: core grounded → edge high
            let modLoc = byModule[mod]!.reduce(0) { $0 + $1.loc }
            let side = min(b, max(6, Float(modLoc).squareRoot() * 1.6))
            out[mod] = (center, side, elevation)
        }
        return out
    }

    /// Volatility-Galaxy XZ offsets (§6 / "Volatility Galaxy") from the shared smooth spiral placement.
    /// Reuses the offsets seam (deterministic; nil for ≤1 module).
    nonisolated static func galaxyFileOffsets(repo: RepoModel?, functionsByFile: [String: [FunctionSymbol]],
                                              externalRefs: [ExternalRef]) -> [String: SIMD2<Float>]? {
        guard let repo, repo.files.count > 1 else { return nil }
        let placement = galaxyPlacement(repo: repo, functionsByFile: functionsByFile, externalRefs: externalRefs)
        guard placement.count > 1 else { return nil }
        let global = treemapCenters(repo: repo)
        var byModule: [String: [FileEntry]] = [:]
        for f in repo.files {
            let top = f.path.contains("/") ? String(f.path.prefix(while: { $0 != "/" })) : "·root"
            byModule[top, default: []].append(f)
        }
        var offs: [String: SIMD2<Float>] = [:]
        for (mod, p) in placement {
            guard let files = byModule[mod] else { continue }
            let rect = Rect(x: p.center.x - p.side / 2, z: p.center.y - p.side / 2, w: p.side, d: p.side)
            let (cells, _) = TreemapLayout.compute(files: files, rect: rect)
            for (file, r) in cells {
                offs[file.path] = SIMD2<Float>(r.centerX, r.centerZ) - (global[file.path] ?? .zero)
            }
        }
        return offs
    }
    nonisolated static func fileOfNode(_ id: String) -> String? {
        if id.hasPrefix("file:") { return String(id.dropFirst(5)) }
        if id.hasPrefix("fn:") {
            let body = id.dropFirst(3)
            if let hash = body.firstIndex(of: "#") { return String(body[..<hash]) }
        }
        return nil
    }
    nonisolated static func groupColor(_ hex: String?, _ id: String) -> SIMD3<Float> {
        if let hex {
            var s = hex.trimmingCharacters(in: .whitespaces); if s.hasPrefix("#") { s.removeFirst() }
            if s.count == 6, let v = UInt32(s, radix: 16) {
                return SIMD3(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
            }
        }
        let h = id.utf8.reduce(5381) { ($0 &* 33 &+ Int($1)) & 0x7fffffff }   // stable (no per-process hash seed)
        return sprayRGBclamped(h % sprayRGB.count)
    }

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

    // MARK: cycle diagnostic overlay

    /// Toggle the dependency-cycle overlay. When on, files in a call-graph cycle are outlined on the board;
    /// recomputed on each analysis change (sceneVersion didSet) so it tracks live edits.
    func setHighlightCycles(_ on: Bool) { highlightCycles = on; recomputeCycleHighlight() }
    private func recomputeCycleHighlight() {
        cycleFiles = highlightCycles ? Set(CycleDetection.fileCycles(callEdges: callEdges).flatMap { $0 }) : []
    }

    /// Switch between function-level and file-level board granularity.
    func toggleViewMode() {
        viewMode = viewMode.toggled
        selectedFocusID = nil   // focus keys differ between modes
        selection = []          // pick ids change between modes
        sceneVersion += 1       // rebuild the board at the new granularity
    }

    // MARK: selection (board click / marquee / MCP all funnel here)

    /// Apply a board pick to the selection set + the primary focus (which drives the editor + link
    /// highlight). `additive` (shift/cmd-click) toggles membership; otherwise it replaces. Clicking empty
    /// space clears — unless additive.
    func selectPicked(_ target: HoverTarget?, additive: Bool) {
        guard let target else {
            if !additive { selection = []; selectedFunction = nil; selectedPath = nil; selectedFocusID = nil; activePlateModule = nil }
            return
        }
        // Arm the plate under this pick for a Move-drag (only while a plate/galaxy layout is showing).
        if platesEnabled || galaxyMode {
            switch target {
            case .file(let p):          activePlateModule = ParadigmClassifier.module(of: p)
            case .function(let f):      activePlateModule = ParadigmClassifier.module(of: f.filePath)
            case .package(let m, _, _): activePlateModule = m
            case .channel:              break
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
        }
    }

    /// Focus a node in the Code panel (from the Selection tab / a double-click) — sets the editor target
    /// + switches to the Code tab, WITHOUT changing the selection set.
    func openNodeInCode(_ id: String) {
        if id.hasPrefix("fn:") {
            let raw = String(id.dropFirst(3))
            for fns in functionsByFile.values where !fns.isEmpty {
                if let f = fns.first(where: { $0.id == raw }) {
                    selectedFunction = f; selectedPath = f.filePath; selectedFocusID = f.id; rightTab = .code; return
                }
            }
        } else if id.hasPrefix("file:") {
            let p = String(id.dropFirst(5))
            selectedPath = p; selectedFunction = nil; selectedFocusID = p; rightTab = .code
        }
    }
    /// Open a board pick in Code (double-click) — keeps it the sole selection but jumps to its source.
    func openInCode(_ target: HoverTarget?) {
        guard let target else { return }
        selectPicked(target, additive: false)
        switch target { case .function, .file: rightTab = .code; default: break }
    }

    /// Show the folder chooser and load the picked repository.
    func promptAndLoad() {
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
        guard let p = UserDefaults.standard.string(forKey: lastRepoKey) else { return nil }
        return RepoLoader.gitToplevel(of: p)
    }

    /// `contentRoot` non-nil = read file contents from an extracted commit tree (History time-travel);
    /// `watch` false in that mode (you're viewing the past). Default = a normal live load of the working tree.
    private func setRepo(_ r: RepoModel, contentRoot: String? = nil, watch: Bool = true) {
        self.contentRoot = contentRoot
        buildProgress = BuildProgress(phase: .analyzing, done: 0, total: r.files.count)
        animateNextReveal = true   // a real load animates the assemble-in (watch updates won't)
        repo = r
        tree = FileTree.build(from: r.files)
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
        loadAuthoredState(validPaths: Set(r.files.map { $0.path }))
        if watch { loadCommits(root: r.root) }   // refresh the timeline on a live load
        sceneVersion += 1
        UserDefaults.standard.set(r.root, forKey: lastRepoKey)
        analysisTask?.cancel()   // supersede any in-flight analysis (even of the same root)
        loadGen += 1
        analyze(r, gen: loadGen, contentRoot: contentRoot)
        if watch { startWatching() } else { stopWatching() }
    }

    private func analyze(_ r: RepoModel, gen: Int, contentRoot: String? = nil) {
        let readRoot = contentRoot ?? r.root   // History time-travel reads contents from the extracted tree
        let live = (contentRoot == nil)        // only a live working-tree load reads/writes the snapshot cache
        let freshOnly = forceFreshAnalysis; forceFreshAnalysis = false   // reanalyze() one-shot: skip the warm cache
        let projID = projectStore.current?.id
        let store = projectStore.fileStore
        analysisTask = Task.detached(priority: .userInitiated) {
            // Warm fast-path: a valid persisted snapshot paints the board instantly, skipping the heavy
            // parse + call-graph + I/O scan. The source-line cache the live watcher needs is then refilled by
            // a plain read (no re-parse) — far cheaper than a full analyze.
            if live, !freshOnly, let projID, let snap = store.load(RepoSnapshot.self, .snapshot, project: projID),
               snap.isValid(for: r) {
                await MainActor.run {
                    guard gen == self.loadGen else { return }
                    self.functionsByFile = snap.functionsByFile
                    self.importsByFile = snap.importsByFile
                    self.callEdges = snap.callEdges
                    self.externalRefs = snap.externalRefs
                    self.sceneVersion += 1
                    self.buildProgress = nil   // board composes immediately from the cache
                }
                var warm: [String: [String]] = [:]
                for f in r.files {
                    if Task.isCancelled { return }
                    let full = readRoot + "/" + f.path
                    if let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
                       let s = String(data: data, encoding: .utf8) {
                        warm[f.path] = s.components(separatedBy: "\n")
                    }
                }
                let filled = warm   // immutable snapshot for the concurrent hop (Swift-6 Sendable capture)
                await MainActor.run { if gen == self.loadGen { self.contentsByFile = filled } }
                return
            }

            var functionsByFile: [String: [FunctionSymbol]] = [:]
            var importsByFile: [String: [ImportSpec]] = [:]
            var contentsByFile: [String: [String]] = [:]
            let total = r.files.count
            for (i, f) in r.files.enumerated() {
                if Task.isCancelled { return }   // a newer load superseded this analysis
                let full = readRoot + "/" + f.path
                if i % 16 == 0 {
                    await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .analyzing, done: i, total: total) } }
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
            await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .linking, done: 0, total: fileCount) } }
            let index = CallGraph.buildIndex(functionsByFile: functionsByFile)
            var callEdges: [CallEdge] = []
            for (li, entry) in functionsByFile.enumerated() {
                if Task.isCancelled { return }
                callEdges.append(contentsOf: CallGraph.edges(forFile: entry.key, symbols: entry.value,
                                                             contentsByFile: maskedByFile, index: index))
                if li % 16 == 0 {
                    let done = li
                    await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .linking, done: done, total: fileCount) } }
                }
            }

            // I/O classification — also per file, its own (smaller) band.
            await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .effects, done: 0, total: fileCount) } }
            var externalRefs: [ExternalRef] = []
            for (ei, entry) in functionsByFile.enumerated() {
                if Task.isCancelled { return }
                let lines = maskedByFile[entry.key] ?? []
                for s in entry.value {
                    let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                    guard lo < hi else { continue }
                    externalRefs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
                }
                if ei % 16 == 0 {
                    let done = ei
                    await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .effects, done: done, total: fileCount) } }
                }
            }
            await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .composing) } }

            let fbf = functionsByFile, ibf = importsByFile, ce = callEdges, er = externalRefs, cbf = contentsByFile
            // Persist the derived representation so the next reopen of this repo paints instantly (off-main,
            // gzipped). Skipped while time-travelling — a historical commit must not overwrite the live cache.
            if live, let projID {
                store.save(RepoSnapshot(files: r.files, functionsByFile: fbf, importsByFile: ibf,
                                        callEdges: ce, externalRefs: er), .snapshot, project: projID)
            }
            await MainActor.run {
                guard gen == self.loadGen else { return }   // a newer load (even same root) superseded this
                self.functionsByFile = fbf
                self.importsByFile = ibf
                self.callEdges = ce
                self.externalRefs = er
                self.contentsByFile = cbf   // retained for the live watcher's incremental re-parse
                self.sceneVersion += 1
                self.hideBuildProgress(gen: gen)   // scene composes → board assembles in (held to a min-visible floor)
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
        let root = r.root
        let oldFiles = r.files
        let store = projectStore.fileStore
        let projID = projectStore.current?.id
        let base = IncrementalAnalysis.Result(functionsByFile: functionsByFile, importsByFile: importsByFile,
                                              contentsByFile: contentsByFile, callEdges: callEdges, externalRefs: externalRefs)
        analysisTask?.cancel()
        loadGen += 1
        let gen = loadGen
        analysisTask = Task.detached(priority: .utility) {
            // Cheap membership (git ls-files only) + reuse cached FileEntry for unchanged files — re-stat /
            // re-read LOC ONLY for the changed + added files (was re-reading the whole working tree per save).
            let paths = RepoLoader.trackedPaths(root: root)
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

            // Fallback: branch switch / ignore change, or a burst too large to patch cheaply → full reload.
            if structural || added.count + removed.count + modified.count > 200 {
                await MainActor.run {
                    guard gen == self.loadGen else { return }
                    let fresh = RepoModel(root: root, files: current)
                    self.repo = fresh
                    self.tree = FileTree.build(from: fresh.files)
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
            let result = IncrementalAnalysis.apply(touched: touched, removed: removed, base: base) { rel in
                let full = root + "/" + rel
                guard let data = FileManager.default.contents(atPath: full), data.count < 1_500_000,
                      let s = String(data: data, encoding: .utf8) else { return nil }
                return s.components(separatedBy: "\n")
            }
            if Task.isCancelled { return }
            await MainActor.run {
                guard gen == self.loadGen else { return }
                self.repo = RepoModel(root: root, files: current)
                self.tree = FileTree.build(from: current)
                self.functionsByFile = result.functionsByFile
                self.importsByFile = result.importsByFile
                self.contentsByFile = result.contentsByFile
                self.callEdges = result.callEdges
                self.externalRefs = result.externalRefs
                self.pruneSelection(toFiles: currentPaths)
                self.lastChangedFiles = Array(touched)   // little devs visit the changed files
                self.animateNextReveal = false
                self.sceneVersion += 1
            }
            // Keep the persisted snapshot in step with the live model so the next reopen stays warm.
            if let projID {
                store.save(RepoSnapshot(files: current, functionsByFile: result.functionsByFile,
                                        importsByFile: result.importsByFile, callEdges: result.callEdges,
                                        externalRefs: result.externalRefs), .snapshot, project: projID)
            }
        }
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
