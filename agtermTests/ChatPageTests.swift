import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ChatPageTests: ChatTestCase {
    private static let long = "A sentence with enough words in it to fill the line of a chat and go on. "
    private static let messages = [
        "paragraphs": "\(long)\(long)\(long)\n\n\(long)\(long)",
        "bullets": "Done:\n\n- \(long)\(long)\n- short\n- \(long)\(long)\(long)",
        "numbers": "Do this:\n\n1. short\n2. \(long)\(long)\n3. \(long)\(long)",
        "nested list": "- \(long)\(long)\n  - \(long)\(long)\n  - short\n\n    \(long)\(long)",
        "table": "| a | b | c |\n|---|---|---|\n| x | \(long)\(long) | \(long)\(long) |\n| y | z | \(long) |",
        "table in a list": "- \(long)\n\n  | a | b |\n  |---|---|\n  | x | \(long)\(long) |",
        "code": "```\nlet a = 1\n\(long)\(long)\n```",
        "quote": "> \(long)\(long)\n>\n> - \(long)\(long)"
    ]

    private var window: NSWindow!

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    private func open(_ number: Int) throws -> NSScrollView {
        window?.close()
        let channel = try XCTUnwrap(chats.channel(number))
        let host = NSHostingView(rootView: ChatPage(center: center, channel: channel, chromeText: .white, actions: actions, keyboardFree: false, onClose: {}))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return try XCTUnwrap(Self.views(in: host).compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height })
    }

    private static func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    private func endOfTheText(_ document: NSView) -> CGFloat {
        Self.views(in: document).filter { "\(type(of: $0))".contains("TextInteraction") }.map { $0.convert($0.bounds, to: document).maxY }.max() ?? 0
    }

    func testEveryKindOfMessageScrollsToItsEnd() throws {
        for (kind, text) in Self.messages.sorted(by: { $0.key < $1.key }) {
            let number = try chats.create(kind.replacingOccurrences(of: " ", with: "-"), in: work).number
            try chats.post(text, to: number, author: .assistant, name: "Rydlouka")
            try chats.post("The last message.", to: number, author: .user, name: "You")
            for width in [1180.0, 560] {
                let scroll = try open(number)
                window.setContentSize(NSSize(width: width, height: 500))
                window.contentView?.layoutSubtreeIfNeeded()
                let document = try XCTUnwrap(scroll.documentView), end = endOfTheText(document)
                XCTAssertGreaterThan(end, 0)
                XCTAssertEqual(document.frame.height, end + ChatLayout.bubbleBottom + 16, accuracy: 2, "\(kind) at \(width): text below the end of the scroll view")
            }
        }
    }
}
