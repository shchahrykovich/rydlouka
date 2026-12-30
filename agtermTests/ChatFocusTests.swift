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

    /// Refuses the first text field, as SwiftUI's window does while it is still putting the field in.
    private final class SlowWindow: NSWindow {
        private(set) var hasRefused = false

        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            guard !hasRefused, responder is NSTextField else { return super.makeFirstResponder(responder) }
            hasRefused = true
            return false
        }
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
                            .id(channel.number)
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
        // SwiftUI joins two changes of the focus into none in some of the rounds
        for round in 1...12 {
            XCTAssertTrue(window.makeFirstResponder(message))
            store.showChat(chat)
            try await fieldTakesTheKeyboard(after: "click \(round) after its text took the keyboard")
        }
    }

    func testAChatAsksAgainWhenTheWindowRefusesItsNewField() async throws {
        let window = SlowWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        self.window = window
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Page(store: store, center: center, actions: actions))
        window.makeKeyAndOrderFront(nil)

        store.setWindowView(.chat)
        try await fieldTakesTheKeyboard(after: "refused once")
        XCTAssertTrue(window.hasRefused)
    }
}
