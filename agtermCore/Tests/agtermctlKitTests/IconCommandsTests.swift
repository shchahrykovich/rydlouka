import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct IconCommandsTests {
    private let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg"/>"#.utf8)

    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    private func message(_ argv: [String]) -> String? {
        do {
            _ = try request(argv)
            return nil
        } catch {
            return Agtermctl.message(for: error)
        }
    }

    private func file(_ data: Data) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("icon-\(UUID().uuidString).svg")
        try data.write(to: url)
        return url.path
    }

    @Test func sessionIconSetReadsTheFileAndMapsFlaggedToMarked() throws {
        let req = try request(["session", "icon", "set", try file(svg), "--state", "flagged", "--theme", "dark", "--target", "s1"])

        var args = ControlArgs(mode: "set")
        args.iconData = svg.base64EncodedString()
        args.iconState = "marked"
        args.iconTheme = "dark"
        #expect(req == ControlRequest(cmd: .sessionIcon, target: "s1", args: args))
    }

    @Test func workspaceIconClearTakesFocusedAndNoImage() throws {
        let req = try request(["workspace", "icon", "clear", "--state", "focused", "--target", "w1"])

        var args = ControlArgs(mode: "clear")
        args.iconState = "marked"
        #expect(req == ControlRequest(cmd: .workspaceIcon, target: "w1", args: args))
    }

    @Test func standardInputIsReadForADash() throws {
        let parsed = try #require(try Agtermctl.parseAsRoot(["session", "icon", "set", "-"]) as? agtermctlKit.Session.Icon)

        let args = try parsed.icon.args(stdin: { svg })

        #expect(args.iconData == svg.base64EncodedString())
    }

    @Test func theHiddenDataOptionPassesThrough() throws {
        let req = try request(["workspace", "icon", "set", "--data=QUJD", "--target", "w"])

        #expect(req.args?.iconData == "QUJD")
    }

    @Test(arguments: [
        (["session", "icon", "set"], "icon set takes one image file (or - for stdin)"),
        (["session", "icon", "clear", "x.svg"], "icon clear takes no image"),
        (["session", "icon", "paint"], "mode must be set or clear"),
        (["session", "icon", "clear", "--state", "lit"], "--state must be normal or marked"),
        (["session", "icon", "clear", "--theme", "dusk"], "--theme must be light or dark"),
        (["session", "icon", "set", "/nonexistent/icon.svg"], "cannot read /nonexistent/icon.svg"),
    ])
    func badInputIsRefusedBeforeSending(_ tc: ([String], String)) {
        #expect(message(tc.0)?.contains(tc.1) == true)
    }

    @Test func aFileThatIsNotAnImageIsRefusedBeforeSending() throws {
        let refusal = message(["session", "icon", "set", try file(Data("hello".utf8))])
        #expect(refusal?.contains("the image is neither SVG nor PNG") == true)
    }

    @Test func iconGetNamesTheImage() throws {
        var args = ControlArgs()
        args.icon = "a.svg"
        #expect(try request(["icon", "get", "a.svg"]) == ControlRequest(cmd: .iconGet, args: args))
    }
}
