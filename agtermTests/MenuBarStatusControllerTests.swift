import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class MenuBarStatusControllerTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var delegate: AppDelegate!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-menu-bar-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        delegate = AppDelegate()
        delegate.library = library
        delegate.actions = AppActions(library: library)
    }

    override func tearDown() async throws {
        delegate.menuBar?.apply(shown: false)
        delegate.dockMenuActionTargets.removeAll()
        delegate = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testTheIconOpensTheDockMenu() throws {
        delegate.installMenuBar(library: library)
        let item = try XCTUnwrap(delegate.menuBar?.statusItem)
        let menu = try XCTUnwrap(item.menu)
        menu.delegate?.menuNeedsUpdate?(menu)

        XCTAssertEqual(menu.items.map(\.title), delegate.buildDockMenu().items.map(\.title))
        XCTAssertTrue(menu.items.map(\.title).contains("New Window"))
        XCTAssertTrue(item.button?.image?.isTemplate == true)
    }

    func testHidingTheElementRemovesTheIconAndShowingBringsItBack() throws {
        delegate.installMenuBar(library: library)
        let controller = try XCTUnwrap(delegate.menuBar)
        controller.apply(shown: false)
        XCTAssertNil(controller.statusItem)
        controller.apply(shown: true)
        XCTAssertNotNil(controller.statusItem)
    }

    func testTheIconIsDottedWhileASessionNeedsAttention() throws {
        delegate.installMenuBar(library: library)
        let button = try XCTUnwrap(delegate.menuBar?.statusItem?.button)
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.workspaces.flatMap(\.sessions).first)
        XCTAssertTrue(button.image === MenuBarStatusController.plainIcon)

        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: session.id)
        waitFor { button.image === MenuBarStatusController.dottedIcon }

        store.setAgentIndicator(AgentIndicator(status: .idle), forSession: session.id)
        waitFor { button.image === MenuBarStatusController.plainIcon }
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}
