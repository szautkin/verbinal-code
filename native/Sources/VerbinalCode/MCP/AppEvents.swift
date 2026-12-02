import Foundation

/// What happens in the app while an assistant works — a repository opened or closed, files changed on disk, the person
/// saving a file, the layout file arriving from git — told to every open session's log (Verbinal's AppEventHub, for
/// this app; plan dev_info/verbinal-tools-parity-plan.md, K6). The model posts; it never learns who listens
/// (orthogonality): the MCP server is the one listener today.
///
/// It also keeps apart WHO changed the person's authored work: during an assistant's call (`duringAssistantCall`) the
/// change is the assistant's; inside `appChanges` it is the app's own (a load, a teammate's file); anything else is the
/// person's (K2).
@MainActor
final class AppEvents {
    static let shared = AppEvents()

    struct Event: Equatable {
        let line: String
        /// A code for the log (`repoOpened`, `filesChanged`, `personSaved` …).
        let tag: String
        let who: SessionLogEntry.Who
        /// What it is about, when a listener acts on it: a load's root (Retry reopens it).
        var subject: String? = nil
    }

    private struct Weak { weak var listener: AppEventListener? }
    private var listeners: [Weak] = []
    private var assistantDepth = 0
    private var appDepth = 0
    /// The assistant whose call is being applied, by name — who the activity bar says started work it sets going.
    private(set) var actingAgent: String?

    func listen(_ listener: AppEventListener) {
        listeners.removeAll { $0.listener == nil || $0.listener === listener }
        listeners.append(Weak(listener: listener))
    }

    private var live: [AppEventListener] {
        listeners.removeAll { $0.listener == nil }
        return listeners.compactMap(\.listener)
    }

    func post(_ line: String, tag: String, who: SessionLogEntry.Who = .app, subject: String? = nil) {
        let event = Event(line: line, tag: tag, who: who, subject: subject)
        for l in live { l.appEvent(event) }
    }

    /// An assistant's call is being applied: what changes meanwhile is the assistant's doing.
    var assistantIsActing: Bool { assistantDepth > 0 }

    func duringAssistantCall<T>(agent: String? = nil, _ body: () -> T) -> T {
        assistantDepth += 1
        let before = actingAgent
        actingAgent = agent ?? before
        defer { assistantDepth -= 1; actingAgent = before }
        return body()
    }

    /// The same, for a call that waits on the screen (the UI pointer's).
    func duringAssistantCall<T>(agent: String? = nil, _ body: () async -> T) async -> T {
        assistantDepth += 1
        let before = actingAgent
        actingAgent = agent ?? before
        defer { assistantDepth -= 1; actingAgent = before }
        return await body()
    }

    /// The app itself changes the authored work — loading a project, adopting a layout or marks file that changed on
    /// disk: never the person's change. Listeners note the person's changes so far first, then take the result as
    /// what they compare against. `line`, when given, is told as an app event.
    func appChanges(_ line: String? = nil, tag: String = "app", _ body: () -> Void) {
        if appDepth == 0 { for l in live { l.workWillChangeByApp() } }
        appDepth += 1
        body()
        appDepth -= 1
        if appDepth == 0 { for l in live { l.workDidChangeByApp() } }
        if let line { post(line, tag: tag) }
    }
}

@MainActor
protocol AppEventListener: AnyObject {
    func appEvent(_ event: AppEvents.Event)
    func workWillChangeByApp()
    func workDidChangeByApp()
}
