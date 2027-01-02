import Foundation

extension AppStore {
    /// Shows `view` in the terminal area; `.chat` here is the common chat. Any selection, even of the already-active
    /// session, returns to `.terminal` (`selectSession` and `selectedSessionID`). Auto-follow is held while another
    /// view is up, so it cannot close the view by moving the selection under the user.
    public func setWindowView(_ view: WindowView) {
        guard view != .folder, view != .automation else { return }
        show(view, chat: view == .chat ? .common : nil)
    }

    /// Shows the contents of a folder; false for an unknown one.
    @discardableResult
    public func showFolder(_ id: UUID) -> Bool {
        guard let (folder, home) = folder(withID: id) else { return false }
        let workspace = home.id
        folderPage(of: folder)
        show(.folder, folder: id)
        freshWorkspaceID = workspace
        noteWorkspaceUse(workspace)
        return true
    }

    /// Shows the folder of the workspace itself, which the app resolves to `path`. Its page is kept under the workspace's
    /// id and made again when the folder is another one. False for the top level and in a window of another host.
    @discardableResult
    public func showOwnFolder(of workspaceID: UUID, at path: String) -> Bool {
        guard takesFoldersAndChannels, namedWorkspaceIndex(of: workspaceID) != nil else { return false }
        if folderPages[workspaceID]?.source.folderRoot != path {
            releaseFolderPages { $0 == workspaceID }
            folderPages[workspaceID] = HtmlOverlay(source: .files(root: path))
        }
        show(.folder, folder: workspaceID)
        freshWorkspaceID = workspaceID
        noteWorkspaceUse(workspaceID)
        return true
    }

    /// Shows the runs of a job by its row in a workspace; false for an unknown one.
    @discardableResult
    public func showAutomation(_ id: UUID) -> Bool {
        guard let workspace = automation(withID: id)?.workspace.id else { return false }
        show(.automation, automation: id)
        freshWorkspaceID = workspace
        noteWorkspaceUse(workspace)
        return true
    }

    public func showChat(_ chat: ShownChat) {
        show(.chat, chat: chat)
        if let workspace = chat.workspace, workspaces.contains(where: { $0.id == workspace }) {
            freshWorkspaceID = workspace
            noteWorkspaceUse(workspace)
        }
    }

    /// Returns to the terminal when the view belongs to a workspace that is gone.
    func leaveView(of workspaceID: UUID) {
        let folderIsGone = shownFolderID.map { workspace(ofFolderPage: $0) == nil } ?? false
        let automationIsGone = shownAutomationID.map { automation(withID: $0) == nil } ?? false
        releaseFolderPages { workspace(ofFolderPage: $0) == nil }
        if folderIsGone || automationIsGone || shownChat?.workspace == workspaceID { setWindowView(.terminal) }
    }

    // a new session goes to the workspace whose folder or channel is on screen, and to the selection's again after it
    private func show(_ view: WindowView, folder: UUID? = nil, automation: UUID? = nil, chat: ShownChat? = nil) {
        if shownFolderID != nil || shownAutomationID != nil || shownChat?.workspace != nil { freshWorkspaceID = nil }
        if shownFolderID != folder { shownFolderID = folder }
        if shownAutomationID != automation { shownAutomationID = automation }
        if shownChat != chat { shownChat = chat }
        if view == .chat { chatRequests += 1 }
        guard windowView != view else { return }
        let wasTerminal = windowView == .terminal
        windowView = view
        if wasTerminal {
            suppressAutoFollow()
        } else if view == .terminal {
            resumeAutoFollow()
        }
    }
}
