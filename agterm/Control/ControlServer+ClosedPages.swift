import Foundation
import agtermCore

/// Reopen for closed pages, shared by `recent.open`, File ▸ Open Recent, Reopen Last Closed Item and the clock popover.
extension ControlServer: ClosedPageReopening {
    /// reopenClosedPage shows closed page `id` again over `store`'s active session, replacing a page shown there; a
    /// page another host opened goes back over the row it covered, through a click forwarded to that host, which
    /// alone can read the file. The entry leaves the list once the page is shown or asked for.
    func reopenClosedPage(_ id: UUID, in store: AppStore) -> ControlResponse {
        guard let page = library.closedPages.first(where: { $0.id == id }) else {
            return ControlResponse(ok: false, error: "no recent item \(id.uuidString)")
        }
        if page.host != nil { return reopenRemotePage(page) }
        guard let session = store.selectedSessionID.flatMap(store.session(withID:)), session.content == .terminal else {
            return ControlResponse(ok: false, error: "no terminal session to show the page over")
        }
        // closing a review would cancel it
        guard session.htmlOverlay?.source.reviewID == nil else {
            return ControlResponse(ok: false, error: "a review is open over the session: finish it first")
        }
        if session.htmlOverlay != nil, session.htmlOverlay?.replicaOf == nil { store.closeOverlay(session.id) }
        let response = openSessionOverlay(session.id.uuidString, window: nil, options: Self.reopenOptions(page))
        if response.ok { _ = library.takeClosedPage(id) }
        return response
    }

    /// recentOpenPage is `recent.open` for a closed page: `reopenClosedPage` answered as a `recentOpen`.
    func recentOpenPage(_ id: UUID, in store: AppStore) -> ControlResponse {
        guard let page = library.closedPages.first(where: { $0.id == id }) else { return reopenClosedPage(id, in: store) }
        let response = reopenClosedPage(id, in: store)
        guard response.ok, let session = response.result?.id.flatMap(UUID.init(uuidString:)),
              let window = library.windowID(forSession: session) else { return response }
        let open = ControlRecentOpen(item: ControlRecentItem(page), window: window.uuidString, complete: true)
        return ControlResponse(ok: true, result: ControlResult(id: session.uuidString, recentOpen: open))
    }

    private func reopenRemotePage(_ page: ClosedPage) -> ControlResponse {
        guard let row = page.session, let path = page.path, library.store(forSession: row)?.session(withID: row) != nil else {
            return ControlResponse(ok: false, error: "the session the page was shown over is closed")
        }
        let raw = page.line.map { "\(path):\($0)" } ?? path
        if let refusal = LinkOpener.shared.forward(RemoteLinkClick(raw: raw, session: row, pane: nil, mode: Self.reopenMode(page)), nil) {
            LinkOpener.shared.refuse(row, refusal)
            return ControlResponse(ok: false, error: "could not reopen \(page.title)")
        }
        _ = library.takeClosedPage(page.id)
        return ControlResponse(ok: true, result: ControlResult(id: row.uuidString))
    }

    /// reopenOptions opens a page as it was: a viewer page as a click would, an HTML file or web page with the options it
    /// was opened with, at the size it floated at.
    static func reopenOptions(_ page: ClosedPage) -> ControlSessionOverlayOpenOptions {
        let source: HtmlSource
        let path = page.path ?? ""
        switch page.kind {
        case .file: source = .file(path: path, grantRoot: page.grantRoot)
        case .url: source = page.url.map(HtmlSource.url) ?? .unreadable(reason: "no address")
        case .image: source = .image(path: path)
        case .markdown: source = .markdown(path: path)
        case .text: source = .text(path: path, line: page.line)
        case .document: source = .document(path: path)
        case .pdf: source = .pdf(path: path)
        case .files: source = .files(root: path)
        }
        let log = page.kind == .text && page.line == nil && TextPage.isLog(file: path)
        let viewer = source.kind.isViewer
        return ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: page.kind == .image ? nil : page.sizePercent,
                                                backgroundColor: nil, page: source, navigation: page.navigation,
                                                javascript: page.javascript, acceptFiles: page.acceptFiles, fileDrops: page.fileDrops == true,
                                                chromeless: page.chromeless, persistent: page.persistent, browse: page.browse, esc: page.esc,
                                                ctrlTab: page.ctrlTab == true, clicked: viewer || page.browse,
                                                textLog: log ? TextLog(tail: TextPage.defaultTail, follow: true) : nil)
    }

    /// reopenMode is the click mode a remote page's reopen is forwarded with, carrying the size it floated at.
    private static func reopenMode(_ page: ClosedPage) -> LinkOpenMode {
        switch page.sizePercent {
        case nil: .overlay
        case 95: .overlay95
        case 75: .overlay75
        case 50: .overlay50
        default: LinkOpener.shared.mode() == .browser ? .overlay95 : LinkOpener.shared.mode()
        }
    }
}

extension ControlServer {
    /// setSessionOverlayPin is `session.overlay.pin`, the strip's pin button for scripts; `result.text` is pinned or unpinned.
    func setSessionOverlayPin(_ target: String?, window: String?, mode: ControlToggleMode) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            switch store.setPagePinned(id, mode: mode) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let pinned): return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: pinned ? "pinned" : "unpinned"))
            }
        }
    }
}
