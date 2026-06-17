import Foundation

/// One MCP tool: a name + description + JSON-Schema, and a main-actor invoke. Most tools return a text
/// result via `invoke`; tools that produce non-text output (e.g. `capture_scene` → a PNG) set `rich`,
/// which returns raw MCP content blocks + an error flag and takes precedence over `invoke`.
struct VerbinalTool {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    let invoke: @MainActor ([String: Any]) -> String
    var rich: (@MainActor ([String: Any]) -> (content: [[String: Any]], isError: Bool))? = nil
}

/// Discovery contract between the running GUI app and the `VerbinalCode mcp` bridge subprocess: on
/// listener-open the app writes its current unix-socket path into a well-known sidecar file; the bridge
/// (this same binary, launched by the MCP client with `mcp`) reads it and `connect()`s there. The path
/// indirection hands out a fresh socket per launch (a stale socket from a crashed run can't confuse a
/// new one) and lets the helper probe without baking in `Bundle.main` paths.
///
/// **Sandbox (App Store):** a sandboxed build gets a private CONTAINER, and the bridge — launched by
/// Claude Desktop — runs in its OWN container at a different path, so neither could see the other under
/// Application Support. The shared **App Group** container is the one location both reach, so the sidecar
/// + socket live there. macOS App Group IDs are team-ID-prefixed and must be declared in the
/// `com.apple.security.application-groups` entitlement of the signed `.app` (see VerbinalCode.entitlements).
///
/// **Non-sandboxed dev build (`swift run`)** has no App Group entitlement, so `groupContainerDirectory()`
/// returns nil and we fall back to `~/Library/Application Support/VerbinalCode` — both processes are
/// unsandboxed there, so the real path is shared. The same code is correct in both worlds.
enum MCPSidecar {
    /// App Store bundle id of the signed `.app`. Placeholder mirroring canfar-mac's `com.codebg.Verbinal`
    /// convention; set it to the real value (matching the provisioning profile) before MAS submission.
    static let appBundleID = "com.codebg.VerbinalCode"

    /// App Group shared between the GUI app and the `mcp` bridge subprocess — both are the SAME signed
    /// binary, so one entitlements file covers both. Team-ID-prefixed (a macOS requirement, unlike iOS's
    /// `group.` prefix). Keep in sync with VerbinalCode.entitlements.
    static let appGroupID = "A4ABW5VD88.com.codebg.VerbinalCode"

    static let fileName = "mcp.sock-path"

    /// Shared App Group container, or nil when the process isn't entitled for it (unsandboxed dev builds,
    /// unit tests) — callers fall back to the legacy per-bundle paths.
    static func groupContainerDirectory() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// Directories the sidecar might live in, in read-probe order (first hit wins): App Group container
    /// (preferred — same path for app + sandboxed bridge), then the legacy sandboxed-container and
    /// unsandboxed Application Support paths as fallbacks for transition / dev builds.
    static func candidateDirectories() -> [URL] {
        var paths: [URL] = []
        if let group = groupContainerDirectory() { paths.append(group) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        paths.append(home.appendingPathComponent(
            "Library/Containers/\(appBundleID)/Data/Library/Application Support/VerbinalCode", isDirectory: true))
        paths.append(home.appendingPathComponent("Library/Application Support/VerbinalCode", isDirectory: true))
        return paths
    }

    /// Directory the running app writes the sidecar into + binds the socket in. App Group container when
    /// entitled; otherwise `~/Library/Application Support/VerbinalCode` for dev builds. Created on demand
    /// (the directory must exist before `bind()`).
    static func writeDirectory() -> URL {
        let dir: URL
        if let group = groupContainerDirectory() {
            dir = group
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            dir = base.appendingPathComponent("VerbinalCode", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Build a fresh socket path. Prefer the App Group container so the sandboxed bridge can `connect()`;
    /// Darwin caps `sockaddr_un.sun_path` at 104 bytes, so guard the length and fall back to temp / `/tmp`.
    /// Includes the PID so concurrent dev runs don't collide.
    static func suggestedSocketPath() -> String {
        let pid = getpid()
        let candidate = writeDirectory().appendingPathComponent("mcp-\(pid).sock").path
        if candidate.utf8.count <= 100 { return candidate }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(pid).sock").path
        if tmp.utf8.count <= 100 { return tmp }
        return "/tmp/verbinal-mcp-\(pid).sock"
    }

    /// Atomically write the socket path (single line + newline) for the bridge to read.
    static func write(socketPath: String) {
        let target = writeDirectory().appendingPathComponent(fileName)
        try? Data((socketPath + "\n").utf8).write(to: target, options: .atomic)
    }

    /// Read the socket path the running app last wrote, probing `directories` in order (tests pass an
    /// explicit list so a real app's sidecar can't shadow them).
    static func read(directories: [URL] = candidateDirectories()) -> String? {
        for dir in directories {
            let url = dir.appendingPathComponent(fileName)
            if let data = try? Data(contentsOf: url), let s = String(data: data, encoding: .utf8) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    static func clear() {
        try? FileManager.default.removeItem(at: writeDirectory().appendingPathComponent(fileName))
    }
}

/// Minimal MCP JSON-RPC dispatcher: initialize / tools/list / tools/call → the verbinal tools. Runs on
/// the main actor so tool invokes can mutate the UI safely.
@MainActor
final class MCPServer {
    private let tools: [VerbinalTool]
    private let byName: [String: VerbinalTool]
    init(tools: [VerbinalTool]) { self.tools = tools; self.byName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }) }

    /// General description handed to the MCP client at `initialize` (clients surface it to the model as
    /// server instructions) — the protocol-level overview of what Verbinal Code is and how to drive it.
    static let instructions = """
    Verbinal Code is a native macOS 3D repository viewer: it renders a git repo as a CAD-style board \
    where files, functions, and packages are shaped, colored 3D glyphs, alongside a right panel with \
    Files / Code / Legend tabs. These tools drive that live app — query the repo and current view; \
    orbit / pan / zoom / frame the camera; select and open files and functions; switch the panel tab and \
    the board's function-vs-file granularity; customize the shape legend (per-category and per-instance \
    shape, color, and material), promote directories to 3D module platforms, and paint graffiti tags; \
    show an info banner; and capture the board to a PNG image. Call describe_app for a categorized tour. \
    Camera/scene changes apply on the next rendered frame. Code-editing tools are present only when the \
    app was launched with VERBINAL_MCP_ALLOW_EDIT.
    """

    func serve(on transport: MCPTransport) async {
        do { for try await frame in transport.incoming { if let resp = handle(frame) { try? await transport.send(resp) } } }
        catch { /* connection ended */ }
        await transport.close()
    }

    /// Pure request→response (testable). Returns nil for notifications.
    func handle(_ frame: Data) -> Data? {
        guard let obj = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
              let method = obj["method"] as? String else { return nil }
        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            return reply(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2024-11-05",
                              "serverInfo": ["name": "verbinal-code", "version": "0.1"],
                              "instructions": Self.instructions,
                              "capabilities": ["tools": ["listChanged": false]]])
        case "notifications/initialized", "initialized": return nil
        case "ping": return reply(id, [:])
        case "tools/list":
            return reply(id, ["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] }])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard let tool = byName[name] else { return errorReply(id, -32602, "Unknown tool: \(name)") }
            let args = params["arguments"] as? [String: Any] ?? [:]
            if let rich = tool.rich {                       // image/binary tools (e.g. capture_scene)
                let r = rich(args)
                return reply(id, ["content": r.content, "isError": r.isError])
            }
            let text = tool.invoke(args)
            return reply(id, ["content": [["type": "text", "text": text]], "isError": false])
        default: return errorReply(id, -32601, "Method not found: \(method)")
        }
    }

    private func reply(_ id: Any?, _ result: [String: Any]) -> Data? {
        var o: [String: Any] = ["jsonrpc": "2.0", "result": result]; o["id"] = id ?? NSNull()
        return try? JSONSerialization.data(withJSONObject: o)
    }
    private func errorReply(_ id: Any?, _ code: Int, _ msg: String) -> Data? {
        var o: [String: Any] = ["jsonrpc": "2.0", "error": ["code": code, "message": msg]]; o["id"] = id ?? NSNull()
        return try? JSONSerialization.data(withJSONObject: o)
    }
}

/// Owns the unix-socket server + sidecar; serves each connection concurrently. Started from AppDelegate.
@MainActor
final class MCPServerService {
    private var server: SocketServer?
    private var loopTask: Task<Void, Never>?
    private let mcpServer: MCPServer
    private(set) var isRunning = false
    private(set) var socketPath: String?
    private(set) var lastError: String?

    init(tools: [VerbinalTool]) { mcpServer = MCPServer(tools: tools) }

    func start() {
        guard !isRunning else { return }
        let path = MCPSidecar.suggestedSocketPath()
        let server = SocketServer(socketPath: path)
        do { try server.start() } catch {
            lastError = error.localizedDescription
            FileHandle.standardError.write(Data("[mcp] server start failed: \(error)\n".utf8)); return
        }
        MCPSidecar.write(socketPath: path)
        self.server = server; self.socketPath = path; self.isRunning = true; self.lastError = nil
        let s = mcpServer
        loopTask = Task {
            for await transport in server.connections {
                Task { await s.serve(on: transport) }   // concurrent: clients hold idle connections
            }
        }
    }
    func stop() {
        loopTask?.cancel(); loopTask = nil
        server?.stop(); server = nil
        MCPSidecar.clear()
        isRunning = false; socketPath = nil
    }

    /// Loopback self-test: dial our own socket and round-trip `initialize`.
    func selfTest() async -> String {
        guard let path = socketPath else { return "Server is not running." }
        let client = SocketTransport.client(socketPath: path)
        do {
            try await client.start()
            let req = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                                  "params": ["protocolVersion": "2024-11-05"]])
            try await client.send(req)
            for try await frame in client.incoming {
                await client.close()
                if let o = (try? JSONSerialization.jsonObject(with: frame)) as? [String: Any],
                   let r = o["result"] as? [String: Any], let info = r["serverInfo"] as? [String: Any] {
                    return "OK — reached \(info["name"] ?? "?")"
                }
                return "Unexpected reply."
            }
            return "No reply."
        } catch { return "Failed: \(error.localizedDescription)" }
    }
}

/// The `VerbinalCode mcp` entry: splice the client's stdio (ndjson) to the running app's socket
/// (Content-Length). Never returns.
enum MCPStdioBridge {
    static func runAndExit() -> Never {
        let sema = DispatchSemaphore(value: 0)
        Task { await run(); sema.signal() }
        sema.wait()
        exit(0)
    }

    private static func run() async {
        let stdio = StdioTransport()
        // The app may be mid-launch, or a stale sidecar may be getting rewritten — poll briefly rather
        // than failing on the first miss.
        guard let socket = await connectToApp(timeout: 3) else {
            FileHandle.standardError.write(Data(noServerHint().utf8))
            return
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do { for try await frame in stdio.incoming { try? await socket.send(frame) } } catch {}
                await socket.close()
            }
            group.addTask {
                do { for try await frame in socket.incoming { try? await stdio.send(frame) } } catch {}
                await stdio.close()
            }
        }
    }

    /// Resolve the sidecar and connect to the running app's socket, retrying briefly. Returns a started
    /// transport, or nil after `timeout` (app not running / MCP disabled / stale socket).
    private static func connectToApp(timeout: TimeInterval) async -> SocketTransport? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let path = MCPSidecar.read() {
                let socket = SocketTransport.client(socketPath: path)
                if (try? await socket.start()) != nil { return socket }
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        } while Date() < deadline
        return nil
    }

    /// Actionable stderr hint (surfaces in the MCP client's logs) for the common failure: this bridge
    /// only relays to the *running* Verbinal Code app with MCP enabled — it isn't a standalone server.
    private static func noServerHint() -> String {
        let probed = MCPSidecar.candidateDirectories()
            .map { "  - " + $0.appendingPathComponent(MCPSidecar.fileName).path }
            .joined(separator: "\n")
        return """
        [mcp] No running Verbinal Code MCP server found. This bridge relays to the Verbinal Code app — it \
        must be running with MCP turned on:
          1. Launch Verbinal Code.
          2. Settings (⌘,) → enable “Allow external AI agents”  (or launch it with VERBINAL_MCP=1).
        Then reconnect this server in your MCP client. Looked for the socket sidecar in:
        \(probed)

        """
    }
}
