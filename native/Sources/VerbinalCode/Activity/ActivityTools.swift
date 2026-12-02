import Foundation

/// The activity bar for an assistant — Verbinal's list_activity, pause_activity, resume_activity, retry_activity
/// (canfar-mac Activity/MCP), and get_job_status for one task.
@MainActor
enum ActivityTools {
    struct Entry: Encodable, Sendable, Equatable {
        /// The task's id: what pause_activity, resume_activity, retry_activity and get_job_status take.
        let id: Int
        /// load, analysis, watch, history or export.
        let kind: String
        let label: String
        /// person, assistant or app — who set it going.
        let startedBy: String
        /// The assistant that started it, by name, when one did.
        var agent: String?
        /// It repeats a task of the same name that failed.
        let again: Bool
        /// running, paused, succeeded, failed, refused or cancelled (abandoned before it finished).
        let status: String
        let stage: String?
        var done: Int?
        var total: Int?
        var pausable: Bool?
        var retryable: Bool?
        var pausedBy: String?
        var pausedWhy: String?
        /// A failure's reason, or a success's note.
        let message: String?
        let startedAt: String
        let finishedAt: String?
        let seconds: Int

        init(_ task: TrackedTask, now: Date = Date()) {
            let iso = ISO8601DateFormatter()
            id = task.id
            kind = task.kind.rawValue
            label = task.label
            startedBy = task.startedBy.rawValue
            agent = task.cause.agent
            again = task.isAgain
            status = task.progress.rawValue
            stage = task.stage.isEmpty ? nil : task.stage
            done = task.done
            total = task.total
            pausable = task.canPause && !task.isFinished ? true : nil
            retryable = task.canRetry && task.progress == .failed ? true : nil
            if task.isPaused, let pause = task.pause {
                pausedBy = pause.by.rawValue
                pausedWhy = pause.cause.why
            }
            message = task.message
            startedAt = iso.string(from: task.started)
            finishedAt = task.finished.map(iso.string(from:))
            seconds = Int(task.elapsed(now: now))
        }
    }

    struct ListOutput: Encodable, Sendable {
        let running: Int
        let paused: Int
        let failed: Int
        /// The bar's one line.
        let summary: String
        /// Newest first.
        let tasks: [Entry]
    }

    static func list(_ registry: TaskRegistry, limit: Int?) -> String {
        let n = min(max(limit ?? 20, 1), TaskRegistry.maxTasks)
        return UIPointerService.json(ListOutput(running: registry.runningCount, paused: registry.pausedCount,
                                                failed: registry.failedCount, summary: ActivitySummary.line(registry.tasks),
                                                tasks: registry.tasks.reversed().prefix(n).map { Entry($0) }))
    }

    static func status(_ registry: TaskRegistry, id: Int) -> String {
        guard let task = registry.task(id) else { return ToolOutcome.fail("no task \(id) on the activity bar — list_activity lists them") }
        return UIPointerService.json(Entry(task))
    }

    /// Pause, resume or retry — as the person's buttons on the bar do; answers the task as it now stands.
    static func act(_ registry: TaskRegistry, _ verb: String, id: Int, why: String?) -> String {
        let refused: String? = switch verb {
        case "pause": registry.pause(id, by: .assistant, why: why)
        case "resume": registry.resume(id, by: .assistant, why: why)
        default: registry.retry(id, by: .assistant)
        }
        if let refused { return ToolOutcome.fail(refused) }
        return status(registry, id: id)
    }
}
