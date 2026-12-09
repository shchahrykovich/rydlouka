import agtermCore
import Foundation
import Testing
@testable import RouterServer

struct RouterHTTPTests {
    private let server = RouterServer()

    @Test func requestGoesToTheRouteOfItsName() async throws {
        let shop = try await FakeTarget(text: "shop"), blog = try await FakeTarget(text: "blog")
        let port = try await server.openHTTP([route("shop", to: shop.port), route("blog", to: blog.port), route("shop", to: blog.port, path: "/blog")])
        #expect(try await RawClient.get("/", host: "shop.localhost", port: port).hasSuffix("\r\n\r\nshop"))
        #expect(try await RawClient.get("/", host: "blog.localhost:\(port)", port: port).hasSuffix("\r\n\r\nblog"))
        #expect(try await RawClient.get("/blog/1", host: "shop.localhost", port: port).hasSuffix("\r\n\r\nblog"))
        await server.close()
    }

    @Test func targetSeesTheNameAndHowTheClientAsked() async throws {
        let target = try await FakeTarget(text: "ok")
        let port = try await server.openHTTP([route("shop", to: target.port)])
        _ = try await RawClient.get("/a?x=1", host: "shop.localhost", port: port, headers: "X-Own: 1\r\nKeep-Alive: 5\r\n")
        let request = target.lastRequest.lowercased()
        #expect(request.hasPrefix("get /a?x=1 http/1.1\r\n"))
        for line in ["host: shop.localhost", "x-own: 1", "x-forwarded-for: 127.0.0.1", "x-forwarded-proto: http", "x-forwarded-host: shop.localhost"] {
            #expect(request.contains("\r\n\(line)\r\n"), "\(line) is missing in \(request)")
        }
        #expect(!request.contains("keep-alive"))
        #expect(!request.contains("connection: close"))
        await server.close()
    }

    @Test(arguments: [("/api/users?x=1", "/users?x=1"), ("/api", "/"), ("/api?x=1", "/?x=1")])
    func stripPathRemovesThePath(_ asked: String, _ sent: String) async throws {
        let target = try await FakeTarget(text: "ok")
        var api = route("shop", to: target.port, path: "/api")
        api.stripPath = true
        let port = try await server.openHTTP([api])
        _ = try await RawClient.get(asked, host: "shop.localhost", port: port)
        #expect(target.lastRequest.hasPrefix("GET \(sent) HTTP/1.1\r\n"))
        #expect(target.lastRequest.lowercased().contains("x-forwarded-prefix: /api\r\n"))
        await server.close()
    }

    @Test func oneConnectionCarriesSeveralRequests() async throws {
        let target = try await FakeTarget(text: "ok")
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        for path in ["/1", "/2", "/3"] {
            client.send("GET \(path) HTTP/1.1\r\nHost: shop.localhost\r\n\r\n")
            try await wait("the request \(path)") { target.lastRequest.contains(path) }
        }
        try await wait("three answers") { client.text.components(separatedBy: "\r\n\r\nok").count == 4 }
        #expect(!client.ended)
        client.close()
        await server.close()
    }

    @Test func chunkedRequestAndResponsePassThrough() async throws {
        let target = try await FakeTarget { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\none\r\n")
            channel.send("3\r\ntwo\r\n0\r\n\r\n")
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("POST /up HTTP/1.1\r\nHost: shop.localhost\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n")
        let answer = try await client.receive("\r\n0\r\n\r\n")
        #expect(answer.contains("one") && answer.contains("two"))
        try await wait("the request's body") { target.lastRequest.contains("5\r\nhello\r\n") }
        client.close()
        await server.close()
    }

    /// An event stream must arrive while the response is still open.
    @Test func responseIsNotHeldUntilItsEnd() async throws {
        let target = try await FakeTarget { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: 1\n\n")
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("GET /events HTTP/1.1\r\nHost: shop.localhost\r\n\r\n")
        try await client.receive("data: 1\n\n")
        #expect(!client.ended)
        client.close()
        await server.close()
    }

    @Test func largeBodyArrivesWhole() async throws {
        let size = 8 * 1_024 * 1_024
        let target = try await FakeTarget { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nContent-Length: \(size)\r\n\r\n")
            channel.send(String(repeating: "x", count: size))
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let url = try #require(URL(string: "http://shop.localhost:\(port)/big"))
        #expect(try await URLSession.shared.data(from: url).0.count == size)
        await server.close()
    }

    @Test func headAnswerHasNoBodyAndKeepsTheConnection() async throws {
        let target = try await FakeTarget { request, channel in
            channel.send(request.hasPrefix("HEAD") ? "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" : "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("HEAD / HTTP/1.1\r\nHost: shop.localhost\r\n\r\n")
        let head = try await client.receive("\r\n\r\n")
        client.send("GET / HTTP/1.1\r\nHost: shop.localhost\r\n\r\n")
        let both = try await client.receive("\r\n\r\nok")
        #expect(both.dropFirst(head.count).hasPrefix("HTTP/1.1 200 OK"))
        client.close()
        await server.close()
    }

    @Test func oldClientGetsAnAnswerThatEndsWithTheConnection() async throws {
        let target = try await FakeTarget { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nok\r\n0\r\n\r\n")
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("GET / HTTP/1.0\r\nHost: shop.localhost\r\n\r\n")
        let answer = try await client.receiveEnd()
        #expect(answer.hasSuffix("\r\n\r\nok"))
        #expect(!answer.lowercased().contains("chunked"))
        await server.close()
    }

    @Test func continueIsPassedOn() async throws {
        let target = try await FakeTarget { text, channel in
            channel.send(text.contains("expect") || text.contains("Expect") ? "HTTP/1.1 100 Continue\r\n\r\n" : "")
            channel.send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("POST / HTTP/1.1\r\nHost: shop.localhost\r\nExpect: 100-continue\r\nContent-Length: 2\r\n\r\n")
        try await client.receive("100 Continue")
        client.send("hi")
        try await client.receive("\r\n\r\nok")
        client.close()
        await server.close()
    }

    // MARK: WebSocket

    @Test func webSocketPassesBytesBothWays() async throws {
        let target = try await FakeTarget { text, channel in
            if text.contains("GET /ws") {
                channel.send("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: x\r\n\r\nhello")
            } else {
                channel.send("echo \(text)")
            }
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("GET /ws HTTP/1.1\r\nHost: shop.localhost\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: y\r\n\r\n")
        let answer = try await client.receive("hello").lowercased()
        #expect(answer.hasPrefix("http/1.1 101"))
        #expect(answer.contains("upgrade: websocket\r\n") && answer.contains("sec-websocket-accept: x\r\n"))
        let request = target.lastRequest.lowercased()
        #expect(request.contains("upgrade: websocket\r\n") && request.contains("connection: upgrade\r\n"))
        client.send("ping\r\n\r\n")
        try await client.receive("echo ping")
        client.close()
        await server.close()
    }

    @Test func refusedWebSocketGetsTheAnswerAndTheEnd() async throws {
        let target = try await FakeTarget { _, channel in channel.send("HTTP/1.1 403 Forbidden\r\nContent-Length: 2\r\n\r\nno") }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port)
        client.send("GET /ws HTTP/1.1\r\nHost: shop.localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
        let answer = try await client.receiveEnd()
        #expect(answer.hasPrefix("HTTP/1.1 403") && answer.hasSuffix("\r\n\r\nno"))
        await server.close()
    }

    // MARK: pages of the router

    @Test func nameWithoutARouteListsTheRoutes() async throws {
        let port = try await server.openHTTP([route("shop", to: 1)])
        for host in ["blog.localhost", "shop.example.com", ""] {
            let answer = try await RawClient.get("/", host: host, port: port)
            #expect(answer.hasPrefix("HTTP/1.1 404"))
            #expect(answer.contains("http://shop.localhost:\(port)"))
        }
        #expect(try await RawClient.get("/", host: "router.localhost", port: port).hasPrefix("HTTP/1.1 200"))
        #expect(try await RawClient.get("/", host: "<b>.localhost", port: port).contains("&lt;b&gt;.localhost"))
        await server.close()
    }

    @Test func targetThatIsDownGetsAPageWithTheReason() async throws {
        let gone = try await FakeTarget(text: "")
        await gone.stop()
        var dead = route("shop", to: gone.port)
        dead.note = "started with npm run dev"
        let port = try await server.openHTTP([dead])
        let answer = try await RawClient.get("/", host: "shop.localhost", port: port)
        #expect(answer.hasPrefix("HTTP/1.1 502"))
        #expect(answer.contains("nothing listens on port \(gone.port)") && answer.contains("started with npm run dev"))
        await server.close()
    }

    @Test func targetThatClosesWithoutAnAnswerGets502() async throws {
        let target = try await FakeTarget { _, channel in channel.close(promise: nil) }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let answer = try await RawClient.get("/", host: "shop.localhost", port: port)
        #expect(answer.hasPrefix("HTTP/1.1 502") && answer.contains("without an answer"))
        await server.close()
    }

    @Test func brokenOffAnswerIsNotShownAsComplete() async throws {
        let target = try await FakeTarget { _, channel in
            channel.send("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npart")
            channel.close(promise: nil)
        }
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let url = try #require(URL(string: "http://shop.localhost:\(port)/"))
        await #expect(throws: URLError.self) { try await URLSession.shared.data(from: url) }
        await server.close()
    }

    @Test func localhostTargetIsFoundOnIPv6() async throws {
        let target = try await FakeTarget(host: "::1", text: "six")
        let port = try await server.openHTTP([LocalRoute(host: "shop", target: "http://localhost:\(target.port)")])
        #expect(try await RawClient.get("/", host: "shop.localhost", port: port).hasSuffix("six"))
        #expect(await server.answers(LocalRoute(host: "shop", target: "http://localhost:\(target.port)")))
        await server.close()
    }

    @Test func connectIsRefused() async throws {
        let port = try await server.openHTTP([route("shop", to: 1)])
        let client = try await RawClient(port: port)
        client.send("CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n")
        #expect(try await client.receiveEnd().hasPrefix("HTTP/1.1 501"))
        await server.close()
    }

    // MARK: ports

    @Test func bothFamiliesListenOnOnePort() async throws {
        let target = try await FakeTarget(text: "ok")
        let port = try await server.openHTTP([route("shop", to: target.port)])
        let client = try await RawClient(port: port, host: "::1")
        client.send("GET / HTTP/1.1\r\nHost: shop.localhost\r\n\r\n")
        try await client.receive("\r\n\r\nok")
        client.close()
        await server.close()
    }

    @Test(arguments: ["127.0.0.1", "::1"])
    func portOfAnotherProgramIsInUse(_ host: String) async throws {
        let other = try await FakeTarget(host: host, text: "other")
        await #expect(throws: RouterServer.PortsInUse(ports: [other.port])) {
            try await server.open(RouterPorts(http: other.port, https: nil), certificates: nil)
        }
        #expect(server.ports == RouterPorts(http: nil, https: nil))
        await other.stop()
        try await server.open(RouterPorts(http: other.port, https: nil), certificates: nil)
        #expect(server.ports.http == other.port)
        await server.close()
    }
}
