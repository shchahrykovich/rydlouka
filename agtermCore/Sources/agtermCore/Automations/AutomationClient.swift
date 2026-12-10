import Foundation
#if canImport(Musl)
import Musl
#endif

/// Talks to the background program of the automations: one connection for each request. Its calls block.
public struct AutomationClient: Sendable {
    public enum Failure: Error, Equatable {
        /// Nothing answers at the socket.
        case notRunning
        case noAnswer
    }

    private static let maxReply = 64 << 20

    public let path: String

    public init(path: String) { self.path = path }

    public func send(_ request: ControlRequest, timeout: Int = 60) throws -> ControlResponse {
        try decode(exchange(JSONEncoder().encode(request), timeout: timeout))
    }

    public func send(_ request: AutomationAppRequest, timeout: Int = 60) throws -> ControlResponse {
        try decode(exchange(JSONEncoder().encode(request), timeout: timeout))
    }

    /// Everything, as soon as it differs from `revision`; after some time also without a change.
    public func watch(after revision: Int?) throws -> AutomationSnapshot {
        try decode(exchange(JSONEncoder().encode(AutomationAppRequest(.watch, revision: revision)), timeout: 60))
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw Failure.noAnswer }
        return value
    }

    /// Sends one line and gives the line that comes back.
    public func exchange(_ line: Data, timeout: Int) throws -> Data {
        guard let connection = UnixSocket.connected(path: path) else { throw Failure.notRunning }
        defer { close(connection) }
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var limit = timeval(tv_sec: .init(timeout), tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        guard Self.send(line, to: connection), let reply = Self.line(from: connection, limit: Self.maxReply) else { throw Failure.noAnswer }
        return reply
    }

    /// Writes `data` and a newline.
    public static func send(_ data: Data, to connection: Int32) -> Bool {
        var rest = (data + [UInt8(ascii: "\n")])[...]
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { bytes in bytes.baseAddress.map { UnixSocket.write(connection, $0, bytes.count) } ?? -1 }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return false }
            rest = rest.dropFirst(count)
        }
        return true
    }

    /// The bytes up to the first newline; nil when the line does not end, or is longer than `limit`.
    public static func line(from connection: Int32, limit: Int) -> Data? {
        var line = Data()
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        while line.count <= limit {
            let count = read(connection, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            if let end = bytes[..<count].firstIndex(of: UInt8(ascii: "\n")) { return line + bytes[..<end] }
            line.append(contentsOf: bytes[..<count])
        }
        return nil
    }
}
