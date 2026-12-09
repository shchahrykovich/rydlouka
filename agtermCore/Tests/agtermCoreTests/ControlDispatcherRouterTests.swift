import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherRouterTests {
    private let actions = MockControlActions()

    private func dispatch(_ cmd: Command, target: String? = nil, route: LocalRoute? = nil, window: String? = nil) async -> ControlResponse? {
        var args = ControlArgs(window: window)
        args.route = route
        return await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: cmd, target: target, args: args))
    }

    @Test func everyCommandReachesItsActionAndKeepsTheReply() async {
        let route = LocalRoute(host: "shop", target: "5173")
        var result = ControlResult()
        result.router = ControlRouterStatus(http: 80, https: nil, routes: 1, online: 0, certificate: .notTrusted)
        actions.nextRouterResponse = ControlResponse(ok: true, result: result)
        #expect(await dispatch(.routerAdd, route: route) == actions.nextRouterResponse)
        _ = await dispatch(.routerRemove, target: " shop/blog ")
        for cmd in [Command.routerList, .routerStatus, .routerTrust] { _ = await dispatch(cmd) }
        #expect(actions.calls == [.routerAdd(route), .routerRemove("shop/blog"), .routerList, .routerStatus, .routerTrust])
    }

    @Test func incompleteRequestsAreRefusedBeforeAnyAction() async {
        #expect(await dispatch(.routerAdd)?.error == "router.add requires a route")
        #expect(await dispatch(.routerRemove, target: " ")?.error == "router.remove requires a route, like shop or shop/blog")
        for cmd in [Command.routerAdd, .routerList, .routerStatus, .routerTrust] {
            #expect(await dispatch(cmd, target: "active")?.error == "\(cmd.rawValue) takes no target")
            #expect(await dispatch(cmd, window: "w1")?.error == "\(cmd.rawValue) takes no --window")
        }
        #expect(actions.calls.isEmpty)
    }

    @Test func aShortRouteIsEnoughOnTheWire() throws {
        let json = #"{"cmd":"router.add","args":{"route":{"host":"shop","target":"5173"}}}"#
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))
        #expect(request.args?.route == LocalRoute(host: "shop", target: "5173"))
        #expect(try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    @Test func aRouteNodeOmitsWhatTheRouteDoesNotHave() throws {
        let node = ControlRouteNode(route: LocalRoute(host: "api.shop", target: "http://localhost:1"), address: "http://api.shop.localhost", online: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        #expect(String(decoding: try encoder.encode(node), as: UTF8.self)
            == #"{"address":"http://api.shop.localhost","key":"api.shop","kind":"http","online":true,"project":"shop","target":"http://localhost:1"}"#)
    }

    @Test func treeNamesTheRoutesOfASession() throws {
        let store = AppStore()
        let workspace = store.addWorkspace(name: "w")
        let first = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let second = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let tree = store.controlTree(paneForeground: { _ in nil }, routes: [first.id.uuidString: ["http://shop.localhost"]])
        let nodes = tree.workspaces.flatMap(\.sessions)
        #expect(nodes.first { $0.id == first.id.uuidString }?.routes == ["http://shop.localhost"])
        let other = try #require(nodes.first { $0.id == second.id.uuidString })
        #expect(!String(decoding: try JSONEncoder().encode(other), as: UTF8.self).contains("routes"))
    }
}
