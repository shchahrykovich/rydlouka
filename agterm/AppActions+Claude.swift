import agtermCore
import AppKit
import ClaudeUsage

/// Sessions that run Claude Code with one of the configurations of Settings ▸ Claude.
extension AppActions {
    /// Claude Code runs on this Mac, so a window that shows another host's sessions has no place for it.
    var canOpenClaudeSession: Bool { store.map { !$0.isRemoteWindow } ?? false }

    func newClaudeSession(_ configuration: ClaudeConfiguration) {
        guard let store, let workspace = store.currentWorkspaceID else { return }
        let directory = resolvedNewSessionCwd(in: workspace, store: store)
        openClaude(configuration.launchCommand(adding: foldersBeside(directory, in: workspace, store: store)), directory: directory)
    }

    /// A sidebar row's Claude button: the session goes into that row's workspace, or into its folder, in the row's window.
    func newClaudeSession(inWorkspace workspace: UUID, folder: WorkspaceFolder?, of store: AppStore) {
        guard let configuration = claudeUsage?.configurations.forNewSession else { return }
        let directory = folder?.path ?? resolvedNewSessionCwd(in: workspace, store: store)
        let beside = folder == nil ? foldersBeside(directory, in: workspace, store: store) : []
        openClaude(configuration.launchCommand(adding: beside), directory: directory, in: store, workspace: workspace, folderID: folder?.id)
    }

    /// Opens a session in which Claude Code asks for a login.
    func logIn(_ configuration: ClaudeConfiguration, again: Bool) {
        openClaude(configuration.shellCommand(again ? "/login" : ""), directory: NSHomeDirectory())
        library.activeWindowID.map { _ = WindowRegistry.shared.raise($0) }
    }

    /// Opens a past session again, in its own folder.
    func resume(_ session: UsageSession, with configuration: ClaudeConfiguration) {
        let exists = FileManager.default.fileExists(atPath: session.directory)
        let folders = store.flatMap { store in store.currentWorkspaceID.map { foldersBeside(session.directory, in: $0, store: store) } } ?? []
        openClaude(configuration.resumeCommand(session.id, adding: folders), directory: exists ? session.directory : NSHomeDirectory())
    }

    private func openClaude(_ command: String, directory: String) {
        guard uiActionsEnabled, canOpenClaudeSession, let store, let workspace = store.currentWorkspaceID else { return }
        openClaude(command, directory: directory, in: store, workspace: workspace, folderID: nil)
    }

    /// The session closes when Claude Code ends well, as a shell's does on `exit`; a failure stays on screen.
    private func openClaude(_ command: String, directory: String, in store: AppStore, workspace: UUID, folderID: UUID?) {
        guard !store.isRemoteWindow else { return }
        let shell = ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh"
        let agents = chatCenter?.agents
        // a folder's sessions follow its own order, as the terminal button's do
        guard let session = store.addSession(toWorkspace: workspace, cwd: directory,
                                             command: agents?.terminalCommand(command, in: directory, shell: shell)
                                                 ?? ClaudeConfiguration.terminalCommand(command, in: directory, shell: shell),
                                             wait: agents != nil,
                                             at: folderID == nil ? resolvedNewSessionIndex(in: workspace, store: store) : nil, folderID: folderID)
        else { return }
        store.markClaudeSession(session.id)
        store.noteUserActivity()
        store.selectSession(session.id)
        focusActiveSession()
    }

    /// The open terminal session a running Claude Code was started in; nil when it runs somewhere else.
    func terminalSession(of running: RunningSession?) -> UUID? {
        guard let running, let text = ForegroundProcess.environment(of: running.process)?["AGTERM_SESSION_ID"],
              let id = UUID(uuidString: text), library.store(forSession: id) != nil else { return nil }
        return id
    }

    func show(terminalSession id: UUID) {
        guard let windowID = library.windowID(forSession: id) else { return }
        reveal(windowID: windowID, sessionID: id, pane: .main)
    }
}

extension AppStore {
    /// A session opened to run Claude Code shows the spark in place of the terminal glyph, as its own `session.icon`.
    func markClaudeSession(_ id: UUID) {
        guard let data = SparkGlyph.png(), case .success(let name) = RowIconImages.shared.store.put(data) else { return }
        setIcon(.set(name, variants: [.normalLight, .normalDark]), forSession: id)
    }
}
