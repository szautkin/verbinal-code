import Foundation
import Observation

/// Who started a piece of work: the person, their assistant, or the app itself (Verbinal's Initiator).
enum Initiator: String, Codable, Sendable {
    case person
    case assistant
    case app
}

/// Why work runs, and what it belongs to: an assistant's reason, its session and name (Verbinal's Cause, for this app).
struct Cause: Codable, Sendable, Equatable {
    var why: String?
    var session: UUID?
    var agent: String?

    init(why: String? = nil, session: UUID? = nil, agent: String? = nil) {
        self.why = why.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        self.session = session
        self.agent = agent
    }
}

/// What the app is doing — the bottom activity bar's tasks and what `list_activity` answers: each with who started
/// it, where it has got to, how it ended, and why it failed. A failure stays readable here after its alert is gone.
/// Verbinal's TaskRegistry (canfar-mac Activity/Services), for Verbinal Code's work; plan E.
@MainActor
@Observable
final class TaskRegistry {
    static let shared = TaskRegistry()
    /// The most kept: the oldest finished go first.
    static let maxTasks = 60

    private(set) var tasks: [TrackedTask] = []
    private var nextID = 1

    /// How a task is paused and resumed, by its owner.
    struct Pausing {
        let pause: @MainActor (Initiator) -> Void
        let resume: @MainActor (Initiator) -> Void
    }
    @ObservationIgnored private var pausing: [Int: Pausing] = [:]
    @ObservationIgnored private var retries: [Int: @MainActor (Initiator) -> Void] = [:]

    /// Who is acting now: the server sets it around an assistant's call (`AppEvents.duringAssistantCall`).
    var currentInitiator: () -> (Initiator, Cause) = {
        AppEvents.shared.assistantIsActing ? (.assistant, Cause(agent: AppEvents.shared.actingAgent)) : (.person, Cause())
    }

    @discardableResult
    func begin(_ kind: TaskKind, _ label: String, by initiator: Initiator? = nil, cause: Cause? = nil) -> TaskHandle {
        let (who, why) = currentInitiator()
        let again = tasks.contains { $0.label == label && $0.progress == .failed }
        let task = TrackedTask(id: nextID, kind: kind, label: label, startedBy: initiator ?? who, cause: cause ?? why,
                               isAgain: again, started: Date())
        nextID += 1
        tasks.append(task)
        trim()
        return TaskHandle(id: task.id, registry: self)
    }

    var runningCount: Int { tasks.filter { $0.progress == .running }.count }
    var pausedCount: Int { tasks.filter(\.isPaused).count }
    var failedCount: Int { tasks.filter(\.wentWrong).count }

    func task(_ id: Int) -> TrackedTask? { tasks.first { $0.id == id } }

    /// Pauses it, as its owner allows: nil when done, else why not.
    func pause(_ id: Int, by initiator: Initiator, why: String? = nil) -> String? {
        guard let i = index(id) else { return "no task \(id)" }
        guard tasks[i].progress == .running else { return "\(tasks[i].label) is not running" }
        guard let p = pausing[id] else { return "\(tasks[i].label) cannot be paused" }
        tasks[i].progress = .paused
        tasks[i].pause = PauseMark(by: initiator, cause: Cause(why: why), at: Date(), resumed: false)
        p.pause(initiator)
        return nil
    }

    func resume(_ id: Int, by initiator: Initiator, why: String? = nil) -> String? {
        guard let i = index(id) else { return "no task \(id)" }
        guard tasks[i].isPaused, let p = pausing[id] else { return "\(tasks[i].label) is not paused" }
        tasks[i].progress = .running
        tasks[i].pause = PauseMark(by: initiator, cause: Cause(why: why), at: Date(), resumed: true)
        p.resume(initiator)
        return nil
    }

    /// Tries a failed task again, as its owner offered: nil when started, else why not.
    func retry(_ id: Int, by initiator: Initiator) -> String? {
        guard let i = index(id) else { return "no task \(id)" }
        guard tasks[i].progress == .failed else { return "\(tasks[i].label) did not fail" }
        guard let retry = retries.removeValue(forKey: id) else { return "\(tasks[i].label) cannot be tried again from here" }
        tasks[i].canRetry = false
        retry(initiator)
        return nil
    }

    func clearFinished() {
        let gone = tasks.filter(\.isFinished).map(\.id)
        tasks.removeAll(where: \.isFinished)
        for id in gone { pausing[id] = nil; retries[id] = nil }
    }

    // MARK: what a handle reports

    fileprivate func setStage(_ id: Int, _ stage: String) { update(id) { $0.stage = stage } }
    fileprivate func setCount(_ id: Int, _ done: Int, _ total: Int?) { update(id) { $0.done = done; $0.total = total } }
    fileprivate func offerPause(_ id: Int, _ p: Pausing) { pausing[id] = p; update(id) { $0.canPause = true } }
    /// Offered before or after it fails — a failure is when Retry is offered — never on a task that ended otherwise.
    fileprivate func offerRetry(_ id: Int, _ retry: @escaping @MainActor (Initiator) -> Void) {
        guard let i = index(id), !tasks[i].isFinished || tasks[i].progress == .failed else { return }
        retries[id] = retry
        tasks[i].canRetry = true
    }
    fileprivate func complete(_ id: Int, _ progress: TaskProgress, _ message: String?) {
        guard let i = index(id), !tasks[i].isFinished else { return }
        tasks[i].progress = progress
        tasks[i].message = message
        tasks[i].finished = Date()
        if progress == .succeeded, let total = tasks[i].total { tasks[i].done = total }   // done is all of it
        tasks[i].canPause = false
        pausing[id] = nil
        if progress != .failed { retries[id] = nil; tasks[i].canRetry = false }
        trim()
    }

    private func update(_ id: Int, _ change: (inout TrackedTask) -> Void) {
        guard let i = index(id), !tasks[i].isFinished else { return }
        change(&tasks[i])
    }

    private func index(_ id: Int) -> Int? { tasks.firstIndex { $0.id == id } }

    private func trim() {
        while tasks.count > Self.maxTasks, let i = tasks.firstIndex(where: \.isFinished) {
            pausing[tasks[i].id] = nil; retries[tasks[i].id] = nil
            tasks.remove(at: i)
        }
    }
}

/// The owner's hold on one task: where it got to, and how it ended.
@MainActor
struct TaskHandle {
    let id: Int
    fileprivate weak var registry: TaskRegistry?

    fileprivate init(id: Int, registry: TaskRegistry) { self.id = id; self.registry = registry }

    func stage(_ stage: String) { registry?.setStage(id, stage) }
    func count(_ done: Int, of total: Int?) { registry?.setCount(id, done, total) }
    var isPaused: Bool { registry?.task(id)?.isPaused ?? false }
    var isFinished: Bool { registry?.task(id)?.isFinished ?? true }
    func offerPause(pause: @escaping @MainActor (Initiator) -> Void, resume: @escaping @MainActor (Initiator) -> Void) {
        registry?.offerPause(id, .init(pause: pause, resume: resume))
    }
    /// Retry tries it again — the bar's button, and `retry_activity`.
    func offerRetry(_ retry: @escaping @MainActor (Initiator) -> Void) { registry?.offerRetry(id, retry) }
    func succeed(_ note: String? = nil) { registry?.complete(id, .succeeded, note) }
    /// Carries a reason — a failure without one is what this exists to stop.
    func fail(_ why: String) { registry?.complete(id, .failed, why) }
    /// It ended without anyone saying how: superseded, or the window closed.
    func abandon() { registry?.complete(id, .cancelled, nil) }
    func refuse(_ why: String) { registry?.complete(id, .refused, why) }
}
