import agtermCore
import AppKit

/// The hover buttons of a workspace or folder row: which ones it shows, how they look and what a click does.
extension WorkspaceSidebar.Coordinator {
    /// The buttons are looked up when the pointer comes, so a change in Settings needs no new row.
    func showRowButtons(in cell: SidebarCellView) {
        guard let strip = cell.rowButtons, let outline = outlineView, case let row = outline.row(for: cell), row >= 0,
              let node = outline.item(atRow: row) as? SidebarNode, let owner = rowButtonOwner(of: node) else { return }
        let buttons = store.rowButtons(of: owner) ?? RowButton.defaults(for: owner.place)
        strip.show(buttons.filter { isShown($0, on: node) }.map { look(of: $0, on: node) }, target: self, action: #selector(rowButtonClicked(_:)))
    }

    private func rowButtonOwner(of node: SidebarNode) -> RowButtonOwner? {
        switch node.kind {
        case .workspace: .workspace(node.id)
        case .folder: .folder(node.id)
        case .session, .channel, .automation: nil
        }
    }

    private func isShown(_ button: RowButton, on node: SidebarNode) -> Bool {
        guard let builtin = button.builtin else { return true }
        let place: RowButtonPlace = node.kind == .folder ? .folder : .workspace
        guard builtin.fits(place), AppActions.hiddenInSettings(builtin) == false else { return false }
        let takesPlaces = store.showsOrdinaryTree && store.takesFoldersAndChannels
        return switch builtin {
        case .channel: takesPlaces && actions.chats != nil
        case .folder: takesPlaces
        case .open: node.kind == .folder || mergedFolder(ofRow: node) != nil
        case .claude: actions.claudeUsage != nil
        case .terminal: true
        }
    }

    private func look(of button: RowButton, on node: SidebarNode) -> RowButtonStrip.Look {
        let title = button.builtin == .open && button.label == nil ? "Open in \(FolderOpener.chosenName)" : button.title
        let prefix = node.kind == .folder ? "folder" : "workspace"
        let identifier = switch button.builtin {
        case .channel: "\(prefix)-new-channel"
        case .folder: "\(prefix)-add-folder"
        case .open: node.kind == .folder ? "folder-open" : "workspace-open-folder"
        case .claude: "\(prefix)-new-claude"
        case .terminal: "\(prefix)-add-session"
        case nil: "row-button-\(button.id)"
        }
        let isEnabled = switch button.builtin {
        case .terminal: !store.serverActionsBlocked
        // Claude Code runs on this Mac, so a window of another host's sessions shows the button disabled
        case .claude: !store.isRemoteWindow
        default: true
        }
        return .init(button: button, title: title, identifier: identifier, image: RowButtonImages.image(for: button), isEnabled: isEnabled)
    }

    @objc func rowButtonClicked(_ sender: NSButton) {
        guard let button = (sender as? RowButtonStrip.Button)?.button, let outline = outlineView,
              case let row = outline.row(for: sender), row >= 0, let node = outline.item(atRow: row) as? SidebarNode else { return }
        // the click must not fold the row too
        cancelRequestedFold(of: node.id)
        foldBack.clickedAt = ProcessInfo.processInfo.systemUptime
        switch button.builtin {
        case .channel: newChannel(in: node.id)
        case .folder:
            // the panel takes the mouse, so the row gets no exit
            (sender.superview as? RowButtonStrip)?.hide()
            pickFolder(forWorkspace: node.id)
        case .open: shownFolder(of: node).map { openFolder($0) }
        case .claude:
            if let place = store.folder(withID: node.id) {
                actions.newClaudeSession(inWorkspace: place.workspace.id, folder: place.folder, of: store)
            } else {
                actions.newClaudeSession(inWorkspace: node.id, folder: mergedFolder(ofRow: node), of: store)
            }
        case .terminal: if node.kind == .folder { addSession(inFolder: node.id) } else { addSession(fromRow: node) }
        case nil: pressOwnButton(button, on: node)
        }
    }

    private func pressOwnButton(_ button: RowButton, on node: SidebarNode) {
        guard let owner = rowButtonOwner(of: node), let place = actions.rowPlace(of: owner, in: store) else { return }
        let window = outlineView?.window
        Task { @MainActor in
            do { try await actions.press(button, at: place, in: store, select: true) } catch {
                guard let window else { return NSSound.beep() }
                let alert = NSAlert()
                alert.messageText = "The button “\(button.title)” did not work"
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window, completionHandler: nil)
            }
        }
    }
}

/// The pictures of the row buttons. The images of one look stay the same object, so a strip sees that nothing changed.
@MainActor
enum RowButtonImages {
    private static var symbols: [String: NSImage] = [:]
    private static let spark = SparkGlyph.image()

    static func image(for button: RowButton) -> NSImage? {
        if let image = button.image.flatMap(RowIconImages.shared.image(named:)) { return image }
        if let symbol = button.symbol.flatMap(symbol) { return symbol }
        switch button.action {
        case .builtin(.channel): return symbol(WindowView.chat.symbolName)
        case .builtin(.folder): return symbol(WindowView.folder.symbolName)
        case .builtin(.open): return symbol(InterfaceElement.folderOpen.symbolName!)
        case .builtin(.claude): return spark
        case .builtin(.terminal): return symbol(InterfaceElement.workspaceAddSession.symbolName!)
        case .session: return symbol("play")
        case .run: return symbol("bolt")
        case .app(let name): return appIcon(name) ?? symbol("app.dashed")
        }
    }

    static func symbol(_ name: String) -> NSImage? {
        if let known = symbols[name] { return known }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        image?.isTemplate = true
        symbols[name] = image
        return image
    }

    private static var apps: [String: NSImage] = [:]

    private static func appIcon(_ name: String) -> NSImage? {
        // an app removed since must not keep its icon
        guard let app = FolderOpener.resolve(name) else { return nil }
        if let known = apps[app.url.path] { return known }
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        icon.size = NSSize(width: 16, height: 16)
        let quiet = icon.muted(saturation: 0.7)
        apps[app.url.path] = quiet
        return quiet
    }
}
