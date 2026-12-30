import agtermCore
import Foundation
import RouterServer

/// `router.*`: the routes of this Mac, which the Router view shows and only these commands change.
extension ControlServer {
    /// Makes the router and brings back its saved routes.
    func installRouter(state: URL, ports: RouterPorts = Router.ports(environment: ProcessInfo.processInfo.environment)) {
        let router = Router(configuration: .init(directory: state.appendingPathComponent("router", isDirectory: true), ports: ports))
        router.onEvent = { [weak self, weak router] event in
            guard let self, let router else { return }
            if case .openerExited(let route) = event { return closeDevServer(of: route) }
            if let draft = Self.draft(event, address: router.address) { library.emitAppEvent(draft) }
        }
        actions.router = router
        Task { await router.start() }
    }

    static func draft(_ event: Router.Event, address: (LocalRoute) -> String) -> ControlEventDraft? {
        if case .openerExited = event { return nil }
        let (route, state, reason): (LocalRoute, String, String?) = switch event {
        case let .added(route): (route, "added", nil)
        case let .removed(route, exited): (route, "removed", exited ? "exited" : nil)
        case let .online(route): (route, "online", nil)
        case let .offline(route): (route, "offline", nil)
        case let .openerExited(route): (route, "", nil)
        }
        return ControlEventDraft(kind: .router, session: route.session,
                                 payload: ControlEventPayload(name: route.key, state: state, reason: reason, address: address(route)))
    }

    func insertRoute(_ route: LocalRoute) async -> ControlResponse {
        await answer { router in
            let added = try await router.add(route)
            return Self.result([added], of: router, id: added.key)
        }
    }

    func removeRoute(_ key: String) async -> ControlResponse {
        await answer { router in
            let removed = try await router.remove(key)
            var result = Self.result([removed], of: router, id: removed.key)
            result.router = nil
            return result
        }
    }

    func listRoutes() async -> ControlResponse {
        await answer { router in
            await router.refresh()
            return Self.result(router.table.routes, of: router)
        }
    }

    func routerStatus() async -> ControlResponse {
        await answer { router in
            await router.refresh()
            return Self.result(nil, of: router)
        }
    }

    func trustRouterCertificate() async -> ControlResponse {
        await answer { router in
            try await router.trustCertificate()
            return Self.result(nil, of: router)
        }
    }

    private static func result(_ routes: [LocalRoute]?, of router: Router, id: String? = nil) -> ControlResult {
        var result = ControlResult(id: id)
        result.routes = routes?.map(router.node)
        result.router = router.status
        return result
    }

    private func answer(_ body: (Router) async throws -> ControlResult) async -> ControlResponse {
        guard let router = actions.router else { return ControlResponse(ok: false, error: "the router is not available") }
        do {
            return ControlResponse(ok: true, result: try await body(router))
        } catch {
            let message = (error as? RouterFailure)?.message ?? (error as? LocalRouteError)?.message
            return ControlResponse(ok: false, error: message ?? error.localizedDescription)
        }
    }
}
