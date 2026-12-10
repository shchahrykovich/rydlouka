import agtermCore
import AppKit

/// The chats, as the sidebar, the chat view and the control API reach them.
extension AppActions {
    var chats: Chats? { chatCenter?.chats }

    func showChatFailure(_ error: any Error, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "This did not work"
        alert.informativeText = error.localizedDescription
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    /// Asks first: nothing in the app brings the messages back.
    func deleteChannel(_ channel: ChatChannel, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Delete \(channel.title)?"
        alert.informativeText = "Its messages are no longer shown. The sessions of its agents stay open."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard let window else {
            if alert.runModal() == .alertFirstButtonReturn { removeChannel(channel, in: nil) }
            return
        }
        alert.beginSheetModal(for: window) { [weak self, weak window] answer in
            if answer == .alertFirstButtonReturn { self?.removeChannel(channel, in: window) }
        }
    }

    private func removeChannel(_ channel: ChatChannel, in window: NSWindow?) {
        do { try removeChat(channel.number) } catch { showChatFailure(error, in: window) }
    }

    /// Removes a channel; a window that shows it returns to the terminal.
    func removeChat(_ number: Int) throws {
        guard let chatCenter else { return }
        try chatCenter.chats.remove(number)
        chatCenter.stop(number)
        for id in library.openIDs() {
            if let store = library.store(for: id), store.shownChat?.number == number { store.setWindowView(.terminal) }
        }
    }
}
