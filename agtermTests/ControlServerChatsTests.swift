import ClaudeUsage
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerChatsTests: ChatTestCase {
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        server = ControlServer(library: library, actions: actions,
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                               socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    override func tearDown() async throws {
        server = nil
        try await super.tearDown()
    }

    private func send(_ cmd: Command, _ target: String? = nil, change: (inout ControlArgs) -> Void = { _ in }) async -> ControlResponse {
        var args = ControlArgs()
        change(&args)
        return await server.dispatch(ControlRequest(cmd: cmd, target: target, args: args))
    }

    func testFoldersAreAddedListedShownAndRemoved() async throws {
        let added = await send(.folderAdd) { $0.path = self.stateDir.path; $0.workspace = self.work.uuidString }
        XCTAssertTrue(added.ok, added.error ?? "")
        let name = try XCTUnwrap(added.result?.folders?.first?.name)
        let list = await send(.folderList) { $0.workspace = self.work.uuidString }
        XCTAssertEqual(list.result?.folders?.map(\.name), ["app", "docs", name])

        try "x".write(toFile: app.path + "/a.txt", atomically: true, encoding: .utf8)
        let shown = await send(.folderShow, "app") { $0.path = "a.txt" }
        XCTAssertTrue(shown.ok, shown.error ?? "")
        XCTAssertEqual(store.shownFolderID, app.id)
        XCTAssertEqual(store.shownFolderPage?.folderState?.selected, "a.txt")
        let outside = await send(.folderShow, "app") { $0.path = "../docs" }
        XCTAssertEqual(outside.error, "no such file in the folder shown: ../docs")

        let removed = await send(.folderRemove, "app")
        XCTAssertTrue(removed.ok, removed.error ?? "")
        XCTAssertNil(store.shownFolderID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
        let again = await send(.folderRemove, "app")
        XCTAssertFalse(again.ok)
    }

    func testKeysOnSizesReachNothingHiddenAndEscapeLeavesTheFolder() async throws {
        for name in ["a.txt", "b.txt"] { try "x".write(toFile: app.path + "/" + name, atomically: true, encoding: .utf8) }
        let shown = await send(.folderShow, "app") { $0.path = "a.txt" }
        XCTAssertTrue(shown.ok, shown.error ?? "")
        let overlay = try XCTUnwrap(store.shownFolderPage)
        let page = try XCTUnwrap(HtmlOverlayRegistry.shared.existing(overlay.id) as? FilesPage)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = page.filesView
        page.focusTree()
        func press(_ characters: String, _ code: UInt16) throws {
            page.filesView.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
        }
        page.model.tree.setFilter("txt")
        try press("s", 1)
        XCTAssertEqual(store.shownFolderPage?.folderState?.sizes, true)
        try press("j", 38)
        XCTAssertEqual(store.shownFolderPage?.folderState?.selected, "a.txt")
        try press("\u{1b}", 53)
        XCTAssertEqual(store.windowView, .terminal)
    }

    func testAFolderIsMovedAndATerminalOpensInIt() async throws {
        let moved = await send(.folderMove, "docs") { $0.to = "top" }
        XCTAssertTrue(moved.ok, moved.error ?? "")
        let list = await send(.folderList) { $0.workspace = self.work.uuidString }
        XCTAssertEqual(list.result?.folders?.map(\.name), ["docs", "app"])

        let selected = store.selectedSessionID
        store.setFolderExpanded(docs.id, expanded: false)
        let opened = await send(.folderSession, "docs")
        let id = try XCTUnwrap(opened.result?.id.flatMap(UUID.init(uuidString:)), opened.error ?? "")
        XCTAssertEqual(store.folder(ofSession: id)?.id, docs.id)
        XCTAssertEqual(store.session(withID: id)?.initialCwd, docs.path)
        XCTAssertEqual(store.selectedSessionID, selected)
        XCTAssertEqual(store.folder(withID: docs.id)?.folder.isExpanded, true)
    }

    func testAFolderTakesOpenSessionsAndSessionMoveTakesThemOut() async throws {
        let first = try XCTUnwrap(store.addSession(toWorkspace: work, cwd: "/tmp", select: false))
        let second = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "other").id, cwd: "/tmp", select: false))
        let taken = await send(.folderTake, "docs") { $0.targets = [first.id.uuidString, second.id.uuidString] }
        XCTAssertEqual(taken.result?.folders?.first?.sessions, [first.id.uuidString, second.id.uuidString], taken.error ?? "")

        let companion = try store.addCompanion(to: first.id).get()
        let refused = await send(.folderTake, "app") { $0.targets = [companion.id.uuidString] }
        XCTAssertEqual(refused.error, "a companion moves into a folder only with its parent")
        let unknown = await send(.folderTake, "app") { $0.targets = [UUID().uuidString] }
        XCTAssertFalse(unknown.ok)

        let out = await server.dispatch(ControlRequest(cmd: .sessionMove, target: first.id.uuidString, args: ControlArgs(workspace: work.uuidString)))
        XCTAssertTrue(out.ok, out.error ?? "")
        XCTAssertNil(store.folder(ofSession: first.id))
    }

    func testTheSameFolderInTwoWorkspacesIsNamedWithItsWorkspace() async throws {
        let other = store.addWorkspace(name: "other").id
        let added = await send(.folderAdd) { $0.path = self.docs.path; $0.workspace = other.uuidString }
        XCTAssertEqual(added.result?.folders?.first?.workspaceName, "other")
        let opened = await send(.folderSession, "docs") { $0.workspace = self.work.uuidString }
        let id = try XCTUnwrap(opened.result?.id.flatMap(UUID.init(uuidString:)), opened.error ?? "")
        XCTAssertEqual(store.folder(ofSession: id)?.id, docs.id)
        let removed = await send(.folderRemove, "docs") { $0.workspace = other.uuidString }
        XCTAssertTrue(removed.ok, removed.error ?? "")
        XCTAssertNotNil(store.folder(withID: docs.id))
    }

    func testATaskWithoutAChatIsAnsweredInTheFirstChannelOfTheWorkspace() async throws {
        let number = try channel()
        let given = await send(.folderTask, "docs") { $0.text = "add a page" }
        XCTAssertTrue(given.ok, given.error ?? "")
        let agent = try XCTUnwrap(given.result?.id.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(chats.chat(ofAgent: agent), number)

        let other = try chats.create("deploys", in: work).number
        try chats.setAgent(agent, chat: other)
        let passed = await send(.folderTask, "app") { $0.text = "deploy"; $0.session = agent.uuidString }
        let second = try XCTUnwrap(passed.result?.id.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(chats.chat(ofAgent: second), other, "an agent's own chat comes first")
    }

    func testAnAgentWritesUnderTheNameOfItsFolder() async throws {
        let number = try channel()
        let agent = try await center.give("x", to: docs, chat: number).session
        let sent = await send(.chatSend) { $0.chat = number; $0.text = "done"; $0.session = agent.uuidString }
        XCTAssertEqual(sent.result?.chatMessages?.first?.name, "docs")
        _ = await send(.chatSend) { $0.chat = number; $0.text = "hello" }
        XCTAssertEqual(try messages(number), ["docs: done", "Script: hello"])

        let read = await send(.chatRead) { $0.chat = number; $0.after = sent.result?.id }
        XCTAssertEqual(read.result?.chatMessages?.map(\.text), ["hello"])
        let gone = await send(.chatSend) { $0.chat = 99; $0.text = "x" }
        XCTAssertEqual(gone.error, "there is no chat 99")
    }

    func testAnAutomationWritesInAChannelUnderItsOwnName() async throws {
        center.automations = { AutomationFixture.snapshot([AutomationFixture.node("nightly")]) }
        let number = try channel()
        let sent = await send(.chatSend) { $0.chat = number; $0.text = "done"; $0.job = "nightly" }
        XCTAssertEqual(sent.result?.chatMessages?.first?.name, "nightly")
        _ = await send(.chatSend) { $0.chat = number; $0.text = "hello"; $0.job = "unknown" }
        XCTAssertEqual(try messages(number), ["nightly: done", "Script: hello"])

        let written = try chats.read(number, after: 0, limit: 10)
        XCTAssertEqual(written.map(center.isAutomation), [true, false])
    }

    func testAChannelIsMadeShownRenamedAndRemoved() async throws {
        let made = await send(.chatNew) { $0.workspace = self.work.uuidString }
        let number = try XCTUnwrap(made.result?.chats?.first?.number)
        XCTAssertEqual(made.result?.chats?.first?.name, "general")
        _ = await send(.chatShow) { $0.chat = number }
        let tree = await send(.tree)
        XCTAssertEqual(tree.result?.tree?.shownChat, number)

        let renamed = await send(.chatRename) { $0.chat = number; $0.name = "News Room" }
        XCTAssertEqual(renamed.result?.chats?.first?.name, "news-room")
        let removed = await send(.chatRemove) { $0.chat = number }
        XCTAssertTrue(removed.ok, removed.error ?? "")
        XCTAssertNil(store.shownChat)
        let list = await send(.chatList)
        XCTAssertEqual(list.result?.chats?.map(\.number), [ChatChannel.commonNumber])
        let common = await send(.chatRemove) { $0.chat = ChatChannel.commonNumber }
        XCTAssertFalse(common.ok)
    }

    func testOnlyAnAgentCanWait() async throws {
        let number = try channel()
        let agent = try await center.give("x", to: docs, chat: number).session
        let waits = await send(.chatWaits) { $0.command = "git push"; $0.session = agent.uuidString }
        XCTAssertTrue(waits.ok, waits.error ?? "")
        XCTAssertEqual(chats.waits[agent]?.command, "git push")
        _ = await send(.chatWaits) { $0.session = agent.uuidString }
        XCTAssertNil(chats.waits[agent])
        let stranger = await send(.chatWaits) { $0.command = "ls"; $0.session = UUID().uuidString }
        XCTAssertEqual(stranger.error, "this session is not an agent of a chat")
    }
}
