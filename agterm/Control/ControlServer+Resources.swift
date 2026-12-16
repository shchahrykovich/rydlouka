import agtermCore
import Foundation

/// `resource.*`: the pages, terminal apps and automations of a workspace.
extension ControlServer {
    func perform(_ command: ResourceCommand, in scope: ChatScope) async -> ControlResponse {
        do {
            switch command {
            case .list:
                var result = ControlResult()
                result.resources = try listed(in: scope).flatMap { store, workspace in
                    workspace.automations.map { node($0, in: workspace, of: store) }
                        + workspace.sessions.compactMap { node($0, in: workspace, of: store) }
                }
                return ControlResponse(ok: true, result: result)
            case .add(let kind, let edit, let folderName, let open):
                let (store, workspace) = try workspace(of: scope)
                let folder = try folderName.map { try store.resolveFolder($0, workspace: workspace.id).get() }
                let place = ResourcePlace(workspace: workspace.id, folder: folder, opens: open)
                return answer(try actions.addResource(kind, edit, at: place, in: store), in: store)
            case .set(let target, let edit):
                let (store, id) = try session(target, scope)
                try actions.changeResource(id, edit, in: store)
                return answer(id, in: store)
            case .show(let target):
                if let (store, link) = try automation(target, scope) {
                    store.showAutomation(link)
                    return answer(link, in: store)
                }
                let (store, id) = try session(target, scope)
                store.selectSession(id)
                return answer(id, in: store)
            case .start(let target):
                let (store, id) = try resource(target, scope)
                store.startResource(id)
                return answer(id, in: store)
            case .stop(let target):
                let (store, id) = try resource(target, scope)
                store.stopResource(id)
                return answer(id, in: store)
            case .remove(let target):
                if let (store, link) = try automation(target, scope) {
                    store.removeAutomation(link)
                    return ControlResponse(ok: true, result: ControlResult(id: link.uuidString))
                }
                let (store, id) = try resource(target, scope)
                store.closeSession(id)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        } catch {
            return Self.failure(error)
        }
    }

    private func session(_ target: String, _ scope: ChatScope) throws -> (AppStore, UUID) {
        switch resolver.resolveSessionTarget(target, window: scope.window) {
        case .failure(let response): throw ResourceRefusal(response.error ?? "no such session")
        case .success(let found): return found
        }
    }

    private func resource(_ target: String, _ scope: ChatScope) throws -> (AppStore, UUID) {
        let (store, id) = try session(target, scope)
        guard store.session(withID: id)?.resource != nil else {
            throw ResourceRefusal("the session is no page or terminal app of its workspace; make one of it with resource set")
        }
        return (store, id)
    }

    /// A row of a job by its id, or by the name of the job when one workspace shows it.
    private func automation(_ target: String, _ scope: ChatScope) throws -> (AppStore, UUID)? {
        let rows = try listed(in: scope).flatMap { store, workspace in workspace.automations.map { (store, $0) } }
        if let row = rows.first(where: { $0.1.id.uuidString.caseInsensitiveCompare(target) == .orderedSame }) { return (row.0, row.1.id) }
        let named = rows.filter { $0.1.job == target }
        let matches = named.isEmpty && target.count >= 4 ? rows.filter { $0.1.id.uuidString.lowercased().hasPrefix(target.lowercased()) } : named
        guard matches.count < 2 else { throw ResourceRefusal("\(target) is in \(matches.count) workspaces; name one with --workspace or use the id of its row") }
        return matches.first.map { ($0.0, $0.1.id) }
    }

    private func answer(_ id: UUID, in store: AppStore) -> ControlResponse {
        var result = ControlResult(id: id.uuidString)
        if let (link, workspace) = store.automation(withID: id) {
            result.resources = [node(link, in: workspace, of: store)]
        } else if let session = store.session(withID: id), let workspace = store.workspace(forSession: id) {
            result.resources = node(session, in: workspace, of: store).map { [$0] }
        }
        return ControlResponse(ok: true, result: result)
    }

    private func node(_ link: WorkspaceAutomation, in workspace: Workspace, of store: AppStore) -> ControlResourceNode {
        placed(ControlResourceNode(link), in: workspace, of: store)
    }

    private func node(_ session: Session, in workspace: Workspace, of store: AppStore) -> ControlResourceNode? {
        guard var node = ControlResourceNode(session) else { return nil }
        node.id = session.id.uuidString
        node.name = session.displayName
        return placed(node, in: workspace, of: store)
    }

    private func placed(_ node: ControlResourceNode, in workspace: Workspace, of store: AppStore) -> ControlResourceNode {
        var node = node
        node.workspace = workspace.id.uuidString
        node.workspaceName = workspace.name
        node.window = library.windowID(for: store)?.uuidString
        return node
    }
}
