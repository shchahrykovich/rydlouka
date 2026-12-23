import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherChatTests {
    private let actions = MockControlActions()

    private func dispatch(_ cmd: Command, _ target: String? = nil, change: (inout ControlArgs) -> Void = { _ in }) async -> ControlResponse? {
        var args = ControlArgs(workspace: "w", window: "win")
        args.session = "s1"
        change(&args)
        return await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: cmd, target: target, args: args))
    }

    private let scope = ChatScope(workspace: "w", window: "win", session: "s1")

    @Test func everyFolderCommandReachesItsAction() async {
        _ = await dispatch(.folderAdd) { $0.path = "/work/app" }
        _ = await dispatch(.folderList)
        _ = await dispatch(.folderShow, "app") { $0.path = "README.md" }
        _ = await dispatch(.folderTask, " app ") { $0.text = " add a page "; $0.chat = 3 }
        _ = await dispatch(.folderMove, "app") { $0.to = "top" }
        _ = await dispatch(.folderSession, "app")
        _ = await dispatch(.folderTake, "app")
        _ = await dispatch(.folderTake, "app") { $0.targets = ["s2", "s3"] }
        _ = await dispatch(.folderRemove, "app")
        #expect(actions.calls == [
            .folder(.add(path: "/work/app"), scope), .folder(.list, scope), .folder(.show("app", file: "README.md", list: nil), scope),
            .folder(.task("app", text: "add a page", chat: 3), scope), .folder(.move("app", .top), scope), .folder(.session("app"), scope),
            .folder(.take("app", sessions: ["active"]), scope), .folder(.take("app", sessions: ["s2", "s3"]), scope), .folder(.remove("app"), scope)
        ])
    }

    @Test func everyChatCommandReachesItsAction() async {
        _ = await dispatch(.chatList)
        _ = await dispatch(.chatNew)
        _ = await dispatch(.chatNew) { $0.name = "deploys" }
        _ = await dispatch(.chatSend) { $0.chat = 3; $0.text = "done" }
        _ = await dispatch(.chatSend) { $0.chat = 3; $0.files = ["/tmp/chart.png"] }
        _ = await dispatch(.chatRead) { $0.chat = 3 }
        _ = await dispatch(.chatRead) { $0.chat = 3; $0.after = "7"; $0.limit = 5 }
        _ = await dispatch(.chatShow) { $0.chat = 1 }
        _ = await dispatch(.chatRename) { $0.chat = 3; $0.name = "news" }
        _ = await dispatch(.chatRemove) { $0.chat = 3 }
        _ = await dispatch(.chatWaits) { $0.command = "git push" }
        #expect(actions.calls == [
            .chat(.list, scope), .chat(.new(name: nil), scope), .chat(.new(name: "deploys"), scope), .chat(.send(3, text: "done", files: []), scope),
            .chat(.send(3, text: "", files: ["/tmp/chart.png"]), scope), .chat(.read(3, after: 0, limit: 50), scope), .chat(.read(3, after: 7, limit: 5), scope), .chat(.show(1), scope),
            .chat(.rename(3, name: "news"), scope), .chat(.remove(3), scope), .chat(.waits(command: "git push"), scope)
        ])
    }

    @Test func theJobOfARunReachesTheAction() async {
        _ = await dispatch(.chatSend) { $0.chat = 3; $0.text = "done"; $0.session = nil; $0.job = " nightly " }
        #expect(actions.calls == [.chat(.send(3, text: "done", files: []), ChatScope(workspace: "w", window: "win", job: "nightly"))])
    }

    @Test func incompleteRequestsAreRefusedBeforeAnyAction() async {
        #expect(await dispatch(.folderAdd) { $0.path = "app" }?.error == "folder.add requires an absolute path")
        #expect(await dispatch(.folderShow)?.error == "folder.show requires a folder name or id")
        #expect(await dispatch(.folderTask, "app")?.error == "folder.task requires a task")
        #expect(await dispatch(.folderMove, "app")?.error == "folder.move --to must be up|down|top|bottom")
        #expect(await dispatch(.folderMove, "app") { $0.to = "left" }?.error == "folder.move --to must be up|down|top|bottom")
        #expect(await dispatch(.folderSession)?.error == "folder.session requires a folder name or id")
        #expect(await dispatch(.chatSend) { $0.text = "x" }?.error == "chat.send requires a chat number, see chat.list")
        #expect(await dispatch(.chatSend) { $0.chat = 1; $0.text = " \n" }?.error == "chat.send requires a text or a file")
        #expect(await dispatch(.chatSend) { $0.chat = 1; $0.files = ["chart.png"] }?.error == "chat.send --file takes absolute paths")
        #expect(await dispatch(.chatRead) { $0.chat = 1; $0.after = "x" }?.error == "chat.read --after takes a message id")
        #expect(await dispatch(.chatRead) { $0.chat = 1; $0.limit = 0 }?.error == "chat.read --limit takes 1 to 500")
        #expect(await dispatch(.chatRename) { $0.chat = 1 }?.error == "chat.rename requires a name")
        #expect(await dispatch(.chatWaits) { $0.session = nil }?.error == "chat.waits requires a session")
        #expect(actions.calls.isEmpty)
    }
}
