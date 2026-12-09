import agtermCore
import CryptoKit
import Foundation
import NIOCore
import Security
import Testing
@testable import RouterServer

struct RouterTLSTests {
    private let folder: TemporaryFolder
    private let directory: URL

    init() throws {
        folder = try TemporaryFolder()
        directory = folder.url.appendingPathComponent("certificates")
    }

    @Test func newAuthorityIsPrivateAndIsLoadedLater() throws {
        let first = try RouterCertificates(directory: directory)
        let key = try FileManager.default.attributesOfItem(atPath: directory.path + "/ca.key")
        #expect(key[.posixPermissions] as? Int == 0o600)
        let pem = try Data(contentsOf: first.certificateFile)
        _ = try RouterCertificates(directory: directory)
        #expect(try Data(contentsOf: first.certificateFile) == pem)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path) == ["certificates"])
    }

    @Test func damagedAuthorityIsReportedAndLeftAlone() throws {
        _ = try RouterCertificates(directory: directory)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("ca.key"))
        #expect(throws: RouterCertificates.Problem.self) { try RouterCertificates(directory: directory) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["ca.pem"])
    }

    @Test func keyOfAnotherAuthorityIsRefused() throws {
        let other = folder.url.appendingPathComponent("other")
        _ = try RouterCertificates(directory: directory)
        _ = try RouterCertificates(directory: other)
        let key = directory.appendingPathComponent("ca.key")
        try FileManager.default.removeItem(at: key)
        try FileManager.default.copyItem(at: other.appendingPathComponent("ca.key"), to: key)
        #expect(throws: RouterCertificates.Problem.self) { try RouterCertificates(directory: directory) }
    }

    /// macOS is the judge here: the authority may sign `.localhost` names and no others.
    @Test func authoritySignsOnlyLocalhostNames() throws {
        let certificates = try RouterCertificates(directory: directory)
        let anchor = [try certificates.authorityForTests()]
        for name in ["shop.localhost", "feat.api.shop.localhost", String(repeating: "x", count: 63) + ".shop.localhost"] {
            #expect(certificates.evaluate(name: name, anchors: anchor) == nil)
        }
        #expect(certificates.evaluate(name: "example.com", anchors: anchor) != nil)
        #expect(certificates.evaluate(name: "shop.localhost", anchors: []) != nil)
        #expect(!certificates.isTrusted())
    }

    @Test func certificateIsReusedAndThenRenewed() throws {
        let certificates = try RouterCertificates(directory: directory)
        let first = try certificates.context(for: "shop.localhost")
        #expect(try certificates.context(for: "shop.localhost") === first)
        #expect(try certificates.context(for: "blog.localhost") !== first)
        #expect(try certificates.context(for: "shop.localhost", now: Date() + 61 * 86_400) !== first)
    }

    private func open(_ routes: [LocalRoute]) async throws -> (server: RouterServer, session: URLSession, ports: RouterPorts) {
        let certificates = try RouterCertificates(directory: directory)
        let server = RouterServer()
        server.update(RouteTable(routes))
        try await server.open(RouterPorts(http: 0, https: 0), certificates: certificates)
        let session = URLSession(configuration: .ephemeral, delegate: AnchorDelegate(anchor: try certificates.authorityForTests()), delegateQueue: nil)
        return (server, session, server.ports)
    }

    @Test func httpsNameGetsItsOwnCertificate() async throws {
        let target = try await FakeTarget(text: "ok")
        let (server, session, ports) = try await open([route("shop", to: target.port)])
        let port = try #require(ports.https)
        for name in ["shop", "feat-x.shop", "router"] {
            let url = try #require(URL(string: "https://\(name).localhost:\(port)/"))
            #expect((try await session.data(from: url).1 as? HTTPURLResponse)?.statusCode == 200, "\(name)")
        }
        #expect(target.lastRequest.lowercased().contains("x-forwarded-proto: https\r\n"))
        let unknown = try #require(URL(string: "https://blog.localhost:\(port)/"))
        await #expect(throws: URLError.self) { try await session.data(from: unknown) }
        await server.close()
    }

    @Test func webSocketWorksOverHTTPS() async throws {
        let target = try await FakeTarget { text, channel in
            guard let key = text.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("sec-websocket-key: ") }) else { return }
            let digest = Insecure.SHA1.hash(data: Data((key.dropFirst("sec-websocket-key: ".count) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            let accept = Data(digest).base64EncodedString()
            channel.send("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n")
            let textFrame: [UInt8] = [0x81, 2] + Array("hi".utf8)
            channel.writeAndFlush(ByteBuffer(bytes: textFrame), promise: nil)
        }
        let (server, session, ports) = try await open([route("shop", to: target.port)])
        let url = try #require(URL(string: "wss://shop.localhost:\(ports.https ?? 0)/ws"))
        let socket = session.webSocketTask(with: url)
        socket.resume()
        guard case .string("hi") = try await socket.receive() else { Issue.record("another message"); return }
        socket.cancel()
        await server.close()
    }

    @Test func httpsOnlyRouteRedirects() async throws {
        var shop = route("shop", to: 1)
        shop.httpsOnly = true
        let (server, _, ports) = try await open([shop])
        let answer = try await RawClient.get("/a?x=1", host: "shop.localhost:\(ports.http ?? 0)", port: ports.http ?? 0)
        #expect(answer.hasPrefix("HTTP/1.1 307") && answer.contains("location: https://shop.localhost:\(ports.https ?? 0)/a?x=1\r\n"))
        await server.close()
    }

    @Test func httpsTargetWithItsOwnCertificateIsAccepted() async throws {
        let target = try await FakeTarget(text: "ok", tls: RouterCertificates(directory: directory).context(for: "localhost"))
        let server = RouterServer()
        let port = try await server.openHTTP([LocalRoute(host: "shop", target: "https://localhost:\(target.port)")])
        #expect(try await RawClient.get("/", host: "shop.localhost", port: port).hasSuffix("\r\n\r\nok"))
        await server.close()
    }

    @Test func httpsTargetThatSpeaksHTTPGetsTheReason() async throws {
        let target = try await FakeTarget { _, _ in }
        let server = RouterServer()
        let port = try await server.openHTTP([LocalRoute(host: "shop", target: "https://localhost:\(target.port)")])
        let client = try await RawClient(port: port)
        client.send("GET / HTTP/1.1\r\nHost: shop.localhost\r\nConnection: close\r\n\r\n")
        try await wait("the first bytes of the handshake") { target.connections.withLockedValue { !$0.isEmpty } }
        target.connections.withLockedValue { $0 }.forEach { $0.send("HTTP/1.1 400 Bad Request\r\n\r\n") }
        #expect(try await client.receiveEnd().contains("does not speak HTTPS"))
        await server.close()
    }
}

private final class AnchorDelegate: NSObject, URLSessionDelegate, Sendable {
    private let anchor: SecCertificate

    init(anchor: SecCertificate) {
        self.anchor = anchor
    }

    func urlSession(_: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        return SecTrustEvaluateWithError(trust, nil) ? (.useCredential, URLCredential(trust: trust)) : (.cancelAuthenticationChallenge, nil)
    }
}
