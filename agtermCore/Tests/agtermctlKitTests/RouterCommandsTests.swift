#if os(macOS)
import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct RouterCommandsTests {
    private func parse<T>(_ argv: [String], as type: T.Type = T.self) throws -> T {
        try #require(try Agtermctl.parseAsRoot(["router"] + argv) as? T)
    }

    private func route(_ argv: [String]) throws -> LocalRoute {
        try parse(["add"] + argv, as: RouterCommand.Add.self).route(environment: ["AGTERM_SESSION_ID": "s1"], directory: "/work/shop")
    }

    private func message(_ argv: [String]) -> String {
        do {
            _ = try Agtermctl.parseAsRoot(["router"] + argv)
            return ""
        } catch { return Agtermctl.message(for: error) }
    }

    @Test func addTakesAPortAPathATCPPortOrAFolder() throws {
        #expect(try route(["shop", "5173"]) == LocalRoute(host: "shop", target: "http://localhost:5173", session: "s1"))
        #expect(try route(["shop", "8000", "--path", "/api/", "--strip-path", "--https-only", "--note", "the API"])
            == LocalRoute(host: "shop", path: "/api", target: "http://localhost:8000", httpsOnly: true, stripPath: true, note: "the API", session: "s1"))
        #expect(try route(["db.shop", "5432", "--tcp", "--listen", "15432"])
            == LocalRoute(host: "db.shop", kind: .tcp, target: "tcp://localhost:5432", listenPort: 15432, session: "s1"))
        #expect(try route(["db.shop", "5432", "--tcp"]).listenPort == 0)
        #expect(try route(["report.shop", "--folder", "./report"]).target == "file:///work/shop/report")
        #expect(try route(["report.shop", "--folder", "/tmp/../srv/site"]).target == "file:///srv/site")
        #expect(try route(["shop", "5173", "--owner-pid", "42"]).ownerPID == 42)
    }

    @Test func addRefusesWhatTheAppWouldRefuse() {
        #expect(message(["add", "shop"]).contains("give a port or URL, or --folder"))
        #expect(message(["add", "shop", "1", "--folder", "x"]).contains("and not both"))
        #expect(message(["add", "shop", "1", "--listen", "2"]).contains("--listen requires --tcp"))
        #expect(message(["add", "shop", "1", "--strip-path"]).contains("--strip-path requires --path"))
        #expect(message(["add", "feat/login.shop", "1"]).contains("feat-login.shop"))
        #expect(message(["add", "router", "1"]).contains("reserved"))
    }

    @Test func theOtherCommandsSendTheirRequest() throws {
        func request(_ argv: [String]) throws -> ControlRequest { try parse(argv, as: (any RequestCommand).self).makeRequest() }
        #expect(try request(["remove", "shop", "--path", "/blog/"]) == ControlRequest(cmd: .routerRemove, target: "shop/blog"))
        #expect(try request(["remove", "shop/blog"]) == ControlRequest(cmd: .routerRemove, target: "shop/blog"))
        #expect(try request(["list"]) == ControlRequest(cmd: .routerList))
        #expect(try request(["status"]) == ControlRequest(cmd: .routerStatus))
        #expect(try request(["trust"]) == ControlRequest(cmd: .routerTrust))
        let added = try request(["add", "shop", "5173"])
        #expect(added.cmd == .routerAdd && added.args?.route?.host == "shop")
    }

    // MARK: run

    @Test func runNotesItsCommandAndItsSession() throws {
        let run = try parse(["run", "shop", "--path", "/blog", "--", "npm", "run", "dev", "--port", "3"], as: RouterCommand.Run.self)
        #expect(run.command == ["npm", "run", "dev", "--port", "3"])
        #expect(try run.route(environment: ["AGTERM_SESSION_ID": "s1"])
            == LocalRoute(host: "shop", path: "/blog", target: "", note: "npm run dev --port 3", session: "s1"))
    }

    @Test func runRefusesAnIncompleteLine() {
        #expect(message(["run", "shop"]).contains("router run shop -- npm run dev"))
        #expect(message(["run", "shop", "--port", "0", "--", "x"]).contains("--port must be 1 to 65535"))
        #expect(message(["run", "shop", "--timeout", "5", "--", "x"]).contains("--timeout requires --companion"))
        #expect(message(["run", "shop", "--json", "--", "x"]).contains("--json requires --companion"))
    }

    @Test func theCompanionRunsTheSameCommandWithThisShellsPath() throws {
        let run = try parse(["run", "shop", "--companion", "--port", "5173", "--https-only", "--", "npm", "run", "dev", "it's"],
                            as: RouterCommand.Run.self)
        #expect(run.companionCommand(executable: "/A pp/ctl", socketPath: "/tmp/s", environment: ["PATH": "/opt/bin:/bin"])
            == #"/usr/bin/env PATH=/opt/bin:/bin '/A pp/ctl' router run shop --socket /tmp/s --https-only --port 5173 -- npm run dev 'it'\''s'"#)
    }

    // MARK: output

    private func node(_ host: String, online: Bool, problem: String? = nil, note: String = "") -> ControlRouteNode {
        ControlRouteNode(route: LocalRoute(host: host, target: "http://localhost:1", note: note), address: "http://\(host).localhost",
                         online: online, problem: problem)
    }

    @Test func listPrintsOneRouteALineAndAddOnlyTheAddress() {
        var result = ControlResult()
        result.routes = [node("shop", online: true, note: "npm run dev"), node("api.shop", online: false, problem: "Port 80 is in use")]
        result.router = ControlRouterStatus(http: nil, https: nil, routes: 2, online: 1, certificate: .none, problems: ["Port 80 is in use"])
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == """
            http://shop.localhost → http://localhost:1  online  # npm run dev
            http://api.shop.localhost → http://localhost:1  offline
            Port 80 is in use
            """)
        result.routes = []
        result.router = ControlRouterStatus(http: nil, https: nil, routes: 0, online: 0, certificate: .none)
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "no routes")
        result.routes = [node("shop", online: true)]
        result.router = ControlRouterStatus(http: 80, https: nil, routes: 1, online: 1, certificate: .none)
        result.id = "shop"
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "http://shop.localhost")
    }

    @Test func statusNamesThePortsTheCertificateAndTheProblems() {
        var result = ControlResult()
        result.router = ControlRouterStatus(http: 80, https: 443, routes: 2, online: 1, certificate: .notTrusted, certificateFile: "/c.pem",
                                            problems: ["Port 15432 is in use"])
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == """
            ports: http 80, https 443
            routes: 1 of 2 online
            certificate: not trusted, run: \(ForkBranding.cliName) router trust
            certificate file: /c.pem
            problem: Port 15432 is in use
            """)
    }
}

struct RouteFollowerTests {
    /// What the follower saw and did; a look runs on the test's own thread.
    private final class Log: @unchecked Sendable {
        var ports: [ListeningPort] = []
        var answers: [Int: PortAnswer] = [:]
        var added: [String] = []
        var said: [String] = []
        var refusal: String?
    }

    private func follower(_ log: Log, port: Int? = nil) -> RouteFollower {
        RouteFollower(route: LocalRoute(host: "shop", target: ""), port: port, dependencies: .init(
            ports: { log.ports },
            answer: { log.answers[$0.port] ?? .silent },
            add: { route in
                log.added.append(route.target)
                if let refusal = log.refusal { return ControlResponse(ok: false, error: refusal) }
                var result = ControlResult()
                result.routes = [ControlRouteNode(route: route, address: "http://shop.localhost", online: true)]
                return ControlResponse(ok: true, result: result)
            },
            say: { log.said.append($0) }))
    }

    private func port(_ number: Int, _ host: String = "127.0.0.1") -> ListeningPort { ListeningPort(host: host, port: number) }

    @Test func takesThePortThatShowsAPageOnceThePortsAreSettled() {
        let log = Log(), follower = follower(log)
        follower.look()
        log.ports = [port(3000)]
        follower.look()
        log.ports = [port(3000), port(5173, "::1")]
        log.answers = [3000: .http, 5173: .page]
        follower.look()
        #expect(log.added.isEmpty)
        follower.look()
        follower.look()
        #expect(log.added == ["http://[::1]:5173"])
        #expect(log.said == ["http://shop.localhost → http://[::1]:5173"])
    }

    @Test func followsAServerThatComesBackOnAnotherPort() {
        let log = Log(), follower = follower(log)
        log.ports = [port(3000)]
        follower.look(); follower.look()
        log.ports = []
        follower.look()
        log.ports = [port(3001)]
        log.answers = [3001: .https]
        follower.look(); follower.look()
        #expect(log.added == ["http://127.0.0.1:3000", "https://127.0.0.1:3001"])
    }

    @Test func aNamedPortLeavesTheOthersAlone() {
        let log = Log(), follower = follower(log, port: 9000)
        log.ports = [port(3000)]
        for _ in 0..<RouteFollower.patience { follower.look() }
        #expect(log.said == ["nothing listens on port 9000 yet"])
        log.ports = [port(3000), port(9000)]
        follower.look(); follower.look()
        #expect(log.added == ["http://127.0.0.1:9000"])
    }

    @Test func aRefusalIsSaidOnce() {
        let log = Log(), follower = follower(log)
        log.refusal = "no room"
        log.ports = [port(3000)]
        for _ in 0..<5 { follower.look() }
        #expect(log.said == ["no route: no room"])
    }
}

/// The built command against a stub of the app's socket, with a small web server in Perl as the dev server.
struct RouterRunProcessTests {
    private static let server = #"""
    $s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1", LocalPort => 0) or die;
    while ($c = $s->accept) {
        sysread($c, $b, 4096);
        syswrite($c, "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nConnection: close\r\n\r\n<p>hi");
        close $c;
        exit 7 if $b =~ m{^GET /stop };
    }
    """#

    private static let cli = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/debug/agtermctl")

    @Test func registersTheServersOwnPortAndPassesItsExitCodeOn() async throws {
        let directory = URL(fileURLWithPath: "/tmp/rt-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("s").path
        let listener = try #require(Self.listen(at: path))
        defer { close(listener) }

        let process = Process()
        process.executableURL = Self.cli
        // the shell between them is what `npm run` does
        process.arguments = ["router", "run", "shop", "--socket", path, "--", "/bin/sh", "-c",
                             "/usr/bin/perl -MIO::Socket::INET -e '\(Self.server)'; exit $?"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let route = try #require(await onThread { Self.answerOneAdd(listener) })
        #expect(route.host == "shop")
        let owner = try #require(route.ownerPID)
        #expect(owner != process.processIdentifier)
        let port = try #require(URLComponents(string: route.target)?.port)
        #expect(route.target == "http://127.0.0.1:\(port)")
        #expect(PortAnswer.of(ListeningPort(host: "127.0.0.1", port: port)) == .page)

        var stop = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)/stop")))
        stop.timeoutInterval = 30
        _ = try await URLSession.shared.data(for: stop)
        await onThread { process.waitUntilExit() }
        #expect(process.terminationStatus == 7)
    }

    @Test func aCommandThatCannotStartIsAnError() async throws {
        let process = Process(), errors = Pipe()
        process.executableURL = Self.cli
        process.arguments = ["router", "run", "shop", "--socket", "/tmp/none.sock", "--", "/no/such/program"]
        process.standardError = errors
        try process.run()
        let text = await onThread { String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
        await onThread { process.waitUntilExit() }
        #expect(process.terminationStatus == 1)
        #expect(text.contains("cannot start /no/such/program"))
    }

    private func onThread<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let run: @Sendable () -> Void = { continuation.resume(returning: body()) }
            Thread(block: run).start()
        }
    }

    private static func listen(at path: String) -> Int32? {
        guard var address = UnixSocket.address(for: path) else { return nil }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(descriptor, 4) == 0 else { return nil }
        return descriptor
    }

    /// Waits up to a minute for one `router.add`, answers it and returns its route.
    private static func answerOneAdd(_ listener: Int32) -> LocalRoute? {
        var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&waiting, 1, 60_000) == 1 else { return nil }
        let client = accept(listener, nil, nil)
        defer { close(client) }
        var bytes: [UInt8] = [], chunk = [UInt8](repeating: 0, count: 4_096)
        while !bytes.contains(0x0A) {
            let count = read(client, &chunk, chunk.count)
            guard count > 0 else { return nil }
            bytes += chunk.prefix(count)
        }
        guard let request = try? JSONDecoder().decode(ControlRequest.self, from: Data(bytes)), request.cmd == .routerAdd,
              let route = request.args?.route else { return nil }
        var result = ControlResult()
        result.routes = [ControlRouteNode(route: route, address: "http://shop.localhost", online: true)]
        guard var reply = try? JSONEncoder().encode(ControlResponse(ok: true, result: result)) else { return nil }
        reply.append(0x0A)
        _ = reply.withUnsafeBytes { UnixSocket.write(client, $0.baseAddress!, $0.count) }
        return route
    }
}
#endif
