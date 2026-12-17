import Foundation
import agtermCore

/// ClosedPageReopening shows a closed page again; `ControlServer` implements it, so the GUI and `recent.open` share it.
@MainActor
protocol ClosedPageReopening: AnyObject {
    func reopenClosedPage(_ id: UUID, in store: AppStore) -> ControlResponse
}

extension AppActions {
    /// openClosedPage shows closed page `id` over the frontmost window's session, or, for a page another host opened,
    /// selects the row it covered first, where it opens again. A refusal is a failed command, since nothing opened.
    func openClosedPage(_ id: UUID) {
        guard uiActionsEnabled, let pageReopener else { return }
        if let page = library.closedPages.first(where: { $0.id == id }), page.host != nil, let row = page.session,
           let owner = library.store(forSession: row), let window = library.windowID(for: owner) {
            owner.selectSession(row)
            revealRestoredWindow(window)
        }
        guard let store = library.activeStore else { return }
        let reply = pageReopener.reopenClosedPage(id, in: store)
        guard !reply.ok else { return }
        NotificationManager.shared.notifyCommandFailure(name: "Reopen Closed Page", detail: reply.error ?? "not reopened")
    }

    /// newestClosedPage is the newest closed page when it is newer than every closed session the frontmost window offers.
    var newestClosedPage: ClosedPage? {
        guard let page = library.closedPages.first else { return nil }
        let sessions: [Date]
        if let server = serverRecentItems {
            sessions = server.map { Date(timeIntervalSince1970: $0.closedAt) }
        } else {
            sessions = library.recentClosedItems.map(\.closedAt) + library.remoteRecentClosedItems.map(\.closedAt)
        }
        return sessions.allSatisfy { $0 < page.closedAt } ? page : nil
    }
}
