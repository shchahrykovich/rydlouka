import agtermCore
import Foundation
import NIOCore
import Testing
@testable import RouterServer

struct RouterTCPTests {
    private let server = RouterServer()

    private func tcp(_ host: String, listen: Int = 0, to port: Int) -> LocalRoute {
        LocalRoute(host: host, kind: .tcp, target: "tcp://127.0.0.1:\(port)", listenPort: listen)
    }

    @Test func bytesPassBothWays() async throws {
        let target = try await FakeTarget { text, channel in channel.send("echo \(text)") }
        let database = tcp("db", to: target.port)
        server.update(RouteTable([database]))
        let port = try await server.openTCP(database)
        for host in ["127.0.0.1", "::1"] {
            let client = try await RawClient(port: port, host: host)
            client.send("one\r\n\r\n")
            try await client.receive("echo one")
            client.send("two\r\n\r\n")
            try await client.receive("echo two")
            client.close()
        }
        await server.closeTCP(host: "db")
    }

    /// The client ends its output first, and a large answer must still arrive whole.
    @Test func answerAfterTheClientEndedItsOutputIsNotCut() async throws {
        let size = 4 * 1_024 * 1_024
        let target = try await FakeTarget { _, channel in
            channel.writeAndFlush(ByteBuffer(string: String(repeating: "x", count: size))).whenComplete { _ in
                channel.close(mode: .output, promise: nil)
            }
        }
        let database = tcp("db", to: target.port)
        server.update(RouteTable([database]))
        let client = try await RawClient(port: server.openTCP(database))
        client.send("all\r\n\r\n")
        client.endOutput()
        #expect(try await client.receiveEnd().utf8.count == size)
        await server.closeTCP(host: "db")
    }

    @Test func removedRouteEndsItsConnectionsAndFreesThePort() async throws {
        let target = try await FakeTarget { text, channel in channel.send(text) }
        let database = tcp("db", to: target.port)
        server.update(RouteTable([database]))
        let port = try await server.openTCP(database)
        let client = try await RawClient(port: port)
        client.send("hi\r\n\r\n")
        try await client.receive("hi")
        await server.closeTCP(host: "db")
        try await client.receiveEnd()
        await #expect(throws: (any Error).self) { try await RawClient(port: port) }
    }

    @Test func changedTargetKeepsThePort() async throws {
        let first = try await FakeTarget { _, channel in channel.send("first") }
        let second = try await FakeTarget { _, channel in channel.send("second") }
        server.update(RouteTable([tcp("db", to: first.port)]))
        let port = try await server.openTCP(tcp("db", to: first.port))
        server.update(RouteTable([tcp("db", listen: port, to: second.port)]))
        #expect(try await server.openTCP(tcp("db", listen: port, to: second.port)) == port)
        let client = try await RawClient(port: port)
        client.send("\r\n\r\n")
        try await client.receive("second")
        client.close()
        await server.closeTCP(host: "db")
    }

    @Test func portOfAnotherProgramIsInUse() async throws {
        let other = try await FakeTarget(text: "other")
        await #expect(throws: RouterServer.PortsInUse(ports: [other.port])) { try await server.openTCP(tcp("db", listen: other.port, to: 1)) }
    }

    @Test func targetThatIsDownEndsTheConnection() async throws {
        let gone = try await FakeTarget(text: "")
        await gone.stop()
        let database = tcp("db", to: gone.port)
        server.update(RouteTable([database]))
        let client = try await RawClient(port: server.openTCP(database))
        #expect(try await client.receiveEnd() == "")
        #expect(await !server.answers(database))
        await server.closeTCP(host: "db")
    }

    @Test func folderRouteAnswersWhileItsFolderIsThere() async throws {
        let folder = try TemporaryFolder()
        #expect(await server.answers(LocalRoute(host: "docs", target: "file://\(folder.url.path)")))
        #expect(await !server.answers(LocalRoute(host: "docs", target: "file://\(folder.url.path)/nope")))
    }
}
