import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ChatFocusTests: ChatTestCase {
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    private struct Page: View {
        let store: AppStore
        let center: ChatCenter
        let actions: AppActions

        var body: some View {
            if store.windowView != .terminal {
                WindowViewPage(view: store.windowView, chromeText: .white, terminalColor: .black, keyboardFree: true, onClose: {}, content: {
                    if let channel = store.shownChat.flatMap({ center.chats.channel($0.number) }) {
                        ChatPage(center: center, channel: channel, chromeText: .white, actions: actions, keyboardFree: true,
                                 request: store.chatRequests, onClose: {})
                    }
                })
            }
        }
    }

    private var window: NSWindow!

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    private static func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func fieldTakesTheKeyboard(after step: String) async throws {
        try await wait(step) { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
    }

    func testAClickOnAChatPutsTheKeyboardInItsField() async throws {
        let number = try channel(), chat = ShownChat(number: number, workspace: work)
        try chats.post("Select me.", to: number, author: .assistant, name: "Rydlouka")
        let host = NSHostingView(rootView: Page(store: store, center: center, actions: actions))
        window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)

        store.showChat(chat)
        try await fieldTakesTheKeyboard(after: "opened")
        let message = try XCTUnwrap(Self.views(in: host).first { ($0 as? NSTextView)?.string.contains("Select me.") == true })
        XCTAssertTrue(window.makeFirstResponder(message))
        store.showChat(chat)
        try await fieldTakesTheKeyboard(after: "clicked again after its text took the keyboard")
    }
}
