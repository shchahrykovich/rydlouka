import Foundation

/// A folded workspace the user has not used for `workspaceIdle` moves below the others, once: it stays there, used
/// again or not, until it is dragged up or is left unused again. Only this Mac's windows reorder; a window of
/// another host keeps the order its host gives. The app runs the move at launch and when the window loses focus,
/// so the list never changes under the user's eyes.
extension AppStore {
    public static let workspaceIdle: TimeInterval = 3 * 24 * 60 * 60

    /// Records a use by the user, never by an agent or a notification; the window's selection counts, so typing
    /// in a session is a use of its workspace.
    func noteWorkspaceUse(_ id: UUID?) {
        guard let id, !isRemoteWindow, !headless, namedWorkspaceIndex(of: id) != nil else { return }
        let now = workspaceClock()
        let previous = workspaceUse.updateValue(now, forKey: id)
        let wasSunk = sunkWorkspaceIDs.remove(id) != nil
        // a write per keystroke or focus change buys nothing for a rule counted in days
        if wasSunk || previous.map({ now.timeIntervalSince($0) > 60 * 60 }) ?? true { scheduleSave() }
    }

    /// The workspace of the selected session is the one the user works in while the window is in front.
    public func noteCurrentWorkspaceUse() {
        noteWorkspaceUse(selectedSessionID.flatMap { location(ofSession: $0) }.map { workspaces[$0.workspaceIndex].id })
    }

    /// Moves every folded workspace left unused for `workspaceIdle` below the others, keeping their order;
    /// the workspace of the selection stays. A workspace seen for the first time counts as used now.
    @discardableResult
    public func sinkUnusedWorkspaces() -> [UUID] {
        guard !isRemoteWindow, !headless else { return [] }
        let now = workspaceClock()
        let named = namedWorkspaces
        let present = Set(named.map(\.id))
        workspaceUse = workspaceUse.filter { present.contains($0.key) }
        sunkWorkspaceIDs.formIntersection(present)
        let current = selectedSessionID.flatMap { location(ofSession: $0) }.map { workspaces[$0.workspaceIndex].id }
        var stale: [UUID] = []
        for workspace in named {
            guard let used = workspaceUse[workspace.id] else {
                workspaceUse[workspace.id] = now
                continue
            }
            if !workspace.isExpanded, workspace.id != current, !sunkWorkspaceIDs.contains(workspace.id),
               now.timeIntervalSince(used) >= Self.workspaceIdle {
                stale.append(workspace.id)
            }
        }
        guard !stale.isEmpty else { return [] }
        let moving = workspaces.filter { stale.contains($0.id) }
        workspaces.removeAll { stale.contains($0.id) }
        workspaces.insert(contentsOf: moving, at: namedEndIndex)
        sunkWorkspaceIDs.formUnion(stale)
        scheduleTreeChanged()
        save()
        return stale
    }
}
