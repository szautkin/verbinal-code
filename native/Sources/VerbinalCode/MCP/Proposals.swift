import Foundation
import AppKit
import SwiftUI
import Combine

/// Changes an assistant asked to make that wait for the person — Verbinal's Pending. A change of a kind the person
/// set to **Ask me**, and every destructive one, is held here with what it would do and the assistant's `why`; the
/// person applies or rejects it (a destructive one after a second confirmation). The assistant's call waits a while for
/// the answer; past that it answers `pending`, and get_proposal / withdraw_proposal follow it. Plan:
/// dev_info/agent-transparency-plan.md, B.
@MainActor
final class ProposalQueue: ObservableObject {
    static let shared = ProposalQueue(file: AppContainer.writableBase.appendingPathComponent("AgentSessions/proposals.json"))

    struct Proposal: Identifiable, Equatable, Codable {
        enum State: String, Codable { case pending, applied, rejected, withdrawn }
        let id: UUID
        let session: UUID
        /// Who asked, as the assistant presents itself, and its client.
        let agent: String
        let client: String
        let tool: String
        /// Its kind of change — what decided it waits (`kind.heldBecause`).
        let kind: ChangeKind
        /// What it would do, in short: the tool's arguments with long values elided.
        let summary: String
        let why: String
        let at: Date
        var state: State = .pending
        var decidedAt: Date?
        /// What applying it answered — "applied", or the failure.
        var result: String?
        /// The call itself (its `why` taken out), so Apply can replay it after a relaunch (Verbinal's ProposalJournal).
        var frame: Data? = nil
        var isDestructive: Bool { kind.isDestructive }
    }

    enum Outcome {
        /// The person applied it: the tool's own reply.
        case applied(Data?)
        case rejected
        case withdrawn
        /// No answer yet within the wait: still in Pending.
        case stillPending
    }

    @Published private(set) var pending: [Proposal] = []
    /// Decided ones, newest first (the last 50) — get_proposal answers for them too.
    @Published private(set) var recent: [Proposal] = []
    /// Told when one is held and when it is decided — the session log writes both.
    var onProposed: ((Proposal) -> Void)?
    var onDecided: ((Proposal) -> Void)?

    private var perform: [UUID: () -> Data?] = [:]
    private var waiters: [UUID: CheckedContinuation<Outcome, Never>] = [:]
    /// Applies a proposal kept from before a relaunch (its waiting call is gone; its `frame` remains). Set by the server.
    var performer: ((Proposal) -> Data?)?
    private let file: URL?

    /// `file` keeps pending and recent proposals across relaunches (the app's); nil keeps them in memory (tests).
    init(file: URL? = nil) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file),
              let kept = try? Self.decoder.decode(Kept.self, from: data) else { return }
        pending = kept.pending
        recent = kept.recent
    }

    private struct Kept: Codable { var pending: [Proposal]; var recent: [Proposal] }

    private func save() {
        guard let file, let data = try? Self.encoder.encode(Kept(pending: pending, recent: recent)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    /// Holds `proposal` and waits up to `wait` for the person; `perform` applies it when they press Apply — now or later.
    func propose(_ proposal: Proposal, wait: Duration, perform: @escaping () -> Data?) async -> Outcome {
        pending.append(proposal)
        self.perform[proposal.id] = perform
        save()
        onProposed?(proposal)
        return await withCheckedContinuation { continuation in
            waiters[proposal.id] = continuation
            Task { [weak self] in
                try? await Task.sleep(for: wait)
                self?.waiters.removeValue(forKey: proposal.id)?.resume(returning: .stillPending)
            }
        }
    }

    /// The person applies it.
    func apply(_ id: UUID) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        let p = pending[i]
        let reply = perform.removeValue(forKey: id)?() ?? performer?(p)   // kept from before a relaunch → replayed
        decide(i, .applied, result: MCPServer.failure(in: reply).map { "failed: \($0)" } ?? "applied")
        waiters.removeValue(forKey: id)?.resume(returning: .applied(reply))
    }

    /// The person rejects it.
    func reject(_ id: UUID) {
        guard let i = pending.firstIndex(where: { $0.id == id }) else { return }
        perform[id] = nil
        decide(i, .rejected, result: nil)
        waiters.removeValue(forKey: id)?.resume(returning: .rejected)
    }

    /// The assistant takes back one of its own; false when it is not its own or no longer pending.
    @discardableResult
    func withdraw(_ id: UUID, by session: UUID) -> Bool {
        guard let i = pending.firstIndex(where: { $0.id == id && $0.session == session }) else { return false }
        perform[id] = nil
        decide(i, .withdrawn, result: nil)
        waiters.removeValue(forKey: id)?.resume(returning: .withdrawn)
        return true
    }

    /// A session ended: what it was still waiting on goes.
    func withdrawAll(of session: UUID) {
        for p in pending where p.session == session { withdraw(p.id, by: session) }
    }

    func proposal(_ id: UUID) -> Proposal? {
        pending.first { $0.id == id } ?? recent.first { $0.id == id }
    }

    private func decide(_ index: Int, _ state: Proposal.State, result: String?) {
        var p = pending.remove(at: index)
        p.state = state
        p.decidedAt = Date()
        p.result = result
        recent.insert(p, at: 0)
        if recent.count > 50 { recent.removeLast(recent.count - 50) }
        save()
        onDecided?(p)
    }

    /// A call's arguments in short, for the person and the log: long text values elided to their size.
    static func summary(_ tool: String, _ args: [String: Any]) -> String {
        let parts = args.keys.sorted().map { key -> String in
            let value = args[key]!
            if let s = value as? String {
                return s.count > 80 ? "\(key): ‹\(s.count) characters›" : "\(key): \(s)"
            }
            if let a = value as? [Any] { return a.count > 6 ? "\(key): ‹\(a.count) items›" : "\(key): \(a.map { "\($0)" }.joined(separator: ", "))" }
            return "\(key): \(value)"
        }
        return parts.isEmpty ? tool : "\(tool) — " + parts.joined(separator: " · ")
    }
}

/// "Pending Changes": the changes waiting for the person, each with who asked, what it would do and why — Apply or
/// Reject. It comes forward when an assistant asks for one and goes when none is left, as the session window does.
struct PendingChangesView: View {
    @ObservedObject var queue: ProposalQueue
    @State private var confirming: ProposalQueue.Proposal?
    /// The changes' own height: the list shows whole up to 420 pt and scrolls past it. A scroll view has no height of
    /// its own, and the window it sized came out 128 pt tall — every change cut off (seen 2026-12-02).
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("An assistant is asking to make changes", systemImage: "hand.raised")
                .font(.title3.weight(.semibold))
            Text("Each waits because of your setting for its kind (Settings ▸ AI Agent ▸ What an assistant may do without asking).")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(queue.pending) { p in row(p) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .frame(height: min(max(listHeight, 1), 420))
        }
        .padding(20)
        .frame(width: 560)
        .confirmationDialog("Apply a change that removes or resets?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            presenting: confirming) { p in
            Button("Apply", role: .destructive) { queue.apply(p.id) }
        } message: { p in
            Text("\(p.summary)\n\nThis cannot be undone from here.")
        }
    }

    private func row(_ p: ProposalQueue.Proposal) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    AgentIcon.image.foregroundStyle(.tint)
                    Text(p.agent).font(.callout.weight(.medium))
                    Text("· \(p.kind.heldBecause)").font(.caption).foregroundStyle(p.isDestructive ? .red : .secondary)
                    Spacer()
                    Text(p.at, format: .dateTime.hour().minute().second()).font(.caption).foregroundStyle(.secondary)
                }
                Text(p.summary).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("Why: \(p.why)").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Reject") { queue.reject(p.id) }
                    Button(p.isDestructive ? "Apply…" : "Apply") {
                        if p.isDestructive { confirming = p } else { queue.apply(p.id) }
                    }
                    .keyboardShortcut(queue.pending.first?.id == p.id ? .defaultAction : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor
final class PendingChangesWindow {
    private let queue: ProposalQueue
    private var window: NSWindow?
    private var watching: AnyCancellable?
    private var shownCount = 0

    init(queue: ProposalQueue) {
        self.queue = queue
        watching = queue.$pending.receive(on: RunLoop.main).sink { [weak self] in self?.refresh($0) }
    }

    func show() { refresh(queue.pending, force: true) }

    private func refresh(_ pending: [ProposalQueue.Proposal], force: Bool = false) {
        guard !pending.isEmpty else { window?.close(); window = nil; shownCount = 0; return }
        let grew = pending.count > shownCount
        shownCount = pending.count
        if window == nil {
            let host = NSHostingController(rootView: PendingChangesView(queue: queue))
            host.sizingOptions = [.preferredContentSize]   // the window grows and shrinks with the changes waiting
            let w = NSWindow(contentViewController: host)
            w.title = "Pending Changes"
            w.styleMask = [.titled, .closable]
            w.level = .floating
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        guard grew || force else { return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        NSApp.requestUserAttention(.informationalRequest)
    }
}
