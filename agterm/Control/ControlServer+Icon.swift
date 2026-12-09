import Foundation
import agtermCore

extension ControlServer {
    var iconStore: IconStore? { RowIconImages.shared.store }

    func setSessionIcon(_ target: String?, window: String?, update: ControlIconUpdate) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            store.setIcon(update, forSession: id)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func setWorkspaceIcon(_ target: String?, window: String?, update: ControlIconUpdate) -> ControlResponse {
        resolver.resolveNamedWorkspace(target, window: window) { store, id in
            store.setIcon(update, forWorkspace: id)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}
