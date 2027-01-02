import Foundation

/// The Files page of each workspace folder that was shown. No session holds one, so it has no slot, size or pin.
extension AppStore {
    public var shownFolderPage: HtmlOverlay? { shownFolderID.flatMap { folderPages[$0] } }

    /// The workspace a Files page belongs to: its folder's, or the one whose own folder it shows (`showOwnFolder`).
    public func workspace(ofFolderPage id: UUID) -> Workspace? {
        folder(withID: id)?.workspace ?? workspaces.first { $0.id == id }
    }

    /// What the page of a folder shows: its files, what changed in them, their sizes, or the commits.
    public func folderList(of id: UUID) -> FolderList {
        guard let state = folderPages[id]?.folderState else { return .files }
        return state.history == true ? .history : state.sizes == true ? .sizes : state.diff ? .changes : .files
    }

    /// Makes the page of a folder on first use and keeps it, so the folder opens again at the same place.
    @discardableResult
    public func folderPage(of folder: WorkspaceFolder) -> HtmlOverlay {
        if let page = folderPages[folder.id] { return page }
        let page = HtmlOverlay(source: .files(root: folder.path))
        folderPages[folder.id] = page
        return page
    }

    /// Ends the pages of the folders `goes` picks, every one by default.
    func releaseFolderPages(where goes: (UUID) -> Bool = { _ in true }) {
        for (folder, page) in folderPages where goes(folder) {
            folderPages[folder] = nil
            HtmlOverlayReleases.shared.release(page)
        }
    }

    func updateFolderPage(_ id: UUID, _ change: (inout HtmlOverlay) -> Void) -> Bool {
        guard let folder = folderPages.first(where: { $0.value.id == id })?.key else { return false }
        change(&folderPages[folder]!)
        return true
    }

    /// Asks the page of a folder to read it again; false for any other page.
    public func reloadFolderPage(_ id: UUID) -> Bool {
        updateFolderPage(id) { $0.requestReload(.original) }
    }
}
