import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `ControlServer`'s `session.icon` and `workspace.icon` arms.
@MainActor
final class ControlServerIconTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!
    private let image = UUID().uuidString.lowercased() + ".svg"

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-icon-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            let actions = AppActions(library: library)
            server = ControlServer(
                library: library,
                actions: actions,
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testTheServerOffersTheAppsIconStore() {
        XCTAssertEqual(server.iconStore?.directory, RowIconImages.shared.store.directory)
    }

    func testSessionIconSetsAndClears() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))

        let set = server.setSessionIcon(session.id.uuidString, window: nil, update: .set(image, variants: [.markedDark]))
        XCTAssertTrue(set.ok, set.error ?? "")
        XCTAssertEqual(set.result?.id, session.id.uuidString)
        XCTAssertEqual(session.icon, RowIcon(markedDark: image))

        _ = server.setSessionIcon(session.id.uuidString, window: nil, update: .clear(RowIconVariant.variants(marked: nil, dark: nil)))
        XCTAssertNil(session.icon)
    }

    func testWorkspaceIconSetsTheNamedWorkspaceAndRefusesTheRoot() throws {
        let store = try XCTUnwrap(library.activeStore)
        let work = store.addWorkspace(name: "icons")

        let set = server.setWorkspaceIcon(work.id.uuidString, window: nil, update: .set(image, variants: [.normalLight]))
        XCTAssertTrue(set.ok, set.error ?? "")
        XCTAssertEqual(store.workspaces.first { $0.id == work.id }?.icon, RowIcon(normalLight: image))
        XCTAssertFalse(server.setWorkspaceIcon("root", window: nil, update: .clear([.normalLight])).ok)
    }
}
