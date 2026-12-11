#if os(macOS)
import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct ChatCommandsTests {
    private func request(_ argv: String...) throws -> ControlRequest {
        var request = try #require(try Agtermctl.parseAsRoot(argv) as? any RequestCommand).makeRequest()
        // the session this test runs in, when it runs in one
        request.args?.session = nil
        return request
    }

    private func args(_ change: (inout ControlArgs) -> Void) -> ControlArgs {
        var args = ControlArgs()
        change(&args)
        return args
    }

    @Test func folderCommandsSayWhichFolder() throws {
        #expect(try request("folder", "add", "/work/../work/app", "--workspace", "w1")
            == ControlRequest(cmd: .folderAdd, args: args { $0.path = "/work/app"; $0.workspace = "w1" }))
        #expect(try request("folder", "add", "~/x").args?.path == NSHomeDirectory() + "/x")
        #expect(try request("folder", "list") == ControlRequest(cmd: .folderList, args: ControlArgs()))
        #expect(try request("folder", "show", "app", "--file", "a.md", "--window", "w")
            == ControlRequest(cmd: .folderShow, target: "app", args: args { $0.path = "a.md"; $0.window = "w" }))
        #expect(try request("folder", "task", "app", "add", "a page", "--chat", "3")
            == ControlRequest(cmd: .folderTask, target: "app", args: args { $0.text = "add a page"; $0.chat = 3 }))
        #expect(try request("folder", "move", "app", "--to", "top", "--workspace", "w1")
            == ControlRequest(cmd: .folderMove, target: "app", args: args { $0.to = "top"; $0.workspace = "w1" }))
        #expect(try request("folder", "session", "app") == ControlRequest(cmd: .folderSession, target: "app", args: ControlArgs()))
        #expect(try request("folder", "take", "app") == ControlRequest(cmd: .folderTake, target: "app", args: args { $0.targets = ["active"] }))
        #expect(try request("folder", "take", "app", "--target", "s1", "--target", "s2", "--workspace", "w1")
            == ControlRequest(cmd: .folderTake, target: "app", args: args { $0.targets = ["s1", "s2"]; $0.workspace = "w1" }))
        #expect(try request("folder", "remove", "app") == ControlRequest(cmd: .folderRemove, target: "app", args: ControlArgs()))
    }

    @Test func chatCommandsTakeANumber() throws {
        #expect(try request("chat", "list") == ControlRequest(cmd: .chatList, args: ControlArgs()))
        #expect(try request("chat", "send", "3", "the build", "is ready")
            == ControlRequest(cmd: .chatSend, args: args { $0.chat = 3; $0.text = "the build is ready" }))
        #expect(try request("chat", "read", "3", "--after", "7", "--limit", "5")
            == ControlRequest(cmd: .chatRead, args: args { $0.chat = 3; $0.after = "7"; $0.limit = 5 }))
        #expect(try request("chat", "new", "deploys", "--workspace", "w1")
            == ControlRequest(cmd: .chatNew, args: args { $0.name = "deploys"; $0.workspace = "w1" }))
        #expect(try request("chat", "show", "1") == ControlRequest(cmd: .chatShow, args: args { $0.chat = 1 }))
        #expect(try request("chat", "rename", "3", "news") == ControlRequest(cmd: .chatRename, args: args { $0.chat = 3; $0.name = "news" }))
        #expect(try request("chat", "remove", "3") == ControlRequest(cmd: .chatRemove, args: args { $0.chat = 3 }))
        #expect(throws: (any Error).self) { try request("chat", "send", "text") }
    }

    @Test func aCommandSaysWhichSessionOrJobItRunsIn() {
        func signed(_ environment: [String: String]) -> ControlArgs {
            args { $0.sign(environment) }
        }
        #expect(signed(["RYDLOUKA_JOB_ID": "daily-deal-check"]) == args { $0.job = "daily-deal-check" })
        #expect(signed(["AGTERM_SESSION_ID": "s1"]) == args { $0.session = "s1" })
        #expect(signed(["RYDLOUKA_JOB_ID": " ", "AGTERM_SESSION_ID": ""]) == ControlArgs())
    }

    @Test func theHookNamesTheSessionAndWhatItAsks() {
        func command(_ payload: String, session: String? = "s1") -> ControlRequest? {
            ChatCommands.Waits.request(payload: Data(payload.utf8), environment: session.map { ["AGTERM_SESSION_ID": $0] } ?? [:])
        }
        #expect(command(#"{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}"#)
            == ControlRequest(cmd: .chatWaits, args: args { $0.session = "s1"; $0.command = "git push origin main" }))
        #expect(command(#"{"tool_name":"Edit","tool_input":{"file_path":"/a.md"}}"#)?.args?.command == "Edit /a.md")
        #expect(command(#"{"tool_name":"AskUserQuestion","tool_input":{}}"#)?.args?.command == "AskUserQuestion")
        #expect(command("{}", session: nil) == nil)
        #expect(command("no json") == nil)
    }

    @Test func listsAreReadable() throws {
        var common = ControlChatNode(ChatChannel(number: 1, workspace: nil, name: "general"), unread: 2)
        let channel = ControlChatNode(ChatChannel(number: 3, workspace: UUID(), name: "general"), workspaceName: "site")
        #expect(SocketClient.formatChats([common, channel]) == "1  # general  (all workspaces)  2 unread\n3  # general  (site)")
        common.unread = nil
        let message = ControlChatMessage(ChatMessage(id: 7, chat: 1, at: Date(timeIntervalSince1970: 0), author: .agent, name: "app",
                                                     text: "one\n\u{1B}[31mtwo"))
        #expect(SocketClient.formatMessages([message], zone: try #require(TimeZone(identifier: "UTC"))) == "[7] 1970-01-01 00:00 app: one\n[31mtwo")
    }
}
#endif
