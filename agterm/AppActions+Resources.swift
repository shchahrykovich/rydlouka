import agtermCore
import AppKit

/// The pages, terminal apps and automations of a workspace, for the sidebar's sheet and menus and for `resource.*`.
extension AppActions {
    static var loginShell: String { ZmxLaunch.passwordDatabaseLoginShell() ?? "/bin/zsh" }

    func addResource(_ kind: ResourceCommand.Kind, _ edit: ResourceEdit, at place: ResourcePlace, in store: AppStore) throws -> UUID {
        if let symbol = edit.symbol { try checkSymbol(symbol) }
        switch kind {
        case .page(let url):
            return try store.addPage(url, named: edit.name, rule: edit.applied(to: ResourceRule()), at: place).get().id
        case .app:
            var rule = edit.applied(to: ResourceRule(shell: Self.loginShell))
            let directory = rule.directory ?? place.folder.flatMap { store.folder(withID: $0)?.folder.path }
                ?? resolvedNewSessionCwd(in: place.workspace, store: store)
            rule.directory = try Self.existing(directory)
            return try store.addTerminalApp(named: edit.name, rule: rule, at: place).get().id
        case .automation(let job):
            if let jobs = automations?.snapshot?.jobs, !jobs.contains(where: { $0.id == job }) { throw ResourceRefusal("no automation \(job)") }
            guard automations?.snapshot != nil else { throw ResourceRefusal("there are no automations yet") }
            return try store.addAutomation(job, toWorkspace: place.workspace).get().id
        }
    }

    /// The rule of a resource, or the one a plain session gets: the program that runs in it now.
    func resourceRule(of session: Session) -> ResourceRule {
        if let rule = session.resource?.rule { return rule }
        guard session.content == .terminal else { return ResourceRule() }
        let program = ResourceMonitor.shared.program(of: session)
        return ResourceRule(command: program?.line, directory: program?.directory ?? session.effectiveCwd, shell: Self.loginShell)
    }

    func changeResource(_ id: UUID, _ edit: ResourceEdit, in store: AppStore) throws {
        guard let session = store.session(withID: id) else { throw ResourceRefusal("no such session") }
        var edit = edit
        if let symbol = edit.symbol { try checkSymbol(symbol) }
        if edit.url != nil, session.content != .page { throw ResourceRefusal("a terminal app has no address") }
        if edit.command != nil, session.content == .page { throw ResourceRefusal("a page has no command") }
        if let directory = edit.directory { edit.directory = try Self.existing(directory) }
        let rule = edit.applied(to: resourceRule(of: session))
        if session.content == .terminal, rule.command == nil { throw ResourceRefusal("no program runs in the session now, so a command is needed") }
        try store.setResource(id, rule: rule, url: edit.url).get()
        // an image would hide the symbol
        if edit.symbol != nil, session.icon != nil, case .success(let update) = RowIconRequest(image: nil).update(in: RowIconImages.shared.store) {
            store.setIcon(update, forSession: id)
        }
        if let name = edit.name { store.renameSession(id, to: name) }
    }

    private static func existing(_ directory: String) throws -> String {
        let path = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ResourceRefusal("no folder \(directory)")
        }
        return path
    }

    private func checkSymbol(_ name: String) throws {
        if !name.isEmpty, RowButtonImages.symbol(name) == nil { throw ResourceRefusal("no SF Symbol named \(name) on this Mac") }
    }

    /// Opens Automations on the job.
    func showAutomation(_ job: String, in store: AppStore) {
        NotificationCenter.default.post(name: .agtermShowAutomation, object: store, userInfo: ["job": job])
        store.setWindowView(.automations)
    }
}

extension Notification.Name {
    /// Chooses a job in the Automations of the window whose `AppStore` is the object.
    static let agtermShowAutomation = Notification.Name("agterm.showAutomation")
}
