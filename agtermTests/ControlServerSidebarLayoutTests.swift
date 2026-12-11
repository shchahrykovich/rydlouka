import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerSidebarLayoutTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!
    private var layout: SidebarLayout = .open

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            layout = GhosttyApp.shared.sidebarLayout
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-sidebar-layout-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            server = ControlServer(
                library: library,
                actions: AppActions(library: library),
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            GhosttyApp.shared.setSidebarLayout(layout)
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testSetsTheLayoutPersistsItAndEchoesTheResult() throws {
        let store = try XCTUnwrap(library.activeStore)
        for layout in [SidebarLayout.open, .nested] {
            let response = server.setSidebarLayout(layout == .open ? .open : .nested)
            XCTAssertEqual(response, ControlResponse(ok: true, result: ControlResult(text: layout.rawValue)))
            XCTAssertEqual(GhosttyApp.shared.sidebarLayout, layout)
            XCTAssertEqual(server.buildTree(in: store).sidebarLayout, layout.rawValue)
        }
        XCTAssertEqual(SettingsStore(directory: stateDir).load().sidebarLayout, "nested")
    }

    func testToggleSwitchesBothWays() {
        _ = server.setSidebarLayout(.open)
        XCTAssertEqual(server.setSidebarLayout(.toggle).result?.text, "nested")
        XCTAssertEqual(server.setSidebarLayout(.toggle).result?.text, "open")
    }

    func testAnUnchangedLayoutAnswersOkWithoutABroadcast() {
        _ = server.setSidebarLayout(.open)
        let posted = expectation(forNotification: .agtermAppearanceChanged, object: nil)
        posted.isInverted = true
        XCTAssertEqual(server.setSidebarLayout(.open).result?.text, "open")
        wait(for: [posted], timeout: 0.3)
    }
}
