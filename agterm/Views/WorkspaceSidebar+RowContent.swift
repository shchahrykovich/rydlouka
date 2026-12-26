import agtermCore
import Foundation

/// What the Coordinator compares to see what changed: the shape of the tree and the content of each row.
extension WorkspaceSidebar.Coordinator {
    /// The tree SHAPE: a workspace's id and its ordered session ids. Equal shapes mean no
    /// add/remove/move/reorder, so a content change takes a targeted per-row update. Row TEXT is NOT
    /// here: a cwd-driven `displayName` change must not `reloadData` + re-expand, which jitters labels.
    struct TreeShape: Equatable {
        let workspaceID: UUID
        let sessionIDs: [UUID]
        /// Each session's parent while companions nest, empty otherwise.
        var parentIDs: [UUID?] = []
        /// The channel and folder rows above the sessions, and the folder each session is listed under.
        var placeIDs: [UUID] = []
        var folderIDs: [UUID?] = []
    }

    /// A row's visible content: label, split icon (`hasSplit`, so it stays while hidden), custom icon image, badge and
    /// status. A delta reloads just that row, except a session's label alone, which its live cell takes in place.
    struct RowContent: Equatable {
        var label: String
        var hasSplit = false
        var splitAxis = SplitAxis.leftRight
        let unseen: Int
        /// Whether a workspace's badge counts notifications, which makes it red.
        var notifies = false
        var indicator = AgentIndicator()
        /// Whether the session is flagged (tree-mode filled-icon variant). A change re-badges just this
        /// row via `reloadItem`. Always false for workspace rows.
        var flagged = false
        /// Whether the workspace is in the focus set (the black-weight grid icon). MEMBERSHIP only,
        /// independent of `focusEnabled`, so marking re-renders just that row even while the filter is
        /// off (with it on the shape changes too and the rebuild branch takes over). False for sessions.
        var focusMember = false
        /// The remote row's stream notice, nil while it is up or for a local row.
        var presentationNotice: String?
        /// The row's own tint, so a recolor or a clear reloads just that row.
        var tint: SidebarTint?
        var icon: String?
        var foldedAttention: [CompanionStatus] = []
        var workspaceWeight: SidebarWorkspaceWeight?
        // a text-only relabel leaves the companion accessibility label stale
        var companion = false
        /// info is the shown info line; a change reloads the row and re-asks its height.
        var info: [SessionInfoSpan]?
        /// The folder a workspace row stands for.
        var path: String?
        /// Whether something runs in the row, which its brightness shows.
        var active = false
        /// The symbol of a page or terminal app.
        var symbol: String?
        /// The row's own hover buttons, so a change takes the shown ones away.
        var buttons: [RowButton]?
        var hasRows = false // a workspace's triangle, which an in-place row edit leaves as it was

        func differsOnlyInLabel(from other: RowContent) -> Bool {
            var relabeled = self
            relabeled.label = other.label
            return label != other.label && relabeled == other
        }
    }

    /// The structural shape for the current mode and layout: the workspace rows `workspaceProjection`
    /// yields, or one flat group of the flagged session ids. A change means an add/remove/move/reorder
    /// (or a flag/unflag in flagged mode) and forces a full rebuild. The ordinary tree derives from
    /// `visibleWorkspaces`, so marking a workspace or flipping the focus filter counts as a shape change too.
    func currentShape() -> [TreeShape] {
        guard rendersWorkspaceRows else {
            return [TreeShape(workspaceID: Self.flaggedShapeID, sessionIDs: flatFlaggedSessions.map(\.id))]
        }
        return workspaceProjection.map {
            TreeShape(workspaceID: $0.workspace.id, sessionIDs: $0.sessions.map(\.id),
                      parentIDs: nestsCompanions ? $0.sessions.map(\.parentID) : [],
                      placeIDs: placeIDs(of: $0.workspace), folderIDs: $0.workspace.folders.isEmpty ? [] : $0.sessions.map(\.folderID))
        }
    }

    /// The visible content of every row, for the snapshot a rebuild takes and for the next diff against it.
    func rowContents() -> [(UUID, RowContent)] {
        let (shows, projected) = (rowFilter(), store.projectedSessionIDs)
        return store.workspaces.flatMap { workspace in
            [(workspace.id, rowContent(forWorkspace: workspace, shows: shows))] + placeContents(of: workspace)
                + workspace.sessions.map { ($0.id, rowContent(forSession: $0, workspaceName: workspace.name, projected: projected)) }
        }
    }

    /// The visible content of a workspace row.
    func rowContent(forWorkspace workspace: Workspace, shows: (Session) -> Bool) -> RowContent {
        let badge = workspaceBadge(workspace, shows: shows)
        return RowContent(label: workspace.name, hasSplit: false, splitAxis: .leftRight,
                          unseen: badge.count, notifies: badge.notifies,
                          indicator: foldedIndicator(of: workspace), flagged: false,
                          focusMember: store.focusedWorkspaceIDs.contains(workspace.id), tint: workspace.tint, icon: customIcon(workspace),
                          workspaceWeight: GhosttyApp.shared.sidebarWorkspaceWeight,
                          path: mergedFolder(of: workspace)?.path, active: workspace.hasRunningSessions,
                          buttons: workspace.buttons,
                          hasRows: workspace.sessions.contains(where: shows) || !placeIDs(of: workspace).isEmpty)
    }

    /// The visible content of a session row.  Both callers pass the owning
    /// `workspaceName` in, so the label needs no per-session lookup and the reconcile stays linear.
    func rowContent(forSession session: Session, workspaceName: String, projected: Set<UUID>?) -> RowContent {
        RowContent(label: rowLabel(for: session, workspaceName: workspaceName), hasSplit: session.hasSplit,
                   splitAxis: session.splitAxis,
                   unseen: effectiveUnseen(store.countedUnseen(of: session)),
                   indicator: session.agentIndicator, flagged: session.flagged,
                   focusMember: false, presentationNotice: presentationNotice(for: session), tint: session.tint, icon: customIcon(session),
                   foldedAttention: foldedAttention(forSession: session.id, projected: projected), companion: session.parentID != nil,
                   info: sessionInfo(for: session), active: !session.isStopped,
                   symbol: session.resource?.rule.symbolName(isPage: session.content == .page))
    }
}
