import agtermCore
import AppKit
import SwiftUI

extension AppActions {
    /// Close session `id` in `store` from a GUI surface (the sidebar row's Close), honoring the "Confirm
    /// before closing a session" setting. `store` is passed in so a background window's sidebar closes ITS
    /// session; ⌘W/menu/palette use `closeActiveSession`, and the control `session.close` never prompts.
    func closeSession(_ id: UUID, removing: Bool = false, in store: AppStore) {
        guard uiActionsEnabled else { return }
        confirmAndCloseSession(id, removing: removing, in: store)
    }

    /// closePageSession closes page row `id` for its page's `window.close()` with the usual confirmation; false
    /// only while a picker is pending in the page's own window, true once it closed or was cancelled.
    func closePageSession(_ id: UUID, in store: AppStore) -> Bool {
        if PickRegistry.shared.controller(for: library.windowID(for: store))?.modalPending == true { return false }
        confirmAndCloseSession(id, in: store)
        return true
    }

    /// A page or terminal app of a workspace is only stopped, unless `removing` takes its row away.
    func confirmAndCloseSession(_ id: UUID, removing: Bool = false, in store: AppStore) {
        guard let session = store.session(withID: id) else { return }
        if closeRemote([id], in: store) { return }
        let stops = session.resource != nil && !removing
        if stops, session.isStopped { return }
        guard confirmClose(session, verb: stops ? "Stop" : session.resource != nil ? "Remove" : "Close",
                           text: stops ? "Its row stays in the sidebar." : closeConfirmationText(for: [session], companions: store.companions(of: id))) else { return }
        if stops {
            store.stopResource(id)
        } else if closeGraceUndoEnabled {
            withAnimation(.easeInOut(duration: 0.16)) {
                _ = store.softCloseSession(id)
            }
        } else {
            store.closeSession(id)
        }
    }

    /// A native warning confirm before closing `session`, gated by `AppSettings.confirmCloseSession`. Returns
    /// whether to proceed: true with no prompt when the setting is off or under XCUITest (a modal hangs it).
    private func confirmClose(_ session: Session, verb: String, text: String) -> Bool {
        guard settingsModel?.settings.confirmCloseSession == true,
              !ContentView.shouldBypassCloseConfirmation else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(verb) “\(session.displayName)”?"
        alert.informativeText = text
        alert.addButton(withTitle: verb)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
