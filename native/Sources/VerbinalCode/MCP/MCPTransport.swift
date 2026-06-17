// VENDORED from canfar-mac (shared/VerbinalKit/Sources/MCPCore) — MPL-2.0, © 2025-2026 Serhii Zautkin.
// The MCP transport protocol + wire framing. Self-contained (Foundation only). Kept as a faithful copy
// so the proven socket/stdio plumbing is reused verbatim; the verbinal-specific server/bridge/tools are
// the lean layer on top.
import Foundation

/// A bidirectional byte-oriented transport carrying MCP JSON-RPC envelopes. `send` accepts one JSON
/// document; `incoming` yields one JSON document per element (framing lives in the transport).
public protocol MCPTransport: AnyObject, Sendable {
    var incoming: AsyncThrowingStream<Data, Error> { get }
    func send(_ payload: Data) async throws
    func close() async
}

public enum MCPTransportError: Error, Sendable, Equatable, LocalizedError {
    case closed
    case io(Int32, String)
    case framing(String)

    public static func == (lhs: MCPTransportError, rhs: MCPTransportError) -> Bool {
        switch (lhs, rhs) {
        case (.closed, .closed): return true
        case (.io(let l, _), .io(let r, _)): return l == r
        case (.framing(let l), .framing(let r)): return l == r
        default: return false
        }
    }
    public var errorDescription: String? {
        switch self {
        case .closed: return "Transport is closed."
        case .io(let code, let msg): return "I/O error (errno \(code)): \(msg)"
        case .framing(let msg): return "Framing error: \(msg)"
        }
    }
}

/// Wire framing: `.ndjson` (one JSON document per `\n`, used over stdio) or `.contentLength`
/// (LSP-style `Content-Length: N\r\n\r\n` + N body bytes, used over the local socket).
public enum FrameCodec {
    public enum Mode: Sendable, Equatable { case ndjson, contentLength }
    public static let maxFrameBytes = 16 * 1024 * 1024
    public static let maxBufferBytes = 32 * 1024 * 1024

    public enum DecodeError: Error, Equatable {
        case invalidHeader, missingContentLength
        case bodyTooLarge(declared: Int, max: Int)
        case bufferOverflow(have: Int, max: Int)
    }

    public static func encode(_ payload: Data, mode: Mode) -> Data {
        switch mode {
        case .ndjson:
            var out = Data(capacity: payload.count + 1); out.append(payload); out.append(0x0A); return out
        case .contentLength:
            let header = "Content-Length: \(payload.count)\r\n\r\n"
            var out = Data(capacity: header.utf8.count + payload.count)
            out.append(contentsOf: header.utf8); out.append(payload); return out
        }
    }

    public final class Decoder {
        public let mode: Mode
        public let maxFrameBytes: Int
        public let maxBufferBytes: Int
        private var buffer: [UInt8] = []
        private var pendingBodyLength: Int?

        public init(mode: Mode, maxFrameBytes: Int = FrameCodec.maxFrameBytes, maxBufferBytes: Int = FrameCodec.maxBufferBytes) {
            self.mode = mode; self.maxFrameBytes = maxFrameBytes; self.maxBufferBytes = maxBufferBytes
            buffer.reserveCapacity(4096)
        }

        public func feed(_ chunk: Data) throws -> [Data] {
            buffer.append(contentsOf: chunk)
            if buffer.count > maxBufferBytes { throw DecodeError.bufferOverflow(have: buffer.count, max: maxBufferBytes) }
            var out: [Data] = []
            while let frame = try extractOne() { out.append(frame) }
            return out
        }

        private func extractOne() throws -> Data? {
            switch mode { case .ndjson: return try extractNdjson(); case .contentLength: return try extractContentLength() }
        }

        private func extractNdjson() throws -> Data? {
            guard let nlIdx = buffer.firstIndex(of: 0x0A) else { return nil }
            if nlIdx == 0 { buffer.removeFirst(1); return Data() }
            var bodyEnd = nlIdx
            if bodyEnd > 0 && buffer[bodyEnd - 1] == 0x0D { bodyEnd -= 1 }
            if bodyEnd > maxFrameBytes { throw DecodeError.bodyTooLarge(declared: bodyEnd, max: maxFrameBytes) }
            let payload = Data(buffer[..<bodyEnd])
            buffer.removeFirst(nlIdx + 1)
            return payload
        }

        private func extractContentLength() throws -> Data? {
            if let length = pendingBodyLength {
                guard buffer.count >= length else { return nil }
                let payload = Data(buffer.prefix(length))
                buffer.removeFirst(length); pendingBodyLength = nil
                return payload
            }
            guard let endIdx = findHeaderEnd() else { return nil }
            let headerBytes = buffer[..<endIdx]
            guard let header = String(bytes: headerBytes, encoding: .utf8) else { throw DecodeError.invalidHeader }
            buffer.removeFirst(endIdx + 4)
            var declaredLength: Int?
            for line in header.split(separator: "\r\n", omittingEmptySubsequences: true) {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "content-length" { declaredLength = Int(value) }
            }
            guard let length = declaredLength, length >= 0 else { throw DecodeError.missingContentLength }
            if length > maxFrameBytes { throw DecodeError.bodyTooLarge(declared: length, max: maxFrameBytes) }
            pendingBodyLength = length
            return try extractContentLength()
        }

        private func findHeaderEnd() -> Int? {
            let pattern: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
            guard buffer.count >= pattern.count else { return nil }
            outer: for i in 0...(buffer.count - pattern.count) {
                for j in 0..<pattern.count where buffer[i + j] != pattern[j] { continue outer }
                return i
            }
            return nil
        }
    }
}
