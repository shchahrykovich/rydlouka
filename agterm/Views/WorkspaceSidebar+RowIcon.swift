import agtermCore
import AppKit
import IconImage
import UniformTypeIdentifiers

/// The row menu's Icon submenu: choose an SVG or PNG for the row's normal state, the dark theme or the marked state,
/// or go back to the built-in glyph. The same seam as `session icon` and `workspace icon`.
extension WorkspaceSidebar.Coordinator {
    /// customIcon is the custom image a workspace row shows now: marked while in the focus set. Nil is the built-in glyph.
    func customIcon(_ workspace: Workspace) -> String? {
        customIcon(workspace.icon, marked: store.focusedWorkspaceIDs.contains(workspace.id))
    }

    /// customIcon is the custom image a session row shows now: marked while flagged in the tree, as the built-in fill is.
    func customIcon(_ session: Session) -> String? {
        customIcon(session.icon, marked: store.sidebarMode == .tree && session.flagged)
    }

    private func customIcon(_ icon: RowIcon?, marked: Bool) -> String? {
        RowIconImages.shared.shown(icon, marked: marked, dark: GhosttyApp.shared.terminalThemeIsDark, remote: store.remoteActions)
    }

    private struct IconMenuRequest {
        var sessionIDs: [UUID] = []
        var workspaceID: UUID?
        var marked: Bool?
        var dark: Bool?
        var clear = false
    }

    func iconMenuItem(forSessions ids: [UUID]) -> NSMenuItem {
        let hasIcon = ids.contains { id in store.session(withID: id).map { $0.icon != nil || $0.resource?.rule.symbol != nil } == true }
        let item = iconMenuItem(markedTitle: "Choose Image for Flagged…", hasIcon: hasIcon) {
            IconMenuRequest(sessionIDs: ids, marked: $0, dark: $1, clear: $2)
        }
        if ids.count == 1, let symbols = ids.first.flatMap(store.session(withID:)).flatMap(symbolMenuItem(for:)) { item.submenu?.insertItem(symbols, at: 0) }
        return item
    }

    func iconMenuItem(forWorkspace id: UUID) -> NSMenuItem {
        let hasIcon = store.workspaces.first { $0.id == id }?.icon != nil
        return iconMenuItem(markedTitle: "Choose Image for Focused…", hasIcon: hasIcon) { IconMenuRequest(workspaceID: id, marked: $0, dark: $1, clear: $2) }
    }

    private func iconMenuItem(markedTitle: String, hasIcon: Bool,
                              request: (_ marked: Bool?, _ dark: Bool?, _ clear: Bool) -> IconMenuRequest) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let entries: [(String, IconMenuRequest)] = [
            ("Choose Image…", request(false, nil, false)),
            ("Choose Image for Dark Theme…", request(false, true, false)),
            (markedTitle, request(true, nil, false)),
        ]
        for (title, choice) in entries {
            let item = NSMenuItem(title: title, action: #selector(menuChooseIcon(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let clear = NSMenuItem(title: "Use Built-in Icon", action: #selector(menuChooseIcon(_:)), keyEquivalent: "")
        clear.target = self
        clear.representedObject = request(nil, nil, true)
        clear.isEnabled = hasIcon
        submenu.addItem(clear)
        let icon = NSMenuItem(title: "Icon", action: nil, keyEquivalent: "")
        icon.submenu = submenu
        return icon
    }

    @objc private func menuChooseIcon(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? IconMenuRequest else { return }
        guard !choice.clear else {
            applyIcon(RowIconRequest(image: nil), to: choice)
            for id in choice.sessionIDs where store.session(withID: id)?.resource?.rule.symbol != nil { setSymbol("", of: id) }
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.svg, .png]
        panel.allowsMultipleSelection = false
        panel.message = "An SVG up to \(RowIconFormat.maxBytes / 1024) KB, or a PNG of any size."
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            guard let file = try? Data(contentsOf: url) else {
                self?.showIconRefusal("Cannot read \(url.lastPathComponent).")
                return
            }
            let data = IconImage.fitted(file, maxPixels: RowIconFormat.maxPixels, maxBytes: RowIconFormat.maxBytes)
            if case .failure(let rejection) = RowIconFormat.detect(data) {
                self?.showIconRefusal(rejection.message)
                return
            }
            self?.applyIcon(RowIconRequest(image: data, marked: choice.marked, dark: choice.dark), to: choice)
        }
        if let window = outlineView?.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    private func applyIcon(_ icon: RowIconRequest, to choice: IconMenuRequest) {
        if let workspaceID = choice.workspaceID {
            if actions.sendWorkspaceIcon(icon, to: workspaceID, in: store) { return }
        } else if actions.sendIcon(icon, forSessions: choice.sessionIDs, in: store) {
            return
        }
        switch icon.update(in: RowIconImages.shared.store) {
        case .failure(let rejection):
            showIconRefusal(rejection.message)
        case .success(let update):
            if let workspaceID = choice.workspaceID {
                store.setIcon(update, forWorkspace: workspaceID)
            } else {
                for id in choice.sessionIDs { store.setIcon(update, forSession: id) }
            }
        }
    }

    private func showIconRefusal(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "This image cannot be used as an icon"
        alert.informativeText = message
        if let window = outlineView?.window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
