import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Real mouse events over a mounted sidebar, where AppKit itself decides between a drag and a selection.
@MainActor
final class SidebarPlaceDragTests: ChatTestCase {
    /// The host app is never active, and a table in a window that is not key ignores the mouse.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private var window: NSWindow!
    private var outline: SidebarOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!

    override func tearDown() async throws {
        window?.orderOut(nil)
        (window, outline, coordinator) = (nil, nil, nil)
        try await super.tearDown()
    }

    func testADragFromAChannelSelectsNoSessions() throws {
        let channel = try XCTUnwrap(chats.channel(try channel()))
        let sessions = try makeSessions()
        buildSidebar()

        try drag(from: row(channel.id), to: row(sessions[2].id))
        XCTAssertEqual(store.sidebarSelectionIDs, [sessions[0].id])
        XCTAssertLessThanOrEqual(outline.selectedRowIndexes.count, 1)
    }

    func testAShiftClickStillSelectsSeveralSessions() throws {
        let sessions = try makeSessions()
        buildSidebar()

        let point = try center(ofRow: row(sessions[2].id))
        NSApp.postEvent(try event(.leftMouseUp, at: point, flags: .shift), atStart: false)
        outline.mouseDown(with: try event(.leftMouseDown, at: point, flags: .shift))
        XCTAssertEqual(store.sidebarSelectionIDs, sessions.map(\.id))
    }

    /// Three sessions after the folders; the first one is selected.
    private func makeSessions() throws -> [Session] {
        let sessions = try (0..<3).map { _ in try XCTUnwrap(store.addSession(toWorkspace: work, cwd: "/tmp", select: false)) }
        store.selectSession(sessions[0].id)
        return sessions
    }

    private func drag(from start: Int, to end: Int) throws {
        for row in start + 1 ... end { NSApp.postEvent(try event(.leftMouseDragged, at: center(ofRow: row)), atStart: false) }
        NSApp.postEvent(try event(.leftMouseUp, at: center(ofRow: end)), atStart: false)
        outline.mouseDown(with: try event(.leftMouseDown, at: center(ofRow: start)))
    }

    private func center(ofRow row: Int) throws -> NSPoint {
        let rect = outline.rect(ofRow: row)
        return outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func row(_ id: UUID) throws -> Int {
        try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id }, "no row for \(id)")
    }

    private func buildSidebar() {
        outline = SidebarOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.headerView = nil
        outline.allowsMultipleSelection = true
        outline.target = coordinator
        outline.action = #selector(WorkspaceSidebar.Coordinator.handleSingleClick(_:))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        scroll.documentView = outline
        window = KeyWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.rebuildAndReload()
        coordinator.syncSelection()
        scroll.layoutSubtreeIfNeeded()
    }
}
