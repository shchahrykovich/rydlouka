import agtermCore
import AppKit

/// Folds an open workspace that nothing has used for five minutes, when the setting is on. Only the dim ones: a workspace
/// where something runs or with unread messages stays as the user left it.
extension WorkspaceSidebar.Coordinator {
    private static let tick: TimeInterval = 15

    func updateInactiveFoldTimer() {
        guard GhosttyApp.shared.foldsInactiveWorkspaces else {
            inactiveFoldTimer?.invalidate()
            inactiveFoldTimer = nil
            inactiveFold = InactiveWorkspaceFold()
            return
        }
        guard inactiveFoldTimer == nil else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.foldInactiveWorkspaces(now: Date()) }
        }
        timer.tolerance = Self.tick / 3
        // the default mode, so nothing folds under an open menu or a drag
        RunLoop.main.add(timer, forMode: .default)
        inactiveFoldTimer = timer
    }

    func foldInactiveWorkspaces(now: Date) {
        let due = inactiveFold.due(quiet: quietWorkspaceIDs(), now: now)
        // rows that move under the pointer take a click meant for another one
        guard !due.isEmpty, !renameController.isRenameInFlight, !pointerIsOverSidebar() else { return }
        for id in due { actions.setWorkspaceExpanded(id, expanded: false, in: store) }
    }

    private func quietWorkspaceIDs() -> Set<UUID> {
        guard isProjectTree, let outline = outlineView else { return [] }
        let shows = rowFilter()
        let shown = [store.currentWorkspaceID, store.shownChat?.workspace, store.soleFocusedWorkspaceID,
                     store.shownFolderID.flatMap { store.folder(withID: $0)?.workspace.id },
                     store.shownAutomationID.flatMap { store.automation(withID: $0)?.workspace.id }]
        return Set((0 ..< outline.numberOfRows).compactMap { row in
            guard let node = outline.item(atRow: row) as? SidebarNode, node.kind == .workspace, outline.isItemExpanded(node),
                  !shown.contains(node.id), let workspace = store.workspaces.first(where: { $0.id == node.id }),
                  !workspace.hasRunningSessions, workspaceBadge(workspace, shows: shows).count == 0,
                  channelIndicators(of: workspace).allSatisfy({ $0.status == .idle }) else { return nil }
            return node.id
        })
    }
}

extension NSView {
    var isUnderPointer: Bool {
        guard let window else { return false }
        return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}
