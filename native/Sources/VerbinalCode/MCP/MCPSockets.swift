// VENDORED from canfar-mac (shared/VerbinalKit/Sources/MCPCore) — MPL-2.0, © 2025-2026 Serhii Zautkin.
// Unix-domain-socket transport (client + server) and the stdio transport. Plain POSIX (not
// Network.framework) so it works under the sandbox without a network.server entitlement.
import Foundation
import Darwin

/// MCP transport over a unix-domain socket, Content-Length framing.
public final class SocketTransport: MCPTransport, @unchecked Sendable {
    private var fd: Int32
    private let connectingPath: String?
    private let decoder: FrameCodec.Decoder
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var closed = false
    private var started = false
    private var readTask: Task<Void, Never>?

    public let incoming: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    public init(connectedFD: Int32) {
        self.fd = connectedFD; self.connectingPath = nil
        self.decoder = FrameCodec.Decoder(mode: .contentLength)
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        self.incoming = AsyncThrowingStream { c = $0 }; self.continuation = c
        continuation.onTermination = { [weak self] _ in self?.tearDown() }
    }
    fileprivate init(connectingTo path: String) {
        self.fd = -1; self.connectingPath = path
        self.decoder = FrameCodec.Decoder(mode: .contentLength)
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        self.incoming = AsyncThrowingStream { c = $0 }; self.continuation = c
        continuation.onTermination = { [weak self] _ in self?.tearDown() }
    }
    public static func client(socketPath: String) -> SocketTransport { SocketTransport(connectingTo: socketPath) }

    public func start() async throws {
        try checkOpen()
        if !markStarted() { return }
        if let path = connectingPath { try await connect(to: path) }
        beginReceive()
    }
    public func send(_ payload: Data) async throws {
        try checkOpen()
        try writeAll(FrameCodec.encode(payload, mode: .contentLength))
    }
    public func close() async { tearDown() }

    private func connect(to path: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let cfd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                guard cfd >= 0 else { cont.resume(throwing: MCPTransportError.io(errno, posixMessage())); return }
                do {
                    try withUnixAddr(path: path) { addr, len in
                        try ptr(of: &addr) { sptr in
                            if Darwin.connect(cfd, sptr, len) != 0 {
                                let err = errno; Darwin.close(cfd); throw MCPTransportError.io(err, posixMessage(err))
                            }
                        }
                    }
                } catch { cont.resume(throwing: error); return }
                self.stateLock.lock(); self.fd = cfd; self.stateLock.unlock()
                cont.resume()
            }
        }
    }

    private func beginReceive() { readTask = Task.detached(priority: .utility) { [weak self] in self?.readLoop() } }

    /// Runs on a detached worker, parked in a blocking `Darwin.read`. A blocked `read` is NOT interrupted
    /// by Task cancellation — it only returns when the fd reaches EOF or errors. So an orderly shutdown
    /// (`tearDown`/`finishStream`) must `shutdown(fd, SHUT_RDWR)` before `close(fd)` to force this `read` to
    /// return 0 promptly; otherwise the worker would stay parked until the *peer* eventually closes. The
    /// `n == 0` it then sees lands in `finishStream(with: nil)`, a no-op once `closed` is set.
    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            stateLock.lock(); let isClosed = closed; let currentFD = fd; stateLock.unlock()
            if isClosed || currentFD < 0 { return }
            let n = buf.withUnsafeMutableBufferPointer { Darwin.read(currentFD, $0.baseAddress, $0.count) }
            if n == 0 { finishStream(with: nil); return }
            if n < 0 { let err = errno; if err == EINTR { continue }; finishStream(with: MCPTransportError.io(err, posixMessage(err))); return }
            do { for frame in try feedDecoder(Data(bytes: buf, count: n)) { continuation.yield(frame) } }
            catch { finishStream(with: MCPTransportError.framing("\(error)")); return }
        }
    }
    private func feedDecoder(_ chunk: Data) throws -> [Data] { stateLock.lock(); defer { stateLock.unlock() }; return try decoder.feed(chunk) }

    private func writeAll(_ data: Data) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        stateLock.lock(); let writeFD = fd; stateLock.unlock()
        guard writeFD >= 0 else { throw MCPTransportError.closed }
        let total = data.count; var sent = 0
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Void in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw MCPTransportError.io(EINVAL, "empty buffer") }
            while sent < total {
                let n = Darwin.write(writeFD, base.advanced(by: sent), total - sent)
                if n < 0 { let err = errno; if err == EINTR { continue }; throw MCPTransportError.io(err, posixMessage(err)) }
                sent += n
            }
        }
    }

    private func tearDown() {
        stateLock.lock(); guard !closed else { stateLock.unlock(); return }
        closed = true; let closingFD = fd; fd = -1; stateLock.unlock()
        readTask?.cancel(); readTask = nil
        Self.shutdownAndClose(closingFD)
        continuation.finish()
    }
    private func finishStream(with error: Error?) {
        stateLock.lock(); guard !closed else { stateLock.unlock(); return }
        closed = true; let closingFD = fd; fd = -1; stateLock.unlock()
        Self.shutdownAndClose(closingFD)
        if let error = error { continuation.finish(throwing: error) } else { continuation.finish() }
    }

    /// `shutdown(SHUT_RDWR)` then `close`. The shutdown is the part that matters: it forces a `readLoop`
    /// blocked in `Darwin.read` on this fd to return 0 immediately (Task cancellation can't wake a blocked
    /// read), so the worker exits promptly instead of lingering until the peer closes. `close` alone is not
    /// enough — the kernel keeps the underlying socket alive for the in-flight `read` until shutdown/EOF.
    private static func shutdownAndClose(_ fd: Int32) {
        guard fd >= 0 else { return }
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        _ = Darwin.close(fd)
    }
    private func checkOpen() throws { stateLock.lock(); defer { stateLock.unlock() }; if closed { throw MCPTransportError.closed } }
    private func markStarted() -> Bool { stateLock.lock(); defer { stateLock.unlock() }; if started { return false }; started = true; return true }

    /// True once `close()`/`tearDown()`/`finishStream` has run. Used by `SocketServer` to prune already-
    /// finished connections from its outstanding set so a long-lived listener doesn't accumulate them.
    var isClosed: Bool { stateLock.lock(); defer { stateLock.unlock() }; return closed }
}

/// Listens on a unix-domain socket path, yields one `SocketTransport` per accepted connection.
public final class SocketServer: @unchecked Sendable {
    public let socketPath: String
    private var listenFD: Int32 = -1
    private var stopped = false
    private let stateLock = NSLock()
    private let queue: DispatchQueue
    public let connections: AsyncStream<SocketTransport>
    private let continuation: AsyncStream<SocketTransport>.Continuation
    /// Every transport we've accepted+started but whose owning fd we haven't yet handed responsibility for
    /// closing. `stop()` closes these so a connection that was buffered in `connections` (or yielded just
    /// as we stopped) doesn't leak its fd; pruned of already-closed entries on each accept so it can't grow
    /// without bound on a long-lived listener. Closing a transport that a consumer is actively serving is a
    /// safe no-op (`tearDown` is idempotent) — the consumer just sees its `incoming` finish.
    private var accepted: [SocketTransport] = []

    public init(socketPath: String, queue: DispatchQueue = DispatchQueue(label: "MCP.SocketServer", qos: .utility)) {
        self.socketPath = socketPath; self.queue = queue
        var c: AsyncStream<SocketTransport>.Continuation!
        self.connections = AsyncStream { c = $0 }; self.continuation = c
    }

    public func start() throws {
        stateLock.lock(); if stopped { stateLock.unlock(); throw MCPTransportError.closed }; stateLock.unlock()
        try? FileManager.default.removeItem(atPath: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MCPTransportError.io(errno, "socket(): \(posixMessage())") }
        try withUnixAddr(path: socketPath) { addr, len in
            try ptr(of: &addr) { sptr in
                if Darwin.bind(fd, sptr, len) != 0 { let err = errno; Darwin.close(fd); throw MCPTransportError.io(err, "bind(): \(posixMessage(err))") }
            }
        }
        // Owner-only (0600): a unix socket's file permissions gate who may connect. In the sandboxed
        // App Group container this is already private, but on the unsandboxed dev path it otherwise
        // inherits the umask — chmod closes any same-machine other-user connect.
        _ = Darwin.chmod(socketPath, 0o600)
        if Darwin.listen(fd, 4) != 0 { let err = errno; Darwin.close(fd); throw MCPTransportError.io(err, "listen(): \(posixMessage(err))") }
        stateLock.lock(); listenFD = fd; stateLock.unlock()
        queue.async { [weak self] in self?.acceptLoop(fd: fd) }
    }

    static let maxConnections = 64   // ceiling on concurrent MCP clients (each = one blocking-read worker)
    private func acceptLoop(fd: Int32) {
        while true {
            stateLock.lock(); let isStopped = stopped; stateLock.unlock()
            if isStopped { return }
            let cfd = Darwin.accept(fd, nil, nil)
            if cfd < 0 { let err = errno; if err == EINTR { continue }; continuation.finish(); return }
            // We may have raced `stop()` while parked in accept(): if we're now stopped, the consumer is
            // gone and a yield would be dropped, so close the bare fd and bail instead of leaking it.
            // Otherwise register the transport BEFORE starting/yielding so `stop()` can always close it
            // (even if it's still buffered in `connections`), and prune entries a consumer already finished.
            stateLock.lock()
            if stopped { stateLock.unlock(); _ = Darwin.close(cfd); return }
            accepted.removeAll { $0.isClosed }
            // Cap live connections so a runaway client can't thread-storm the app (each parks a
            // blocking-read worker). Drop the freshly-accepted fd past the ceiling and keep listening.
            if accepted.count >= Self.maxConnections {
                stateLock.unlock(); _ = Darwin.close(cfd); continue
            }
            let transport = SocketTransport(connectedFD: cfd)
            accepted.append(transport)
            stateLock.unlock()
            // acceptLoop is the single owner that starts the transport — the consumer (`MCPServer.serve`)
            // only iterates `incoming` and relies on this start. For a freshly-accepted connected fd,
            // start() can't throw (not closed, not yet started, no connect step), so nothing is lost here.
            Task.detached { try? await transport.start() }
            continuation.yield(transport)
        }
    }

    public func stop() {
        stateLock.lock(); guard !stopped else { stateLock.unlock(); return }
        stopped = true; let fd = listenFD; listenFD = -1
        let outstanding = accepted; accepted = []      // drain under the lock so acceptLoop can't re-add
        stateLock.unlock()
        if fd >= 0 { _ = Darwin.close(fd) }
        try? FileManager.default.removeItem(atPath: socketPath)
        continuation.finish()
        // Close any connection that was accepted+yielded but never consumed (e.g. buffered in `connections`
        // when we stopped) so its fd doesn't leak. Idempotent for any a consumer is already serving.
        for t in outstanding { Task { await t.close() } }
    }
}

/// MCP transport over stdin/stdout, ndjson framing. Direct `read(2)` on a detached worker (not
/// FileHandle.readabilityHandler, which buffers inherited pipes and stalls short MCP messages).
public final class StdioTransport: MCPTransport, @unchecked Sendable {
    private let stdinFD: Int32
    private let stdout: FileHandle
    private let decoder = FrameCodec.Decoder(mode: .ndjson)
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var closed = false
    private var readTask: Task<Void, Never>?
    public let incoming: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation

    public init(stdin: FileHandle = .standardInput, stdout: FileHandle = .standardOutput) {
        self.stdinFD = stdin.fileDescriptor; self.stdout = stdout
        var c: AsyncThrowingStream<Data, Error>.Continuation!
        self.incoming = AsyncThrowingStream { c = $0 }; self.continuation = c
        continuation.onTermination = { [weak self] _ in self?.tearDown() }
        readTask = Task.detached(priority: .utility) { [weak self] in self?.readLoop() }
    }

    private func readLoop() {
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            stateLock.lock(); let isClosed = closed; stateLock.unlock()
            if isClosed { return }
            let n = buf.withUnsafeMutableBufferPointer { Darwin.read(stdinFD, $0.baseAddress, $0.count) }
            if n == 0 { finishStream(with: nil); return }
            if n < 0 { let err = errno; if err == EINTR { continue }; finishStream(with: MCPTransportError.io(err, String(cString: strerror(err)))); return }
            do { for frame in try feedDecoder(Data(bytes: buf, count: n)) { continuation.yield(frame) } }
            catch { finishStream(with: MCPTransportError.framing("\(error)")); return }
        }
    }
    private func feedDecoder(_ chunk: Data) throws -> [Data] { stateLock.lock(); defer { stateLock.unlock() }; return try decoder.feed(chunk) }

    public func send(_ payload: Data) async throws {
        try checkOpen()
        let framed = FrameCodec.encode(payload, mode: .ndjson)
        // Scoped `withLock` (not bare lock()/unlock(), which are @available(*, noasync)) — the body is
        // synchronous, so no lock is held across a suspension point.
        try writeLock.withLock {
            do { try stdout.write(contentsOf: framed) }
            catch { let e = error as NSError; throw MCPTransportError.io(Int32(e.code), e.localizedDescription) }
        }
    }
    public func close() async { tearDown() }

    private func checkOpen() throws { stateLock.lock(); defer { stateLock.unlock() }; if closed { throw MCPTransportError.closed } }
    private func tearDown() {
        stateLock.lock(); guard !closed else { stateLock.unlock(); return }; closed = true; stateLock.unlock()
        readTask?.cancel(); readTask = nil; continuation.finish()
    }
    private func finishStream(with error: Error?) {
        stateLock.lock(); guard !closed else { stateLock.unlock(); return }; closed = true; stateLock.unlock()
        readTask?.cancel(); readTask = nil
        if let error = error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
}

// MARK: - POSIX helpers

/// The one source of truth for the unix-domain socket path length budget. `sockaddr_un.sun_path` is a
/// fixed C buffer (104 bytes on Darwin); a path must fit with room for the NUL terminator, so the usable
/// limit is `sizeof(sun_path) - 1`. Derived from the type once and shared by every caller (`withUnixAddr`
/// when binding/connecting, and `MCPSidecar` when picking a path) so the guard can't drift from the real
/// `bind()` constraint. `path.utf8.count <= maxPathBytes` is the exact predicate `withUnixAddr` enforces.
public enum MCPSocketPath {
    public static let maxPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
    /// True iff `path` fits the socket-path budget (UTF-8 byte length, matching the kernel's view).
    public static func fits(_ path: String) -> Bool { path.utf8.count <= maxPathBytes }
}

func withUnixAddr(path: String, body: (inout sockaddr_un, socklen_t) throws -> Void) throws {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxPathLen = MCPSocketPath.maxPathBytes
    guard pathBytes.count <= maxPathLen else { throw MCPTransportError.io(ENAMETOOLONG, "socket path too long: \(path)") }
    withUnsafeMutablePointer(to: &addr.sun_path) { tuplePtr in
        tuplePtr.withMemoryRebound(to: CChar.self, capacity: maxPathLen + 1) { cptr in
            for (i, byte) in pathBytes.enumerated() { cptr[i] = CChar(bitPattern: byte) }
            cptr[pathBytes.count] = 0
        }
    }
    try body(&addr, socklen_t(MemoryLayout<sockaddr_un>.size))
}

func ptr(of addr: inout sockaddr_un, _ body: (UnsafePointer<sockaddr>) throws -> Void) throws {
    try withUnsafePointer(to: &addr) { (aptr: UnsafePointer<sockaddr_un>) in
        try aptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0) }
    }
}

func posixMessage(_ code: Int32 = errno) -> String { String(cString: strerror(code)) }
