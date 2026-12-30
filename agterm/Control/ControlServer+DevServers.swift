import agtermCore
import Foundation

/// A dev server in a companion closes with the program that opened the companion, such as Claude Code.
extension ControlServer {
    func addRoute(_ given: LocalRoute) async -> ControlResponse {
        var route = given
        route.openerPID = given.session.flatMap(UUID.init(uuidString:)).flatMap { openers[$0] }
        return await insertRoute(route)
    }

    /// closeDevServer runs when the program that opened `route`'s companion ended. A session the user took out of its
    /// group is theirs, and a route without a process is no server.
    func closeDevServer(of route: LocalRoute) {
        guard let id = route.session.flatMap(UUID.init(uuidString:)) else { return }
        openers[id] = nil
        guard settingsModel.settings.closeDevServersWithProgram ?? true, route.ownerPID != nil,
              let store = library.store(forSession: id), store.session(withID: id)?.parentID != nil else { return }
        if actions.closeGraceUndoEnabled { _ = store.softCloseSession(id) } else { store.closeSession(id) }
    }
}
