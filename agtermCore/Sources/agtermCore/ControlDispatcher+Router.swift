extension ControlDispatcher {
    /// Only `router.remove` takes a target, the route's key; no router command takes a window.
    func dispatchRouterCommand(_ request: ControlRequest) async -> ControlResponse {
        let name = request.cmd.rawValue
        guard request.args?.window == nil else { return ControlResponse(ok: false, error: "\(name) takes no --window") }
        if request.cmd == .routerRemove {
            guard let key = request.target?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "router.remove requires a route, like shop or shop/blog")
            }
            return await actions.removeRoute(key)
        }
        guard request.target == nil else { return ControlResponse(ok: false, error: "\(name) takes no target") }
        switch request.cmd {
        case .routerAdd:
            guard let route = request.args?.route else { return ControlResponse(ok: false, error: "router.add requires a route") }
            return await actions.addRoute(route)
        case .routerTrust: return await actions.trustRouterCertificate()
        case .routerStatus: return await actions.routerStatus()
        default: return await actions.listRoutes()
        }
    }
}
