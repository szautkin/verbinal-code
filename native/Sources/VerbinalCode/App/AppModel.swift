import SwiftUI
import AppKit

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

    // Analysis (filled asynchronously after a repo loads). `sceneVersion` bumps whenever the
    // board needs rebuilding (new repo, or analysis finished).
    @Published var functionsByFile: [String: [FunctionSymbol]] = [:]
    @Published var importsByFile: [String: [ImportSpec]] = [:]
    @Published var callEdges: [CallEdge] = []
    @Published var externalRefs: [ExternalRef] = []
    @Published var sceneVersion = 0
    @Published var viewMode: ViewMode = .function

    // Graffiti "spray" tags the user paints on file boxes (path → tag), persisted per repo.
    @Published var sprays: [String: SprayTag] = [:]

    /// Build progress shown while a repo loads + analyzes; nil when idle. The board assembles in
    /// (the renderer's reveal) once the scene composes, so this clears as that animation starts.
    struct BuildProgress: Equatable {
        enum Phase: String { case reading = "Reading repository", analyzing = "Analyzing", composing = "Composing board" }
        var phase: Phase
        var done: Int = 0
        var total: Int = 0
        var fraction: Double {
            if total > 0 { return min(1, Double(done) / Double(total)) }
            return phase == .composing ? 0.96 : 0.04
        }
    }
    @Published var buildProgress: BuildProgress?

    // User-editable primitive→shape/color/material legend (+ per-instance overrides + promoted dirs),
    // persisted per repo like sprays. Mutating it bumps `sceneVersion` so the board rebuilds.
    @Published var legend: BoardLegend = .default
    @Published var shapeEditMode = false   // board click → edit the picked shape instead of focusing it

    // Cross-cutting hooks the MCP control surface drives (the board is free-running, so mutating the
    // camera is picked up next frame; no explicit redraw needed).
    enum RightTab: String { case files, code, legend }
    @Published var rightTab: RightTab = .files
    weak var boardCamera: Camera?          // set by BoardViewport; MCP camera tools drive it
    @Published var mcpInfo: String?        // transient info banner (MCP show_info tool)

    // MCP control surface — opt-in (private until you turn it on), persisted. Server lives here so the
    // Settings UI + AppDelegate can start/stop it.
    @Published var mcpEnabled = UserDefaults.standard.bool(forKey: "VerbinalMCPEnabled")
    private(set) var mcpService: MCPServerService?
    var mcpRunning: Bool { mcpService?.isRunning ?? false }
    var mcpSocketPath: String? { mcpService?.socketPath }

    func startMCPIfEnabled() {
        // Persisted opt-in, or VERBINAL_MCP=1 for headless/automation (no Settings UI needed).
        if mcpEnabled || ProcessInfo.processInfo.environment["VERBINAL_MCP"] != nil { ensureMCP() }
    }
    func setMCPEnabled(_ on: Bool) {
        mcpEnabled = on
        UserDefaults.standard.set(on, forKey: "VerbinalMCPEnabled")
        if on { ensureMCP() } else { mcpService?.stop() }
        objectWillChange.send()
    }
    private func ensureMCP() {
        if mcpService == nil { mcpService = MCPServerService(tools: VerbinalTools.all()) }
        mcpService?.start()
    }

    // The Code panel's editing buffer (load/dirty/save). Owned here so ⌘S (a menu action) reaches it.
    let document = EditorDocument()

    private let lastRepoKey = "VerbinalLastRepo"
    private var loadGen = 0                       // bumps per load; discriminates analysis results
    private var analysisTask: Task<Void, Never>?  // in-flight analysis, cancelled on a new load

    private init() {
        if let root = RepoLoader.resolveRepoRoot() ?? lastSavedRoot() {
            load(root: root)
        }
    }

    /// Load a repo off-main (so the progress bar paints), then analyze. Drives `buildProgress`
    /// through reading → analyzing → composing.
    func load(root: String) {
        buildProgress = BuildProgress(phase: .reading)
        Task.detached(priority: .userInitiated) { [weak self] in
            let r = RepoLoader.load(root: root)
            await MainActor.run {
                guard let self else { return }
                if let r { self.setRepo(r) } else { self.buildProgress = nil }
            }
        }
    }

    /// Paint (or clear, when `tag` is nil) a graffiti spray on a file box. Persisted per repo.
    func setSpray(_ path: String, _ tag: SprayTag?) {
        if let tag { sprays[path] = tag } else { sprays[path] = nil }
        guard let root = repo?.root, let data = try? JSONEncoder().encode(sprays) else { return }
        UserDefaults.standard.set(data, forKey: "VerbinalSprays:" + root)
    }

    private func loadSprays(root: String, validPaths: Set<String>) {
        var loaded: [String: SprayTag] = [:]
        if let data = UserDefaults.standard.data(forKey: "VerbinalSprays:" + root),
           let s = try? JSONDecoder().decode([String: SprayTag].self, from: data) {
            loaded = s
        }
        // Drop tags whose file was renamed/deleted so UserDefaults can't accumulate dead keys.
        let pruned = loaded.filter { validPaths.contains($0.key) }
        sprays = pruned
        if pruned.count != loaded.count, let data = try? JSONEncoder().encode(pruned) {
            UserDefaults.standard.set(data, forKey: "VerbinalSprays:" + root)
        }
    }

    // MARK: legend (shape/material editing)

    private func loadLegend(root: String) {
        if let data = UserDefaults.standard.data(forKey: "VerbinalLegend:" + root),
           let l = try? JSONDecoder().decode(BoardLegend.self, from: data) {
            legend = l
        } else {
            legend = .default
        }
    }
    private func legendChanged() {
        if let root = repo?.root, let data = try? JSONEncoder().encode(legend) {
            UserDefaults.standard.set(data, forKey: "VerbinalLegend:" + root)
        }
        sceneVersion += 1   // rebuild the board with the new mapping
    }
    func setCategoryStyle(_ category: PrimitiveCategory, _ style: PrimitiveStyle) { legend.categories[category] = style; legendChanged() }
    func clearCategoryStyle(_ category: PrimitiveCategory) { legend.categories[category] = nil; legendChanged() }
    /// Persist + rebuild after a live edit (e.g. a slider drag) mutated `legend` directly.
    func commitLegend() { legendChanged() }
    func setInstanceOverride(_ id: String, _ style: PrimitiveStyle) { legend.instanceOverrides[id] = style; legendChanged() }
    func clearInstanceOverride(_ id: String) { legend.instanceOverrides[id] = nil; legendChanged() }
    func setDirectoryPromoted(_ dir: String, _ promoted: Bool) {
        if promoted { legend.promotedDirs.insert(dir) } else { legend.promotedDirs.remove(dir) }
        legendChanged()
    }
    func resetLegend() { legend = .default; legendChanged() }

    /// Switch between function-level and file-level board granularity.
    func toggleViewMode() {
        viewMode = viewMode.toggled
        selectedFocusID = nil   // focus keys differ between modes
        sceneVersion += 1       // rebuild the board at the new granularity
    }

    /// Show the folder chooser and load the picked repository.
    func promptAndLoad() {
        NSApp.activate(ignoringOtherApps: true)
        if let root = promptForRepoRoot() { load(root: root) }
    }

    private func lastSavedRoot() -> String? {
        guard let p = UserDefaults.standard.string(forKey: lastRepoKey) else { return nil }
        return RepoLoader.gitToplevel(of: p)
    }

    private func setRepo(_ r: RepoModel) {
        buildProgress = BuildProgress(phase: .analyzing, done: 0, total: r.files.count)
        repo = r
        tree = FileTree.build(from: r.files)
        selectedPath = nil
        selectedFunction = nil
        selectedFocusID = nil
        functionsByFile = [:]
        importsByFile = [:]
        callEdges = []
        externalRefs = []
        loadSprays(root: r.root, validPaths: Set(r.files.map { $0.path }))
        loadLegend(root: r.root)
        sceneVersion += 1
        UserDefaults.standard.set(r.root, forKey: lastRepoKey)
        analysisTask?.cancel()   // supersede any in-flight analysis (even of the same root)
        loadGen += 1
        analyze(r, gen: loadGen)
    }

    private func analyze(_ r: RepoModel, gen: Int) {
        analysisTask = Task.detached(priority: .userInitiated) {
            var functionsByFile: [String: [FunctionSymbol]] = [:]
            var importsByFile: [String: [ImportSpec]] = [:]
            var contentsByFile: [String: [String]] = [:]
            let total = r.files.count
            for (i, f) in r.files.enumerated() {
                if Task.isCancelled { return }   // a newer load superseded this analysis
                let full = r.root + "/" + f.path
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

            await MainActor.run { if gen == self.loadGen { self.buildProgress = BuildProgress(phase: .composing) } }
            let callEdges = CallGraph.extract(functionsByFile: functionsByFile, contentsByFile: contentsByFile)
            var externalRefs: [ExternalRef] = []
            for (path, syms) in functionsByFile {
                let lines = contentsByFile[path] ?? []
                for s in syms {
                    let lo = max(0, s.startLine - 1), hi = min(lines.count, s.endLine)
                    guard lo < hi else { continue }
                    externalRefs.append(contentsOf: ExternalClassifier.classify(s, bodyLines: Array(lines[lo..<hi])))
                }
            }

            let fbf = functionsByFile, ibf = importsByFile, ce = callEdges, er = externalRefs
            await MainActor.run {
                guard gen == self.loadGen else { return }   // a newer load (even same root) superseded this
                self.functionsByFile = fbf
                self.importsByFile = ibf
                self.callEdges = ce
                self.externalRefs = er
                self.sceneVersion += 1
                self.buildProgress = nil   // scene composes → the board assembles in (renderer reveal)
            }
        }
    }
}
