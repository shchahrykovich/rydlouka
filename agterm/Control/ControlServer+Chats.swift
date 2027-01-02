import agtermCore
import ClaudeUsage
import Foundation

/// `folder.*` and `chat.*`: the folders and channels of the workspaces on this Mac.
extension ControlServer {
    /// What runs beside the windows: the router, the chats and the automations.
    func installServices(state: URL) {
        installRouter(state: state)
        installChats(state: state)
        installAutomations(state: state)
        ResourceMonitor.shared.start(library: library, foreground: zmxForegroundResolver)
    }

    private func installChats(state: URL) {
        do {
            let center = ChatCenter(chats: try Chats(ChatStore(ChatStore.file(in: state))), library: library, state: state) { [weak actions] in
                actions?.claudeUsage?.configurations ?? ClaudeConfigurations()
            }
            actions.chatCenter = center
            center.agents.start()
        } catch {
            actions.chatProblem = error.localizedDescription
        }
    }

    // MARK: - Folders

    private func show(_ file: String?, _ list: FolderList?, of folder: WorkspaceFolder, in store: AppStore) async throws {
        guard file != nil || list != nil else { return }
        var past: String?
        guard let page = HtmlOverlayRegistry.shared.viewPage(for: store.folderPage(of: folder), store: store, backgroundColor: nil) as? FilesPage else { return }
        if let file {
            // a shell names the folder by its real path, the sidebar as it was added
            func plain(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
            let path = file.hasPrefix("/") ? FileTree.relative(file, to: page.root) ?? FileTree.relative(plain(file), to: plain(page.root)) : file
            if list == .history { past = path ?? file } else if let refusal = await page.openFile(path ?? file) { throw ChatStoreError(message: refusal) }
        }
        guard let list else { return }
        if list == .history {
            do { _ = try await page.history(.on, to: FolderHistoryTarget(file: past)).get() } catch { throw ChatStoreError(message: error.message) }
        } else if list == .sizes {
            _ = try await page.sizes(.on).get()
        } else {
            page.showFiles()
            // files outside git have no changes to turn off
            if case .failure(let failure) = await page.diff(list == .changes ? .on : .off), list == .changes { throw ChatStoreError(message: failure.message) }
        }
    }

    func perform(_ command: FolderCommand, in scope: ChatScope) async -> ControlResponse {
        do {
            switch command {
            case .add(let path):
                let (store, workspace) = try workspace(of: scope)
                let folder = try store.addFolder(path, toWorkspace: workspace.id).get()
                return try answer(folder.id, in: store)
            case .own(let change):
                let (store, workspace) = try workspace(of: scope)
                switch change {
                case .set(let path): _ = try store.setDirectory(path, ofWorkspace: workspace.id).get()
                case .clear: _ = try store.setDirectory(nil, ofWorkspace: workspace.id).get()
                case nil: break
                }
                let path = actions.workspaceDirectoryPath(of: workspace.id, store: store)
                return ControlResponse(ok: true, result: ControlResult(id: workspace.id.uuidString, text: path ?? "no folder of its own"))
            case .showOwn:
                let (store, workspace) = try workspace(of: scope)
                guard actions.showWorkspaceDirectory(of: workspace.id, store: store) else { throw ChatStoreError(message: "the workspace has no folder of its own") }
                return ControlResponse(ok: true, result: ControlResult(id: workspace.id.uuidString, text: actions.workspaceDirectoryPath(of: workspace.id, store: store)))
            case .remove(let name):
                let (store, folder) = try folder(name, in: scope)
                store.removeFolder(folder.id)
                return ControlResponse(ok: true, result: ControlResult(id: folder.id.uuidString))
            case .list:
                return ControlResponse(ok: true, result: list(try listed(in: scope)))
            case .show(let name, let file, let list):
                let (store, folder) = try folder(name, in: scope)
                try await show(file, list ?? (file == nil ? nil : .files), of: folder, in: store)
                guard store.showFolder(folder.id) else { throw ChatStoreError(message: "the folder was removed meanwhile") }
                return try answer(folder.id, in: store)
            case .task(let name, let text, let chat):
                let center = try center()
                let (store, folder) = try folder(name, in: scope)
                let number = try chat ?? self.chat(for: folder, in: store, caller: scope)
                let handover = try await center.give(text, to: folder, chat: number)
                return ControlResponse(ok: true, result: ControlResult(id: handover.session.uuidString))
            case .move(let name, let direction):
                let (store, folder) = try folder(name, in: scope)
                store.reorderFolder(folder.id, direction)
                return try answer(folder.id, in: store)
            case .session(let name):
                let (store, folder) = try folder(name, in: scope)
                guard let workspace = store.folder(withID: folder.id)?.workspace,
                      let session = store.addSession(toWorkspace: workspace.id, cwd: folder.path, select: false, folderID: folder.id)
                else { throw ChatStoreError(message: "a session could not be opened in \(folder.name)") }
                store.setFolderExpanded(folder.id, expanded: true)
                return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
            case .open(let name, let app):
                let (_, folder) = try folder(name, in: scope)
                let opened = try await FolderOpener.open(folder.path, app: app)
                return ControlResponse(ok: true, result: ControlResult(id: folder.id.uuidString, text: "opened \(folder.name) in \(opened.name)"))
            case .openOnGitHub(let name):
                let (_, folder) = try folder(name, in: scope)
                let page = try await FolderOpener.openOnGitHub(folder.path)
                return ControlResponse(ok: true, result: ControlResult(id: folder.id.uuidString, text: "opened \(page.absoluteString)"))
            case .take(let name, let sessions):
                let (store, folder) = try folder(name, in: scope)
                let window = library.windowID(for: store)?.uuidString
                return resolveBatchSessions(sessions, window: window) { owner, ids in
                    guard owner === store, store.moveSessions(ids, toFolder: folder.id) else {
                        return ControlResponse(ok: false, error: "a companion moves into a folder only with its parent")
                    }
                    do { return try answer(folder.id, in: store) } catch { return Self.failure(error) }
                }
            }
        } catch {
            return Self.failure(error)
        }
    }

    private func answer(_ id: UUID, in store: AppStore) throws -> ControlResponse {
        guard let (folder, workspace) = store.folder(withID: id) else { throw WorkspaceFolderRefusal.noSuchFolder(id.uuidString) }
        var result = ControlResult(id: id.uuidString)
        result.folders = [ControlFolderNode(folder, in: workspace, window: library.windowID(for: store)?.uuidString ?? "")]
        return ControlResponse(ok: true, result: result)
    }

    private func list(_ places: [(AppStore, Workspace)]) -> ControlResult {
        var result = ControlResult()
        result.folders = places.flatMap { store, workspace in
            let window = library.windowID(for: store)?.uuidString ?? ""
            return workspace.folders.map { ControlFolderNode($0, in: workspace, window: window) }
        }
        return result
    }

    /// The chat an agent answers in when the task names none: the caller's own, else the folder's workspace's first.
    private func chat(for folder: WorkspaceFolder, in store: AppStore, caller scope: ChatScope) throws -> Int {
        let chats = try center().chats
        if let caller = scope.session.flatMap(UUID.init(uuidString:)), let number = chats.chat(ofAgent: caller) { return number }
        let workspace = store.folder(withID: folder.id)?.workspace.id
        return workspace.flatMap { chats.channels(of: $0).first?.number } ?? ChatChannel.commonNumber
    }

    // MARK: - Chats

    func perform(_ command: ChatCommand, in scope: ChatScope) async -> ControlResponse {
        do {
            let center = try center(), chats = center.chats
            switch command {
            case .list:
                let open = try listed(in: scope).map(\.1.id)
                let isLimited = scope.workspace != nil || scope.window != nil
                var result = ControlResult()
                result.chats = chats.channels.filter { $0.workspace.map(open.contains) ?? !isLimited }.map(node)
                return ControlResponse(ok: true, result: result)
            case .new(let name):
                return answer(try chats.create(name, in: try workspace(of: scope).workspace.id))
            case .send(let number, let text, let files):
                let (name, session) = author(scope)
                let message = try chats.post(text, to: number, author: .agent, name: name, session: session,
                                             files: files.map { URL(fileURLWithPath: $0) })
                session.map(center.agents.didWrite)
                var result = ControlResult(id: String(message.id))
                result.chatMessages = [ControlChatMessage(message)]
                return ControlResponse(ok: true, result: result)
            case .read(let number, let after, let limit):
                var result = ControlResult()
                result.chatMessages = try chats.read(number, after: after, limit: limit).map(ControlChatMessage.init)
                return ControlResponse(ok: true, result: result)
            case .show(let number):
                let channel = try self.channel(number)
                let store = try channel.isCommon ? openStore(scope.window) : home(of: channel).store
                store.showChat(ShownChat(number: number, workspace: channel.workspace))
                return answer(channel)
            case .rename(let number, let name):
                try chats.rename(number, to: name)
                return answer(try self.channel(number))
            case .remove(let number):
                try actions.removeChat(number)
                return ControlResponse(ok: true, result: ControlResult(id: String(number)))
            case .waits(let command):
                guard let session = scope.session.flatMap(UUID.init(uuidString:)), chats.chat(ofAgent: session) != nil else {
                    throw ChatStoreError(message: "this session is not an agent of a chat")
                }
                if let command { center.agents.waits(session, command: command) } else { center.agents.endWait(session) }
                return ControlResponse(ok: true, result: ControlResult(id: session.uuidString))
            }
        } catch {
            return Self.failure(error)
        }
    }

    private func answer(_ channel: ChatChannel) -> ControlResponse {
        var result = ControlResult(id: String(channel.number))
        result.chats = [node(channel)]
        return ControlResponse(ok: true, result: result)
    }

    private func node(_ channel: ChatChannel) -> ControlChatNode {
        let place = try? home(of: channel)
        return ControlChatNode(channel, workspaceName: place?.workspace.name, window: place.flatMap { library.windowID(for: $0.store)?.uuidString },
                               unread: actions.chats?.unread[channel.number], status: actions.chatCenter?.status(of: channel.number) ?? .idle)
    }

    /// Who writes: the agent of a folder goes by the folder's name, any other session by its own, and a run by the name of its automation.
    private func author(_ scope: ChatScope) -> (name: String, session: UUID?) {
        guard let id = scope.session.flatMap(UUID.init(uuidString:)), let store = library.store(forSession: id),
              let session = store.session(withID: id) else {
            return (actions.chatCenter?.automation(scope.job)?.id ?? "Script", nil)
        }
        return (store.folder(ofSession: id)?.name ?? session.displayName, id)
    }

    // MARK: - Where a command works

    private func center() throws -> ChatCenter {
        guard let center = actions.chatCenter else { throw ChatStoreError(message: actions.chatProblem ?? "the chats are not available") }
        return center
    }

    private func channel(_ number: Int) throws -> ChatChannel {
        guard let channel = try center().chats.channel(number) else { throw ChatStoreError(message: "there is no chat \(number)") }
        return channel
    }

    private func home(of channel: ChatChannel) throws -> (store: AppStore, workspace: Workspace) {
        guard let found = places.first(where: { $0.1.id == channel.workspace }) else {
            throw ChatStoreError(message: "the workspace of chat \(channel.number) is not open")
        }
        return found
    }

    private var places: [(AppStore, Workspace)] {
        library.openIDs().compactMap { library.store(for: $0) }.flatMap { store in store.workspaces.map { (store, $0) } }
    }

    private func openStore(_ window: String?) throws -> AppStore {
        if window == nil, library.activeStore == nil { throw ChatStoreError(message: "no open window") }
        guard let store = resolver.placementStore(window) else { throw ChatStoreError(message: "no such open window: \(window ?? "active")") }
        return store
    }

    /// The named workspace, else the calling session's, else the active one.
    func workspace(of scope: ChatScope) throws -> (store: AppStore, workspace: Workspace) {
        if scope.workspace == nil, scope.window == nil, let place = callerPlace(scope) { return place }
        var found: (AppStore, Workspace)?
        let response = resolver.resolveNamedWorkspace(scope.workspace, window: scope.window) { store, id in
            found = store.workspaces.first { $0.id == id }.map { (store, $0) }
            return ControlResponse(ok: true)
        }
        guard let found else { throw ChatStoreError(message: response.error ?? "no such workspace") }
        guard found.0.takesFoldersAndChannels else { throw WorkspaceFolderRefusal.remote }
        return found
    }

    private func callerPlace(_ scope: ChatScope) -> (store: AppStore, workspace: Workspace)? {
        guard let id = scope.session.flatMap(UUID.init(uuidString:)), let store = library.store(forSession: id), store.takesFoldersAndChannels,
              let workspace = store.workspace(forSession: id), store.rootRefusal(workspace.id) == nil else { return nil }
        return (store, workspace)
    }

    /// The workspaces a list covers: all open ones unless the command names one or a window.
    func listed(in scope: ChatScope) throws -> [(AppStore, Workspace)] {
        if scope.workspace != nil {
            let place = try workspace(of: scope)
            return [(place.store, place.workspace)]
        }
        guard let window = scope.window else { return places }
        let store = try openStore(window)
        return places.filter { $0.0 === store }
    }

    /// A folder by name or id, in the caller's workspace before the others.
    func folder(_ name: String, in scope: ChatScope) throws -> (store: AppStore, folder: WorkspaceFolder) {
        func found(_ id: UUID, _ store: AppStore) throws -> (AppStore, WorkspaceFolder) {
            guard let folder = store.folder(withID: id)?.folder else { throw WorkspaceFolderRefusal.noSuchFolder(name) }
            return (store, folder)
        }
        if scope.workspace != nil {
            let (store, workspace) = try workspace(of: scope)
            return try found(store.resolveFolder(name, workspace: workspace.id).get(), store)
        }
        if scope.window != nil {
            let store = try openStore(scope.window)
            return try found(store.resolveFolder(name).get(), store)
        }
        let near = callerPlace(scope) ?? library.activeStore.flatMap { store in
            store.workspaces.first { $0.id == store.currentWorkspaceID }.map { (store, $0) }
        }
        if let near, case .success(let id) = near.store.resolveFolder(name, workspace: near.workspace.id) { return try found(id, near.store) }
        var matches: [(UUID, AppStore)] = []
        for store in library.openIDs().compactMap({ library.store(for: $0) }) {
            switch store.resolveFolder(name) {
            case .success(let id): matches.append((id, store))
            case .failure(.ambiguous(let name)): throw WorkspaceFolderRefusal.ambiguous(name)
            case .failure: continue
            }
        }
        guard let first = matches.first else { throw WorkspaceFolderRefusal.noSuchFolder(name) }
        guard matches.count == 1 else { throw WorkspaceFolderRefusal.ambiguous(name) }
        return try found(first.0, first.1)
    }

    static func failure(_ error: any Error) -> ControlResponse {
        ControlResponse(ok: false, error: error.localizedDescription)
    }
}
