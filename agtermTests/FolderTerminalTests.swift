import XCTest
@testable import agterm
import agtermCore

/// A terminal opened on a folder stays there although a start file of the user's shell ends with `cd`.
@MainActor
final class FolderTerminalTests: ChatTestCase {
    private func terminal(_ session: Session) -> GhosttySurfaceView {
        let view = agtermApp.makeSurface(for: session, store: store, env: [:], services: .init(
            library: library, actions: actions, zmxForegroundResolver: nil, spawnRegistry: nil, launchContext: agtermApp.LaunchSpawnContext()))
        session.surface = view
        return view
    }

    private func open(_ folder: WorkspaceFolder?, command: String? = nil) throws -> Session {
        try XCTUnwrap(store.addSession(toWorkspace: work, cwd: docs.path, command: command, folderID: folder?.id))
    }

    func testItGoesBackOnceWhenTheShellStartedElsewhere() throws {
        let view = terminal(try open(docs))
        XCTAssertEqual(view.commandBackToFolder(from: "/Users"), " cd -- " + CommandRestore.shellQuotedLine([docs.path]) + "\n")
        XCTAssertNil(view.commandBackToFolder(from: "/Users"), "later the user goes where they like")
    }

    func testItTypesNothingWhenTheShellIsThere() throws {
        XCTAssertNil(terminal(try open(docs)).commandBackToFolder(from: "/private" + docs.path))
    }

    func testOtherTerminalsAreLeftAlone() throws {
        XCTAssertNil(terminal(try open(nil)).commandBackToFolder(from: "/Users"))
        XCTAssertNil(terminal(try open(docs, command: "top")).commandBackToFolder(from: "/Users"), "it would type into the program")
        let gone = terminal(try open(docs))
        try FileManager.default.removeItem(atPath: docs.path)
        XCTAssertNil(gone.commandBackToFolder(from: "/Users"))
    }
}
