import agtermCore
import AppKit
import ClaudeUsage

/// Sessions that run Claude Code with one of the configurations of Settings ▸ Claude.
extension AppActions {
    /// Claude Code runs on this Mac, so a window that shows another host's sessions has no place for it.
    var canOpenClaudeSession: Bool { store.map { !$0.isRemoteWindow } ?? false }

    func newClaudeSession(_ configuration: ClaudeConfiguration) {
        guard let store, let workspace = store.currentWorkspaceID else { return }
        openClaude(configuration.launchCommand, directory: resolvedNewSessionCwd(in: workspace, store: store))
    }

    /// Opens a session in which Claude Code asks for a login.
    func logIn(_ configuration: ClaudeConfiguration, again: Bool) {
        openClaude(configuration.shellCommand(again ? "/login" : ""), directory: NSHomeDirectory())
        library.activeWindowID.map { _ = WindowRegistry.shared.raise($0) }
    }

    /// Opens a past session again, in its own folder.
    func resume(_ session: UsageSession, with configuration: ClaudeConfiguration) {
        let exists = FileManager.default.fileExists(atPath: session.directory)
        openClaude(configuration.resumeCommand(session.id), directory: exists ? session.directory : NSHomeDirectory())
    }

    /// Stays on screen when Claude Code ends: the reason it could not start is printed there.
    private func openClaude(_ command: String, directory: String) {
        guard uiActionsEnabled, canOpenClaudeSession, let store, let workspace = store.currentWorkspaceID else { return }
        let shell = ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh"
        guard let session = store.addSession(toWorkspace: workspace, cwd: directory,
                                             command: ClaudeConfiguration.terminalCommand(command, in: directory, shell: shell), wait: true,
                                             at: resolvedNewSessionIndex(in: workspace, store: store))
        else { return }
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
