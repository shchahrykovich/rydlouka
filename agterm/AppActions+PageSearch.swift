import AppKit
import agtermCore

extension AppActions {
    /// coverTakesSearch is true when what sits on top owns ⌘F, so the terminal behind it never opens or closes its
    /// search: the quick terminal holding the keys, a view shown in place of the terminal, or a shown page or program overlay over the pane the user is in,
    /// full or floating. A native text or markdown page opens or closes its own Find; every other cover keeps the key
    /// and does nothing with it.
    func coverTakesSearch() -> Bool {
        if quickTerminal.holdsKey { return true }
        if !terminalZoomActive, let store, store.windowView != .terminal {
            if let folder = store.shownFolderID, let browser = store.shownBrowser {
                if store.folderList(of: folder) == .sizes { store.setFolderList(.files, of: folder) }
                browser.searchRequests += 1
            }
            return true
        }
        guard let session = store?.activeSession, session.visibleCover != nil else { return false }
        if let page = session.topmostHtmlOverlay, [.text, .markdown].contains(page.source.kind) {
            let shown = HtmlOverlayRegistry.shared.existing(page.id)
            if let native = shown as? NativeTextPage { native.toggleSearch() } else { shown?.focusSearch() }
        }
        return true
    }
}
