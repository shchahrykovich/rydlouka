import Foundation

// Sidebar row icons for sessions and workspaces: the store seam `session.icon`, `workspace.icon` and the row menus share.
extension AppStore {
    /// setIcon applies `update` to a session's icon and persists; returns whether it changed.
    @discardableResult
    public func setIcon(_ update: ControlIconUpdate, forSession id: UUID) -> Bool {
        guard let session = session(withID: id) else { return false }
        return replaceIcon(RowIcon.applying(update, to: session.icon), forSession: id)
    }

    /// setIcon applies `update` to a named workspace's icon and persists; returns whether it changed.
    @discardableResult
    public func setIcon(_ update: ControlIconUpdate, forWorkspace id: UUID) -> Bool {
        guard let index = namedWorkspaceIndex(of: id) else { return false }
        let icon = RowIcon.applying(update, to: workspaces[index].icon)
        guard icon != workspaces[index].icon else { return false }
        workspaces[index].icon = icon
        save()
        scheduleTreeChanged()
        return true
    }

    /// replaceIcon sets a session's whole icon, as a server's catalog row carries it.
    @discardableResult
    func replaceIcon(_ icon: RowIcon?, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), session.icon != icon else { return false }
        session.icon = icon
        save()
        scheduleTreeChanged()
        return true
    }
}
