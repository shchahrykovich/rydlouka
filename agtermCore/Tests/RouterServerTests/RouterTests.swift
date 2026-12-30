import agtermCore
import Foundation
import os
import Testing
@testable import RouterServer

@MainActor
struct RouterTests {
    private let folder: TemporaryFolder

    init() throws {
        folder = try TemporaryFolder()
    }

    private func router(http: Int = 0, https: Int? = nil, interval: Duration = .seconds(3_600)) -> Router {
        Router(configuration: .init(directory: folder.url, ports: RouterPorts(http: http, https: https), interval: interval, watchedInterval: interval))
    }

    private func savedHosts() throws -> [String] {
        struct Saved: Decodable { let route: LocalRoute }
        let data = try Data(contentsOf: folder.url.appendingPathComponent("routes.json"))
        return try JSONDecoder().decode([Saved].self, from: data).map(\.route.host)
    }

    private func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["600"]
        try process.run()
        return process
    }

    @Test func portsAreOpenOnlyWhileThereAreRoutes() async throws {
        let target = try await FakeTarget(text: "ok")
        let router = router()
        await router.start()
        #expect(router.openPorts.http == nil)
        try await router.add(route("shop", to: target.port))
        let port = try #require(router.openPorts.http)
        #expect(try await RawClient.get("/", host: "shop.localhost", port: port).hasSuffix("ok"))
        try await router.remove("shop")
        #expect(router.openPorts.http == nil)
        await #expect(throws: (any Error).self) { try await RawClient(port: port) }
    }

    @Test func routesComeBackAfterARestartExceptThoseOfAProcessThatEnded() async throws {
        let target = try await FakeTarget(text: "ok")
        let owner = try sleeper(), gone = try sleeper()
        defer { owner.terminate() }
        let first = router()
        try await first.add(route("shop", to: target.port))
        var owned = route("feat.shop", to: target.port)
        owned.ownerPID = owner.processIdentifier
        try await first.add(owned)
        owned = route("old.shop", to: target.port)
        owned.ownerPID = gone.processIdentifier
        try await first.add(owned)
        #expect(try Set(savedHosts()) == ["shop", "feat.shop", "old.shop"])
        await first.stop()
        gone.terminate()
        gone.waitUntilExit()

        let second = router()
        await second.start()
        #expect(Set(second.table.routes.map(\.host)) == ["shop", "feat.shop"])
        let port = try #require(second.openPorts.http)
        #expect(try await RawClient.get("/", host: "shop.localhost", port: port).hasSuffix("ok"))
        owner.terminate()
        for _ in 0..<3_000 where second.table["feat.shop"] != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(second.table.routes.map(\.host) == ["shop"])
        await second.stop()
    }

    @Test func routeGoesAwayWithItsProcess() async throws {
        let owner = try sleeper()
        let router = router()
        var events: [Router.Event] = []
        router.onEvent = { events.append($0) }
        var owned = route("shop", to: 1)
        owned.ownerPID = owner.processIdentifier
        let added = try await router.add(owned)
        owner.terminate()
        for _ in 0..<3_000 where !router.table.isEmpty || events.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(router.table.isEmpty)
        #expect(router.openPorts.http == nil)
        #expect(events == [.added(added), .removed(added, exited: true)])
    }

    @Test func theEndOfTheProgramThatOpenedAServerIsToldOnceAfterAPortChangeAndARestart() async throws {
        let owner = try sleeper(), opener = try sleeper()
        defer { owner.terminate() }
        let first = router()
        var served = route("shop", to: 1)
        (served.ownerPID, served.openerPID) = (owner.processIdentifier, opener.processIdentifier)
        try await first.add(served)
        (served.openerPID, served.target) = (nil, "http://127.0.0.1:2")
        try await first.add(served)
        await first.stop()

        let second = router()
        var told: [String] = []
        second.onEvent = { if case .openerExited(let route) = $0 { told.append(route.key) } }
        await second.start()
        opener.terminate()
        for _ in 0..<3_000 where told.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(told == ["shop"])
        #expect(second.table["shop"]?.openerPID == nil)
        await second.stop()
    }

    @Test func routeOfAProcessThatIsGoneIsRefused() async throws {
        let owner = try sleeper()
        owner.terminate()
        owner.waitUntilExit()
        var owned = route("shop", to: 1)
        owned.ownerPID = owner.processIdentifier
        let router = router()
        await #expect(throws: RouterFailure.self) { try await router.add(owned) }
        #expect(router.table.isEmpty)
    }

    @Test func busyPortIsReportedAndOpenedOnceItIsFree() async throws {
        let target = try await FakeTarget(text: "ok"), other = try await FakeTarget(text: "other")
        let router = router(http: other.port)
        let added = try await router.add(route("shop", to: target.port))
        #expect(router.notice == .portsInUse([other.port]))
        #expect(router.node(added).problem == "Port \(other.port) is in use")
        #expect(!router.node(added).online && router.status.online == 0)
        #expect(router.status.problems == ["Port \(other.port) is in use"])
        await other.stop()
        await router.refresh()
        #expect(router.notice == nil)
        #expect(try await RawClient.get("/", host: "shop.localhost", port: other.port).hasSuffix("ok"))
        await router.stop()
    }

    @Test func onlineStateFollowsTheTarget() async throws {
        let target = try await FakeTarget(text: "ok")
        let router = router()
        var events: [Router.Event] = []
        let shop = try await router.add(route("shop", to: target.port))
        router.onEvent = { events.append($0) }
        await router.refresh()
        #expect(router.node(shop).online && router.node(shop).problem == nil)
        await target.stop()
        await router.refresh()
        #expect(!router.node(shop).online)
        #expect(router.node(shop).problem == "Not answering: nothing listens on port \(target.port)")
        #expect(events == [.offline(shop)])
        await router.stop()
    }

    @Test func tcpRouteGetsAFreePortAndKeepsItWhenReplaced() async throws {
        let target = try await FakeTarget { text, channel in channel.send(text) }
        let router = router()
        let given = LocalRoute(host: "db.shop", kind: .tcp, target: "\(target.port)")
        let first = try await router.add(given)
        let port = try #require(first.listenPort)
        #expect(port >= 1_024)
        #expect(router.address(first) == "db.shop.localhost:\(port)")
        #expect(try await router.add(given).listenPort == port)
        let client = try await RawClient(port: port)
        client.send("hi\r\n\r\n")
        try await client.receive("hi")
        try await router.remove("db.shop")
        await #expect(throws: (any Error).self) { try await RawClient(port: port) }
        #expect(router.openPorts.http == nil)
    }

    @Test func tcpPortOfAnotherProgramIsRefusedAndTheOldRouteStays() async throws {
        let target = try await FakeTarget { text, channel in channel.send(text) }, other = try await FakeTarget(text: "other")
        let router = router()
        let first = try await router.add(LocalRoute(host: "db", kind: .tcp, target: "\(target.port)"))
        await #expect(throws: RouterFailure("Port \(other.port) is in use")) {
            try await router.add(LocalRoute(host: "db", kind: .tcp, target: "\(target.port)", listenPort: other.port))
        }
        #expect(router.table["db"] == first)
        let client = try await RawClient(port: first.listenPort ?? 0)
        client.send("hi\r\n\r\n")
        try await client.receive("hi")
        client.close()
        await router.stop()
    }

    @Test func certificateIsMadeWithTheFirstRouteAndAsksForTrust() async throws {
        let target = try await FakeTarget(text: "ok")
        let router = router(https: 0)
        #expect(router.status.certificate == .none)
        let shop = try await router.add(route("shop", to: target.port))
        #expect(router.status.certificate == .notTrusted)
        #expect(router.notice == .certificateNotTrusted)
        #expect(router.openPorts.https != nil)
        #expect(router.address(shop) == "http://shop.localhost:\(router.openPorts.http ?? 0)")
        #expect(FileManager.default.fileExists(atPath: router.status.certificateFile ?? ""))
        await router.stop()
    }

    private func router(trust: @escaping @Sendable (URL) throws -> Void) -> Router {
        Router(configuration: .init(directory: folder.url, ports: RouterPorts(http: 0, https: 0), interval: .seconds(3_600), trust: trust))
    }

    @Test(arguments: [("", "the request was cancelled"), ("not allowed", "not allowed")])
    func refusedTrustSaysWhyAndCanBeAskedAgain(reason: String, shown: String) async throws {
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let router = router { file in
            asked.withLock { $0.append(file.lastPathComponent) }
            throw CertificateTrust.Refused(reason: reason)
        }
        for _ in 1...2 {
            await #expect(throws: RouterFailure("macOS did not trust the certificate: \(shown)")) { try await router.trustCertificate() }
            #expect(!router.isAskingForTrust)
        }
        #expect(asked.withLock { $0 } == ["ca.pem", "ca.pem"])
    }

    @Test func onlyOnePasswordDialogIsOpenAtATime() async throws {
        let (dialogs, opened) = AsyncStream.makeStream(of: Void.self)
        let answer = DispatchSemaphore(value: 0)
        let router = router { _ in
            opened.yield()
            answer.wait()
            throw CertificateTrust.Refused(reason: "")
        }
        let first = Task { try await router.trustCertificate() }
        for await _ in dialogs { break }
        #expect(router.isAskingForTrust)
        await #expect(throws: RouterFailure("macOS already asks for the password")) { try await router.trustCertificate() }
        #expect(router.isAskingForTrust)
        answer.signal()
        await #expect(throws: RouterFailure.self) { try await first.value }
        #expect(!router.isAskingForTrust)
    }

    @Test func brokenCertificateLeavesHTTP() async throws {
        try folder.write("not a certificate", to: "certificate/ca.pem")
        let target = try await FakeTarget(text: "ok")
        let router = router(https: 0)
        try await router.add(route("shop", to: target.port))
        #expect(router.status.certificate == .broken)
        #expect(router.status.problems.count == 1)
        #expect(router.openPorts.https == nil)
        #expect(try await RawClient.get("/", host: "shop.localhost", port: router.openPorts.http ?? 0).hasSuffix("ok"))
        await router.stop()
    }

    @Test func unreadableFileIsKeptAside() async throws {
        try folder.write("{", to: "routes.json")
        let router = router()
        await router.start()
        #expect(router.table.isEmpty && router.fileProblem != nil)
        #expect(try String(contentsOf: folder.url.appendingPathComponent("routes.unreadable.json"), encoding: .utf8) == "{")
        await router.stop()
    }

    @Test func missingRouteCannotBeRemoved() async throws {
        let router = router()
        await #expect(throws: RouterFailure("there is no route \"shop/blog\"")) { try await router.remove("Shop/blog") }
    }

    @Test func commandsAtTheSameTimeLeaveEveryRouteWorking() async throws {
        let target = try await FakeTarget(text: "ok")
        let router = router()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<8 { group.addTask { _ = try? await router.add(route("app\(index)", to: target.port)) } }
        }
        #expect(router.table.routes.count == 8)
        let port = try #require(router.openPorts.http)
        for index in 0..<8 { #expect(try await RawClient.get("/", host: "app\(index).localhost", port: port).hasSuffix("ok")) }
        #expect(try savedHosts().count == 8)
        await router.stop()
    }
}
