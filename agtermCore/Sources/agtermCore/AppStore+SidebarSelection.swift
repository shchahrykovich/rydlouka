import Foundation

extension AppStore {
    /// Replaces the transient sidebar selection with ids from the current visible sidebar projection.
    public func setSidebarSelection(_ ids: [UUID]) {
        sidebarSelectionRaw = ids
    }

    /// Replaces the transient sidebar selection with a single active row.
    public func replaceSidebarSelection(with sessionID: UUID?) {
        sidebarSelectionRaw = sessionID.map { [$0] } ?? []
    }

    /// Context-menu target resolution for sidebar session commands.
    public func sidebarSelectionTargets(forContextSession clickedID: UUID?) -> [UUID] {
        let selectionIDs = sidebarSelectionIDs
        if let clickedID, selectionIDs.contains(clickedID) { return selectionIDs }
        if let clickedID, visibleSidebarSessionIDs.contains(clickedID) { return [clickedID] }
        if !selectionIDs.isEmpty { return selectionIDs }
        guard let selectedSessionID, visibleSidebarSessionIDs.contains(selectedSessionID) else { return [] }
        return [selectedSessionID]
    }

    /// The selected session ids that are still visible in the current sidebar mode/focus.
    public var sidebarSelectionIDs: [UUID] {
        let requested = Set(sidebarSelectionRaw)
        let normalized = visibleSidebarSessionIDs.filter { requested.contains($0) }
        guard let selectedSessionID else { return [] }
        return normalized.contains(selectedSessionID) ? normalized : []
    }

    /// selectedGroupIDs is the workspaces holding a selected session, the parents of selected companions, and the
    /// folders of both.
    public var selectedGroupIDs: Set<UUID> {
        let selected = Set(sidebarSelectionIDs).union([selectedSessionID].compactMap { $0 })
        let owners = workspaces.filter { $0.sessions.contains { selected.contains($0.id) } }.map(\.id)
        let parents = selected.compactMap { session(withID: $0)?.parentID }
        let folders = (Array(selected) + parents).compactMap { session(withID: $0)?.folderID }
        return Set(parents + folders).union(owners)
    }

    /// leftRevealedGroupIDs is the groups to close once the selection moves: open in the sidebar, saved folded,
    /// holding no selected session. The ordinary tree's sole focused workspace stays open.
    /// Meaningful only while a sidebar reports what it shows.
    public var leftRevealedGroupIDs: Set<UUID> {
        var savedOpen = Set(workspaces.filter(\.isExpanded).map(\.id))
        savedOpen.formUnion(workspaces.flatMap(\.sessions).filter(\.isExpanded).map(\.id))
        savedOpen.formUnion(workspaces.flatMap(\.folders).filter(\.isExpanded).map(\.id))
        var left = sidebarExpandedWorkspaceIDs.union(sidebarExpandedParentIDs).subtracting(savedOpen).subtracting(selectedGroupIDs)
        if showsOrdinaryTree, let focused = soleFocusedWorkspaceID { left.remove(focused) }
        return left
    }

    func pruneSidebarSelection() {
        sidebarSelectionRaw = sidebarSelectionIDs
    }

    /// preservingSelection runs `body`, a change made from another Mac, without moving what the person at this window
    /// is looking at: selected row, sidebar selection, filter, fresh workspace, recency and history come back, and nothing in
    /// between is reported as a selection. A workspace undo or Recent Closed brought back keeps its focus mark, a new
    /// workspace's reveal is dropped, and when `body` removed the selected row its reselection stands and is reported.
    public func preservingSelection<T>(_ body: () async -> T) async -> T {
        let selected = selectedSessionID, sidebar = sidebarSelectionRaw, enabled = focusEnabled
        let focused = focusedWorkspaceIDs, fresh = freshWorkspaceID, recency = sessionRecency, history = navigationHistory
        restoringSelection = true
        let result = await body()
        navigationHistory = history
        pruneHistory(history.entries.filter { session(withID: $0) == nil })
        guard selected.map({ session(withID: $0) != nil }) ?? true else {
            restoringSelection = false
            if selectedSessionID != selected {
                activeSession?.lastSelectedAt = Date()
                emitSessionSelected(previous: selected)
            }
            return result
        }
        let revealed = freshWorkspaceID == fresh ? nil : freshWorkspaceID
        selectedSessionID = selected
        restoringSelection = false
        let live = Set(workspaces.flatMap(\.sessions).map(\.id))
        let liveWorkspaces = Set(workspaces.map(\.id))
        sidebarSelectionRaw = sidebar.filter(live.contains)
        focusedWorkspaceIDs = focused.union(focusedWorkspaceIDs.subtracting([revealed].compactMap { $0 })).intersection(liveWorkspaces)
        focusEnabled = enabled && !focusedWorkspaceIDs.isEmpty
        freshWorkspaceID = fresh.flatMap { liveWorkspaces.contains($0) ? $0 : nil }
        sessionRecency = RecencyStack(limit: recency.limit, items: recency.items.filter(live.contains))
        return result
    }

    private var visibleSidebarSessionIDs: [UUID] {
        navigableSessions.map(\.id)
    }

    /// Follow the outline while shown. When hidden, use saved folds and the ordinary tree's sole-focus reveal.
    /// Flagged layouts never nest companions, even in the flagged tree.
    func foldedSessionIDs() -> Set<UUID> {
        guard rendersWorkspaceRows(flaggedLayout: flaggedLayout) else { return [] }
        let focused = showsOrdinaryTree ? soleFocusedWorkspaceID : nil
        var folded = Set<UUID>()
        for workspace in workspaces {
            let open = sidebarVisible ? sidebarExpandedWorkspaceIDs.contains(workspace.id)
                : workspace.isExpanded || workspace.id == focused
            if !workspace.isRoot && !open {
                folded.formUnion(workspace.sessions.map(\.id))
            } else if sidebarMode == .tree {
                // the sidebar reports a folder that has no row of its own as open
                var expanded = sidebarExpandedParentIDs
                if !sidebarVisible {
                    expanded = Set(workspace.sessions.filter(\.isExpanded).map(\.id))
                    expanded.formUnion(workspace.folders.filter(\.isExpanded).map(\.id))
                    if let merged = workspace.folderOfTheSameName { expanded.insert(merged.id) }
                }
                let rows = showsOrdinaryTree && takesFoldersAndChannels
                for session in workspace.sessions {
                    if let parent = session.parentID, !expanded.contains(parent) { folded.insert(session.id) }
                    let folder = rows ? (session.parentID.flatMap { self.session(withID: $0) } ?? session).folderID : nil
                    if let folder, !expanded.contains(folder) { folded.insert(session.id) }
                }
            }
        }
        return folded
    }

    /// Whether the CURRENT workspace is folded ON SCREEN — what Collapse/Expand Workspace acts on, NOT the
    /// persisted `!isExpanded` the `collapsed` read-back reports. The two diverge constantly here, since a
    /// reveal opens the owner of a newly selected session without persisting and this workspace is by
    /// definition the selection's owner: the persisted flag would call a visibly open row collapsed and spend
    /// the keystroke re-persisting. With no sidebar there are no rows to read.
    public var isCurrentWorkspaceCollapsed: Bool {
        guard let id = currentWorkspaceID else { return false }
        guard sidebarVisible else { return workspaces.first(where: { $0.id == id })?.isExpanded == false }
        return !sidebarExpandedWorkspaceIDs.contains(id)
    }

    /// Marks each workspace expanded iff its id is in `expandedIDs`, one `save()` for the whole diff and no
    /// write when nothing changed. Backs Expand / Collapse Workspaces, which set every workspace at once;
    /// per-row toggles use `setWorkspaceExpanded` instead.
    public func setWorkspacesExpanded(_ expandedIDs: Set<UUID>) {
        var changed = false
        for index in workspaces.indices where !workspaces[index].isRoot {
            let expanded = expandedIDs.contains(workspaces[index].id)
            if workspaces[index].isExpanded != expanded {
                workspaces[index].isExpanded = expanded
                changed = true
            }
        }
        if changed { save() }
    }
}
