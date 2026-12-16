import agtermCore
import AppKit

/// Local-only pasteboard types: the row of an automation, and a job dragged from the list of Automations.
let automationPasteboardType = NSPasteboard.PasteboardType("com.shchahrykovich.rydlouka.automation")
let automationJobPasteboardType = NSPasteboard.PasteboardType(AutomationDrag.type)

enum AutomationDrag {
    static let type = "com.shchahrykovich.rydlouka.automation-job"

    static func provider(_ job: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .ownProcess) { done in
            done(Data(job.utf8), nil)
            return nil
        }
        return provider
    }
}

/// The pages, terminal apps and automations of a workspace: their rows, menus and drops.
extension WorkspaceSidebar.Coordinator {
    // MARK: - Automation rows

    /// The jobs a workspace shows; one that is gone from Automations has no row.
    func automationRows(of workspace: Workspace) -> [WorkspaceAutomation] {
        guard store.sidebarMode == .tree else { return [] }
        guard let jobs = actions.automations?.snapshot?.jobs else { return workspace.automations }
        return workspace.automations.filter { link in jobs.contains { $0.id == link.job } }
    }

    func automationNode(_ id: UUID) -> AutomationNode? {
        store.automation(withID: id).flatMap { actions.automations?.node($0.link.job) }
    }

    func automationInfo(_ id: UUID) -> [SessionInfoSpan]? { automationNode(id).map { AutomationText.row($0) } }

    func automationContents(of workspace: Workspace) -> [(UUID, RowContent)] {
        automationRows(of: workspace).map { link in
            let node = actions.automations?.node(link.job)
            return (link.id, RowContent(label: link.job, unseen: 0, icon: node?.job.icon?.imageName(marked: false, dark: GhosttyApp.shared.terminalThemeIsDark),
                                        info: node.map { AutomationText.row($0) }, active: node?.activeRun != nil))
        }
    }

    func configureAutomation(_ cell: SidebarCellView, for node: SidebarNode, info: [SessionInfoSpan]?) {
        cell.statusIcon.apply(AgentIndicator())
        cell.setProgress(nil)
        cell.setCompanionMarker([])
        cell.tint = nil
        let size = GhosttyApp.shared.sidebarFontSize
        cell.textField?.stringValue = store.automation(withID: node.id)?.link.job ?? ""
        cell.textField?.font = .systemFont(ofSize: size)
        cell.imageView?.image = automationNode(node.id).flatMap { AutomationJobGlyph.image(of: $0.job) } ?? ResourceSymbols.icon(WindowView.automations.symbolName)
        if let info { (cell as? SidebarInfoCellView)?.apply(spans: info, base: size, density: GhosttyApp.shared.sidebarDensity) }
    }

    private func openInAutomations(_ node: SidebarNode) {
        guard let job = store.automation(withID: node.id)?.link.job else { return }
        actions.showAutomation(job, in: store)
    }

    // MARK: - Dropping an automation

    private enum AutomationDrop { case row(UUID, UUID), job(String, UUID) }

    private func automationDrop(from info: NSDraggingInfo, onto workspace: UUID?) -> AutomationDrop? {
        guard let workspace, let target = store.namedWorkspaces.first(where: { $0.id == workspace }), store.takesFoldersAndChannels else { return nil }
        let pasteboard = info.draggingPasteboard
        if let id = pasteboard.string(forType: automationPasteboardType).flatMap(UUID.init(uuidString:)) {
            guard let (link, home) = store.automation(withID: id), home.id != workspace,
                  !target.automations.contains(where: { $0.job == link.job }) else { return nil }
            return .row(id, workspace)
        }
        guard let job = pasteboard.string(forType: automationJobPasteboardType), !target.automations.contains(where: { $0.job == job }) else { return nil }
        return .job(job, workspace)
    }

    func carriesAutomation(_ info: NSDraggingInfo) -> Bool {
        info.draggingPasteboard.availableType(from: [automationPasteboardType, automationJobPasteboardType]) != nil
    }

    func validateAutomationDrop(_ info: NSDraggingInfo, onto workspace: UUID?, in outline: NSOutlineView) -> NSDragOperation {
        guard let drop = automationDrop(from: info, onto: workspace), let workspace else { return [] }
        outline.setDropItem(workspaceNode(forID: workspace), dropChildIndex: SidebarDrop.onItemIndex)
        if case .row = drop { return .move }
        return .copy
    }

    func acceptAutomationDrop(_ info: NSDraggingInfo, onto workspace: UUID?) -> Bool {
        switch automationDrop(from: info, onto: workspace) {
        case .row(let id, let workspace): return store.moveAutomation(id, toWorkspace: workspace)
        case .job(let job, let workspace):
            guard case .success = store.addAutomation(job, toWorkspace: workspace) else { return false }
            // the row would otherwise appear out of sight
            actions.setWorkspaceExpanded(workspace, expanded: true, in: store)
            return true
        case nil: return false
        }
    }

    // MARK: - Menus

    private final class ResourceRequest {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    private func item(_ title: String, enabled: Bool = true, run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(menuResource(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = ResourceRequest(run)
        item.isEnabled = enabled
        return item
    }

    @objc private func menuResource(_ sender: NSMenuItem) { (sender.representedObject as? ResourceRequest)?.run() }

    func addResourceItems(toWorkspace id: UUID, folder: WorkspaceFolder? = nil) -> [NSMenuItem] {
        let takes = store.takesFoldersAndChannels
        return [
            item("Add Web Page…", enabled: takes) { [weak self] in self?.showResourceSheet(.addPage(workspace: id, folder: folder)) },
            item("Add Terminal App…", enabled: takes) { [weak self] in self?.showResourceSheet(.addApp(workspace: id, folder: folder)) },
        ]
    }

    func addAutomationItem(toWorkspace id: UUID) -> NSMenuItem {
        let present = Set(store.workspaces.first { $0.id == id }?.automations.map(\.job) ?? [])
        let jobs = actions.automations?.nodes.map(\.id) ?? []
        let item = NSMenuItem(title: "Add Automation", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for job in jobs {
            let choice = self.item(job, enabled: !present.contains(job)) { [weak self] in
                guard let self, case .success = store.addAutomation(job, toWorkspace: id) else { return }
                actions.setWorkspaceExpanded(id, expanded: true, in: store)
            }
            choice.state = present.contains(job) ? .on : .off
            submenu.addItem(choice)
        }
        item.submenu = submenu
        item.isEnabled = store.takesFoldersAndChannels && !jobs.isEmpty
        return item
    }

    func automationMenu(for node: SidebarNode) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let job = automationNode(node.id)
        if let run = job?.activeRun {
            menu.addItem(item("Stop") { [weak self] in self?.perform(.cancel(run.id, force: false)) })
        } else {
            menu.addItem(item("Run Now", enabled: job != nil) { [weak self] in job.map { self?.perform(.run($0.id, early: false)) } })
        }
        menu.addItem(item("Open in Automations") { [weak self] in self?.openInAutomations(node) })
        let copy = NSMenuItem(title: "Copy Name", action: #selector(menuCopyName(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = node
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(item("Remove from Workspace") { [weak self] in self?.store.removeAutomation(node.id) })
        return menu
    }

    private func perform(_ command: AutomationCommand) {
        guard let center = actions.automations else { return }
        Task { @MainActor [weak self] in
            let response = await center.perform(command)
            if !response.ok { self?.showResourceFailure(response.error ?? "The automation could not be changed.") }
        }
    }

    /// Start, Stop and Edit of a page or terminal app; a plain terminal offers to become one.
    func resourceItems(for session: Session) -> [NSMenuItem] {
        guard store.takesFoldersAndChannels, session.remoteHost == nil else { return [] }
        let id = session.id
        guard session.resource != nil else {
            guard session.content == .terminal else { return [] }
            return [item("Make Terminal App…") { [weak self] in self?.showResourceSheet(.edit(session: id)) }, .separator()]
        }
        let toggle = session.isStopped
            ? item("Start") { [weak self] in self?.store.startResource(id) }
            : item("Stop") { [weak self] in self?.store.stopResource(id) }
        return [toggle, item(session.content == .page ? "Edit Web Page…" : "Edit Terminal App…") { [weak self] in
            self?.showResourceSheet(.edit(session: id))
        }, .separator()]
    }

    /// The symbols of a page or terminal app, in its Icon menu.
    func symbolMenuItem(for session: Session) -> NSMenuItem? {
        guard let rule = session.resource?.rule else { return nil }
        let id = session.id
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (name, title) in ResourceSymbols.choices {
            let choice = item(title) { [weak self] in self?.setSymbol(name, of: id) }
            choice.image = ResourceSymbols.icon(name)
            choice.state = rule.symbol == name ? .on : .off
            submenu.addItem(choice)
        }
        let item = NSMenuItem(title: "Symbol", action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    func setSymbol(_ name: String, of id: UUID) {
        var edit = ResourceEdit()
        edit.symbol = name
        do { try actions.changeResource(id, edit, in: store) } catch { showResourceFailure(error.localizedDescription) }
    }

    // MARK: - The sheet

    func showResourceSheet(_ subject: ResourceSheet.Subject) {
        guard let window = outlineView?.window, window.attachedSheet == nil,
              let form = ResourceForm(subject, store: store, actions: actions) else { return NSSound.beep() }
        ResourceSheet.present(form, in: window)
    }

    private func showResourceFailure(_ message: String) {
        guard let window = outlineView?.window else { return NSSound.beep() }
        let alert = NSAlert()
        alert.messageText = AutomationText.capitalized(message)
        alert.beginSheetModal(for: window)
    }
}
