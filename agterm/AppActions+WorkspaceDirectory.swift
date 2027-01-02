import agtermCore
import Foundation

/// The folder of a workspace itself, where its own sessions open.
extension AppActions {
    /// The folder set for the workspace, else the folder its row stands for, else the one the Settings template gives.
    /// nil without any of them, for the top level, and in a window of another host, whose workspaces have no folders.
    func workspaceDirectoryPath(of workspaceID: UUID, store: AppStore) -> String? {
        guard store.takesFoldersAndChannels, let workspace = store.workspaces.first(where: { $0.id == workspaceID }), !workspace.isRoot else { return nil }
        if let own = workspace.directory { return own }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let path = settingsModel?.settings.workspaceDirectory(named: workspace.name, home: home) else { return nil }
        return sharedFolder(of: workspace)?.path ?? path
    }

    /// `workspaceDirectoryPath`, made on disk when missing; a folder that cannot be made is reported and counts as none.
    func workspaceDirectory(of workspaceID: UUID, store: AppStore) -> String? {
        guard let path = workspaceDirectoryPath(of: workspaceID, store: store) else { return nil }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        } catch {
            NotificationManager.shared.notifyCommandFailure(name: "Workspace Folder", detail: "\(path) could not be made: \(error.localizedDescription)")
            return nil
        }
        return path
    }

    /// Shows the files of the workspace's own folder; false when it has none or the folder cannot be made.
    @discardableResult
    func showWorkspaceDirectory(of workspaceID: UUID, store: AppStore) -> Bool {
        guard let path = workspaceDirectory(of: workspaceID, store: store) else { return false }
        return store.showOwnFolder(of: workspaceID, at: path)
    }

    /// The folder the shown page of a workspace's own folder should be on; nil while the window shows anything else.
    func shownWorkspaceDirectoryPath(in store: AppStore) -> String? {
        store.shownFolderID.flatMap { workspaceDirectoryPath(of: $0, store: store) }
    }

    /// Keeps that page on the workspace's folder after a rename, a new choice or a Settings change; without a folder it closes.
    func followWorkspaceDirectory(in store: AppStore) {
        guard let id = store.shownFolderID, store.folder(withID: id) == nil, store.shownFolderPage?.source.folderRoot != shownWorkspaceDirectoryPath(in: store),
              !showWorkspaceDirectory(of: id, store: store) else { return }
        store.setWindowView(.terminal)
    }

    /// The workspace's folders that Claude Code also gets when it starts in the workspace's own folder.
    func foldersBeside(_ directory: String, in workspaceID: UUID, store: AppStore) -> [String] {
        guard directory == workspaceDirectoryPath(of: workspaceID, store: store),
              let workspace = store.workspaces.first(where: { $0.id == workspaceID }) else { return [] }
        var isDirectory: ObjCBool = false
        return workspace.folders.map(\.path).filter { $0 != directory && FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue }
    }
}
