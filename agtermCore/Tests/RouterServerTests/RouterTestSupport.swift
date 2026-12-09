import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSL
@testable import RouterServer

struct TimedOut: Error, CustomStringConvertible {
    let description: String
}

/// Waits for a state, with a bound that only a hang reaches.
func wait(_ what: String, _ condition: @Sendable () -> Bool) async throws {
    for _ in 0..<3_000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw TimedOut(description: "waited 30 s for \(what)")
}

/// Keeps everything a channel receives.
private final class Recorder: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer

    let text = NIOLockedValueBox("")
    let ended = NIOLockedValueBox(false)
    private let reply: @Sendable (String, any Channel) -> Bool

    /// `reply` gets the text so far, and says whether it used it up.
    init(reply: @escaping @Sendable (String, any Channel) -> Bool) {
        self.reply = reply
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let all = text.withLockedValue { text in
            text += String(buffer: unwrapInboundIn(data))
            return text
        }
        if reply(all, context.channel) { text.withLockedValue { $0 = "" } }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case .some(.inputClosed) = event as? ChannelEvent { ended.withLockedValue { $0 = true } }
    }

    func channelInactive(context: ChannelHandlerContext) {
        ended.withLockedValue { $0 = true }
    }
}

extension Channel {
    func send(_ text: String) { writeAndFlush(ByteBuffer(string: text), promise: nil) }
}

/// A dev server for tests. It answers each complete request with the given bytes and keeps what it was sent.
struct FakeTarget {
    let port: Int
    let requests: NIOLockedValueBox<[String]>
    let connections = NIOLockedValueBox<[any Channel]>([])
    private let channel: any Channel

    init(host: String = "127.0.0.1", tls: NIOSSLContext? = nil, answer: @escaping @Sendable (String, any Channel) -> Void) async throws {
        let requests = NIOLockedValueBox<[String]>([])
        self.requests = requests
        channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelOption(.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { [connections] channel in
                channel.eventLoop.makeCompletedFuture {
                    connections.withLockedValue { $0.append(channel) }
                    if let tls { try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls)) }
                    try channel.pipeline.syncOperations.addHandler(Recorder { text, channel in
                        guard text.contains("\r\n\r\n") else { return false }
                        requests.withLockedValue { $0.append(text) }
                        answer(text, channel)
                        return true
                    })
                }
            }
            .bind(host: host, port: 0).get()
        port = channel.localAddress?.port ?? 0
    }

    /// Answers every request with 200 and this text.
    init(host: String = "127.0.0.1", text: String, tls: NIOSSLContext? = nil) async throws {
        try await self.init(host: host, tls: tls) { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nContent-Length: \(text.utf8.count)\r\nContent-Type: text/plain\r\n\r\n\(text)")
        }
    }

    var lastRequest: String { requests.withLockedValue { $0.last ?? "" } }

    func stop() async { try? await channel.close() }
}

/// A client that sees the exact bytes of the answer.
struct RawClient {
    private let channel: any Channel
    private let recorder: Recorder

    init(port: Int, host: String = "127.0.0.1") async throws {
        let recorder = Recorder { _, _ in false }
        self.recorder = recorder
        channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .channelOption(.allowRemoteHalfClosure, value: true)
            .channelInitializer { channel in channel.pipeline.addHandler(recorder) }
            .connect(host: host, port: port).get()
    }

    var text: String { recorder.text.withLockedValue { $0 } }
    var ended: Bool { recorder.ended.withLockedValue { $0 } }

    func send(_ text: String) { channel.send(text) }
    func endOutput() { channel.close(mode: .output, promise: nil) }
    func close() { channel.close(promise: nil) }

    @discardableResult
    func receive(_ expected: String) async throws -> String {
        let recorder = recorder
        do {
            try await wait("\"\(expected)\"") { recorder.text.withLockedValue { $0.contains(expected) } }
        } catch {
            throw TimedOut(description: "\(error); received \"\(text)\"")
        }
        return text
    }

    @discardableResult
    func receiveEnd() async throws -> String {
        let recorder = recorder
        try await wait("the end of the connection") { recorder.ended.withLockedValue { $0 } }
        return text
    }

    /// One GET on a connection of its own, with the whole answer.
    static func get(_ path: String, host: String, port: Int, method: String = "GET", headers: String = "") async throws -> String {
        let client = try await RawClient(port: port)
        client.send("\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\(headers)\r\n")
        return try await client.receiveEnd()
    }
}

/// A folder that is removed with the test.
final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("router-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ text: String, to path: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}

extension RouterServer {
    /// Opens the HTTP port, a free one, with these routes.
    func openHTTP(_ routes: [LocalRoute]) async throws -> Int {
        update(RouteTable(routes))
        try await open(RouterPorts(http: 0, https: nil), certificates: nil)
        return ports.http ?? 0
    }
}

func route(_ host: String, to port: Int, path: String? = nil) -> LocalRoute {
    LocalRoute(host: host, path: path, target: "http://127.0.0.1:\(port)")
}
