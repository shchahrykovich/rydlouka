import agtermCore
import AppKit

/// Where a row's own button works.
struct RowPlace {
    let workspace: Workspace
    /// The folder the row is of, or stands for.
    let folder: WorkspaceFolder?
}

extension AppActions {
    /// The folder that shares the row of its workspace, having its name and no channel beside it.
    private func sharedFolder(of workspace: Workspace) -> WorkspaceFolder? {
        chats?.channels(of: workspace.id).isEmpty == false ? nil : workspace.folderOfTheSameName
    }

    /// The row that shows the buttons of a folder: its own, or its workspace's when they share one.
    func rowButtonOwner(ofFolder id: UUID, in store: AppStore) -> RowButtonOwner {
        guard let workspace = store.folder(withID: id)?.workspace, sharedFolder(of: workspace)?.id == id else { return .folder(id) }
        return .workspace(workspace.id)
    }

    func rowPlace(of owner: RowButtonOwner, in store: AppStore) -> RowPlace? {
        switch owner {
        case .workspace(let id): store.workspaces.first { $0.id == id }.map { RowPlace(workspace: $0, folder: sharedFolder(of: $0)) }
        case .folder(let id): store.folder(withID: id).map { RowPlace(workspace: $0.workspace, folder: $0.folder) }
        }
    }

    static func hiddenInSettings(_ builtin: RowButtonBuiltin) -> Bool {
        let hidden = GhosttyApp.shared.hiddenInterfaceElements
        return switch builtin {
        case .channel, .folder: false
        case .open: hidden.contains(.folderOpen)
        case .claude, .terminal: hidden.contains(.workspaceAddSession)
        }
    }

    /// Does what a button of the user's own says; returns the session it opened.
    @discardableResult
    func press(_ button: RowButton, at place: RowPlace, in store: AppStore, select: Bool) async throws -> UUID? {
        let workspace = place.workspace.id
        let directory = place.folder?.path ?? resolvedNewSessionCwd(in: workspace, store: store)
        switch button.action {
        case .builtin:
            throw RowButtonError(message: "\(button.id) is a built-in button, which has a command of its own")
        case .app(let app):
            try await FolderOpener.open(directory, app: app)
            return nil
        case .run(let line):
            guard let customCommandRunner else { throw RowButtonError(message: "commands cannot run yet") }
            // the runner tells the user of a failure itself
            customCommandRunner.runRowButton(button.title, line: line, at: place, in: store, directory: directory)
            return nil
        case .session(let line):
            let command = RowButtonLine.terminalCommand(line, in: directory, shell: ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh")
            guard let session = store.addSession(toWorkspace: workspace, cwd: directory, command: command, name: button.title, wait: true,
                                                 at: place.folder == nil ? resolvedNewSessionIndex(in: workspace, store: store) : nil,
                                                 select: select, folderID: place.folder?.id) else {
                throw RowButtonError(message: "a session could not be opened in \(directory)")
            }
            guard select else {
                place.folder.map { store.setFolderExpanded($0.id, expanded: true) }
                return session.id
            }
            store.noteUserActivity()
            store.selectSession(session.id)
            focusActiveSession()
            return session.id
        }
    }
}

struct RowButtonError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
