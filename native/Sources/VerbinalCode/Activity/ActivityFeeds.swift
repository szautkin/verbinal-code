import Combine
import Foundation

/// Feeds the activity bar from what the app already says about its work — the load's progress (`buildProgress`)
/// and the app's events — so the model never learns the bar is there (orthogonality; Verbinal's tasks are fed the
/// same way, by their owners' observers). A load is one task from "Opening x…" to its board composed: its phase is the
/// stage, its count the count; a failure keeps its reason and offers Retry (the same folder, opened again).
@MainActor
final class ActivityFeeds: AppEventListener {
    static let shared = ActivityFeeds()

    private var registry: TaskRegistry?

    /// `registry` nil → the app's own, set by `start`.
    init(registry: TaskRegistry? = nil) { self.registry = registry }
    private var load: (handle: TaskHandle, root: String?)?
    private var watching: AnyCancellable?
    private weak var model: AppModel?
    /// Reopens a folder — Retry's work (the model's `load`, or a test's stand-in).
    var reopen: (@MainActor (String, Initiator) -> Void)?

    /// Listens first, then takes the model: the launch load starts while the model is made, and its "Opening x…" must
    /// already be heard.
    func start(model: @autoclosure () -> AppModel, registry: TaskRegistry? = nil, events: AppEvents? = nil) {
        let registry = registry ?? self.registry ?? .shared, events = events ?? .shared
        self.registry = registry
        events.listen(self)
        let model = model()
        self.model = model
        watching = model.$buildProgress.removeDuplicates().sink { [weak self] p in
            MainActor.assumeIsolated { self?.progress(p) }
        }
    }

    /// The bar's view of a load: begun on its first progress (when nothing announced it), staged and counted as it goes,
    /// done when the progress clears — a turn later, so a failure told in the same turn wins.
    func progress(_ p: AppModel.BuildProgress?) {
        guard let p else {
            guard let handle = load?.handle, !handle.isFinished else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model?.buildProgress == nil, let current = self.load?.handle, current.id == handle.id,
                      !current.isFinished else { return }
                current.succeed(self.model?.repo.map { "\($0.files.count) files" })
            }
            return
        }
        if load == nil || load!.handle.isFinished {
            let name = model?.repo.map { ($0.root as NSString).lastPathComponent } ?? "the repository"
            guard let registry else { return }
            load = (registry.begin(.analysis, "Analysing \(name)"), model?.repo?.root)
        }
        load?.handle.stage(p.phase.rawValue)
        if p.total > 0 { load?.handle.count(p.done, of: p.total) }
    }

    func appEvent(_ event: AppEvents.Event) {
        switch event.tag {
        case "repoLoading":
            load?.handle.abandon()   // superseded: a new load replaces it
            guard let registry else { return }
            let root = event.subject
            load = (registry.begin(.load, event.line.hasSuffix("…") ? String(event.line.dropLast()) : event.line), root)
        case "repoFailed":
            guard let (handle, root) = load, !handle.isFinished else { return }
            handle.fail(event.line)
            if let root {
                handle.offerRetry { [weak self] who in
                    // An assistant's retry never raises an alert nobody is there to dismiss: like load_repo.
                    if let reopen = self?.reopen { reopen(root, who) } else { AppModel.shared.load(root: root, interactive: who == .person) }
                }
            }
        case "repoClosed":
            load?.handle.abandon()
        default:
            break
        }
    }

    func workWillChangeByApp() {}
    func workDidChangeByApp() {}
}
