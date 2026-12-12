import agtermCore
import AppKit
import LocalAuthentication

/// What the Automations page, the chats and the control API do with a job.
extension AppActions {
    /// Opens the common chat with the name of the job in its field.
    func ask(automation job: String, in store: AppStore) {
        guard let chatCenter else { return }
        let draft = chatCenter.drafts[ChatChannel.commonNumber] ?? ""
        if ChatMention.parse(draft, folders: [job]) == nil {
            // a name that stands alone is the rest of an earlier click
            let rest = draft.hasPrefix("@") && draft.split(separator: " ").count < 2 ? "" : draft
            chatCenter.drafts[ChatChannel.commonNumber] = "@\(job) " + rest
        }
        store.showChat(.common)
    }

    /// Shows the terminal of a run or a job, or a shell in the folder of the job when there is none. The session goes to that folder in the
    /// sidebar when the window has it, else to the current workspace.
    @discardableResult
    func openTerminal(_ target: String) throws -> UUID {
        guard let center = automations else { throw AutomationError("the automations are not available") }
        let (job, run) = try center.terminal(target)
        let key = run?.id ?? job.id
        if let open = center.sessions[key], library.store(forSession: open) != nil {
            show(terminalSession: open)
            return open
        }
        guard FileManager.default.fileExists(atPath: job.dir) else { throw AutomationError("the folder \(job.dir) is gone") }
        let stores = library.openIDs().compactMap { library.store(for: $0) }.filter(\.takesFoldersAndChannels)
        guard let store = library.activeStore.flatMap({ $0.takesFoldersAndChannels ? $0 : nil }) ?? stores.first else {
            throw AutomationError("no window of this Mac is open")
        }
        let zmx = ZmxLaunch.executablePath(bundleURL: Bundle.main.bundleURL, environment: ProcessInfo.processInfo.environment,
                                           allowDebugOverride: ZmxLaunch.allowDebugOverride)
        let agents = chatCenter?.agents
        let command = run.map { center.sessionCommand($0, of: job, zmx: zmx, shell: ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh",
                                                      claude: agents?.terminalCommand) }
        // only a resumed Claude Code holds its end; a run's own terminal ends with the run
        let holds = agents != nil && run != nil && run?.terminal == nil
        let home = store.workspaces.lazy.compactMap { workspace in workspace.folders.first { $0.path == job.dir }.map { (workspace.id, $0.id) } }.first
        guard let workspace = home?.0 ?? store.currentWorkspaceID ?? store.workspaces.first?.id,
              let session = store.addSession(toWorkspace: workspace, cwd: job.dir, command: command, name: job.id, wait: holds,
                                            folderID: home?.1) else {
            throw AutomationError("a session could not be opened")
        }
        center.sessions[key] = session.id
        show(terminalSession: session.id)
        return session.id
    }

    /// Asks for Touch ID or the password: a program that clicks for the user must not get this far.
    func allow(_ job: AutomationJob) async -> String? {
        guard let automations else { return "The automations are not available." }
        let secrets = Set(job.secretEnv.values).sorted().joined(separator: ", ")
        do {
            guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "let \(job.id) read \(secrets)") else { return "Not allowed." }
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            return nil
        } catch {
            return error.localizedDescription
        }
        let response = await automations.allow(job)
        return response.ok ? nil : response.error
    }
}
