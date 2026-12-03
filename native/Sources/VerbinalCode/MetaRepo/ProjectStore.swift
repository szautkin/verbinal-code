import Foundation
import Combine

/// Owns the lifecycle of *projects* (one per opened repository) and brokers all MetaRepo persistence, so
/// `AppModel` stays free of file paths. Authored shards (groups / legend / sprays) load through here —
/// migrating once from the pre-project `UserDefaults` keys — and persist back here. The bulky derived
/// snapshot round-trips through `fileStore` directly, off the main actor, inside the analysis task.
@MainActor
final class ProjectStore: ObservableObject {
    /// The `Sendable` backing store, exposed for the off-main snapshot read/write in `AppModel.analyze`.
    let fileStore: MetaRepoStore
    /// The committable in-repo overlay copy (`.verbinal-code/overlay.json`). When the file exists it is
    /// the overlay's source of truth on load, and every overlay save dual-writes it; the project shard
    /// stays the private cache/fallback either way.
    let repoStore = RepoOverlayStore()
    @Published private(set) var projects: [ProjectMeta] = []
    /// The project the app is currently showing; nil until a repo is activated. Persistence no-ops while
    /// nil, so tests that seed `AppModel` directly (bypassing a real load) never touch disk.
    private(set) var current: ProjectMeta?

    init(store: MetaRepoStore) {
        self.fileStore = store
        self.projects = store.listProjects()
    }

    /// The production store under the app's managed container — or a per-process temp dir when `isTest`, so
    /// nothing ever writes to the real container during a test run. `isTest` is a parameter (not a read of
    /// `AppModel.isRunningTests` inside the body) so the test/prod choice is injected, not a layering crack;
    /// it merely DEFAULTS to the test-detection flag so the no-arg production call is unchanged.
    static func makeDefault(isTest: Bool = AppModel.isRunningTests) -> ProjectStore {
        let base: URL = isTest
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("VerbinalTestProjects-\(getpid())", isDirectory: true)
            : developmentBase() ?? AppContainer.managedBase()
        return ProjectStore(store: FileMetaRepoStore(root: base.appendingPathComponent("Projects", isDirectory: true)))
    }

    /// A development harness (a `swift run` binary, never the packaged app) keeps its projects in a folder of its
    /// own with `VERBINAL_PROJECTS_DIR` — so the throwaway copies a QA run opens never land in the person's recent
    /// projects. (Every run of the harnesses opened a new temporary folder; 25 of them filled the switcher.)
    nonisolated static func developmentBase(environment: [String: String] = ProcessInfo.processInfo.environment,
                                packaged: Bool = Bundle.main.bundleURL.pathExtension == "app") -> URL? {
        guard !packaged, let dir = environment["VERBINAL_PROJECTS_DIR"], !dir.isEmpty else { return nil }
        return URL(fileURLWithPath: dir, isDirectory: true)
    }

    /// Find-or-create the project for `repoRoot` and make it current. Cheap (small index JSON).
    @discardableResult
    func activate(repoRoot: String, name: String) -> ProjectMeta {
        let p = fileStore.createOrActivate(repoRoot: repoRoot, name: name, now: Date())
        current = p
        projects = fileStore.listProjects()
        return p
    }

    /// The skip-override sets `loadOverlay` WOULD return once `repoRoot` is activated — read WITHOUT activating,
    /// creating or refreshing anything, so a load can capture them on the main actor before its work leaves it
    /// (`LayoutSeed` is only adopted if built with the repo's real overrides). Same precedence as `loadOverlay`:
    /// the committable in-repo overlay wins, else the project's private copy. nil when that cannot be known
    /// cheaply (no in-repo overlay and no saved overlay for an existing project — a legacy migration might
    /// apply); the caller then seeds with the defaults and adoption simply checks it, as before.
    func peekSkipSets(repoRoot: String) -> (excluded: Set<String>, included: Set<String>)? {
        if let o = repoStore.load(root: repoRoot) { return (o.excludedDirs, o.includedDirs) }
        guard let p = projects.first(where: { $0.repoRoot == repoRoot }),
              let o = fileStore.load(SceneOverlay.self, .overlay, project: p.id) else { return nil }
        return (o.excludedDirs, o.includedDirs)
    }

    // MARK: authored shards — load migrates once from the legacy per-repo UserDefaults keys

    func loadOverlay(legacy defaults: UserDefaults) -> SceneOverlay? {
        // The committable in-repo copy wins when present (a teammate's layout arrives by `git pull`);
        // refresh the private shard from it so the cache never serves a stale overlay later.
        if let root = current?.repoRoot, let o = repoStore.load(root: root) {
            if let id = current?.id {   // refresh the private shard THROUGH the serialize queue (was a bare write)
                let store = fileStore
                Self.overlaySaveQueue.sync { store.save(o, .overlay, project: id) }
            }
            return o
        }
        return load(.overlay) ?? migrate(SceneOverlay.self, .overlay, legacyKey: "VerbinalOverlay:", defaults: defaults)
    }
    /// Whether the current project keeps its overlay in the repo (`.verbinal-code/overlay.json` exists).
    var repoStorageEnabled: Bool {
        guard let root = current?.repoRoot else { return false }
        return repoStore.isEnabled(root: root)
    }
    /// Synchronous overlay save (quit-flush, resign-active). Routed through the SAME serial queue as
    /// saveOverlayAsync so an in-flight debounced write can never land AFTER this newer flush and lose
    /// the very edit the flush exists to protect (mirrors the RepoOverlayStore q.sync ordering fix).
    /// While a temporary view is up (CF-01) nothing is written — the layout, legend, marks and notes on disk stay the
    /// person's own until they Keep it. One switch at the storage boundary, so every save path honours it.
    var holdingWrites = false { didSet { repoStore.holdingWrites = holdingWrites } }

    func saveOverlay(_ o: SceneOverlay) {
        guard !holdingWrites else { return }
        if let id = current?.id {
            let store = fileStore
            Self.overlaySaveQueue.sync { store.save(o, .overlay, project: id) }
        }
        if let root = current?.repoRoot, repoStore.isEnabled(root: root) { repoStore.save(o, root: root) }
    }
    /// Persist the overlay WITHOUT blocking the main actor: the project id is read on main, then the heavy
    /// encode+compress+bak+atomic-write runs on a SERIAL background queue (the file backing is a Sendable
    /// value type — the same off-main pattern the analysis snapshot uses; serial → no two writes interleave).
    /// Used for the debounced editor saves so dragging/typing on slabs never stalls on disk I/O.
    func saveOverlayAsync(_ o: SceneOverlay) {
        guard !holdingWrites, let id = current?.id else { return }
        let store = fileStore
        Self.overlaySaveQueue.async { store.save(o, .overlay, project: id) }
        if let root = current?.repoRoot, repoStore.isEnabled(root: root) { repoStore.saveAsync(o, root: root) }
    }
    private static let overlaySaveQueue = DispatchQueue(label: "verbinal.overlay.save", qos: .utility)

    func loadLegend(legacy defaults: UserDefaults) -> BoardLegend? {
        load(.legend) ?? migrate(BoardLegend.self, .legend, legacyKey: "VerbinalLegend:", defaults: defaults)
    }
    func saveLegend(_ l: BoardLegend) { save(l, .legend) }

    func loadSprays(legacy defaults: UserDefaults) -> [String: SprayTag]? {
        load(.sprays) ?? migrate([String: SprayTag].self, .sprays, legacyKey: "VerbinalSprays:", defaults: defaults)
    }
    func saveSprays(_ s: [String: SprayTag]) { save(s, .sprays) }

    func loadNotes() -> NoteBook? { load(.notes) }          // new shard — no legacy UserDefaults to migrate
    func saveNotes(_ n: NoteBook) { save(n, .notes) }
    func loadMadeBy() -> [String: MadeBy]? { load(.madeBy) }
    func saveMadeBy(_ m: [String: MadeBy]) { save(m, .madeBy) }

    private func load<T: Decodable>(_ shard: Shard) -> T? {
        guard let id = current?.id else { return nil }
        return fileStore.load(T.self, shard, project: id)
    }
    private func save<T: Encodable>(_ value: T, _ shard: Shard) {
        guard !holdingWrites, let id = current?.id else { return }   // no current project → nothing to persist (tests)
        fileStore.save(value, shard, project: id)
    }
    /// One-time import of a pre-project per-repo `UserDefaults` value into the project's shard. The old
    /// key is left intact (rollback safety); the project shard wins on every subsequent load.
    private func migrate<T: Codable>(_ type: T.Type, _ shard: Shard, legacyKey: String, defaults: UserDefaults) -> T? {
        guard let id = current?.id, let root = current?.repoRoot,
              let data = defaults.data(forKey: legacyKey + root),
              let value = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        fileStore.save(value, shard, project: id)
        return value
    }

    /// Forget the current project entirely (deletes its folder). The repo on disk is untouched.
    func deleteCurrent() {
        guard let id = current?.id else { return }
        fileStore.deleteProject(id: id)
        current = nil
        projects = fileStore.listProjects()
    }
}
