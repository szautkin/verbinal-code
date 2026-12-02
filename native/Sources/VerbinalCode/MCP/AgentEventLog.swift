import Foundation

/// The event log an assistant polls (`list_events`): what happened that it may be waiting on — a change it proposed
/// arrived in Pending, was applied (by the person or at once), rejected, withdrawn or failed; the hints it showed went;
/// a session ended; the repository opened, closed or changed on disk. In memory, the last 500, each with a rising
/// token. Verbinal's AgentEventLog, for this app (plan D).
@MainActor
final class AgentEventLog {
    static let shared = AgentEventLog()

    struct Event: Equatable, Sendable {
        let token: Int
        let at: Date
        /// proposalArrived · proposalApplied · proposalRejected · proposalWithdrawn · proposalFailed · hintsDismissed ·
        /// sessionEnded · an app event's tag (repoOpened, repoClosed, repoFailed, filesChanged, personSaved, …)
        let kind: String
        let fields: [String: String]
    }

    let cap: Int
    private(set) var events: [Event] = []
    private var next = 1

    init(cap: Int = 500) { self.cap = cap }

    /// The newest token handed out (0 before any).
    var currentToken: Int { next - 1 }

    func append(_ kind: String, _ fields: [String: String] = [:], at: Date = Date()) {
        events.append(Event(token: next, at: at, kind: kind, fields: fields))
        next += 1
        if events.count > cap { events.removeFirst(events.count - cap) }
    }

    /// The events after `token` — and whether some after it have already dropped off the back (`expired`: start again
    /// from 0).
    func since(_ token: Int) -> (events: [Event], expired: Bool) {
        let expired = token > 0 && (events.first.map { $0.token > token + 1 } ?? (token < currentToken))
        return (events.filter { $0.token > token }, expired)
    }
}
