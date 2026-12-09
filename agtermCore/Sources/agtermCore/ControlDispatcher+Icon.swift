import Foundation

extension ControlDispatcher {
    /// `session.icon` and `workspace.icon` share one parse. A set stores the image before the target resolves, so a
    /// refused target can leave an unused file, which the next identical set reuses.
    func dispatchIcon(_ request: ControlRequest) -> ControlResponse {
        let args = request.args
        guard let store = actions.iconStore else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message(request.cmd.rawValue))
        }
        switch RowIconRequest.parse(args, command: request.cmd.rawValue).flatMap({ $0.update(in: store) }) {
        case .failure(let rejection):
            return ControlResponse(ok: false, error: rejection.message)
        case .success(let update) where request.cmd == .workspaceIcon:
            return actions.setWorkspaceIcon(request.target, window: args?.window, update: update)
        case .success(let update):
            return actions.setSessionIcon(request.target, window: args?.window, update: update)
        }
    }

    func dispatchIconGet(_ request: ControlRequest) -> ControlResponse {
        guard let store = actions.iconStore else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message(request.cmd.rawValue))
        }
        guard let name = request.args?.icon, IconStore.isValidName(name) else {
            return ControlResponse(ok: false, error: "icon.get requires an icon name")
        }
        guard let data = store.data(named: name) else { return ControlResponse(ok: false, error: "no icon \(name)") }
        var result = ControlResult()
        result.iconData = data.base64EncodedString()
        return ControlResponse(ok: true, result: result)
    }
}
