import agtermCore
import AppKit

/// How bright the rows of the ordinary tree are: a workspace or folder where nothing runs, a stopped page or app and the
/// channels stand behind the rest, and what waits for the user is at full strength. A workspace with one folder of its name stands for the folder.
extension WorkspaceSidebar.Coordinator {
    var isProjectTree: Bool { store.showsOrdinaryTree }

    /// The folder a workspace row stands for, so the folder has no row of its own.
    func mergedFolder(of workspace: Workspace) -> WorkspaceFolder? {
        guard isProjectTree, channelRows(of: workspace).isEmpty else { return nil }
        return workspace.folderOfTheSameName
    }

    var rowlessFolderIDs: [UUID] { store.workspaces.compactMap { mergedFolder(of: $0)?.id } }

    func mergedFolder(ofRow node: SidebarNode) -> WorkspaceFolder? {
        guard node.kind == .workspace else { return nil }
        return store.workspaces.first { $0.id == node.id }.flatMap(mergedFolder)
    }

    /// The status a folded workspace shows for the sessions and channels it hides; idle while it is open or nothing in it has one.
    func foldedIndicator(of workspace: Workspace) -> AgentIndicator {
        guard isProjectTree, !expandedWorkspaceIDs.contains(workspace.id) else { return AgentIndicator() }
        return (workspace.sessions.filter { !store.snoozeHoldsDelivery($0) }.map(\.agentIndicator) + channelIndicators(of: workspace)).filter { $0.status != .idle }
            .min { $0.status.attentionRank < $1.status.attentionRank } ?? AgentIndicator()
    }

    /// Sets how bright a row's name and image are; everything is at full strength in the flagged view.
    func applyEmphasis(to cell: SidebarCellView, for node: SidebarNode, status: AgentStatus) {
        guard isProjectTree else { return cell.setEmphasis(text: 1, image: 1) }
        let waits = cell.badge.count > 0 || status == .blocked
        let runs = hasRunningSessions(node)
        if node.kind == .session, runs { return cell.setEmphasis(text: waits ? 1 : 0.88, image: 1) }
        let bright = waits || runs || status == .active
        cell.setEmphasis(text: bright ? 1 : 0.6, image: bright ? 1 : 0.55)
    }

    private func hasRunningSessions(_ node: SidebarNode) -> Bool {
        switch node.kind {
        case .workspace: store.workspaces.first { $0.id == node.id }?.hasRunningSessions == true
        case .folder: hasRunningSessions(inFolder: node.id)
        case .session: store.session(withID: node.id)?.isStopped != true
        case .automation: automationNode(node.id)?.activeRun != nil
        case .channel: false
        }
    }

    func hasRunningSessions(inFolder id: UUID) -> Bool {
        store.folder(withID: id)?.workspace.sessions(inFolder: id).contains { !$0.isStopped } == true
    }

    /// Puts the status of what a fold hides on the row itself, without a reload in the middle of the fold.
    func refreshFoldedStatus(of node: SidebarNode) {
        guard let outline = outlineView, let workspace = store.workspaces.first(where: { $0.id == node.id }),
              case let row = outline.row(forItem: node), row >= 0,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else { return }
        let indicator = foldedIndicator(of: workspace)
        cell.statusIcon.apply(indicator)
        applyEmphasis(to: cell, for: node, status: indicator.status)
        cell.setColors(selected: outline.selectedRowIndexes.contains(row))
    }
}
