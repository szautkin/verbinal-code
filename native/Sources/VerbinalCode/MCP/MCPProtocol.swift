import Foundation

/// The MCP versions Verbinal Code speaks, as Verbinal does (canfar-mac MCPCore/MCPProtocol.swift): the four legacy
/// versions, negotiated at `initialize`, and the stateless 2026-07-28, where every request declares its version in
/// `_meta` and `server/discover` stands in for the handshake. A version it does not speak is refused clearly, naming
/// those it does — by the app and by the bridge while the app is closed. Plan I1.
enum MCPProtocol {
    /// The modern versions.
    static let modern = ["2026-07-28"]
    /// The legacy versions, newest first.
    static let legacy = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    /// Every version, newest first — `server/discover`'s `supportedVersions`.
    static var supported: [String] { modern + legacy }

    enum Meta {
        static let protocolVersion = "io.modelcontextprotocol/protocolVersion"
        static let clientInfo = "io.modelcontextprotocol/clientInfo"
        static let serverInfo = "io.modelcontextprotocol/serverInfo"
    }

    /// "Unsupported protocol version" (2026-07-28 reserves -32020…-32099).
    static let unsupportedVersionCode = -32_022
    /// A list result may be kept this long by the client (modern `ttlMs`).
    static let listTTLMilliseconds = 60_000
    /// The results a modern client may cache.
    static let listMethods: Set<String> = ["tools/list", "resources/list", "server/discover"]

    /// The version a request declares in its `_meta` — modern requests only.
    static func declaredVersion(_ params: [String: Any]?) -> String? {
        (params?["_meta"] as? [String: Any])?[Meta.protocolVersion] as? String
    }

    /// The client's identity a modern request declares in its `_meta`.
    static func declaredClient(_ params: [String: Any]?) -> [String: Any]? {
        (params?["_meta"] as? [String: Any])?[Meta.clientInfo] as? [String: Any]
    }

    /// The version an `initialize` is answered with: the one asked for when Verbinal Code speaks it, else the newest
    /// legacy one (the modern version has no handshake).
    static func negotiated(_ requested: String?) -> String {
        requested.flatMap { legacy.contains($0) ? $0 : nil } ?? legacy[0]
    }

    /// -32022, naming the versions spoken and the one asked for.
    static func unsupported(id: Any?, requested: String) -> Data {
        let frame: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull(),
                                    "error": ["code": unsupportedVersionCode, "message": "Unsupported protocol version",
                                              "data": ["supported": supported, "requested": requested]]]
        return (try? JSONSerialization.data(withJSONObject: frame)) ?? Data()
    }

    /// `server/discover`'s answer.
    static func discover(instructions: String?) -> [String: Any] {
        var result: [String: Any] = ["supportedVersions": supported, "capabilities": ["tools": [String: Any]()],
                                     "ttlMs": listTTLMilliseconds, "cacheScope": "private"]
        if let instructions { result["instructions"] = instructions }
        return result
    }

    /// A reply as a modern client reads it: its result typed `complete`, the server's identity in `_meta`, and a
    /// list's caching. An error passes as it is.
    static func modernized(_ reply: Data, method: String) -> Data {
        guard var frame = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
              var result = frame["result"] as? [String: Any] else { return reply }
        if result["resultType"] == nil { result["resultType"] = "complete" }
        var meta = result["_meta"] as? [String: Any] ?? [:]
        meta[Meta.serverInfo] = ["name": "verbinal-code", "version": AppInfo.current.marketing]
        result["_meta"] = meta
        if listMethods.contains(method) {
            result["ttlMs"] = listTTLMilliseconds
            result["cacheScope"] = "private"
        }
        frame["result"] = result
        return (try? JSONSerialization.data(withJSONObject: frame)) ?? reply
    }
}
