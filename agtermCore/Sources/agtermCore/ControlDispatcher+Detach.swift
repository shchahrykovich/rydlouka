import Foundation

extension ControlDispatcher {
    func dispatchDetachCommand(_ request: ControlRequest) -> ControlResponse {
        let window = request.args?.window
        switch request.cmd {
        case .sessionDetach:
            let targets = request.args?.targets ?? [request.target ?? "active"]
            guard !targets.isEmpty else { return ControlResponse(ok: false, error: "session.detach requires at least one --target") }
            return actions.detachSessions(targets, window: window)
        case .sessionReattach:
            guard let target = Self.detachedTarget(request) else {
                return ControlResponse(ok: false, error: "session.reattach requires a detached session's id")
            }
            return actions.reattachSession(target, window: window)
        case .workspaceDetach:
            return actions.detachWorkspace(request.target, window: window)
        case .workspaceReattach:
            guard let target = Self.detachedTarget(request) else {
                return ControlResponse(ok: false, error: "workspace.reattach requires a detached workspace's id")
            }
            return actions.reattachWorkspace(target, window: window)
        case .windowRemoteDismiss:
            return actions.dismissRemoteUnknown(window: request.target)
        case .windowRemoteReconnect:
            return actions.reconnectRemoteWindow(window: request.target)
        default:
            return ControlResponse(ok: false, error: "unknown command \(request.cmd.rawValue)")
        }
    }

    /// detachedTarget is a reattach's id or prefix; a hidden row is never `active`.
    private static func detachedTarget(_ request: ControlRequest) -> String? {
        guard let target = request.target?.trimmedOrNil, target.lowercased() != "active" else { return nil }
        return target
    }

    func dispatchCatalogOperation(_ request: ControlRequest) -> ControlResponse {
        guard let opID = request.target?.trimmedOrNil, CatalogReceipt.isValidOpID(opID) else {
            return ControlResponse(ok: false, error: "catalog.op requires an operation id")
        }
        let epoch = request.args?.epoch?.trimmedOrNil
        let rev = request.args?.rev
        guard (epoch == nil) == (rev == nil) else {
            return ControlResponse(ok: false, error: "catalog.op takes epoch and rev together")
        }
        return actions.catalogOperation(opID, sent: epoch.flatMap { epoch in rev.map { CatalogPosition(epoch: epoch, rev: $0) } },
                                        window: request.args?.window)
    }
}
