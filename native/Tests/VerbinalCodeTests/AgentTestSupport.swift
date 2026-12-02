import XCTest
@testable import VerbinalCode

// Shared by the agent tests (AgentConnectivityTests, SessionGateTests): JSON-RPC over in-memory pipes.

/// Everything a transport receives, collected in the background; `next` waits (bounded) for the first that matches.
final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[String: Any]] = []
    init(_ transport: InMemoryTransport) {
        Task { [weak self] in
            do { for try await frame in transport.incoming {
                if let o = ResilientBridge.object(frame) { self?.lock.withLock { self?.frames.append(o) } }
            } } catch {}
        }
    }
    func next(timeout: TimeInterval = 3, where match: @escaping ([String: Any]) -> Bool = { _ in true }) async -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let hit: [String: Any]? = lock.withLock {
                guard let i = frames.firstIndex(where: match) else { return nil }
                return frames.remove(at: i)
            }
            if let hit { return hit }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }
}

func rpc(_ id: Int, _ method: String, _ params: [String: Any] = [:]) -> Data {
    json(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
}
func note(_ method: String) -> Data { json(["jsonrpc": "2.0", "method": method]) }
func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

/// `XCTUnwrap` for a value produced by an `await` (XCTUnwrap's autoclosure cannot hold one).
func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
