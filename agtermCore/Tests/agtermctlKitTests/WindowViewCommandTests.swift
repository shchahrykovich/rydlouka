import ArgumentParser
import Testing
import agtermCore
@testable import agtermctlKit

struct WindowViewCommandTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        guard let command = try Agtermctl.parseAsRoot(argv) as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test(arguments: WindowView.commandViews)
    func windowViewSendsTheView(_ view: WindowView) throws {
        #expect(try request(["window", "view", view.rawValue]) == ControlRequest(cmd: .windowView, args: ControlArgs(mode: view.rawValue)))
    }

    @Test func windowViewTakesAWindow() throws {
        #expect(try request(["window", "view", "usage", "--window", "abc"]) ==
            ControlRequest(cmd: .windowView, args: ControlArgs(mode: "usage", window: "abc")))
    }

    @Test func windowViewRejectsAnUnknownView() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["window", "view", "dashboard"]) }
    }

    @Test func windowViewRequiresAView() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["window", "view"]) }
    }
}
