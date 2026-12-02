import Foundation

/// What an assistant launches as Verbinal Code's MCP server (`… mcp`): it relays between the assistant (stdio) and the
/// running app (socket), and keeps the assistant's connection alive while the app is not there.
///
/// An assistant whose server fails its handshake gives up on it, and one whose server exits loses its tools until the
/// person reconnects it by hand. So while Verbinal Code is closed the bridge answers the handshake itself, lists the
/// tools the app listed last, and answers each call with a tool error saying what to open — something the assistant
/// reads, not a protocol error. When the app appears, the bridge introduces itself (so the app continues the same
/// session), replays the assistant's `initialize`, and tells the assistant its tool list has changed; when the app
/// quits mid-call, every request it was holding gets an answer. It ends with its client — or when the app closes it.
///
/// Ported from Verbinal (canfar-mac, shared/VerbinalKit MCPCore/ResilientBridge.swift — MPL-2.0, same author), on this
/// app's dictionary JSON-RPC.
actor ResilientBridge {

    struct Configuration: Sendable {
        var serverName = "verbinal-code"
        var serverVersion: String
        /// The tool error and handshake words while the app cannot be reached.
        var notRunningMessage: String
        /// What the handshake tells an assistant besides that the app is closed — how to start once it is running.
        var instructions: String?
        /// Who the bridge is, told to the app with its introduction.
        var identity: RelayIdentity?
        /// How often it looks for the app at first, and after `patience`.
        var reconnectInterval: Duration = .seconds(2)
        var patientReconnectInterval: Duration = .seconds(30)
        var patience: Duration = .seconds(60)
        /// How long a replayed handshake may take.
        var handshakeTimeout: Duration = .seconds(120)
        /// How long the assistant's first messages wait for the first connection attempt; past it they are answered
        /// as if the app were closed, and a late connection replays the handshake.
        var firstConnectGrace: Duration = .seconds(3)
    }

    /// The tool list the app gave last, so an assistant still sees its tools while the app is closed. Kept at the
    /// first of `urls` that takes the write: an unentitled process can be handed an App Group path it cannot write,
    /// so — like the socket — it falls through to the next place.
    struct ManifestCache: Sendable {
        let urls: [URL]
        init(url: URL) { urls = [url] }
        init(urls: [URL]) { self.urls = urls }
        func load() -> [Any] {
            for url in urls {
                if let data = try? Data(contentsOf: url),
                   let tools = try? JSONSerialization.jsonObject(with: data) as? [Any] { return tools }
            }
            return []
        }
        func save(_ tools: [Any]) {
            guard JSONSerialization.isValidJSONObject(tools),
                  let data = try? JSONSerialization.data(withJSONObject: tools) else { return }
            for url in urls {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if (try? data.write(to: url, options: .atomic)) != nil { return }
            }
        }
    }

    /// JSON-RPC "server error" — the app is not there, or the bridge is ending.
    static let serviceUnavailable = -32000

    private let client: any MCPTransport
    private let connect: @Sendable () async -> (any MCPTransport)?
    private let manifest: ManifestCache
    private let configuration: Configuration
    private let log: @Sendable (String) -> Void
    /// The concise per-frame trace (`VERBINAL_MCP_TRACE=1`): direction, method, id, size — never a frame's content.
    private let trace: (@Sendable (String) -> Void)?

    private var app: (any MCPTransport)?
    /// Bumped per app connection so a late frame from a closed one is ignored.
    private var generation = 0
    /// The assistant's own `initialize` params, replayed to each new app connection.
    private var clientInitialize: [String: Any]?
    private var clientSentInitialized = false
    /// Requests relayed to the app and not yet answered: id key → (the id as sent, its method).
    private var pending: [String: (id: Any, method: String)] = [:]
    private var handshake: (key: String, waiter: CheckedContinuation<Data?, Never>)?
    private var reconnecting: Task<Void, Never>?
    private var awaySince: ContinuousClock.Instant?
    private var waker: ResumeOnce?
    /// Why the bridge is ending; nil while it relays.
    private var stopReason: String?
    private var finished: ResumeOnce?
    /// Made once: each connection introduces the bridge with it first, so the app continues this assistant's
    /// session after a restart.
    private let relaySecret = AgentSession.newRelaySecret()

    init(client: any MCPTransport, connect: @escaping @Sendable () async -> (any MCPTransport)?,
         manifest: ManifestCache, configuration: Configuration, log: @escaping @Sendable (String) -> Void = { _ in },
         trace: (@Sendable (String) -> Void)? = nil) {
        self.client = client; self.connect = connect; self.manifest = manifest
        self.configuration = configuration; self.log = log; self.trace = trace
    }

    /// One trace line: `→` assistant to app, `←` app to assistant.
    static func traceLine(_ arrow: String, _ object: [String: Any]?, bytes: Int, app attached: Bool) -> String {
        let method = object?["method"] as? String ?? (object?["error"] != nil ? "error" : "result")
        let id = object?["id"].map { "\($0)" } ?? "-"
        return "\(arrow) \(method) id=\(id) \(bytes) bytes\(attached ? "" : " (app closed)")"
    }

    /// Relays until the assistant hangs up, or the bridge is stopped.
    func run() async {
        guard stopReason == nil else { return }
        let first = Task { if await !self.attach() { self.startReconnecting() } }
        await Self.wait(for: first, atMost: configuration.firstConnectGrace)
        let relaying = Task { await self.relayClient() }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            finished = ResumeOnce(done)
            if stopReason != nil { finished?.resume() }
        }
        relaying.cancel()
        reconnecting?.cancel()
        waker?.resume()
        await app?.close()
    }

    private func relayClient() async {
        do { for try await frame in client.incoming { await fromClient(frame) } }
        catch { log("client stream ended: \(error)") }
        finished?.resume()
    }

    /// Ends the bridge: every request the app was holding is answered with `reason`, the app's link closes, and
    /// `run()` returns.
    func stop(_ reason: String) async {
        guard stopReason == nil else { return }
        stopReason = reason
        log("stopping: \(reason)")
        reconnecting?.cancel(); reconnecting = nil
        waker?.resume()
        abandonHandshake()
        await answerPending { _ in reason }
        if let app { self.app = nil; generation += 1; await app.close() }
        finished?.resume()
    }

    // MARK: - Assistant → app

    private func fromClient(_ frame: Data) async {
        let request = Self.object(frame)
        let method = request?["method"] as? String
        let id = request?["id"].flatMap { $0 is NSNull ? nil : $0 }
        let isRequest = method != nil && id != nil
        trace?(Self.traceLine("→", request, bytes: frame.count, app: app != nil))
        if method == "initialize", isRequest { clientInitialize = request?["params"] as? [String: Any] ?? [:] }
        if method == "notifications/initialized" { clientSentInitialized = true }

        if let stopReason {
            if isRequest, let id { await sendError(id, stopReason) }
            return
        }
        if let app {
            // Recorded before sending: the answer can arrive while `send` awaits.
            if isRequest, let id, let method, let key = Self.key(id) { pending[key] = (id, method) }
            do { try await app.send(frame); return }
            catch {
                log("app send failed: \(error)")
                if isRequest, let id, let key = Self.key(id) { pending[key] = nil }
                await appClosed(generation: generation)
            }
        }
        // Detached. Notifications need no answer; anything unparseable is left for the app once it is back.
        guard isRequest, let id, let method else { return }
        await answerWhileClosed(id: id, method: method, params: request?["params"] as? [String: Any])
    }

    private func answerWhileClosed(id: Any, method: String, params: [String: Any]?) async {
        let message = configuration.notRunningMessage
        let handshakeText = [message, configuration.instructions].compactMap { $0 }.joined(separator: " ")
        // I1: as the app — a version not spoken refused, a modern request answered in its shape, `initialize` negotiated.
        let declared = MCPProtocol.declaredVersion(params)
        if let declared, !MCPProtocol.supported.contains(declared) {
            do { try await client.send(MCPProtocol.unsupported(id: id, requested: declared)) } catch { log("client send failed: \(error)") }
            return
        }
        let modern = declared != nil || method == "server/discover"
        switch method {
        case "server/discover":
            await sendResult(id, MCPProtocol.discover(instructions: handshakeText), modern: method)
        case "initialize":
            await sendResult(id, ["protocolVersion": MCPProtocol.negotiated(params?["protocolVersion"] as? String),
                                  "capabilities": ["tools": ["listChanged": true]],
                                  "serverInfo": ["name": configuration.serverName, "version": configuration.serverVersion],
                                  "instructions": handshakeText])
        case "tools/list":
            await sendResult(id, ["tools": manifest.load()], modern: modern ? method : nil)
        case "tools/call":
            await sendResult(id, ["content": [["type": "text", "text": message]], "isError": true], modern: modern ? method : nil)
        case "ping":
            await sendResult(id, [:])
        default:
            await sendError(id, message)
        }
    }

    // MARK: - App → assistant

    private func fromApp(_ frame: Data, generation gen: Int) async {
        guard gen == generation else { return }
        let object = Self.object(frame)
        trace?(Self.traceLine("←", object, bytes: frame.count, app: true))
        // The app closing this bridge: for the bridge, not the assistant.
        if let reason = AgentSession.closeReason(object) { await stop(reason); return }
        if let object, object["method"] == nil, let id = object["id"], let key = Self.key(id) {
            if let handshake, handshake.key == key {
                self.handshake = nil
                handshake.waiter.resume(returning: frame)
                return
            }
            if pending.removeValue(forKey: key)?.method == "tools/list",
               let tools = (object["result"] as? [String: Any])?["tools"] as? [Any] {
                manifest.save(tools)
            }
        }
        do { try await client.send(frame) } catch { log("client send failed: \(error)") }
    }

    private func appClosed(generation gen: Int) async {
        guard gen == generation, app != nil || handshake != nil else { return }
        log("app connection closed")
        app = nil
        abandonHandshake()
        let closed = configuration.notRunningMessage
        await answerPending { method in "Verbinal Code closed before answering \(method). \(closed)" }
        startReconnecting()
    }

    /// Answers every request the app was holding, each with what `message` says for its method.
    private func answerPending(_ message: (String) -> String) async {
        let unanswered = pending
        pending.removeAll()
        for (_, request) in unanswered.sorted(by: { $0.key < $1.key }) { await sendError(request.id, message(request.method)) }
    }

    // MARK: - Connecting

    /// Connects to the app, introduces the bridge and, when the assistant has already shaken hands, replays that
    /// handshake. True once relaying.
    private func attach() async -> Bool {
        guard stopReason == nil, let link = await connect() else { return false }
        generation += 1
        let gen = generation
        Task { [weak self] in
            do { for try await frame in link.incoming { await self?.fromApp(frame, generation: gen) } } catch {}
            await self?.appClosed(generation: gen)
        }
        do { try await link.send(AgentSession.relayIntroduction(secret: relaySecret, identity: configuration.identity)) }
        catch { generation += 1; await link.close(); return false }
        if let initialize = clientInitialize {
            guard await replay(initialize, over: link, generation: gen) else {
                generation += 1   // the link is abandoned; ignore what it still sends
                await link.close()
                return false
            }
        }
        app = link
        awaySince = nil
        log("attached to the app")
        if clientInitialize != nil { await notifyClient("notifications/tools/list_changed") }
        return true
    }

    private func replay(_ params: [String: Any], over link: any MCPTransport, generation gen: Int) async -> Bool {
        let id = "verbinal-bridge-handshake-\(gen)"
        guard let bytes = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id,
                                                                       "method": "initialize", "params": params]),
              let key = Self.key(id) else { return false }
        let timeout = configuration.handshakeTimeout
        let response: Data? = await withCheckedContinuation { waiter in
            handshake = (key, waiter)
            Task { [weak self] in
                do { try await link.send(bytes) } catch { await self?.abandonHandshake(key) }
                try? await Task.sleep(for: timeout)
                await self?.abandonHandshake(key)
            }
        }
        guard let response, let object = Self.object(response), object["error"] == nil else { return false }
        if clientSentInitialized {
            try? await link.send(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        }
        return true
    }

    /// Ends the handshake being replayed, if it is `key`'s — or any, without one.
    private func abandonHandshake(_ key: String? = nil) {
        guard let handshake, key == nil || handshake.key == key else { return }
        self.handshake = nil
        handshake.waiter.resume(returning: nil)
    }

    private func startReconnecting() {
        guard reconnecting == nil, stopReason == nil else { return }
        if awaySince == nil { awaySince = .now }
        reconnecting = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pauseBeforeLooking()
                guard let self, !Task.isCancelled else { return }
                if await self.reconnectOnce() { return }
            }
        }
    }

    private func pauseBeforeLooking() async {
        let away = awaySince.map { ContinuousClock.now - $0 } ?? .zero
        let interval = away < configuration.patience ? configuration.reconnectInterval : configuration.patientReconnectInterval
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(next)
            waker = once
            Task { try? await Task.sleep(for: interval); once.resume() }
        }
        waker = nil
    }

    private func reconnectOnce() async -> Bool {
        if await attach() || stopReason != nil { reconnecting = nil; return true }
        return false
    }

    /// Returns when `task` finishes or `limit` passes, whichever is first; `task` itself carries on.
    private static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { await task.value; once.resume() }
            Task { try? await Task.sleep(for: limit); once.resume() }
        }
    }

    // MARK: - Sending

    /// `modern`: the method of a modern request — its answer gets the modern shape.
    private func sendResult(_ id: Any, _ result: [String: Any], modern method: String? = nil) async {
        guard let method, let bytes = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result]) else {
            return await send(["jsonrpc": "2.0", "id": id, "result": result])
        }
        do { try await client.send(MCPProtocol.modernized(bytes, method: method)) } catch { log("client send failed: \(error)") }
    }
    private func sendError(_ id: Any, _ message: String) async {
        await send(["jsonrpc": "2.0", "id": id, "error": ["code": Self.serviceUnavailable, "message": message]])
    }
    private func send(_ object: [String: Any]) async {
        guard let bytes = try? JSONSerialization.data(withJSONObject: object) else { return }
        do { try await client.send(bytes) } catch { log("client send failed: \(error)") }
    }
    private func notifyClient(_ method: String) async {
        do { try await client.send(Data(#"{"jsonrpc":"2.0","method":"\#(method)"}"#.utf8)) }
        catch { log("client send failed: \(error)") }
    }

    // MARK: - JSON

    static func object(_ frame: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any]
    }
    /// A JSON-RPC id as a dictionary key — a string and a number with the same digits are different ids.
    static func key(_ id: Any) -> String? {
        if let s = id as? String { return "s:" + s }
        if let n = id as? NSNumber { return "n:" + n.stringValue }
        return nil
    }
}

/// Resumes a continuation from whichever caller gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    func resume() {
        lock.withLock { defer { continuation = nil }; return continuation }?.resume()
    }
}
