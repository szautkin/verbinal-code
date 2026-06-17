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
        if closingFD >= 0 { _ = Darwin.close(closingFD) }
        continuation.finish()
    }
    private func finishStream(with error: Error?) {
        stateLock.lock(); guard !closed else { stateLock.unlock(); return }
        closed = true; let closingFD = fd; fd = -1; stateLock.unlock()
        if closingFD >= 0 { _ = Darwin.close(closingFD) }
        if let error = error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
    private func checkOpen() throws { stateLock.lock(); defer { stateLock.unlock() }; if closed { throw MCPTransportError.closed } }
    private func markStarted() -> Bool { stateLock.lock(); defer { stateLock.unlock() }; if started { return false }; started = true; return true }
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
        if Darwin.listen(fd, 4) != 0 { let err = errno; Darwin.close(fd); throw MCPTransportError.io(err, "listen(): \(posixMessage(err))") }
        stateLock.lock(); listenFD = fd; stateLock.unlock()
        queue.async { [weak self] in self?.acceptLoop(fd: fd) }
    }

    private func acceptLoop(fd: Int32) {
        while true {
            stateLock.lock(); let isStopped = stopped; stateLock.unlock()
            if isStopped { return }
            let cfd = Darwin.accept(fd, nil, nil)
            if cfd < 0 { let err = errno; if err == EINTR { continue }; continuation.finish(); return }
            let transport = SocketTransport(connectedFD: cfd)
            Task.detached { try? await transport.start() }
            continuation.yield(transport)
        }
    }

    public func stop() {
        stateLock.lock(); guard !stopped else { stateLock.unlock(); return }
        stopped = true; let fd = listenFD; listenFD = -1; stateLock.unlock()
        if fd >= 0 { _ = Darwin.close(fd) }
        try? FileManager.default.removeItem(atPath: socketPath)
        continuation.finish()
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

func withUnixAddr(path: String, body: (inout sockaddr_un, socklen_t) throws -> Void) throws {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8)
    let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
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
