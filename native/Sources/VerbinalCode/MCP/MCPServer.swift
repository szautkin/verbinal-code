import Foundation

/// One MCP tool: a name + description + JSON-Schema, and a main-actor invoke returning a text result.
struct VerbinalTool {
    let name: String
    let description: String
    let inputSchema: [String: Any]
    let invoke: @MainActor ([String: Any]) -> String
}

/// Advertises the running app's MCP socket path to the `VerbinalCode mcp` bridge via a sidecar file.
/// verbinal-code is a non-sandboxed `swift run` executable, so a fixed path under Application Support
/// works (no App Group / entitlement needed).
enum MCPSidecar {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("VerbinalCode", isDirectory: true)
    }
    static var sidecarPath: URL { directory.appendingPathComponent("mcp.sock-path") }
    static func suggestedSocketPath() -> String {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)  // must exist before bind()
        return directory.appendingPathComponent("mcp-\(getpid()).sock").path
    }
    static func write(socketPath: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(socketPath.utf8).write(to: sidecarPath, options: .atomic)
    }
    static func read() -> String? {
        guard let data = try? Data(contentsOf: sidecarPath), let s = String(data: data, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
    static func clear() { try? FileManager.default.removeItem(at: sidecarPath) }
}

/// Minimal MCP JSON-RPC dispatcher: initialize / tools/list / tools/call → the verbinal tools. Runs on
/// the main actor so tool invokes can mutate the UI safely.
@MainActor
final class MCPServer {
    private let tools: [VerbinalTool]
    private let byName: [String: VerbinalTool]
    init(tools: [VerbinalTool]) { self.tools = tools; self.byName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }) }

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
                              "capabilities": ["tools": ["listChanged": false]]])
        case "notifications/initialized", "initialized": return nil
        case "ping": return reply(id, [:])
        case "tools/list":
            return reply(id, ["tools": tools.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.inputSchema] }])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard let tool = byName[name] else { return errorReply(id, -32602, "Unknown tool: \(name)") }
            let text = tool.invoke(params["arguments"] as? [String: Any] ?? [:])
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
        guard let socketPath = MCPSidecar.read() else {
            FileHandle.standardError.write(Data("[mcp] no sidecar — is Verbinal Code running?\n".utf8))
            return
        }
        let stdio = StdioTransport()
        let socket = SocketTransport.client(socketPath: socketPath)
        do { try await socket.start() } catch {
            FileHandle.standardError.write(Data("[mcp] connect failed: \(error)\n".utf8)); return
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
}
