import agtermCore
import AppKit

/// `WorkspaceSidebar.Coordinator`'s per-row context menu and actions — the double-click rename trigger, the
/// menu builder, and the `@objc` handlers driving the store/`AppActions`. Split from `WorkspaceSidebar.swift`
/// for the swiftlint size limit; selector dispatch from an extension works, so the handlers stay private.
extension WorkspaceSidebar.Coordinator {
    // MARK: - Context menu

    /// handleSingleClick folds a workspace row: the icon at once, the rest of the row after the double-click
    /// interval so a rename double-click never folds it. A workspace without rows ignores both: it has no triangle to
    /// show the fold. `action` never fires during a drag.
    @objc func handleSingleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let node = sender.item(atRow: row) as? SidebarNode else { return }
        foldBack.clickedAt = ProcessInfo.processInfo.systemUptime
        // a click on the already-selected session changes no selection, so it returns from a menu view here
        if node.kind == .session {
            store.setWindowView(.terminal)
            if store.selectedSessionID == node.id, store.startResource(node.id) { actions.focusActiveSession() }
        }
        if node.kind.isPlace {
            guard let event = NSApp.currentEvent, !clickHitsControl(event, in: sender, row: row) else { return }
            return openPlace(node)
        }
        guard node.kind == .workspace else { return }
        if clickHitsWorkspaceIcon(sender, row: row), !node.children.isEmpty {
            cancelRequestedFold(of: node.id)
            toggleExpansion(of: node, in: sender)
            return
        }
        if mergedFolder(ofRow: node) != nil || showsOwnFolder(ofRow: node) {
            guard let event = NSApp.currentEvent, !clickHitsControl(event, in: sender, row: row) else { return }
            return openPlace(node)
        }
        guard !node.children.isEmpty, GhosttyApp.shared.workspaceRowClickExpands else { return }
        if let event = NSApp.currentEvent, clickHitsControl(event, in: sender, row: row) { return }
        requestedFolds[node.id] = !(requestedFolds[node.id] ?? sender.isItemExpanded(node))
        scheduleRequestedFolds(after: NSEvent.doubleClickInterval)
    }

    /// scheduleRequestedFolds applies every requested fold at once, so none moves the row a second click aims at.
    private func scheduleRequestedFolds(after delay: TimeInterval) {
        pendingRowToggle?.cancel()
        let toggle = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let hold = rowsHold
            guard hold == 0 else { return scheduleRequestedFolds(after: hold) }
            pendingRowToggle = nil
            let folds = requestedFolds
            requestedFolds = [:]
            // the setting can be turned off while the click is pending.
            guard let outline = outlineView, GhosttyApp.shared.workspaceRowClickExpands else { return }
            for (id, expand) in folds {
                if let node = nodeCache[id], !node.children.isEmpty { setExpansion(of: node, to: expand, in: outline) }
            }
        }
        pendingRowToggle = toggle
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: toggle)
    }

    /// cancelRequestedFold drops one workspace's pending name click and keeps the others.
    func cancelRequestedFold(of id: UUID) {
        requestedFolds[id] = nil
        guard requestedFolds.isEmpty else { return }
        pendingRowToggle?.cancel()
        pendingRowToggle = nil
    }

    @objc func handleDoubleClick(_ sender: NSOutlineView) {
        let row = sender.clickedRow
        guard row >= 0, let node = sender.item(atRow: row) as? SidebarNode else { return }
        // a double-click outside the icon is a rename: cancel this row's pending single-click toggle.
        cancelRequestedFold(of: node.id)
        // the second click of an icon double-click arrives only here, so it toggles back as the triangle does.
        if node.kind == .workspace, clickHitsWorkspaceIcon(sender, row: row) {
            if !node.children.isEmpty { toggleExpansion(of: node, in: sender) }
            return
        }
        beginMouseRename(of: node)
    }

    /// beginMouseRename edits `node`'s name, ending the focus retries that would take the keyboard from the field;
    /// the first click of a double-click starts one when it selects the row.
    func beginMouseRename(of node: SidebarNode) {
        actions.activeFocusGeneration += 1
        if let session = store.activeSession { actions.supersedePaneFocus(for: session) }
        renameController.beginEditing(node: node)
    }

    /// Whether the click belongs to the row's disclosure triangle or to one of its hover buttons, which handle it themselves.
    private func clickHitsControl(_ event: NSEvent, in outline: NSOutlineView, row: Int) -> Bool {
        if outline.convert(event.locationInWindow, from: nil).x < outline.frameOfOutlineCell(atRow: row).maxX { return true }
        let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView
        return cell?.hoverButtonContains(event.locationInWindow) == true
    }

    private func clickHitsWorkspaceIcon(_ outline: NSOutlineView, row: Int) -> Bool {
        guard let event = NSApp.currentEvent,
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView,
              let icon = cell.imageView, !icon.isHidden else { return false }
        let point = outline.convert(event.locationInWindow, from: nil)
        return icon.convert(icon.bounds, to: outline).contains(point)
    }

    /// setExpansion applies the fold the user asked for when he clicked. A selection move may have opened or
    /// folded the row since, which saves nothing, so an unchanged row still saves.
    private func setExpansion(of node: SidebarNode, to expand: Bool, in outline: NSOutlineView) {
        if outline.isItemExpanded(node) == expand {
            store.setWorkspaceExpanded(node.id, expanded: expand)
        } else {
            toggleExpansion(of: node, in: outline)
        }
    }

    /// Animated to match the disclosure triangle; `.claude/rules/sidebar.md` owns why, why it is not gated on
    /// Reduce Motion, and which sites stay unanimated. The proxy fires didExpand/didCollapse synchronously, so
    /// the persist write-back still runs and the other sites' `suppressExpansionPersist` brackets still hold.
    private func toggleExpansion(of node: SidebarNode, in outline: NSOutlineView) {
        let proxy = outline.animator()
        if outline.isItemExpanded(node) { proxy.collapseItem(node) } else { proxy.expandItem(node) }
    }

    /// Builds the per-row context menu, resolving the clicked row lazily so one menu serves every row.
    func menu(forRow row: Int) -> NSMenu? {
        guard let outline = outlineView, row >= 0, let node = outline.item(atRow: row) as? SidebarNode else { return nil }
        if node.kind.isPlace { return placeMenu(for: node) }
        let menu = NSMenu()
        // explicit enabled state (a remote window's server-blocked items), not responder-chain auto-enabling.
        menu.autoenablesItems = false
        let sessionTargets = node.kind == .session ? store.sidebarSelectionTargets(forContextSession: node.id) : []
        let sessionCount = sessionTargets.count
        // a remote window's rows change only on its server, which cannot be asked while the window is not connected
        let serverBlocked = store.serverActionsBlocked

        if node.kind == .session { addStatusItems(to: menu, for: sessionTargets) }

        if node.kind == .workspace || sessionCount <= 1 {
            let rename = NSMenuItem(title: "Rename", action: #selector(menuRename(_:)), keyEquivalent: "")
            rename.target = self
            rename.representedObject = node
            rename.isEnabled = !serverBlocked
            menu.addItem(rename)
        }

        if node.kind == .workspace || sessionCount == 1 {
            let copyName = NSMenuItem(title: "Copy Name", action: #selector(menuCopyName(_:)), keyEquivalent: "")
            copyName.target = self
            copyName.representedObject = node
            menu.addItem(copyName)
        }

        switch node.kind {
        case .channel, .folder, .automation:
            break
        case .session:
            // "Duplicate Session" opens a fresh shell in this session's directory, right after it.
            // Single-selection only and next to Rename, mirroring Finder; the title matches the New
            // Session / Close Session naming on this menu.
            if sessionCount == 1 {
                let duplicate = NSMenuItem(title: "Duplicate Session", action: #selector(menuDuplicate(_:)), keyEquivalent: "")
                duplicate.target = self
                duplicate.representedObject = node
                duplicate.isEnabled = !serverBlocked
                menu.addItem(duplicate)
            }
            if sessionCount == 1 {
                menu.addItem(.separator())
                if let session = store.session(withID: node.id) { resourceItems(for: session).forEach(menu.addItem) }
                let companion = NSMenuItem(title: "New Companion", action: #selector(menuNewCompanion(_:)), keyEquivalent: "")
                companion.target = self
                companion.representedObject = node
                companion.isEnabled = !serverBlocked
                menu.addItem(companion)
                if store.session(withID: node.id)?.content == .terminal {
                    let copy = NSMenuItem(title: "Duplicate as Companion", action: #selector(menuDuplicateCompanion(_:)),
                                          keyEquivalent: "")
                    copy.target = self
                    copy.representedObject = node
                    copy.isEnabled = !serverBlocked
                    menu.addItem(copy)
                }
                if let session = store.session(withID: node.id), session.parentID == nil {
                    let convert = NSMenuItem(title: "Convert to Companion", action: #selector(menuConvertCompanion(_:)),
                                             keyEquivalent: "")
                    convert.target = self
                    convert.representedObject = node
                    // a server window's row is converted by its server, a row attached from another host by its origin
                    convert.isEnabled = !store.isRemoteWindow || !serverBlocked
                    menu.addItem(convert)
                }
                menu.addItem(.separator())
            }
            // an owner predating top-level sessions has no root to move into
            let ownerLacksRoot = store.isRemoteWindow && store.rootWorkspace == nil
                && sessionTargets.contains { store.session(withID: $0)?.parentID == nil }
            let targets = store.displayWorkspaces.filter { workspace in
                sessionTargets.contains { ownerWorkspaceID(ofSession: $0) != workspace.id }
                    && store.canMoveSessions(sessionTargets, toWorkspace: workspace.id)
            }
            let companionID = sessionCount == 1 ? sessionTargets.first : nil
            let promotions = companionID.flatMap(companionPromotionMenu(for:))
            let parents = companionID.flatMap(companionParentMenu(for:))
            if promotions != nil || parents != nil {
                for (title, submenu) in [("Move to", promotions), ("Move Under", parents)] {
                    guard let submenu else { continue }
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.submenu = submenu
                    item.isEnabled = !serverBlocked
                    menu.addItem(item)
                }
            } else if !targets.isEmpty || ownerLacksRoot || store.workspaces.contains(where: { !$0.folders.isEmpty }) {
                let moveTo = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                if ownerLacksRoot {
                    let unavailable = NSMenuItem(title: ControlWorkspaceNode.rootLabel, action: nil, keyEquivalent: "")
                    unavailable.isEnabled = false
                    submenu.addItem(unavailable)
                }
                for workspace in store.displayWorkspaces {
                    let isTarget = targets.contains { $0.id == workspace.id }
                    guard isTarget || !workspace.folders.isEmpty else { continue }
                    let item = NSMenuItem(title: workspace.label, action: #selector(menuMove(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = SessionBatchRequest(sessionIDs: sessionTargets, targetID: workspace.id)
                    item.isEnabled = isTarget || workspace.sessions.contains { sessionTargets.contains($0.id) && workspace.folder(of: $0) != nil }
                    submenu.addItem(item)
                    folderItems(of: workspace, moving: sessionTargets).forEach(submenu.addItem)
                }
                moveTo.submenu = submenu
                moveTo.isEnabled = !serverBlocked
                menu.addItem(moveTo)
            }
            if let root = store.rootWorkspace, ownerWorkspaceID(ofSession: node.id) == root.id {
                addRootFocusItems(to: menu, root: root.id)
            }
            // "Flag"/"Unflag" toggles flagged working-set membership; the label reflects the current state.
            let allFlagged = !sessionTargets.isEmpty && sessionTargets.allSatisfy { store.session(withID: $0)?.flagged == true }
            let flagTitle: String
            if sessionCount == 1 {
                flagTitle = allFlagged ? "Unflag" : "Flag"
            } else {
                flagTitle = allFlagged ? "Unflag Sessions" : "Flag Sessions"
            }
            let flag = NSMenuItem(title: flagTitle, action: #selector(menuToggleFlag(_:)), keyEquivalent: "")
            flag.target = self
            flag.representedObject = SessionBatchRequest(sessionIDs: sessionTargets)
            flag.isEnabled = !store.marksBlocked
            menu.addItem(flag)
            menu.addItem(snoozeMenuItem(forSessions: sessionTargets))
            let tint = tintMenuItem(forSessions: sessionTargets)
            tint.isEnabled = !store.marksBlocked
            menu.addItem(tint)
            let icon = iconMenuItem(forSessions: sessionTargets)
            icon.isEnabled = !store.marksBlocked
            menu.addItem(icon)
            if sessionCount == 1 {
                let reveal = NSMenuItem(title: "Reveal in Finder", action: #selector(menuRevealInFinder(_:)), keyEquivalent: "")
                reveal.target = self
                reveal.representedObject = node
                reveal.isEnabled = actions.canRevealSessionInFinder(node.id, in: store)
                menu.addItem(reveal)
                if store.session(withID: node.id)?.remotePresentation != nil {
                    let retry = NSMenuItem(title: "Retry Connection", action: #selector(menuRetryConnection(_:)), keyEquivalent: "")
                    retry.target = self
                    retry.representedObject = node
                    retry.isEnabled = actions.canRetryConnection(node.id)
                    menu.addItem(retry)
                }
            }
            menu.addItem(closeItem(for: sessionTargets))
        case .workspace:
            let newSession = NSMenuItem(title: "New Session", action: #selector(menuNewSession(_:)), keyEquivalent: "")
            newSession.target = self
            newSession.representedObject = node
            newSession.isEnabled = !serverBlocked
            menu.addItem(newSession)
            let openSession = NSMenuItem(title: "Open Directory…", action: #selector(menuOpenSession(_:)), keyEquivalent: "")
            openSession.target = self
            openSession.representedObject = node
            openSession.isEnabled = !store.isRemoteWindow
            menu.addItem(openSession)
            let addFolder = NSMenuItem(title: "Add Folder…", action: #selector(menuAddFolder(_:)), keyEquivalent: "")
            addFolder.target = self
            addFolder.representedObject = node
            addFolder.isEnabled = store.takesFoldersAndChannels
            menu.addItem(addFolder)
            menu.addItem(workspaceFolderItem(for: node))
            addResourceItems(toWorkspace: node.id).forEach(menu.addItem)
            menu.addItem(addAutomationItem(toWorkspace: node.id))
            // the one per-row fold that survives a hidden chevron with row click turned off.
            if !node.children.isEmpty {
                let expanded = outline.isItemExpanded(node)
                let fold = NSMenuItem(title: expanded ? "Collapse Workspace" : "Expand Workspace",
                                      action: expanded ? #selector(menuCollapseWorkspace(_:)) : #selector(menuExpandWorkspace(_:)),
                                      keyEquivalent: "")
                fold.target = self
                fold.representedObject = node
                menu.addItem(fold)
            }
            if mergedFolder(ofRow: node) != nil {
                let github = isOnGitHub(node) ? [("Open on GitHub", #selector(menuOpenFolderOnGitHub(_:)))] : []
                for (title, action) in [("Reveal in Finder", #selector(menuRevealFolder(_:))),
                                        ("Open in \(FolderOpener.chosenName)", #selector(menuOpenFolder(_:)))]
                    + github + [("Remove Folder", #selector(menuRemoveFolder(_:)))] {
                    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                    item.target = self
                    item.representedObject = node
                    menu.addItem(item)
                }
            }
            // the focus items are their own group: they filter what the tree shows, unlike the create items
            // above and the destructive one below.
            menu.addItem(.separator())
            // "Focus"/"Unfocus" REPLACES the marked set with this workspace (or clears it when this is
            // already the only marked one, with the filter on); the label reflects the current state.
            let focused = store.isSoleFocus(node.id) // the same predicate the item's action toggles on
            let focus = NSMenuItem(title: focused ? "Unfocus" : "Focus", action: #selector(menuFocusWorkspace(_:)), keyEquivalent: "")
            focus.target = self
            focus.representedObject = node
            menu.addItem(focus)
            // "Add to Focus"/"Remove from Focus" toggles THIS workspace's membership, leaving the other
            // marked workspaces alone — how a multi-workspace working set is built up row by row.
            let member = store.focusedWorkspaceIDs.contains(node.id)
            let membership = NSMenuItem(title: member ? "Remove from Focus" : "Add to Focus",
                                        action: #selector(menuToggleFocusMembership(_:)), keyEquivalent: "")
            membership.target = self
            membership.representedObject = node
            menu.addItem(membership)
            menu.addItem(.separator())
            // targets every session of the workspace, including the ones the flagged tree layout hides.
            let flagAll = NSMenuItem(title: store.workspaceAllFlagged(node.id) ? "Unflag All Sessions" : "Flag All Sessions",
                                     action: #selector(menuToggleWorkspaceFlag(_:)), keyEquivalent: "")
            flagAll.target = self
            flagAll.representedObject = node
            flagAll.isEnabled = store.workspaceHasSessions(node.id) && !store.marksBlocked
            menu.addItem(flagAll)
            let workspaceTint = tintMenuItem(forWorkspace: node.id)
            workspaceTint.isEnabled = !store.marksBlocked
            menu.addItem(workspaceTint)
            let workspaceIcon = iconMenuItem(forWorkspace: node.id)
            workspaceIcon.isEnabled = !store.marksBlocked
            menu.addItem(workspaceIcon)
            menu.addItem(.separator())
            let delete = NSMenuItem(title: "Delete Workspace", action: #selector(menuDeleteWorkspace(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = node
            delete.isEnabled = store.canCloseWorkspace
            menu.addItem(delete)
        }
        return menu
    }

    private func ownerWorkspaceID(ofSession id: UUID) -> UUID? {
        store.workspaces.first(where: { ws in ws.sessions.contains(where: { $0.id == id }) })?.id
    }

    /// Wraps session batch commands so menu items can carry both the selected ids and a target workspace.
    private final class SessionBatchRequest {
        let sessionIDs: [UUID]
        let targetID: UUID?
        init(sessionIDs: [UUID], targetID: UUID? = nil) {
            self.sessionIDs = sessionIDs
            self.targetID = targetID
        }
    }

    @objc private func menuCollapseWorkspace(_ sender: NSMenuItem) { setExpansion(from: sender, to: false) }

    @objc private func menuExpandWorkspace(_ sender: NSMenuItem) { setExpansion(from: sender, to: true) }

    private func setExpansion(from sender: NSMenuItem, to expand: Bool) {
        guard let node = sender.representedObject as? SidebarNode, let outline = outlineView,
              outline.row(forItem: node) >= 0 else { return }
        setExpansion(of: node, to: expand, in: outline)
    }

    @objc func menuRename(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        beginMouseRename(of: node)
    }

    /// Copies the clicked row's name — `Session.displayName`, or the workspace's, channel's or folder's — to the general
    /// pasteboard.
    @objc func menuCopyName(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        let name = switch node.kind {
        case .session: store.session(withID: node.id)?.displayName
        case .workspace: store.workspaceName(node.id)
        case .channel: actions.chats?.channel(withID: node.id)?.name
        case .folder: store.folder(withID: node.id)?.folder.name
        case .automation: store.automation(withID: node.id)?.link.job
        }
        // a row gone between the right-click and the choice, or a blank workspace name: leave the
        // pasteboard as the user had it rather than clearing it to write nothing.
        guard let name else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    @objc private func menuMove(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest, let targetID = request.targetID else { return }
        if store.remoteActions != nil {
            let ids = request.sessionIDs
            let operation: RemoteOperation = ids.count == 1 ? .moveSession(ids[0], to: .workspace(targetID))
                : .moveSessions(ids, to: .workspace(targetID))
            actions.performRemote(operation, in: store)
            return
        }
        store.moveSessions(request.sessionIDs, outOfFoldersTo: targetID)
    }

    private func folderItems(of workspace: Workspace, moving ids: [UUID]) -> [NSMenuItem] {
        workspace.folders.map { folder in
            let item = NSMenuItem(title: folder.name, action: #selector(menuMoveToFolder(_:)), keyEquivalent: "")
            item.target = self
            item.indentationLevel = 1
            item.representedObject = SessionBatchRequest(sessionIDs: ids, targetID: folder.id)
            item.isEnabled = store.canMoveSessions(ids, toFolder: folder.id) && !ids.allSatisfy { store.folder(ofSession: $0)?.id == folder.id }
            return item
        }
    }

    @objc private func menuMoveToFolder(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest, let folder = request.targetID else { return }
        store.moveSessions(request.sessionIDs, toFolder: folder)
    }

    private func companionPromotionMenu(for id: UUID) -> NSMenu? {
        guard store.session(withID: id)?.parentID != nil else { return nil }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        // an owner predating top-level sessions has no root to promote into
        if store.isRemoteWindow, store.rootWorkspace == nil {
            let unavailable = NSMenuItem(title: ControlWorkspaceNode.rootLabel, action: nil, keyEquivalent: "")
            unavailable.isEnabled = false
            submenu.addItem(unavailable)
        }
        for workspace in store.displayWorkspaces {
            guard case .success = store.canPromoteCompanion(id, to: .workspace(workspace.id, slot: nil)) else { continue }
            let item = NSMenuItem(title: workspace.label, action: #selector(menuPromoteCompanion(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SessionBatchRequest(sessionIDs: [id], targetID: workspace.id)
            submenu.addItem(item)
        }
        return submenu.items.isEmpty ? nil : submenu
    }

    private func companionParentMenu(for id: UUID) -> NSMenu? {
        guard let parentID = store.session(withID: id)?.parentID else { return nil }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for workspace in store.displayWorkspaces {
            let parents = workspace.sessions.filter { candidate in
                guard candidate.parentID == nil, candidate.id != parentID, !store.isSnoozed(candidate) else { return false }
                if case .success = store.canMoveCompanion(id, under: candidate.id) { return true }
                return false
            }
            guard !parents.isEmpty else { continue }
            submenu.addItem(.sectionHeader(title: workspace.label))
            for parent in parents {
                let item = NSMenuItem(title: parent.displayName, action: #selector(menuMoveCompanion(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = SessionBatchRequest(sessionIDs: [id], targetID: parent.id)
                submenu.addItem(item)
            }
        }
        return submenu.items.isEmpty ? nil : submenu
    }

    @objc private func menuMoveCompanion(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest, let id = request.sessionIDs.first,
              let parentID = request.targetID else { return }
        actions.moveCompanion(id, under: parentID, at: nil, in: store)
    }

    @objc private func menuPromoteCompanion(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest, let id = request.sessionIDs.first,
              let workspace = request.targetID else { return }
        actions.promoteCompanion(id, to: .workspace(workspace, slot: nil), in: store)
    }

    /// "Clear Status" sits first for a session row with a status, the `agtermctl session status idle` effect;
    /// "Mark for Attention" is its idle-row counterpart, `session status completed` on the idle targets.
    private func addStatusItems(to menu: NSMenu, for sessionTargets: [UUID]) {
        let statuses = sessionTargets.compactMap { store.session(withID: $0)?.agentIndicator.status }
        if statuses.contains(where: { $0 != .idle }) {
            let clearStatus = NSMenuItem(title: sessionTargets.count == 1 ? "Clear Status" : "Clear Statuses",
                                         action: #selector(menuClearStatus(_:)), keyEquivalent: "")
            clearStatus.target = self
            clearStatus.representedObject = SessionBatchRequest(sessionIDs: sessionTargets)
            menu.addItem(clearStatus)
        }
        if statuses.contains(.idle) {
            let mark = NSMenuItem(title: "Mark for Attention", action: #selector(menuMarkForAttention(_:)),
                                  keyEquivalent: "")
            mark.target = self
            mark.representedObject = SessionBatchRequest(sessionIDs: sessionTargets)
            menu.addItem(mark)
        }
        if !statuses.isEmpty { menu.addItem(.separator()) }
    }

    /// Removes rows that are only pages and terminal apps of the workspace; a close among other sessions stops them.
    private func closeItem(for ids: [UUID]) -> NSMenuItem {
        let sessions = ids.compactMap { store.session(withID: $0) }
        let title = if !sessions.isEmpty, sessions.allSatisfy({ $0.resource != nil }) {
            sessions.count > 1 ? "Remove \(sessions.count) Items" : sessions[0].content == .page ? "Remove Web Page" : "Remove Terminal App"
        } else {
            ids.count == 1 ? "Close Session" : "Close \(ids.count) Sessions"
        }
        let close = NSMenuItem(title: title, action: #selector(menuClose(_:)), keyEquivalent: "")
        close.target = self
        close.representedObject = SessionBatchRequest(sessionIDs: ids)
        return close
    }

    @objc private func menuClose(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest else { return }
        // pass THIS sidebar's window-local store — a background window's Close must target its own
        // session, not the frontmost window's (which `AppActions.store` would resolve to).
        let onlyResources = request.sessionIDs.allSatisfy { store.session(withID: $0)?.resource != nil }
        actions.closeSessions(request.sessionIDs, removing: onlyResources, in: store)
    }

    @objc private func menuClearStatus(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest else { return }
        store.clearStatuses(request.sessionIDs)
    }

    @objc private func menuMarkForAttention(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest else { return }
        store.markForAttention(request.sessionIDs)
    }

    /// snoozeMenuItem is the Snooze submenu for the menu's session targets, one return time for all of them.
    private func snoozeMenuItem(forSessions ids: [UUID]) -> NSMenuItem {
        let item = NSMenuItem(title: ids.count == 1 ? "Snooze" : "Snooze \(ids.count) Sessions", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for preset in SessionSnooze.presets {
            submenu.addItem(SnoozeMenuTarget.item(SessionSnooze.presetTitle(preset.name)) { [weak self] in
                guard let self else { return }
                actions.snoozeSessions(ids, preset: preset.name, in: store)
            })
        }
        item.submenu = submenu
        return item
    }

    @objc private func menuToggleFlag(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? SessionBatchRequest else { return }
        actions.toggleFlags(request.sessionIDs, in: store)
    }

    @objc private func menuToggleWorkspaceFlag(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        if actions.sendWorkspaceFlag(!store.workspaceAllFlagged(node.id), to: node.id, in: store) { return }
        store.applyWorkspaceFlag(.toggle, to: node.id)
    }

    @objc private func menuDuplicate(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        // this sidebar's window-local store, like Close/Flag — a background window acts on its own row.
        actions.duplicateSession(node.id, in: store)
    }

    @objc private func menuDuplicateCompanion(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.duplicateAsCompanion(node.id, in: store)
    }

    @objc private func menuConvertCompanion(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.convertToCompanion(node.id, in: store)
    }

    @objc private func menuNewCompanion(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.newCompanion(node.id, in: store)
    }

    @objc private func menuRevealInFinder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.revealSessionInFinder(node.id, in: store)
    }

    @objc private func menuRetryConnection(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.retryConnection(node.id)
    }

    @objc private func menuNewSession(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        addSession(fromRow: node)
    }

    /// A workspace row that stands for its folder starts the session there, as the folder's row does.
    func addSession(fromRow node: SidebarNode) {
        if let folder = mergedFolder(ofRow: node) { addSession(inFolder: folder.id) } else { addNewSession(toWorkspace: node.id) }
    }

    @objc private func menuDeleteWorkspace(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        // this sidebar's window-local store, like Close/Flag/Duplicate/Focus: the enabled state came from
        // `store.canRemoveWorkspace`, and the frontmost store would not find the id — a silent no-op.
        actions.deleteWorkspace(node.id, in: store)
    }

    @objc private func menuFocusWorkspace(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        // this sidebar's window-local store, like Close/Flag/Duplicate: the "Focus"/"Unfocus" label was
        // computed from it, and the frontmost store would read one window and write another.
        actions.focusWorkspace(node.id, in: store)
    }

    /// Direction is derived from the same store the item's label was built from — and applied to that
    /// store — so the action always matches what the row's menu reads, in a background window too.
    @objc private func menuToggleFocusMembership(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        actions.setFocusMembership(node.id, member: !store.focusedWorkspaceIDs.contains(node.id), in: store)
    }

    private func addRootFocusItems(to menu: NSMenu, root: UUID) {
        menu.addItem(.separator())
        let label = ControlWorkspaceNode.rootLabel
        let focus = NSMenuItem(title: store.isSoleFocus(root) ? "Unfocus \(label)" : "Focus \(label)",
                               action: #selector(menuFocusRoot(_:)), keyEquivalent: "")
        focus.target = self
        menu.addItem(focus)
        let member = store.focusedWorkspaceIDs.contains(root)
        let membership = NSMenuItem(title: member ? "Remove \(label) from Focus" : "Add \(label) to Focus",
                                    action: #selector(menuToggleRootFocusMembership(_:)), keyEquivalent: "")
        membership.target = self
        menu.addItem(membership)
        menu.addItem(.separator())
    }

    @objc private func menuFocusRoot(_: NSMenuItem) {
        guard let root = store.rootWorkspace?.id else { return }
        actions.focusWorkspace(root, in: store)
    }

    @objc private func menuToggleRootFocusMembership(_: NSMenuItem) {
        guard let root = store.rootWorkspace?.id else { return }
        actions.setFocusMembership(root, member: !store.focusedWorkspaceIDs.contains(root), in: store)
    }

    /// "Open Directory…": pick a folder and add a session rooted there.
    @objc private func menuOpenSession(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        openDirectoryAndAddSession(toWorkspace: node.id)
    }

    /// addNewSession shares the directory and placement settings of `AppActions.newSession()`
    /// with the workspace row's New Session and "+".
    private func addNewSession(toWorkspace workspaceID: UUID) {
        if store.remoteActions != nil { return actions.newRemoteSession(inWorkspace: workspaceID, of: store) }
        addSession(toWorkspace: workspaceID, cwd: actions.resolvedNewSessionCwd(in: workspaceID, store: store),
                   at: actions.resolvedNewSessionIndex(in: workspaceID, store: store))
    }

    /// Adds a session to `workspaceID` at `cwd` and selects it; a nil `index` appends.
    private func addSession(toWorkspace workspaceID: UUID, cwd: String, at index: Int? = nil) {
        if let session = store.addSession(toWorkspace: workspaceID, cwd: cwd, at: index) {
            // creating + selecting from the sidebar context menu is a user-initiated selection on THIS
            // window's store: note activity so it buys the full idle grace before auto-follow pulls away.
            store.noteUserActivity()
            store.selectSession(session.id)
            actions.focusActiveSession()
        }
    }

    private func openDirectoryAndAddSession(toWorkspace workspaceID: UUID) {
        guard !store.isRemoteWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = DirectoryPanelDefaults.url(paths: store.activeSession?.focusedCwd)
        panel.prompt = "Open"
        panel.message = "Choose a directory for the new session"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addSession(toWorkspace: workspaceID, cwd: url.path)
    }
}
