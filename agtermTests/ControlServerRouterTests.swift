import AppKit
import RouterServer
import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRouterTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-router-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            server = ControlServer(
                library: library,
                actions: AppActions(library: library),
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
            server.installRouter(state: stateDir, ports: RouterPorts(http: 0, https: nil))
        }
    }

    override func tearDown() async throws {
        await server.actions.router?.stop()
        await MainActor.run {
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    private func send(_ cmd: Command, target: String? = nil, route: LocalRoute? = nil) async -> ControlResponse {
        var args = ControlArgs()
        args.route = route
        return await server.dispatch(ControlRequest(cmd: cmd, target: target, args: args))
    }

    private func folderRoute(_ host: String, session: UUID? = nil) -> LocalRoute {
        LocalRoute(host: host, target: "file://\(stateDir.path)", session: session?.uuidString)
    }

    func testARouteIsServedListedReportedInTheTreeAndRemoved() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.workspaces.flatMap(\.sessions).first)
        try "hello".write(to: stateDir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

        let added = await send(.routerAdd, route: folderRoute("report.shop", session: session.id))
        XCTAssertTrue(added.ok, added.error ?? "")
        XCTAssertEqual(added.result?.id, "report.shop")
        let address = try XCTUnwrap(added.result?.routes?.first?.address)
        let port = try XCTUnwrap(added.result?.router?.http)
        XCTAssertEqual(address, "http://report.shop.localhost:\(port)")
        let (page, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: address)))
        XCTAssertEqual(String(decoding: page, as: UTF8.self), "hello")

        let list = await send(.routerList)
        XCTAssertEqual(list.result?.routes?.map(\.key), ["report.shop"])
        XCTAssertEqual(list.result?.routes?.first?.online, true)
        XCTAssertNil(list.result?.id)
        let tree = await send(.tree)
        let nodes = tree.result?.tree?.workspaces.flatMap(\.sessions)
        XCTAssertEqual(nodes?.first { $0.id == session.id.uuidString }?.routes, [address])

        let removed = await send(.routerRemove, target: "report.shop.localhost")
        XCTAssertEqual(removed.result?.id, "report.shop")
        let status = await send(.routerStatus)
        XCTAssertEqual(status.result?.router?.routes, 0)
        XCTAssertNil(status.result?.router?.http)
        let again = await send(.routerRemove, target: "report.shop")
        XCTAssertEqual(again.error, "there is no route \"report.shop\"")
    }

    private func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        return process
    }

    func testOnlyADevServerStillUnderItsSessionClosesWithTheProgramThatOpenedIt() async throws {
        let store = try XCTUnwrap(library.activeStore), opener = try sleeper(), serving = try sleeper()
        defer { serving.terminate() }
        let parent = try XCTUnwrap(store.workspaces.flatMap(\.sessions).first)
        func companion(_ host: String?) async throws -> UUID {
            var args = ControlArgs(noSelect: true)
            args.openerPID = opener.processIdentifier
            let made = await server.dispatch(ControlRequest(cmd: .sessionCompanionNew, target: parent.id.uuidString, args: args))
            let id = try XCTUnwrap(made.result?.id.flatMap(UUID.init(uuidString:)), made.error ?? "")
            if let host {
                var route = LocalRoute(host: host, target: "http://127.0.0.1:1", session: id.uuidString)
                route.ownerPID = serving.processIdentifier
                let added = await send(.routerAdd, route: route)
                XCTAssertTrue(added.ok, added.error ?? "")
            }
            return id
        }
        let shell = try await companion(nil), taken = try await companion("taken.shop"), served = try await companion("shop")
        _ = await server.dispatch(ControlRequest(cmd: .sessionCompanionPromote, target: taken.uuidString))
        opener.terminate()
        for _ in 0..<500 where store.session(withID: served) != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(store.session(withID: served))
        XCTAssertNotNil(store.session(withID: shell))
        XCTAssertNotNil(store.session(withID: taken))
    }

    func testChangesBecomeEventsOfTheSession() async throws {
        var events: [ControlEvent] = []
        library.onControlEvent = { if $0.kind == .router { events.append($0) } }
        let session = UUID()
        _ = await send(.routerAdd, route: folderRoute("shop", session: session))
        _ = await send(.routerRemove, target: "shop")
        XCTAssertEqual(events.map(\.payload.state), ["added", "removed"])
        XCTAssertEqual(events.map(\.session), [session.uuidString, session.uuidString])
        XCTAssertEqual(events.first?.payload.name, "shop")
        XCTAssertEqual(events.first?.payload.address?.hasPrefix("http://shop.localhost:"), true)
    }

    func testABadRouteIsRefusedInWords() async {
        let response = await send(.routerAdd, route: LocalRoute(host: "router", target: "1"))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error?.contains("reserved"), true)
    }

    func testTheSidebarLineNamesTheRoutesBeforeTheSessionsOwnInfo() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.workspaces.flatMap(\.sessions).first)
        let sidebar = WorkspaceSidebar.Coordinator(store: store, actions: server.actions)
        XCTAssertNil(sidebar.sessionInfo(for: session))

        _ = await send(.routerAdd, route: folderRoute("shop", session: session.id))
        XCTAssertEqual(sidebar.sessionInfo(for: session)?.map(\.text).joined(), "shop.localhost")
        XCTAssertEqual(sidebar.sessionInfo(forSession: session.id), sidebar.sessionInfo(for: session))
        _ = server.setSessionInfo(session.id.uuidString, window: nil, info: try SessionInfo.make(source: "3 agents", markdown: false, hideAfter: 0).get())
        XCTAssertEqual(sidebar.sessionInfo(for: session)?.map(\.text).joined(), "shop.localhost · 3 agents")
    }

    func testPortsComeFromTheEnvironmentAndADebugBuildLeavesTheStandardOnes() {
        XCTAssertEqual(Router.ports(environment: [:]), RouterPorts(http: 10_080, https: 10_443))
        XCTAssertEqual(Router.ports(environment: ["AGTERM_ROUTER_HTTP_PORT": "9080", "AGTERM_ROUTER_HTTPS_PORT": "no"]),
                       RouterPorts(http: 9_080, https: 10_443))
    }

    func testABusySharedPortIsSaidOnceAboveTheRows() async throws {
        let router = try XCTUnwrap(server.actions.router)
        _ = await send(.routerAdd, route: folderRoute("shop"))
        let port = try XCTUnwrap(router.openPorts.http)
        let other = Router(configuration: .init(directory: stateDir.appendingPathComponent("other"), ports: RouterPorts(http: port, https: nil)))
        var note = folderRoute("blog")
        note.note = "my blog"
        _ = try await other.add(note)
        XCTAssertEqual(other.notice?.summary, "Port \(port) is in use")
        let node = try XCTUnwrap(RouterPage.nodes(of: other).first)
        XCTAssertNil(node.problem)
        XCTAssertEqual(node.note, "my blog")
        XCTAssertFalse(node.online)
        await other.stop()
    }
}
