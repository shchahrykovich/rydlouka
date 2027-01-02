import agtermCore
import AppKit

/// The places of a workspace: its channels and folders, listed above its other sessions in the ordinary tree only.
/// A click opens one in the terminal area, and the row stays highlighted while it is shown.
extension WorkspaceSidebar.Coordinator {
    // MARK: - Rows

    private func channels(of workspace: Workspace) -> [ChatChannel] {
        guard store.showsOrdinaryTree, store.takesFoldersAndChannels else { return [] }
        return actions.chats?.channels(of: workspace.id) ?? []
    }

    private func folders(of workspace: Workspace) -> [WorkspaceFolder] {
        store.showsOrdinaryTree ? workspace.folders : []
    }

    /// Whether a click on the workspace's row shows the folder of the workspace itself: it lists several folders and has one of its own.
    func showsOwnFolder(ofRow node: SidebarNode) -> Bool {
        guard node.kind == .workspace, let workspace = store.workspaces.first(where: { $0.id == node.id }) else { return false }
        return folders(of: workspace).count > 1 && actions.workspaceDirectoryPath(of: node.id, store: store) != nil
    }

    func channelRows(of workspace: Workspace) -> [UUID] {
        let unnamed = unnamedChannel.flatMap { $0.workspace == workspace.id ? $0.id : nil }
        return channels(of: workspace).map(\.id) + [unnamed].compactMap(\.self)
    }

    func placeIDs(of workspace: Workspace) -> [UUID] {
        (mergedFolder(of: workspace) == nil ? channelRows(of: workspace) + folders(of: workspace).map(\.id) : [])
            + automationRows(of: workspace).map(\.id)
    }

    func childNodes(of workspace: Workspace, sessions: [Session]) -> [SidebarNode] {
        let automations = automationRows(of: workspace).map { node(for: $0.id, kind: .automation) }
        guard mergedFolder(of: workspace) == nil else { return automations + sessionNodes(for: sessions) }
        let channels = channelRows(of: workspace).map { node(for: $0, kind: .channel) }
        let folders = folders(of: workspace).map { node(for: $0.id, kind: .folder) }
        folders.forEach { $0.children = [] }
        var loose: [SidebarNode] = []
        for row in sessionNodes(for: sessions) {
            let folder = store.session(withID: row.id).flatMap(workspace.folder(of:))
            if let holder = folders.first(where: { $0.id == folder?.id }) { holder.children.append(row) } else { loose.append(row) }
        }
        return channels + folders + automations + loose
    }

    func unreadInChannels(of workspace: Workspace) -> Int {
        channels(of: workspace).reduce(0) { $0 + (actions.chats?.unread[$1.number] ?? 0) }
    }

    func channelIndicators(of workspace: Workspace) -> [AgentIndicator] { channels(of: workspace).map { indicator(of: $0) } }

    private func indicator(of channel: ChatChannel?) -> AgentIndicator {
        AgentIndicator(status: channel.flatMap { actions.chatCenter?.status(of: $0.number) } ?? .idle)
    }

    func placeContents(of workspace: Workspace) -> [(UUID, RowContent)] {
        channels(of: workspace).map { ($0.id, RowContent(label: $0.name, unseen: actions.chats?.unread[$0.number] ?? 0, indicator: indicator(of: $0))) }
            + folders(of: workspace).map {
                ($0.id, RowContent(label: $0.name, unseen: hiddenUnseen(inFolder: $0.id), foldedAttention: foldedAttention(forFolder: $0.id),
                                   active: hasRunningSessions(inFolder: $0.id), buttons: $0.buttons))
            }
            + automationContents(of: workspace)
    }

    /// The channel or folder row of what the window shows; the common chat has its row in the sidebar menu.
    var shownPlaceID: UUID? {
        if let folder = store.shownFolderID {
            return store.folder(withID: folder).flatMap { mergedFolder(of: $0.workspace) == nil ? nil : $0.workspace.id } ?? folder
        }
        if let automation = store.shownAutomationID { return automation }
        guard let chat = store.shownChat, chat.workspace != nil else { return nil }
        return actions.chats?.channel(chat.number)?.id
    }

    func place(of node: SidebarNode) -> Workspace? {
        switch node.kind {
        case .workspace, .session: nil
        case .folder: store.folder(withID: node.id)?.workspace
        case .automation: store.automation(withID: node.id)?.workspace
        case .channel:
            store.workspaces.first { $0.id == actions.chats?.channel(withID: node.id)?.workspace }
        }
    }

    // a folded folder shows what it hides, as a folded parent does, less what a snooze holds
    private func hiddenSessions(inFolder id: UUID) -> [Session] {
        guard !expandedParentIDs.contains(id), let workspace = store.folder(withID: id)?.workspace else { return [] }
        let top = workspace.sessions(inFolder: id)
        return (top + top.flatMap { store.companions(of: $0.id) }).filter { !store.snoozeHoldsDelivery($0) }
    }

    func foldedAttention(forFolder id: UUID) -> [CompanionStatus] {
        hiddenSessions(inFolder: id).filter { $0.agentIndicator.status != .idle }
            .sorted { $0.agentIndicator.status.attentionRank < $1.agentIndicator.status.attentionRank }
            .map { CompanionStatus(name: $0.displayName, indicator: $0.agentIndicator) }
    }

    private func hiddenUnseen(inFolder id: UUID) -> Int {
        effectiveUnseen(hiddenSessions(inFolder: id).reduce(0) { $0 + $1.unseenCount })
    }

    /// Fills the cell of a channel or folder row; returns its unread count.
    func configurePlace(_ cell: SidebarCellView, for node: SidebarNode) -> Int {
        cell.setProgress(nil)
        cell.tint = nil
        let size = GhosttyApp.shared.sidebarFontSize
        if node.kind == .folder {
            cell.statusIcon.apply(AgentIndicator())
            let folder = store.folder(withID: node.id)?.folder
            cell.textField?.stringValue = folder?.name ?? ""
            cell.textField?.font = .systemFont(ofSize: size)
            cell.imageView?.image = folderIcon
            cell.path = folder?.path
            cell.setCompanionMarker(foldedAttention(forFolder: node.id), title: "sessions")
            return hiddenUnseen(inFolder: node.id)
        }
        let channel = actions.chats?.channel(withID: node.id)
        let unread = channel.flatMap { actions.chats?.unread[$0.number] } ?? 0
        cell.statusIcon.apply(indicator(of: channel))
        cell.textField?.stringValue = channel?.name ?? ""
        cell.textField?.font = .systemFont(ofSize: size, weight: unread > 0 ? .semibold : .regular)
        cell.imageView?.image = channelIcon
        return unread
    }

    // MARK: - Opening

    func openPlace(_ node: SidebarNode) {
        store.noteUserActivity()
        place(of: node).map { inactiveFold.restart($0.id) }
        if node.kind == .automation {
            store.showAutomation(node.id)
        } else if let folder = mergedFolder(ofRow: node)?.id ?? (node.kind == .folder ? node.id : nil) {
            store.showFolder(folder)
        } else if showsOwnFolder(ofRow: node) {
            actions.showWorkspaceDirectory(of: node.id, store: store)
        } else if let channel = actions.chats?.channel(withID: node.id) {
            store.showChat(ShownChat(number: channel.number, workspace: channel.workspace))
        }
    }

    // MARK: - A new channel

    /// The first channel is made at once; the next ones get a name in a row of their own.
    func newChannel(in workspaceID: UUID) {
        guard store.takesFoldersAndChannels, let chats = actions.chats, !renameController.isRenameInFlight else { return }
        if chats.channels(of: workspaceID).isEmpty { return saveChannel(nil, in: workspaceID) }
        guard let outline = outlineView, let workspace = workspaceNode(forID: workspaceID) else { return }
        let suppressed = suppressExpansionPersist
        suppressExpansionPersist = true
        outline.expandItem(workspace)
        suppressExpansionPersist = suppressed
        let id = UUID()
        unnamedChannel = (id, workspaceID)
        reconcile()
        guard let node = nodeCache[id] else { return unnamedChannel = nil }
        outline.scrollRowToVisible(outline.row(forItem: node))
        renameController.beginEditing(node: node)
    }

    /// The name typed in a channel's row: a new channel's, or the new name of one that is there.
    func nameChannel(_ id: UUID, _ name: String) {
        guard ChatChannel.normalized(name) != nil else { return }
        if let unnamedChannel, unnamedChannel.id == id { return saveChannel(name, in: unnamedChannel.workspace) }
        guard let channel = actions.chats?.channel(withID: id) else { return }
        do { try actions.chats?.rename(channel.number, to: name) } catch { actions.showChatFailure(error, in: outlineView?.window) }
    }

    private func saveChannel(_ name: String?, in workspaceID: UUID) {
        do {
            guard let channel = try actions.chats?.create(name, in: workspaceID) else { return }
            store.noteUserActivity()
            store.showChat(ShownChat(number: channel.number, workspace: workspaceID))
        } catch {
            actions.showChatFailure(error, in: outlineView?.window)
        }
    }

    // MARK: - Folders

    @objc func menuAddFolder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        pickFolder(forWorkspace: node.id)
    }

    /// "Add Folder…": pick a folder, list it in the workspace and show what it holds.
    func pickFolder(forWorkspace id: UUID) {
        guard store.takesFoldersAndChannels, let path = chooseFolder(store) else { return }
        addFolder(path, toWorkspace: id)
    }

    /// "Workspace Folder": the folder of the workspace itself, with the one in use on its first line.
    func workspaceFolderItem(for node: SidebarNode) -> NSMenuItem {
        let item = NSMenuItem(title: "Workspace Folder", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        let path = actions.workspaceDirectoryPath(of: node.id, store: store)
        let shown = NSMenuItem(title: path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None", action: nil, keyEquivalent: "")
        shown.isEnabled = false
        let choose = NSMenuItem(title: "Choose…", action: #selector(menuChooseWorkspaceFolder(_:)), keyEquivalent: "")
        let clear = NSMenuItem(title: "Use the Folder from Settings", action: #selector(menuClearWorkspaceFolder(_:)), keyEquivalent: "")
        for entry in [choose, clear] {
            entry.target = self
            entry.representedObject = node
        }
        clear.isEnabled = store.workspaces.first { $0.id == node.id }?.directory != nil
        [shown, .separator(), choose, clear].forEach(menu.addItem)
        item.submenu = menu
        item.isEnabled = store.takesFoldersAndChannels
        return item
    }

    @objc private func menuChooseWorkspaceFolder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = DirectoryPanelDefaults.url(paths: actions.workspaceDirectoryPath(of: node.id, store: store), store.activeSession?.focusedCwd)
        panel.prompt = "Choose"
        panel.message = "Choose the folder of this workspace"
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        if case .failure = store.setDirectory(path, ofWorkspace: node.id) { NSSound.beep() }
    }

    @objc private func menuClearWorkspaceFolder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode else { return }
        store.setDirectory(nil, ofWorkspace: node.id)
    }

    static func folderFromPanel(_ store: AppStore) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = DirectoryPanelDefaults.url(paths: store.activeSession?.focusedCwd)
        panel.prompt = "Add"
        panel.message = "Choose a folder for this workspace"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    func addFolder(_ path: String, toWorkspace workspaceID: UUID) {
        let before = store.workspaces.first { $0.id == workspaceID }?.folders ?? []
        guard case .success(let folder) = store.addFolder(path, toWorkspace: workspaceID) else { return NSSound.beep() }
        store.noteUserActivity()
        store.showFolder(folder.id)
        if before.contains(where: { $0.id == folder.id }) { showAlreadyAdded(folder) }
    }

    private func showAlreadyAdded(_ folder: WorkspaceFolder) {
        guard let window = outlineView?.window, let workspace = store.folder(withID: folder.id)?.workspace else { return }
        let alert = NSAlert()
        alert.messageText = "“\((folder.path as NSString).lastPathComponent)” is already in this workspace"
        alert.informativeText = mergedFolder(of: workspace) == nil ? "Click its row in the sidebar to see the files."
            : "The folder has the same name as the workspace, so they share one row in the sidebar. Click that row to see the files."
        alert.beginSheetModal(for: window)
    }

    func addSession(inFolder id: UUID) {
        guard let (folder, workspace) = store.folder(withID: id),
              let session = store.addSession(toWorkspace: workspace.id, cwd: folder.path, folderID: id) else { return }
        store.noteUserActivity()
        store.selectSession(session.id)
        actions.focusActiveSession()
    }

    // MARK: - Context menus

    func placeMenu(for node: SidebarNode) -> NSMenu? {
        guard let workspace = place(of: node) else { return nil }
        if node.kind == .automation { return automationMenu(for: node) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = node
            menu.addItem(item)
        }
        if node.kind == .folder {
            add("New Session", #selector(menuNewFolderSession(_:)))
            addResourceItems(toWorkspace: workspace.id, folder: store.folder(withID: node.id)?.folder).forEach(menu.addItem)
            menu.addItem(.separator())
            add("Reveal in Finder", #selector(menuRevealFolder(_:)))
            add("Open in \(FolderOpener.chosenName)", #selector(menuOpenFolder(_:)))
            if isOnGitHub(node) { add("Open on GitHub", #selector(menuOpenFolderOnGitHub(_:))) }
            add("Copy Name", #selector(menuCopyName(_:)))
            menu.addItem(.separator())
            add("Remove", #selector(menuRemoveFolder(_:)))
        } else {
            add("Rename", #selector(menuRename(_:)))
            add("Copy Name", #selector(menuCopyName(_:)))
            menu.addItem(.separator())
            add("Delete Channel", #selector(menuDeleteChannel(_:)))
        }
        return menu
    }

    @objc private func menuNewFolderSession(_ sender: NSMenuItem) {
        (sender.representedObject as? SidebarNode).map { addSession(inFolder: $0.id) }
    }

    /// The folder a folder row, or a workspace row that stands for its folder, shows.
    func shownFolder(of node: SidebarNode) -> WorkspaceFolder? {
        mergedFolder(ofRow: node) ?? (node.kind == .folder ? store.folder(withID: node.id)?.folder : nil)
    }

    @objc func menuRevealFolder(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, let folder = shownFolder(of: node) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path, isDirectory: true)])
    }

    @objc func menuOpenFolder(_ sender: NSMenuItem) {
        (sender.representedObject as? SidebarNode).flatMap(shownFolder(of:)).map(openFolder)
    }

    // an open menu that changed would move its items under the pointer, so it waits, and not long
    func isOnGitHub(_ node: SidebarNode) -> Bool {
        shownFolder(of: node).flatMap { GitHubRepository.of($0.path, within: 0.3) } != nil
    }

    @objc func menuOpenFolderOnGitHub(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, let folder = shownFolder(of: node) else { return }
        open(folder) { _ = try await FolderOpener.openOnGitHub(folder.path) }
    }

    /// Opens the folder in Finder or the app chosen in Settings, and says in a sheet why when it cannot.
    func openFolder(_ folder: WorkspaceFolder) {
        open(folder) { try await FolderOpener.open(folder.path) }
    }

    private func open(_ folder: WorkspaceFolder, with opener: @escaping @MainActor () async throws -> Void) {
        let window = outlineView?.window
        Task { @MainActor in
            do { try await opener() } catch {
                guard let window else { return NSSound.beep() }
                let alert = NSAlert()
                alert.messageText = "“\(folder.name)” could not be opened"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }

    @objc func menuRemoveFolder(_ sender: NSMenuItem) {
        (sender.representedObject as? SidebarNode).map { _ = store.removeFolder(mergedFolder(ofRow: $0)?.id ?? $0.id) }
    }

    @objc private func menuDeleteChannel(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? SidebarNode, let channel = actions.chats?.channel(withID: node.id) else { return }
        actions.deleteChannel(channel, in: outlineView?.window)
    }
}
