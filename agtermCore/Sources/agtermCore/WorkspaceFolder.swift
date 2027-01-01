import Foundation

/// A folder of a workspace: what it holds is shown in the window, and an agent started for a task works in it.
public struct WorkspaceFolder: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let path: String
    /// The folder's own name, with a number when another folder of the workspace has the same one. `@name` in a chat.
    public let name: String
    /// Written only when true, like a workspace's.
    var collapsed: Bool?
    /// The hover buttons of the folder's row (`folder.buttons`); nil is the default set.
    public internal(set) var buttons: [RowButton]?

    public var isExpanded: Bool { collapsed != true }

    init(id: UUID = UUID(), path: String, name: String) {
        self.id = id
        self.path = path
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id, path, name, collapsed, buttons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        name = try c.decode(String.self, forKey: .name)
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed)
        // one bad button must not drop the workspace's folders
        buttons = c.rowButtons(forKey: .buttons)
    }

    /// A chat message names a folder as one word, so the name has none of the characters that end it.
    static func name(forPath path: String, taken: [String]) -> String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        let words = last.split { $0.isWhitespace || $0 == "/" || $0 == "@" }.joined(separator: "-")
        let base = words.isEmpty ? "folder" : words
        let used = Set(taken.map { $0.lowercased() }).union([ChatMention.assistant])
        guard used.contains(base.lowercased()) else { return base }
        return (2...).lazy.map { "\(base)-\($0)" }.first { !used.contains($0.lowercased()) } ?? base
    }
}

extension Session {
    /// Whether its terminal is a new shell that belongs in a folder. One that attaches after a restart finds its old shell.
    public func startsInFolder(attaches: Bool) -> Bool {
        folderID != nil && initialCommand == nil && !(attaches && wasRestored)
    }
}

extension Workspace {
    /// The folder `session` is listed under; nil for a companion, whose parent names the place, and for a folder that is gone.
    public func folder(of session: Session) -> WorkspaceFolder? {
        guard session.parentID == nil, let id = session.folderID else { return nil }
        return folders.first { $0.id == id }
    }

    public func sessions(inFolder id: UUID) -> [Session] {
        sessions.filter { folder(of: $0)?.id == id }
    }

    /// The top-level sessions of no folder: the rows after the folders.
    public var looseSessions: [Session] {
        sessions.filter { $0.parentID == nil && folder(of: $0) == nil }
    }

    /// The sessions as the sidebar lists them: each folder's, then the others, every companion after its parent.
    public var sessionsInRowOrder: [Session] {
        guard !folders.isEmpty else { return sessions }
        var groups: [UUID?: [Session]] = [:]
        var current: UUID?
        for session in sessions {
            if session.parentID == nil { current = folder(of: session)?.id }
            groups[current, default: []].append(session)
        }
        return folders.flatMap { groups[$0.id] ?? [] } + (groups[nil] ?? [])
    }

    var inRowOrder: Workspace {
        var copy = self
        copy.sessions = sessionsInRowOrder
        return copy
    }
}

/// Why a folder was not added or found; `message` is the text every caller shows.
public enum WorkspaceFolderRefusal: LocalizedError, Equatable, Sendable {
    case noSuchWorkspace
    case topLevel
    case remote
    case noSuchDirectory(String)
    case noSuchFolder(String)
    case ambiguous(String)

    public var errorDescription: String? { message }

    public var message: String {
        switch self {
        case .noSuchWorkspace: "no such workspace"
        case .topLevel: "a folder belongs to a workspace, not to the top level"
        case .remote: "folders work only in a window of this Mac"
        case .noSuchDirectory(let path): "no such directory: \(path)"
        case .noSuchFolder(let name): "no such folder: \(name)"
        case .ambiguous(let name): "more than one workspace has a folder \(name): give --workspace"
        }
    }
}

extension AppStore {
    /// Whether this window's workspaces can have folders and channels: both work only in a window of this Mac.
    public var takesFoldersAndChannels: Bool { !isRemoteWindow && !headless }

    /// Adds the directory at `path`. A directory that is already there is returned as it is.
    @discardableResult
    public func addFolder(_ path: String, toWorkspace workspaceID: UUID) -> Result<WorkspaceFolder, WorkspaceFolderRefusal> {
        guard takesFoldersAndChannels else { return .failure(.remote) }
        guard let workspace = workspaces.first(where: { $0.id == workspaceID }) else { return .failure(.noSuchWorkspace) }
        guard let index = namedWorkspaceIndex(of: workspaceID) else { return .failure(.topLevel) }
        let expanded = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(.noSuchDirectory(path))
        }
        if let existing = workspace.folders.first(where: { $0.path == expanded }) { return .success(existing) }
        let folder = WorkspaceFolder(path: expanded, name: WorkspaceFolder.name(forPath: expanded, taken: workspace.folders.map(\.name)))
        workspaces[index].folders.append(folder)
        save()
        scheduleTreeChanged()
        return .success(folder)
    }

    /// Sets the folder of the workspace itself, which must be on disk; nil goes back to the one Settings gives.
    @discardableResult
    public func setDirectory(_ path: String?, ofWorkspace workspaceID: UUID) -> Result<String?, WorkspaceFolderRefusal> {
        guard takesFoldersAndChannels else { return .failure(.remote) }
        guard workspaces.contains(where: { $0.id == workspaceID }) else { return .failure(.noSuchWorkspace) }
        guard let index = namedWorkspaceIndex(of: workspaceID) else { return .failure(.topLevel) }
        let expanded = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        var isDirectory: ObjCBool = false
        if let path, let expanded, !FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) || !isDirectory.boolValue {
            return .failure(.noSuchDirectory(path))
        }
        guard workspaces[index].directory != expanded else { return .success(expanded) }
        workspaces[index].directory = expanded
        save()
        scheduleTreeChanged()
        return .success(expanded)
    }

    /// Takes a folder out of its workspace. Its files stay on disk and its sessions stay open among the others.
    @discardableResult
    public func removeFolder(_ id: UUID) -> Bool {
        guard let index = workspaces.firstIndex(where: { $0.folders.contains { $0.id == id } }) else { return false }
        workspaces[index].folders.removeAll { $0.id == id }
        for session in workspaces[index].sessions where session.folderID == id { session.folderID = nil }
        if shownFolderID == id { setWindowView(.terminal) }
        releaseFolderPages { $0 == id }
        save()
        scheduleTreeChanged()
        return true
    }

    /// Moves a folder among the folders of its workspace; `index` is its place once it is taken out.
    public func moveFolder(_ id: UUID, at index: Int) {
        guard let workspace = workspaces.firstIndex(where: { $0.folders.contains { $0.id == id } }),
              let current = workspaces[workspace].folders.firstIndex(where: { $0.id == id }) else { return }
        var folders = workspaces[workspace].folders
        let folder = folders.remove(at: current)
        folders.insert(folder, at: max(0, min(index, folders.count)))
        guard folders != workspaces[workspace].folders else { return }
        workspaces[workspace].folders = folders
        save()
        scheduleTreeChanged()
    }

    public func reorderFolder(_ id: UUID, _ direction: ReorderDirection) {
        guard let folders = folder(withID: id)?.workspace.folders, let current = folders.firstIndex(where: { $0.id == id }),
              let destination = direction.destinationIndex(from: current, count: folders.count) else { return }
        moveFolder(id, at: destination)
    }

    /// Lists the sessions among the workspace's others; they stay open and where they are.
    public func takeOutOfFolder(_ ids: [UUID]) {
        let inside = ids.compactMap { session(withID: $0) }.filter { $0.folderID != nil }
        guard !inside.isEmpty else { return }
        inside.forEach { $0.folderID = nil }
        save()
        scheduleTreeChanged()
    }

    /// A companion goes into a folder only with its parent.
    public func canMoveSessions(_ ids: [UUID], toFolder folderID: UUID) -> Bool {
        guard folder(withID: folderID) != nil, !ids.isEmpty else { return false }
        return ids.allSatisfy { id in session(withID: id).map { $0.parentID.map(ids.contains) ?? true } ?? false }
    }

    /// Lists the sessions under a folder, last without an index into its workspace's sessions. They go on in their own directories.
    @discardableResult
    public func moveSessions(_ ids: [UUID], toFolder folderID: UUID, at index: Int? = nil) -> Bool {
        guard canMoveSessions(ids, toFolder: folderID), let workspace = folder(withID: folderID)?.workspace else { return false }
        for moving in ids.compactMap({ session(withID: $0) }) where moving.parentID == nil { moving.folderID = folderID }
        moveSessions(ids, toWorkspace: workspace.id, at: index ?? workspace.sessions.count)
        scheduleTreeChanged() // the order can stay the same
        return true
    }

    /// Moves the sessions to the workspace's other sessions, also those that a folder of that workspace lists now.
    @discardableResult
    public func moveSessions(_ ids: [UUID], outOfFoldersTo workspaceID: UUID) -> Int {
        guard let workspace = workspaces.first(where: { $0.id == workspaceID }) else { return 0 }
        let leaving = workspace.sessions.filter { ids.contains($0.id) && workspace.folder(of: $0) != nil }
        takeOutOfFolder(ids)
        return moveSessions(ids, toWorkspace: workspaceID) + (ids.count > 1 ? leaving.count : 0)
    }

    public func setFolderExpanded(_ id: UUID, expanded: Bool) {
        guard let index = workspaces.firstIndex(where: { $0.folders.contains { $0.id == id } }),
              let position = workspaces[index].folders.firstIndex(where: { $0.id == id }),
              workspaces[index].folders[position].isExpanded != expanded else { return }
        workspaces[index].folders[position].collapsed = expanded ? nil : true
        save()
    }

    public func folder(withID id: UUID) -> (folder: WorkspaceFolder, workspace: Workspace)? {
        for workspace in workspaces {
            if let folder = workspace.folders.first(where: { $0.id == id }) { return (folder, workspace) }
        }
        return nil
    }

    /// A folder by id or by name, in one workspace or in all of this window.
    public func resolveFolder(_ target: String, workspace: UUID? = nil) -> Result<UUID, WorkspaceFolderRefusal> {
        let name = target.hasPrefix("@") ? String(target.dropFirst()) : target
        let folders = workspaces.filter { workspace == nil || $0.id == workspace }.flatMap(\.folders)
        if let id = UUID(uuidString: name), folders.contains(where: { $0.id == id }) { return .success(id) }
        let named = folders.filter { $0.name.lowercased() == name.lowercased() }
        guard let first = named.first else { return .failure(.noSuchFolder(name)) }
        return named.count == 1 ? .success(first.id) : .failure(.ambiguous(name))
    }

    /// The folder `session` works in, a companion's being its parent's.
    public func folder(ofSession id: UUID) -> WorkspaceFolder? {
        guard let workspace = workspace(forSession: id), let session = workspace.sessions.first(where: { $0.id == id }) else { return nil }
        let top = session.parentID.flatMap { parent in workspace.sessions.first { $0.id == parent } } ?? session
        return workspace.folder(of: top)
    }
}

extension Workspace {
    /// The only folder of the workspace when both have the same name, so one row can stand for the two. `name` can carry a
    /// number or differ from the directory, so the directory's own name counts.
    public var folderOfTheSameName: WorkspaceFolder? {
        guard !isRoot, folders.count == 1, let folder = folders.first,
              (folder.path as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame else { return nil }
        return folder
    }
}
